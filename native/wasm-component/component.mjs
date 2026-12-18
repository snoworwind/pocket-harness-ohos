// Run a synchronous WIT component through the interpreter-only Node bridge.
// Never hand a path, a URL, guest JS, or the process environment to the resolver.
import { closeSync, constants, fstatSync, openSync, readSync, writeSync } from 'node:fs';
import { randomBytes } from 'node:crypto';

const usage = `Usage: wasm-component [--list | --invoke NAME] [--] FILE [ARGS...]
  Default: call wasi:cli/run@0.2.x. No network, directories or host environment.
  --invoke NAME   call a WIT export (NAME or INTERFACE#METHOD), JSON arguments
  --list          list component interfaces without instantiating guest modules`;

function readComponent(path) {
  const fd = openSync(path, constants.O_RDONLY | constants.O_NONBLOCK);
  try {
    const stat = fstatSync(fd);
    if (!stat.isFile() || stat.size < 8 || stat.size > 64 * 1024 * 1024) {
      throw new Error('expected a regular component file (8 bytes to 64 MiB)');
    }
    const data = new Uint8Array(stat.size);
    for (let offset = 0; offset < data.length;) {
      const n = readSync(fd, data, offset, data.length - offset);
      if (!n) throw new Error('unexpected EOF');
      offset += n;
    }
    const header = [0, 97, 115, 109, 13, 0, 1, 0];
    if (!header.every((v, i) => v === data[i])) {
      throw new Error('expected a WebAssembly component; use wasm for core modules');
    }
    return data;
  } finally {
    closeSync(fd);
  }
}

// Object identity is the capability, never a numeric fd supplied by the guest.
function host(keys, argv) {
  const outputs = new WeakMap();
  function output(fd) {
    const handle = Object.create(null);
    outputs.set(handle, fd);
    return handle;
  }
  function checkedFd(handle) {
    if (!outputs.has(handle)) throw new Error('invalid output-stream');
    return outputs.get(handle);
  }
  function write(handle, bytes) {
    const fd = checkedFd(handle);
    if (Array.isArray(bytes) && bytes.every(v => Number.isInteger(v) && v >= 0 && v <= 255)) {
      bytes = Uint8Array.from(bytes);
    }
    if (!(bytes instanceof Uint8Array)) throw new Error('expected list<u8>');
    for (let i = 0; i < bytes.length;) {
      const n = writeSync(fd, bytes, i, bytes.length - i);
      if (!n) throw new Error('short write');
      i += n;
    }
    return { tag: 'ok' };
  }
  function flush(handle) {
    checkedFd(handle);
    return { tag: 'ok' };
  }
  const allowed = {
    'cli/environment': {
      'get-arguments': () => argv,
      'get-environment': () => [],
      'initial-cwd': () => null,
    },
    'cli/stdout': { 'get-stdout': () => output(1) },
    'cli/stderr': { 'get-stderr': () => output(2) },
    'io/error': {},
    'io/streams': {
      '[method]output-stream.check-write': handle => {
        checkedFd(handle);
        return { tag: 'ok', val: 4096n };
      },
      '[method]output-stream.write': write,
      '[method]output-stream.blocking-write-and-flush': write,
      '[method]output-stream.flush': flush,
      '[method]output-stream.blocking-flush': flush,
    },
    'random/random': {
      'get-random-u64': () => randomBytes(8).readBigUInt64LE(),
      'get-random-bytes': n => {
        if (typeof n !== 'bigint' || n < 0n || n > 1048576n) throw new Error('random byte limit');
        return randomBytes(Number(n));
      },
    },
    'clocks/monotonic-clock': { now: () => process.hrtime.bigint(), resolution: () => 1n },
    'clocks/wall-clock': {
      now: () => {
        const ms = Date.now();
        return { seconds: BigInt(Math.floor(ms / 1000)), nanoseconds: (ms % 1000) * 1000000 };
      },
      resolution: () => ({ seconds: 0n, nanoseconds: 1000000 }),
    },
  };
  const imports = Object.create(null);
  for (const key of keys) {
    const name = /^wasi:([a-z-]+\/[a-z-]+)@0\.2\.\d+$/.exec(key)?.[1];
    if (!name || !Object.hasOwn(allowed, name)) throw new Error(`unsupported component import: ${key}`);
    imports[key] = Object.assign(Object.create(null), allowed[name]);
  }
  return imports;
}

async function main(args) {
  if (args[0] === '--help' || args[0] === '-h') return console.log(usage);
  const list = args[0] === '--list';
  const invoke = args[0] === '--invoke';
  if (list || invoke) args.shift();
  const name = invoke && args.shift();
  if (args[0] === '--') args.shift();
  else if (args[0]?.startsWith('-')) throw new Error(usage);
  const path = args.shift();
  if (!path || (list && args.length) || (invoke && !name)) throw new Error(usage);
  if (!globalThis.WebAssembly?.wamrVersion || !process.execArgv.includes('--disallow-code-generation-from-strings')) {
    throw new Error('requires the WAMR Node bridge and --disallow-code-generation-from-strings');
  }
  const bytes = readComponent(path);
  const params = invoke ? args.map(arg => JSON.parse(arg)) : [];
  const { createComponent } = await import('./jsco.mjs');
  let instances = 0;
  const modules = [];
  const component = await createComponent(bytes, {
    noJspi: true,
    validateTypes: true,
    compileStreaming(response) {
      // The resolver starts core loads eagerly, including for --list. Observe
      // failures immediately and wait for them before publishing any result.
      const task = WebAssembly.compileStreaming(response);
      task.catch(() => {});
      modules.push(task);
      return task;
    },
    async wasmInstantiate(module, imports) {
      if (++instances > 8) throw new Error('at most 8 core instances');
      for (const item of WebAssembly.Module.imports(module)) {
        if (item.kind !== 'function') throw new Error(`unsupported core import kind: ${item.kind}`);
        if (!Object.hasOwn(imports, item.module) || !Object.hasOwn(imports[item.module], item.name)) {
          throw new Error('unbound core import');
        }
      }
      return WebAssembly.instantiate(module, imports);
    },
  });
  await Promise.all(modules);
  const keys = component.exports();
  if (list) return console.log(JSON.stringify({ imports: component.imports(), exports: keys }));
  const imports = host(component.imports(), [path, ...args]);
  const [key, method] = invoke ? name.split('#') : [keys.find(k => /^wasi:cli\/run@0\.2\.\d+$/.test(k))];
  if (invoke && (method === '' || name.split('#').length > 2)) throw new Error(usage);
  if (!key || !keys.includes(key)) throw new Error('missing component entry; check --list or use --invoke NAME');
  const instance = await component.instantiate(imports);
  try {
    if (!Object.hasOwn(instance.exports, key)) throw new Error('missing component export');
    const entry = instance.exports[key];
    if (invoke) {
      if (method && (!entry || typeof entry !== 'object' || !Object.hasOwn(entry, method))) {
        throw new Error('missing WIT interface method');
      }
      const fn = method ? entry[method] : entry;
      if (typeof fn !== 'function') throw new Error('expected a WIT function');
      const value = await fn(...params);
      if (value !== undefined) console.log(JSON.stringify(value, (_, v) => typeof v === 'bigint' ? String(v) : v));
    } else {
      if (!Object.hasOwn(entry, 'run') || typeof entry.run !== 'function') throw new Error('no CLI run function');
      const result = await entry.run();
      if (result?.tag === 'err') process.exitCode = 1;
      else if (result?.tag !== 'ok') throw new Error('expected CLI result<_, _>');
    }
  } finally {
    instance.dispose();
  }
}

try {
  await main(process.argv.slice(2));
} catch (error) {
  console.error(`wasm-component: ${error.message}`);
  process.exitCode = 1;
}

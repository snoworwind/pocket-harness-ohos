'use strict';

// Install *after* the fetch and TypeScript shims. Node's internal Wasm bindings
// are not replaced, even when this opt-in JS compatibility layer is active.
if (process.env.IEC_WASM_NODE === '1' && typeof globalThis.WebAssembly === 'undefined') {
  const { load, access } = require('./harmony_wasm.node');
  // Node 26 assigns a V8 detach key in markAsUntransferable; that breaks
  // the native buffer finalizer. N-API already owns this backing store.
  const modules = new WeakMap();
  const memories = new WeakMap();
  const internal = Symbol('WAMR export');
  const page = 65536;
  class CompileError extends Error {}
  class LinkError extends Error {}
  class RuntimeError extends Error {}
  for (const type of [CompileError, LinkError, RuntimeError]) {
    Object.defineProperty(type.prototype, 'name', { value: type.name, configurable: true });
  }
  function wrap(ErrorClass, callback) {
    try { return callback(); } catch (err) {
      if (err?.code !== 'ERR_WAMR') throw err;
      throw new ErrorClass(err.message, { cause: err });
    }
  }
  function bytesOf(source) {
    if (ArrayBuffer.isView(source)) source = new Uint8Array(source.buffer, source.byteOffset, source.byteLength);
    else if (source instanceof ArrayBuffer) source = new Uint8Array(source);
    else throw new TypeError('expected a Wasm BufferSource');
    if (source.byteLength > 64 * 1024 * 1024) throw new CompileError('module exceeds 64 MiB');
    return new Uint8Array(source).buffer;
  }
  function metadata(module) {
    const meta = modules.get(module);
    if (!meta) throw new TypeError('expected WebAssembly.Module');
    return meta;
  }
  class Module {
    constructor(source) {
      const bytes = bytesOf(source);
      modules.set(this, { bytes, ...wrap(CompileError, () => load(bytes)) });
    }
    static imports(module) { return metadata(module).imports.map(item => ({ ...item })); }
    static exports(module) { return metadata(module).exports.map(({ name, kind }) => ({ name, kind })); }
    static customSections(module, name) {
      // The engine has already validated the complete section framing.
      const data = new Uint8Array(metadata(module).bytes);
      let pos = 8;
      function u32() {
        let value = 0;
        for (let shift = 0; shift < 35 && pos < data.length; shift += 7) {
          const byte = data[pos++];
          value |= (byte & 127) << shift;
          if (!(byte & 128)) return value >>> 0;
        }
        throw new CompileError('invalid section length');
      }
      const sections = [];
      while (pos < data.length) {
        const id = data[pos++];
        const end = u32() + pos;
        if (!id) {
          const length = u32();
          if (new TextDecoder().decode(data.subarray(pos, pos + length)) === name) {
            sections.push(data.slice(pos + length, end).buffer);
          }
        }
        pos = end;
      }
      return sections;
    }
  }
  function index(n) {
    n = Math.trunc(+n);
    if (!(n >= 0 && n <= 0xffffffff)) throw new RangeError('invalid wasm32 index');
    return n;
  }
  function leb(n) { return n < 128 ? [n] : [128 | (n & 127), ...leb(n >>> 7)]; }
  let syncMemory;
  class Memory {
    #handle; #buffer;
    static {
      // Run at every guest -> JS boundary, including callbacks reached from
      // start. Do not allocate a buffer until JS actually asks for one.
      syncMemory = memory => {
        const buffer = memory?.#buffer;
        if (!buffer) return;
        if (buffer.detached) memory.#buffer = undefined;
        else if (buffer.byteLength !== access(memory.#handle, 1, 0) * page) {
          access(memory.#handle, 4, 0, buffer);
          memory.#buffer = undefined;
        }
      };
    }
    constructor(descriptor, handle) {
      if (descriptor !== internal) {
        if (descriptor.shared || descriptor.address === 'i64') throw new TypeError('requires unshared wasm32 memory');
        const n = index(descriptor.initial);
        const max = Math.min(index(descriptor.maximum ?? 4096), 4096);
        if (n > max) throw new RangeError('memory exceeds maximum');
        // Allocate through the same WAMR path used for exported memories:
        // (module (memory initial maximum)). No copy on import or re-export.
        const section = [1, 1, ...leb(n), ...leb(max)];
        handle = load(Uint8Array.of(0, 97, 115, 109, 1, 0, 0, 0, 5, section.length, ...section).buffer, []);
      }
      this.#handle = handle;
      memories.set(this, handle);
    }
    get buffer() {
      syncMemory(this);
      return this.#buffer ??= access(this.#handle, 1, 1);
    }
    grow(delta) {
      delta = index(delta);
      const n = this.buffer.byteLength / page;
      wrap(RangeError, () => access(this.#handle, 1, 0, delta));
      access(this.#handle, 4, 0, this.#buffer);
      this.#buffer = undefined;
      return n;
    }
  }
  class Global {
    #handle; #idx; #convert; #value; #mutable;
    constructor(descriptor, value, idx) {
      if (descriptor === internal) { this.#handle = value; this.#idx = idx; return; }
      const type = descriptor.value;
      this.#convert = new Map([['i32', n => n | 0], ['i64', n => BigInt.asIntN(64, n)],
        ['f32', Math.fround], ['f64', Number]]).get(type);
      if (!this.#convert) throw new TypeError('unsupported global type');
      this.#mutable = !!descriptor.mutable;
      this.#value = this.#convert(value ?? (type === 'i64' ? 0n : 0));
    }
    get value() { return this.#handle ? access(this.#handle, 2, this.#idx) : this.#value; }
    set value(v) {
      if (this.#handle) wrap(TypeError, () => access(this.#handle, 2, this.#idx, v));
      else if (this.#mutable) this.#value = this.#convert(v);
      else throw new TypeError('immutable global');
    }
    valueOf() { return this.value; }
  }
  class Table {
    #handle; #idx; #func;
    constructor(token, handle, idx, func) {
      if (token !== internal) throw new TypeError('only exported funcref tables are supported');
      this.#handle = handle; this.#idx = idx; this.#func = func;
    }
    get length() { return access(this.#handle, 3, this.#idx); }
    get(n) {
      const id = wrap(RangeError, () => access(this.#handle, 3, this.#idx, index(n)));
      return id === 0xffffffff ? null : this.#func(id);
    }
  }
  class Instance {
    #exports;
    constructor(module, imports = {}) {
      const meta = metadata(module);
      let memory;
      const callbacks = meta.imports.map(({ module, name, kind }) => {
        const v = imports[module]?.[name];
        if (kind === 'memory') {
          if (!memories.has(v)) throw new LinkError(`expected Memory import ${module}.${name}`);
          memory = v;
          return memories.get(v);
        }
        if (kind === 'function' && typeof v === 'function') return (...args) => {
          syncMemory(memory);
          return v(...args);
        };
        return kind === 'global' && v instanceof Global ? v.value : v;
      });
      let handle;
      try { handle = wrap(LinkError, () => load(meta.bytes, callbacks)); }
      finally { syncMemory(memory); }
      const functions = new Map();
      const func = idx => {
        if (!functions.has(idx)) functions.set(idx, (...args) => {
          try { return wrap(RuntimeError, () => access(handle, 0, idx, callbacks, args)); }
          finally { syncMemory(memory); }
        });
        return functions.get(idx);
      };
      const out = Object.create(null);
      for (const { kind, index, name } of meta.exports) {
        if (kind === 'function') out[name] = func(index);
        if (kind === 'global') out[name] = new Global(internal, handle, index);
        if (kind === 'table') out[name] = new Table(internal, handle, index, func);
        if (kind === 'memory') out[name] = memory ??= new Memory(internal, handle);
      }
      this.#exports = Object.freeze(out);
    }
    get exports() { return this.#exports; }
  }
  function validate(source) {
    try { new Module(source); return true; }
    catch (error) { if (error instanceof CompileError) return false; throw error; }
  }
  async function compile(source) { return new Module(source); }
  async function instantiate(source, imports) {
    if (modules.has(source)) return new Instance(source, imports);
    const module = new Module(source);
    return { module, instance: new Instance(module, imports) };
  }
  async function compileStreaming(response) {
    const r = await response;
    if (!r?.ok || r.headers?.get('content-type')?.toLowerCase() !== 'application/wasm') {
      throw new TypeError('expected successful application/wasm response');
    }
    return compile(await r.arrayBuffer());
  }
  async function instantiateStreaming(response, imports) {
    const module = await compileStreaming(response);
    return { module, instance: new Instance(module, imports) };
  }
  const api = { Module, Instance, Memory, Global, Table, CompileError, LinkError, RuntimeError,
    validate, compile, compileStreaming, instantiate, instantiateStreaming };
  Object.defineProperty(api, 'wamrVersion', { value: '2.4.6' });
  Object.defineProperty(globalThis, 'WebAssembly', { value: api, writable: true, configurable: true });
}

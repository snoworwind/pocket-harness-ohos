'use strict';

// Explicit host suite, not part of the Windows tests: Linux + WABT + addon.
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const path = require('node:path');
const preload = path.resolve(process.argv[2]);
assert.equal(typeof globalThis.WebAssembly, 'undefined', 'run with --jitless');
delete process.env.IEC_WASM_NODE;
require(preload);
assert.equal(typeof globalThis.WebAssembly, 'undefined');
delete require.cache[preload];
process.env.IEC_WASM_NODE = '1';
require(preload);
const W = WebAssembly;
assert.equal(W.wamrVersion, '2.4.6');
const wat = s => execFileSync('wat2wasm', ['-', '--output=-'], { input: `(module ${s})` });
const fixture = wat(`
  (import "env" "offset" (global $offset i32))
  (import "env" "map" (func $map (param i32) (result i32)))
  (memory (export "memory") 1 3)
  (global (export "g") (mut i64) (i64.const 5))
  (table (export "table") 2 funcref)
  (elem (i32.const 0) $run)
  (func $run (export "run") (param i32) (result i32)
    (i32.add (global.get $offset) (call $map (local.get 0))))
  (func (export "echo") (param i64 f32 f64) (result i64 f32 f64)
    local.get 0 local.get 1 local.get 2)
  (func (export "store") (param i32) (i32.store (i32.const 0) (local.get 0)))
  (func (export "read") (result i32) (i32.load (i32.const 0)))
  (func (export "grow") (result i32) (memory.grow (i32.const 1)))
  (func (export "trap") unreachable)
`);

async function main() {
  const imports = { env: { offset: 2, map: x => 2 * x } };
  assert.ok(W.validate(fixture));
  assert.equal(W.validate(Buffer.alloc(8)), false);
  for (const body of [
    '(import "env\\00suffix" "f" (func))',
    '(import "env" "f\\00suffix" (func))',
    '(func (export "f\\00suffix"))',
  ]) {
    const nul = wat(body);
    assert.equal(W.validate(nul), false);
    assert.throws(() => new W.Module(nul), { name: 'CompileError', message: /embedded NUL/ });
  }
  let calls = 0;
  const hook = { env: { init() { calls++; } } };
  const imported = '(import "env" "init" (func $init))';
  const invalidStart = new W.Module(wat(`${imported} (start $init)`));
  assert.throws(() => new W.Instance(invalidStart, hook), { name: 'LinkError', message: /imported start/ });
  const reexport = new W.Module(wat(`${imported}
    (export "__post_instantiate" (func $init))
    (export "__wasm_call_ctors" (func $init))
    (export "_initialize" (func $init))
    (func $start call $init) (start $start)`));
  assert.equal(calls, 0);
  const hooks = new W.Instance(reexport, hook).exports;
  assert.equal(calls, 1); // only the local start, never the re-exported hooks
  hooks.__wasm_call_ctors();
  assert.equal(calls, 2);
  assert.throws(() => new W.Module(wat('(memory 4097)')), W.CompileError);
  assert.throws(() => new W.Instance(new W.Module(wat('(import "wasi_snapshot_preview1" "proc_exit" (func (param i32)))'))), W.LinkError);
  const padded = Buffer.concat([Buffer.from('xx'), fixture, Buffer.from('yy')]);
  const module = await W.compile(padded.subarray(2, -2));
  padded.fill(0);
  assert.ok(W.Module.imports(module).some(e => e.kind === 'function' && e.name === 'map'));
  assert.ok(W.Module.exports(module).some(e => e.kind === 'memory' && e.name === 'memory'));
  assert.throws(() => new W.Instance(module), W.LinkError);
  const a = new W.Instance(module, imports).exports;
  const b = (await W.instantiate(module, { env: { offset: 1, map: x => x } })).exports;
  assert.equal(a.run(20), 42);
  assert.equal(b.run(20), 21);
  assert.equal(a.table.get(0), a.run);
  assert.equal(a.table.get(1), null);
  assert.throws(() => a.table.get(2), RangeError);
  assert.equal(a.g.value, 5n);
  a.g.value = 2n ** 60n;
  assert.equal(a.g.value, 2n ** 60n);
  assert.deepEqual(a.echo(2n ** 61n + 1n, 1.5, -2.25), [2n ** 61n + 1n, 1.5, -2.25]);
  assert.throws(() => a.trap(), W.RuntimeError);
  assert.equal(a.run(20), 42);
  const error = new Error('expected');
  const throwing = new W.Instance(module, { env: { offset: 0, map: x => { if (x) throw error; return 7; } } });
  assert.throws(() => throwing.exports.run(1), e => e === error);
  assert.equal(throwing.exports.run(0), 7);
  const view = new Int32Array(a.memory.buffer);
  a.store(42);
  assert.equal(view[0], 42);
  view[0] = 13;
  assert.equal(a.read(), 13);
  assert.equal(b.read(), 0);
  assert.equal(a.grow(), 1);
  assert.equal(view.byteLength, 0);
  const old = a.memory.buffer;
  assert.equal(a.memory.grow(1), 2);
  assert.equal(old.byteLength, 0);
  assert.throws(() => a.memory.grow(1), RangeError);
  assert.equal(a.grow(), -1);
  assert.equal(a.read(), 13);
  const useMemory = new W.Module(wat(`
    (import "host" "mem" (memory 1 3)) (export "memory" (memory 0))
    (func (export "read") (result i32) (i32.load (i32.const 0)))
    (func (export "grow") (result i32) (memory.grow (i32.const 1)))`));
  const mem = new W.Memory({ initial: 0, maximum: 3 });
  assert.throws(() => new W.Instance(useMemory, { host: { mem } }), W.LinkError);
  assert.equal(mem.grow(1), 0);
  const shared = new W.Instance(useMemory, { host: { mem } }).exports;
  assert.equal(shared.memory, mem);
  const live = new Int32Array(mem.buffer);
  live[0] = 212;
  assert.equal(shared.read(), 212);
  assert.equal(shared.grow(), 1);
  assert.equal(live.byteLength, 0);
  assert.equal(mem.buffer.byteLength, 2 * 65536);
  assert.equal(new W.Instance(useMemory, { host: { mem: a.memory } }).exports.read(), 13);
  // Growth from start must detach a previously exposed view, even on a trap.
  for (const end of ['', 'unreachable']) {
    const mem = new W.Memory({ initial: 1, maximum: 3 });
    const before = new Uint8Array(mem.buffer);
    const start = new W.Module(wat(`(import "host" "mem" (memory 1 3))
      (func $init (drop (memory.grow (i32.const 1))) ${end}) (start $init)`));
    if (end) assert.throws(() => new W.Instance(start, { host: { mem } }), /unreachable/);
    else new W.Instance(start, { host: { mem } });
    assert.equal(before.byteLength, 0);
    assert.equal(mem.buffer.byteLength, 2 * 65536);
  }
  const callbackModule = new W.Module(wat(`
    (import "host" "notify" (func $notify)) (import "host" "mem" (memory 1 3))
    (func $run (export "run") (drop (memory.grow (i32.const 1))) call $notify)
    (start $run)`));
  const cbMem = new W.Memory({ initial: 1, maximum: 3 });
  let exposed = new Uint8Array(cbMem.buffer), notified = 0;
  const cb = new W.Instance(callbackModule, { host: { mem: cbMem, notify() {
    assert.equal(exposed.byteLength, 0); // before reading memory.buffer again
    exposed = new Uint8Array(cbMem.buffer);
    notified++;
  } } });
  cb.exports.run();
  assert.equal(notified, 2);
  const moved = (() => {
    const mem = new W.Memory({ initial: 1, maximum: 3 });
    const guest = new W.Instance(useMemory, { host: { mem } });
    const original = mem.buffer;
    assert.throws(() => structuredClone(original, { transfer: [original] }), { name: 'DataCloneError' });
    const transferred = new Int32Array(original.transfer());
    assert.equal(original.detached, true);
    transferred[0] = 42;
    assert.equal(guest.exports.read(), 42);
    assert.equal(guest.exports.grow(), 1);
    assert.equal(new Int32Array(mem.buffer)[0], 42);
    return transferred;
  })();
  const response = new Response(fixture, { headers: { 'content-type': 'application/wasm' } });
  assert.equal((await W.instantiateStreaming(Promise.resolve(response), imports)).instance.exports.run(20), 42);
  await assert.rejects(W.compileStreaming(new Response(fixture)), TypeError);
  const held = new Int32Array(new W.Instance(module, imports).exports.memory.buffer);
  held[0] = 12;
  for (let i = 0; i < 50; i++) new W.Instance(module, imports).exports.store(i);
  global.gc();
  await new Promise(resolve => setImmediate(resolve));
  global.gc();
  assert.equal(held[0], 12);
  assert.equal(moved[0], 42);
  console.log('WAMR addon: jitless host checks passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });

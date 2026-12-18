#!/usr/bin/env python3
"""Linux CPython: python3 test_python.py /absolute/path/to/libwasmcmd.so"""
import gc
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
import weakref

import pocket_wasm as wasm


def binary(body):
    with tempfile.TemporaryDirectory() as tmp:
        target = Path(tmp) / 'm.wasm'
        subprocess.run(['wat2wasm', '--enable-threads', '-', '-o', target],
                       input=f'(module {body})', text=True, check=True)
        return target.read_bytes()


class TestWasm(unittest.TestCase):
    def test_numeric(self):
        raw = binary('''(func (export "echo") (param i32 i64 f32 f64) (result i32 i64 f32 f64)
                          local.get 0 local.get 1 local.get 2 local.get 3)
                        (func (export "nop")) (func (export "ref") (param funcref))''')
        with wasm.loads(memoryview(raw)) as m:
            args = (-123, (1 << 56) + 1, -3.25, 1.75)
            self.assertEqual(m.exports.echo(*args), args)
            self.assertIsNone(m.call('nop'))
            with self.assertRaises(TypeError):
                m.exports.echo(1)
            with self.assertRaises(struct.error):
                m.exports.echo(1 << 32, 0, 0, 0)
            with self.assertRaises(wasm.WasmError):
                m.exports.ref(1)
            with self.assertRaises(wasm.WasmError):
                m.exports.missing()
            with self.assertRaises(ValueError):
                m.call('nop\0junk')

    def test_state_and_close(self):
        raw = binary('''(global $n (mut i32) (i32.const 0))
            (func (export "next") (result i32)
               (global.set $n (i32.add (global.get $n) (i32.const 1))) (global.get $n))''')
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'm.wasm'
            path.write_bytes(raw)
            with wasm.load(path) as first, wasm.loads(raw) as second:
                self.assertEqual(first.exports.next(), 1)
                self.assertEqual(first.exports.next(), 2)
                self.assertEqual(second.exports.next(), 1)
                first.close()
                first.close()
                with self.assertRaises(wasm.WasmError):
                    first.exports.next()
                self.assertEqual(second.exports.next(), 2)
            for _ in range(20):
                with wasm.loads(raw) as fresh:
                    self.assertEqual(fresh.exports.next(), 1)

    def test_memory(self):
        raw = binary('''(memory (export "memory") 1 2)
            (func (export "grow") (result i32) (memory.grow (i32.const 1)))
            (func (export "byte") (param i32) (result i32) (i32.load8_u (local.get 0)))''')
        with wasm.loads(bytearray(raw)) as m:
            self.assertEqual(m.memory_size, 65536)
            data = bytearray(b'\0\xffhi')
            m.write(65532, data)
            self.assertEqual(m.read(65532, 4), data)
            self.assertEqual(m.exports.byte(65533), 255)
            self.assertEqual(m.read(65536, 0), b'')
            for offset, length in [(65535, 2), (-1, 1), (0, -1), (2**64, 1), (0, 2**64)]:
                with self.assertRaises(IndexError):
                    m.read(offset, length)
            with self.assertRaises(IndexError):
                m.write(65536, data)
            self.assertEqual(m.exports.grow(), 1)
            m.write(65536, memoryview(data))
            self.assertEqual(m.read(65532, 8), data * 2)
        with self.assertRaises(wasm.WasmError):
            m.read(0, 0)
        for body in ['', '(memory 1)', '(memory (export "private") 1)']:
            with wasm.loads(binary(body)) as m, self.assertRaises(wasm.WasmError):
                m.read(0, 0)

    def test_callback_isolation(self):
        raw = binary('''(import "env" "f" (func $f (param i32 i64 f32 f64) (result f64)))
            (func (export "run") (result f64)
                (call $f (i32.const -2) (i64.const -3) (f32.const 0.5) (f64.const 1.25)))''')
        with wasm.loads(raw, imports={'f': lambda *a: sum(a)}) as m:
            self.assertEqual(m.exports.run(), -3.25)
            with self.assertRaises(wasm.WasmError):
                wasm.loads(raw)
            with wasm.loads(raw, imports={'f': lambda *a: 42}) as other:
                self.assertEqual(other.exports.run(), 42)
                self.assertEqual(m.exports.run(), -3.25)
            self.assertEqual(m.exports.run(), -3.25)

    def test_callback_memory_and_errors(self):
        raw = binary('''(import "env" "notify" (func $f)) (memory (export "memory") 1)
            (func (export "run") (call $f)) (func (export "trap") unreachable)''')
        def notify():
            with self.assertRaises(wasm.WasmError):
                m.close()
            with self.assertRaises(wasm.WasmError):
                m.exports.run()
            if not m.read(0, 1)[0]:
                m.write(0, b'!')
                raise ArithmeticError('callback failed')
            m.write(0, b'*')

        with wasm.loads(raw, imports={'notify': notify}) as m:
            with self.assertRaisesRegex(ArithmeticError, 'callback failed'):
                m.exports.run()
            with self.assertRaises(wasm.WasmError):
                m.exports.trap()
            self.assertIsNone(m.exports.run())
            self.assertEqual(m.read(0, 1), b'*')

    def test_reexported_callback_and_nested_instance(self):
        raw = binary('''(import "env" "f" (func (param i64) (result i64)))
            (export "run" (func 0))''')

        def nested(x):
            with wasm.loads(raw, imports={'f': lambda n: n + 1}) as other:
                return other.exports.run(x)

        with wasm.loads(raw, imports={'f': nested}) as m:
            self.assertEqual(m.exports.run(-(1 << 61)), -(1 << 61) + 1)
            self.assertEqual(m.exports.run(0), 1)

    def test_large_signature(self):
        raw = binary('(func (export "many") (param ' + 'i64 ' * 129 + '))')
        with wasm.loads(raw) as m, self.assertRaises(wasm.WasmError):
            m.exports.many(*(1,) * 129)

    def test_start_and_gc(self):
        raw = binary('''(import "env" "visit" (func $f (param i32)))
            (func $start (call $f (i32.const 7))) (start $start)''')
        seen = []
        m = wasm.loads(raw, imports={'visit': seen.append})
        self.assertEqual(seen, [7])
        ref = weakref.ref(m)
        del m
        gc.collect()
        self.assertIsNone(ref())
        with self.assertRaises(ZeroDivisionError):
            wasm.loads(raw, imports={'visit': lambda n: n / 0})

    def test_rejected(self):
        for body in ['(import "wasi_snapshot_preview1" "proc_exit" (func (param i32)))',
                     '(import "env" "memory" (memory 1))', '(memory 1 2 shared)',
                     '(import "env" "_f" (func))', '(import "elsewhere" "f" (func))',
                     '(import "env" "f" (func (result i32 i32)))',
                     '(import "env" "f" (func (param externref)))',
                     '(memory 4097)', '(func $s unreachable) (start $s)']:
            with self.subTest(body=body), self.assertRaises(wasm.WasmError):
                wasm.loads(binary(body), imports={'f': lambda: None})
        for data in [b'', b'not wasm', b'\0asm\1\0\0\0\xff']:
            with self.assertRaises(wasm.WasmError):
                wasm.loads(data)


if __name__ == '__main__':
    wasm._api = wasm._bind(str(Path(sys.argv.pop(1)).resolve(strict=True)))
    unittest.main()

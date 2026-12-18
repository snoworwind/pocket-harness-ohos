#!/usr/bin/env python3
"""Run against a host-built wasm command. Requires wat2wasm (WABT)."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SPAWN = '(import "wasi" "thread-spawn" (func $spawn (param i32) (result i32)))'
MEMORY = '(import "env" "memory" (memory 1 2 shared))'
THREADS = f'''(module {SPAWN} {MEMORY}
  (func (export "wasi_thread_start") (param $tid i32) (param $arg i32)
    (i32.atomic.store (i32.const 0) (local.get $arg))
    (drop (memory.atomic.notify (i32.const 0) (i32.const 1))))
  (func (export "run") (result i32)
    (if (i32.lt_s (call $spawn (i32.const 42)) (i32.const 1)) (then unreachable))
    (drop (memory.atomic.wait32 (i32.const 0) (i32.const 0) (i64.const 2000000000)))
    (i32.atomic.load (i32.const 0))))'''
ADD = '(module (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add))'
USE = '''(module (import "math" "add" (func $add (param i32 i32) (result i32)))
  (func (export "run") (result i32) i32.const 19 i32.const 23 call $add))'''


class Proposals(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)

    def build(self, wat, name='app.wasm'):
        subprocess.run(['wat2wasm', '--enable-threads', '-', '-o', name], input=wat,
                       check=True, text=True, cwd=self.work)

    def run_cli(self, *args, reject=False):
        result = subprocess.run([CLI, *args], timeout=8, capture_output=True, cwd=self.work)
        if reject:
            self.assertGreater(result.returncode, 0, result)
            self.assertTrue(result.stderr.strip(), result)
        else:
            self.assertEqual(result.returncode, 0, result)
        return result.stdout

    def test_simd(self):
        self.build('''(module (memory 1) (func (export "run") (result i32)
            i32.const 7 v128.const i32x4 5 13 20 3 i32.const 22 i32x4.splat
            i32x4.add v128.store i32.const 7 v128.load i32x4.extract_lane 2))''')
        self.assertEqual(self.run_cli('--invoke', 'run', 'app.wasm'), b'42\n')
        self.assertIn(b'simd128=yes', self.run_cli('--features', 'app.wasm'))
        self.build('(module (memory 1) (func (export "_start") i32.const 65521 v128.load drop))')
        self.run_cli('app.wasm', reject=True)

    def test_spawn(self):
        self.build(THREADS)
        self.assertIn(b'atomics=yes', self.run_cli('--features', 'app.wasm'))
        self.assertEqual(self.run_cli('--threads=1', '--invoke', 'run', 'app.wasm'), b'42\n')
        self.build(THREADS.replace(MEMORY, '(memory 1 2 shared)'))
        self.assertEqual(self.run_cli('--threads=2', '--invoke', 'run', 'app.wasm'), b'42\n')

    def test_spawn_initialization(self):
        # Initialization runs on the parent before the worker is counted.
        start = '''(func $init (if (i32.ge_s (call $spawn (i32.const 1)) (i32.const 0))
                                 (then unreachable))) (start $init)'''
        self.build(THREADS.replace(MEMORY, MEMORY + start))
        self.assertEqual(self.run_cli('--threads=1', '--invoke', 'run', 'app.wasm'), b'42\n')

    def test_worker_start_inherits_wasi(self):
        args = '''(import "wasi_snapshot_preview1" "args_sizes_get"
                         (func $args (param i32 i32) (result i32)))'''
        start = '''(export "memory" (memory 0))
          (func $init (if (call $args (i32.const 8) (i32.const 12)) (then unreachable)))
          (start $init)'''
        self.build(THREADS.replace(MEMORY, args + MEMORY + start))
        self.assertEqual(self.run_cli('--threads=1', '--invoke', 'run', 'app.wasm'), b'42\n')

    def test_thread_cap(self):
        self.build(f'''(module {SPAWN} {MEMORY}
          (func (export "wasi_thread_start") (param i32 i32) (loop $spin br $spin))
          (func (export "_start")
            (if (i32.lt_s (call $spawn (i32.const 1)) (i32.const 1)) (then unreachable))
            (if (i32.ge_s (call $spawn (i32.const 2)) (i32.const 0)) (then unreachable))))''')
        self.run_cli('--threads=1', 'app.wasm')

    def test_thread_grants(self):
        self.build(f'(module {SPAWN} {MEMORY} (func (export "_start")))')
        self.run_cli('app.wasm', '--threads=1', reject=True)
        for args in [('--threads=0',), ('--threads=9',), ('--threads=1', '--threads=2')]:
            self.run_cli(*args, 'app.wasm', reject=True)
        for memory in ['(memory 1)', '(import "env" "memory" (memory 1))',
                       '(import "env" "other" (memory 1 2 shared))']:
            self.build(f'(module {SPAWN} {memory} (func (export "_start")))')
            self.run_cli('--threads=2', 'app.wasm', reject=True)
        self.build('(module (memory 1 2 shared) (func (export "_start")))')
        self.run_cli('app.wasm', reject=True)

    def test_link(self):
        self.build(ADD, 'math.wasm')
        self.build(USE)
        args = ('--invoke', 'run', 'app.wasm')
        self.run_cli(*args, reject=True)
        self.assertEqual(self.run_cli('--link=math=math.wasm', *args), b'42\n')
        self.build(USE.replace('"math"', '"other"'))
        self.run_cli('--link=math=math.wasm', *args, reject=True)

    def test_multiple_links(self):
        self.build(ADD, 'math.wasm')
        self.build('(module (func (export "inc") (param i32) (result i32) local.get 0 i32.const 1 i32.add))',
                   'counter.wasm')
        self.build(USE.replace('(module', '(module (import "counter" "inc" '
                               '(func $inc (param i32) (result i32)))').replace('call $add', 'call $add call $inc'))
        args = ('--link=math=math.wasm', '--link=counter=counter.wasm', '--invoke', 'run', 'app.wasm')
        self.assertEqual(self.run_cli(*args), b'43\n')
        self.build(ADD.replace('i32.add', 'unreachable'), 'math.wasm')
        self.run_cli(*args, reject=True)

    def test_link_constraints(self):
        self.build(USE)
        for lib in [ADD.replace('"add"', '"sub"'),
                    '(module (func (export "add")))',
                    ADD.replace('(module', '(module (func $entry) (start $entry)'),
                    ADD.replace('(module', '(module (memory 1 2 shared)'),
                    ADD.replace('(module', '(module (import "env" "x" (func))'),
                    ADD.replace('(module', '(module (import "wasi_snapshot_preview1" "sched_yield" '
                                           '(func (result i32))) (memory (export "memory") 1)')]:
            with self.subTest(lib=lib):
                self.build(lib, 'math.wasm')
                self.run_cli('--link=math=math.wasm', '--invoke', 'run', 'app.wasm', reject=True)

    def test_link_options(self):
        self.build('(module (func (export "_start")))')
        self.build(ADD, 'math.wasm')
        for arg in ['--link=env=math.wasm', '--link=wasi=math.wasm', '--link=../a=math.wasm',
                    '--link=math=math.wasm', '--link==math.wasm', '--link=m=', '--threads=1']:
            self.run_cli('--link=math=math.wasm', arg, 'app.wasm', reject=True)


if __name__ == '__main__':
    CLI = Path(sys.argv.pop()).resolve(strict=True)
    unittest.main()

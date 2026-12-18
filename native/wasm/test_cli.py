#!/usr/bin/env python3
"""Linux host: python3 native/wasm/test_cli.py /path/to/wasm (requires wat2wasm)."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


# Preview 1: one iovec at 0, byte count at 8, read buffer at 4096.
IO = '''
  (import "wasi_snapshot_preview1" "fd_read" (func $read (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write" (func $write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (func $receive (param $fd i32) (result i32)
    (i32.store (i32.const 0) (i32.const 4096))
    (i32.store (i32.const 4) (i32.const 256))
    (if (call $read (local.get $fd) (i32.const 0) (i32.const 1) (i32.const 8)) (then unreachable))
    (i32.load (i32.const 8)))
  (func $send (param $fd i32) (param $ptr i32) (param $len i32)
    (i32.store (i32.const 0) (local.get $ptr))
    (i32.store (i32.const 4) (local.get $len))
    (if (call $write (local.get $fd) (i32.const 0) (i32.const 1) (i32.const 8)) (then unreachable)))
'''

MODULES = {
    'math': '''(module (func (export "add") (param i32 i32) (result i32)
                 (i32.add (local.get 0) (local.get 1))))''',
    'plain': '(module (func (export "_start")))',
    'numbers': '''(module (func (export "echo") (param i32 i64 f32 f64) (result i32 i64 f32 f64)
                  local.get 0 local.get 1 local.get 2 local.get 3))''',
    'large': '(module (memory 4097) (func (export "_start")))',
    'grow': '''(module (memory 1 65536) (func (export "_start")
               (if (i32.ne (memory.grow (i32.const 4096)) (i32.const -1)) (then unreachable))))''',
    'socket': '''(module (import "wasi_snapshot_preview1" "sock_open"
                 (func (param i32 i32 i32 i32) (result i32)))
                 (memory (export "memory") 1) (func (export "_start")))''',
    'js': '''(module (import "env" "alert" (func)) (func (export "_start")))''',
    'trap': '(module (func (export "_start") unreachable))',
    'loop': '(module (func (export "_start") (loop br 0)))',
    'init': '(module (func $init (loop br 0)) (start $init) (func (export "_start")))',
    'nul': r'(module (func (export "_start\00x")))',
    'imported_start': '''(module (import "env" "initialize" (func $init))
                         (start $init) (func (export "_start")))''',
    'labels': r'''(module (memory (export "buf") 1)
                  (global (export "flag") (mut i32) (i32.const 0))
                  (table (export "t") 1 funcref)
                  (func (export "escape\1b[0m")))''',
    'fixed': '(module (memory 2 2) (func (export "_start")))',
    'bulk': r'''(module (memory 1) (data (i32.const 0) "\fd\fe")
             (func (export "_start") i32.const 0 i32.const 1 i32.const 2 memory.fill))''',
    'smallgrow': '''(module (memory 1 16) (func (export "_start")
                 (if (i32.ne (memory.grow (i32.const 1)) (i32.const -1)) (then unreachable))))''',
    'bounds': '''(module (memory 1)
                 (func (export "_start") (drop (i32.load (i32.const 65535)))))''',
    'exit': '''(module
      (import "wasi_snapshot_preview1" "proc_exit" (func $exit (param i32)))
      (memory (export "memory") 1)
      (func (export "_start") (call $exit (i32.const 7))))''',
    'stdio': rf'''(module {IO}
      (data (i32.const 64) "err\00\ff\0a")
      (func (export "_start")
        (call $send (i32.const 1) (i32.const 4096) (call $receive (i32.const 0)))
        (call $send (i32.const 2) (i32.const 64) (i32.const 6))))''',
    'params': f'''(module
      (import "wasi_snapshot_preview1" "args_sizes_get" (func $as (param i32 i32) (result i32)))
      (import "wasi_snapshot_preview1" "args_get" (func $args (param i32 i32) (result i32)))
      (import "wasi_snapshot_preview1" "environ_sizes_get" (func $es (param i32 i32) (result i32)))
      (import "wasi_snapshot_preview1" "environ_get" (func $env (param i32 i32) (result i32)))
      {IO}
      ;; Emit the NUL-separated argv and environment buffers on distinct streams.
      (func (export "_start")
        (if (call $as (i32.const 16) (i32.const 20)) (then unreachable))
        (if (call $args (i32.const 32) (i32.const 4096)) (then unreachable))
        (call $send (i32.const 1) (i32.const 4096) (i32.load (i32.const 20)))
        (if (call $es (i32.const 16) (i32.const 20)) (then unreachable))
        (if (i32.load (i32.const 16)) (then
          (if (call $env (i32.const 32) (i32.const 4096)) (then unreachable))
          (call $send (i32.const 2) (i32.const 4096) (i32.load (i32.const 20)))))))''',
    'files': f'''(module
      (import "wasi_snapshot_preview1" "fd_prestat_get" (func $prestat (param i32 i32) (result i32)))
      (import "wasi_snapshot_preview1" "path_open" (func $open
        (param i32 i32 i32 i32 i32 i64 i64 i32 i32) (result i32)))
      {IO}
      (data (i32.const 64) "input")
      (data (i32.const 80) "output")
      (data (i32.const 96) "../outside")
      (data (i32.const 112) "link")
      ;; Follow symlinks, request FD_READ, and store the opened fd at 24.
      (func $open_read (param $path i32) (param $len i32) (result i32)
        (call $open (i32.const 3) (i32.const 1) (local.get $path) (local.get $len)
          (i32.const 0) (i64.const 2) (i64.const 0) (i32.const 0) (i32.const 24)))
      (func (export "_start") (local $len i32)
        (if (call $prestat (i32.const 3) (i32.const 16)) (then return))
        (if (call $open_read (i32.const 64) (i32.const 5)) (then unreachable))
        (local.set $len (call $receive (i32.load (i32.const 24))))
        ;; Create output with FD_WRITE, then try both direct and symlink escapes.
        (if (call $open (i32.const 3) (i32.const 0) (i32.const 80) (i32.const 6)
              (i32.const 1) (i64.const 64) (i64.const 0) (i32.const 0) (i32.const 24))
          (then unreachable))
        (call $send (i32.load (i32.const 24)) (i32.const 4096) (local.get $len))
        (if (i32.eqz (call $open_read (i32.const 96) (i32.const 10))) (then unreachable))
        (if (i32.eqz (call $open_read (i32.const 112) (i32.const 4))) (then unreachable))))''',
}


def build_modules(work):
    for name, wat in MODULES.items():
        subprocess.run(['wat2wasm', '-', '-o', work / f'{name}.wasm'],
                       input=wat, text=True, check=True)


class WasmCLI(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.work = Path(tmp.name) / 'work'
        cls.work.mkdir()
        build_modules(cls.work)

    def cli(self, *args, stdin=b'', status=0):
        result = subprocess.run([CLI, *args], cwd=self.work, input=stdin, timeout=10,
                                capture_output=True, env={'K': 'host-only'})
        if status is None:
            self.assertGreater(result.returncode, 0, result)  # A signal is not a CLI error.
            self.assertTrue(result.stderr.strip(), result)
        else:
            self.assertEqual(result.returncode, status, result)
        return result

    def test_version(self):
        self.assertIn(b'WAMR 2.4.6', self.cli('--version').stdout)
        self.assertIn(b'--invoke', self.cli('--help').stdout)

    def test_invoke(self):
        self.assertEqual(self.cli('--invoke', 'add', 'math.wasm', '10', '20').stdout.strip(), b'30')
        result = self.cli('--invoke', 'echo', 'numbers.wasm', '-1', '9007199254740993', '2.5', '-4.75')
        self.assertEqual(result.stdout, b'-1 9007199254740993 2.5 -4.75\n')
        for args in [('1',), ('1', '2', '3'), ('', '1'), ('1x', '2'), ('2147483648', '1')]:
            with self.subTest(args=args):
                self.cli('--invoke', 'add', 'math.wasm', *args, status=None)

    def test_limits_and_imports(self):
        self.cli('grow.wasm')
        self.cli('large.wasm', status=None)
        self.cli('bounds.wasm', status=None)
        for module in ['js.wasm', 'socket.wasm']:
            result = self.cli(module, status=None)
            self.assertIn(b'unsupported import', result.stderr)
            self.assertEqual(result.stdout, b'')

    def test_plain_start(self):
        self.assertEqual(self.cli('plain.wasm').stdout, b'')
        (self.work / '-plain.wasm').write_bytes((self.work / 'plain.wasm').read_bytes())
        self.cli('--', '-plain.wasm')

    def test_no_execution(self):
        self.cli('--validate', 'init.wasm')
        self.cli('--inspect', 'init.wasm')
        info = self.cli('--features', 'bulk.wasm').stdout
        self.assertIn(b'simd128=no atomics=no bulk-memory=yes', info)
        self.assertIn(b'initial=1 effective-max=4096', info)
        names = self.cli('--exports', 'math.wasm').stdout
        self.assertIn(b'add func (i32, i32) -> (i32)', names)
        self.assertNotIn(b'Imports', names)
        imports = self.cli('--imports', 'js.wasm').stdout
        self.assertIn(b'env.alert', imports)
        self.assertNotIn(b'Exports', imports)
        labels = self.cli('--inspect', 'labels.wasm').stdout
        for label in (b'buf memory', b't table funcref', b'flag global mut i32', b'escape\\x1b'):
            self.assertIn(label, labels)
        self.assertNotIn(b'\x1b', labels)
        self.cli('--inspect', '--invoke', 'add', 'math.wasm', status=2)
        self.cli('--validate', 'nul.wasm', status=None)
        self.cli('imported_start.wasm', status=None)

    def test_execution_budgets(self):
        for target in ('loop.wasm', 'init.wasm'):
            self.cli('--timeout=50ms', target, status=124)
            failure = self.cli('--fuel=1000', target, status=1)
            self.assertIn(b'instruction limit exceeded', failure.stderr)
        self.cli('--max-memory=64K', 'fixed.wasm', status=1)
        self.cli('--max-memory=128K', 'fixed.wasm')
        self.cli('--max-memory=64K', 'smallgrow.wasm')
        self.cli('--max-module=8', 'math.wasm', status=1)
        stats = self.cli('--stats', '--fuel=10000', '--timeout=5s', '--max-module=80M',
                         '--stack-size=1M', '--invoke', 'add', 'math.wasm', '10', '20')
        self.assertEqual(stats.stdout, b'30\n')
        self.assertRegex(stats.stderr, rb'fuel-used=[1-9]')
        self.assertIn(b'linear-memory=', stats.stderr)
        for invalid in ('--stack-size=1024', '--max-memory=257M', '--max-memory=65K',
                        '--max-output=0', '--timeout=-1', '--timeout=3hours', '--fuel=123x',
                        '--fuel=18446744073709551616', '--max-module=81M'):
            self.cli(invalid, 'plain.wasm', status=2)

    def test_diagnostics_and_write_budget(self):
        trap = self.cli('--trace', 'trap.wasm', status=1)
        self.assertEqual(trap.stdout, b'')
        self.assertIn(b'#00', trap.stderr)
        self.assertEqual(self.cli('--trace', 'exit.wasm', status=7).stdout, b'')
        self.cli('--threads=1', '--trace', 'plain.wasm', status=2)
        failure = self.cli('--max-output=3', 'stdio.wasm', stdin=b'1234', status=1)
        self.assertEqual(failure.stdout, b'')
        self.assertIn(b'output limit exceeded', failure.stderr)
        self.cli('--max-output=9', 'stdio.wasm', stdin=b'123')
        self.cli('--max-output=8', 'stdio.wasm', stdin=b'123', status=1)

    def test_proc_exit(self):
        self.assertEqual(self.cli('exit.wasm', status=7).stderr, b'')

    def test_stdio(self):
        data = b'\x00in\xff\r\n'
        result = self.cli('stdio.wasm', stdin=data)
        self.assertEqual(result.stdout, data)
        self.assertEqual(result.stderr, b'err\x00\xff\n')

    def test_arguments_and_environment(self):
        result = self.cli('params.wasm', '--version', 'two words')
        self.assertEqual(result.stdout.partition(b'\0')[2], b'--version\0two words\0')
        self.assertEqual(result.stderr, b'')
        self.assertEqual(self.cli('--env=K=V', '--env=B=A=B', 'params.wasm').stderr, b'K=V\0B=A=B\0')
        self.assertEqual(self.cli('params.wasm', '--env=K=V').stderr, b'')

    def test_directory_access(self):
        (self.work.parent / 'outside').write_bytes(b'not granted')
        (self.work / 'link').symlink_to('../outside')
        (self.work / 'input').write_bytes(b'local\0data')
        output = self.work / 'output'
        self.cli('files.wasm', '--dir=.')
        self.assertFalse(output.exists())
        self.cli('--dir=.', 'files.wasm')
        self.assertEqual(output.read_bytes(), b'local\0data')

    def test_errors(self):
        (self.work / 'invalid.wasm').write_bytes(b'not a module')
        (self.work / 'empty.wasm').write_bytes(b'')
        with (self.work / 'oversize.wasm').open('wb') as sparse:
            sparse.truncate(64 * 1024 * 1024 + 1)
        self.assertIn(b'64 MiB', self.cli('oversize.wasm', status=None).stderr)
        for args in [(), ('--invoke',), ('--unknown', 'plain.wasm'), ('trap.wasm',),
                     ('--env==V', 'plain.wasm'), ('--env=K', 'plain.wasm'), ('--dir=', 'plain.wasm'),
                     ('--dir=missing', 'files.wasm'), ('--invoke', 'absent', 'math.wasm'),
                     ('math.wasm',), ('missing.wasm',), ('invalid.wasm',), ('empty.wasm',)]:
            with self.subTest(args=args):
                self.cli(*args, status=None)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    CLI = Path(sys.argv.pop()).resolve(strict=True)
    unittest.main()

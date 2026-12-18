#!/usr/bin/env python3
"""Linux host: python3 native/wasm/test_grants.py /path/to/wasm (requires wat2wasm)."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


# Use raw Preview 1 calls: libc may mask the requested rights before path_open.
SIGNATURES = {
    'fd_prestat_get': 'ii', 'fd_prestat_dir_name': 'iii', 'fd_fdstat_get': 'ii',
    'fd_fdstat_set_rights': 'iII', 'fd_renumber': 'ii', 'fd_allocate': 'iII',
    'fd_write': 'iiii', 'fd_pwrite': 'iiiIi', 'fd_read': 'iiii', 'fd_readdir': 'iiiIi',
    'fd_filestat_set_size': 'iI', 'fd_filestat_set_times': 'iIIi',
    'path_create_directory': 'iii', 'path_remove_directory': 'iii', 'path_unlink_file': 'iii',
    'path_open': 'iiiiiIIii', 'path_link': 'iiiiiii', 'path_symlink': 'iiiii',
    'path_rename': 'iiiiii', 'path_filestat_set_times': 'iiiiIIi', 'path_filestat_get': 'iiiii',
}
TYPES = {'i': 'i32', 'I': 'i64'}
IMPORTS = '\n'.join(
    f'(import "wasi_snapshot_preview1" "{name}" (func ${name} '
    f'(param {" ".join(TYPES[k] for k in sig)}) (result i32)))'
    for name, sig in SIGNATURES.items())
READ, WRITE, OPEN, ENUM = 2, 64, 8192, 16384
CREATE, DIRECTORY, TRUNC = 1, 2, 8
DENIED = 76  # __WASI_ENOTCAPABLE, not a generic filesystem error
FD = '(i32.load (i32.const 24))'


def check(name, *args, error=0):
    sig = SIGNATURES[name]
    assert len(args) == len(sig)
    values = ' '.join(v if isinstance(v, str) else f'({TYPES[k]}.const {v})'
                      for v, k in zip(args, sig))
    return f'(if (i32.ne (call ${name} {values}) (i32.const {error})) (then unreachable))'


class Grants(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        self.src = self.work / 'src'
        self.out = self.work / 'src-out'  # shared lexical prefix, not a descendant
        self.out.mkdir()
        (self.src / 'dir').mkdir(parents=True)
        (self.src / 'file').write_bytes(b'hello')
        (self.src / 'dir/file').write_bytes(b'hello')
        (self.src / 'link').symlink_to('dir/file')
        (self.work / 'alias').symlink_to('src')
        self.data = {}

    def path(self, s):
        return self.data.setdefault(s, 1024 + len(self.data) * 128), len(s.encode())

    def op(self, name, rights=READ, *, fd=3, oflags=0, inherit=0, error=0, flags=0):
        return check('path_open', fd, 1, *self.path(name), oflags, rights, inherit, flags, 24,
                     error=error)

    def build(self, *body, start='', worker=''):
        data = '\n'.join(f'(data (i32.const {offset}) "{name}")' for name, offset in self.data.items())
        spawn = '(import "wasi" "thread-spawn" (func $spawn (param i32) (result i32)))'
        wat = f'''(module {IMPORTS}
          {spawn if worker else ''}
          (memory (export "memory") 1 {'2 shared' if worker else ''})
          {data}
          (data (i32.const 512) "hello")
          (func $init {start}) (start $init)
          {worker}
          (func (export "_start") (local $dir i32)
            (i32.store (i32.const 0) (i32.const 512))
            (i32.store (i32.const 4) (i32.const 5))
            {" ".join(body)}))'''
        subprocess.run(['wat2wasm', '--enable-threads', '-', '-o', self.work / 'app.wasm'], input=wat, text=True,
                       check=True, timeout=10)

    def cli(self, *args, fail=False):
        result = subprocess.run([CLI, *args], cwd=self.work, capture_output=True, timeout=10)
        if fail:
            self.assertGreater(result.returncode, 0, (args, result))
            self.assertTrue(result.stderr.strip(), (args, result))
            self.assertFalse(result.stdout, result)
        else:
            self.assertEqual(result.returncode, 0, (args, result))
        return result.stdout

    def test_names_order_and_aliases(self):
        body = []
        for fd in (3, 4):
            body += [check('fd_prestat_get', fd, 32),
                     '(i32.store (i32.const 4) (i32.load (i32.const 36)))',
                     check('fd_prestat_dir_name', fd, 512, '(i32.load (i32.const 4))'),
                     check('fd_write', 1, 0, 1, 8)]
        self.build(*body)
        self.assertEqual(self.cli('--mapdir-ro=/in::src', '--dir-rw=src-out', 'app.wasm'),
                         b'/insrc-out')
        self.assertEqual(self.cli('--dir-ro=src', f'--mapdir=/out::{self.out}', 'app.wasm'),
                         b'src/out')
        self.assertEqual(self.cli('--dir=./src', '--mapdir-ro=/other::src-out', 'app.wasm'),
                         b'./src/other')

    def test_rw_and_legacy_dir(self):
        self.build(self.op('output', WRITE, oflags=CREATE | TRUNC), check('fd_write', FD, 0, 1, 8),
                   check('path_link', 3, 1, *self.path('output'), 3, *self.path('other')),
                   check('path_unlink_file', 3, *self.path('output')),
                   check('path_symlink', *self.path('other'), 3, *self.path('local')),
                   self.op('local'))
        for flag in ['--dir=src-out', '--dir-rw=src-out', '--mapdir=/save::src-out']:
            with self.subTest(flag=flag):
                self.cli(flag, 'app.wasm')
                self.assertEqual((self.out / 'local').read_bytes(), b'hello')
                (self.out / 'local').unlink()
                (self.out / 'other').unlink()

    def test_ro_read_and_metadata(self):
        self.build(check('fd_fdstat_get', 3, 32),
                   # Both masks must omit FD_WRITE and PATH_LINK_SOURCE.
                   '''(if (i64.ne (i64.and (i64.or (i64.load (i32.const 40)) (i64.load (i32.const 48)))
                                      (i64.const 2112)) (i64.const 0)) (then unreachable))''',
                   check('fd_readdir', 3, 8192, 1024, 0, 16),
                   check('path_filestat_get', 3, 1, *self.path('link'), 64), self.op('link'),
                   '(i32.store (i32.const 0) (i32.const 768))',
                   check('fd_read', FD, 0, 1, 8), check('fd_write', 1, 0, 1, 8))
        for flag in ['--dir-ro=src', '--mapdir-ro=/input::src', '--mapdir-ro=/::alias']:
            self.assertEqual(self.cli(flag, 'app.wasm'), b'hello')

    def test_ro_denies_mutation_before_and_after_start(self):
        old = (self.src / 'file').stat()
        file, directory, new = self.path('file'), self.path('dir'), self.path('new')
        self.build(self.op('file', WRITE, error=DENIED), self.op('link', WRITE, flags=1, error=DENIED),
                   self.op('new', READ, oflags=CREATE, error=DENIED),
                   self.op('file', READ, oflags=TRUNC, error=DENIED),
                   check('path_create_directory', 3, *new, error=DENIED),
                   check('path_remove_directory', 3, *directory, error=DENIED),
                   check('path_unlink_file', 3, *file, error=DENIED),
                   check('path_filestat_set_times', 3, 1, *file, 0, 0, 4, error=DENIED),
                   check('path_symlink', *file, 3, *new, error=DENIED),
                   check('path_link', 3, 1, *file, 4, *new, error=DENIED),
                   check('path_rename', 3, *file, 4, *new, error=DENIED),
                   self.op('file'), check('fd_write', FD, 0, 1, 8, error=DENIED),
                   check('fd_pwrite', FD, 0, 1, 0, 8, error=DENIED),
                   check('fd_allocate', FD, 0, 4096, error=DENIED),
                   check('fd_filestat_set_size', FD, 0, error=DENIED),
                   check('fd_filestat_set_times', FD, 0, 0, 4, error=DENIED),
                   check('fd_fdstat_set_rights', FD, WRITE, 0, error=DENIED),
                   self.op('new', WRITE, fd=4, oflags=CREATE), check('fd_write', FD, 0, 1, 8),
                   check('path_link', 4, 1, *new, 3, *new, error=DENIED),
                   check('path_rename', 4, *new, 3, *new, error=DENIED),
                   start=self.op('file', READ, oflags=TRUNC, error=DENIED))
        self.cli('--mapdir-ro=/src::src', '--mapdir=/dst::src-out', 'app.wasm')
        self.assertEqual((self.src / 'file').stat().st_mtime_ns, old.st_mtime_ns)
        self.assertEqual((self.src / 'file').read_bytes(), b'hello')
        self.assertFalse((self.src / 'new').exists())
        self.assertEqual((self.out / 'new').read_bytes(), b'hello')

    def test_inheritance_and_renumber(self):
        child = '(local.get $dir)'
        self.build(check('fd_fdstat_set_rights', 3, OPEN, WRITE, error=DENIED),
                   self.op('dir', OPEN, oflags=DIRECTORY, inherit=WRITE, error=DENIED),
                   self.op('dir', OPEN, oflags=DIRECTORY, inherit=READ | OPEN | ENUM),
                   f'(local.set $dir {FD})', self.op('file', fd=child),
                   self.op('file', WRITE, fd=child, error=DENIED),
                   check('fd_renumber', 3, 4), self.op('file', fd=4),
                   self.op('file', WRITE, fd=4, error=DENIED))
        self.cli('--dir-ro=src', '--dir=src-out', 'app.wasm')

    def test_go_wasip1_read_request_is_narrowed(self):
        # syscall.Open(O_RDONLY) requests all inheriting rights and some
        # unnecessary metadata rights. It must get only the readable subset.
        all_rights = (1 << 28) - 1
        go_read = all_rights & ~(1 | WRITE | 256 | (1 << 19))
        self.build(self.op('file', go_read, inherit=all_rights),
                   check('fd_read', FD, 0, 1, 8),
                   check('fd_filestat_set_times', FD, 0, 0, 4, error=DENIED),
                   check('fd_write', FD, 0, 1, 8, error=DENIED),
                   self.op('file', go_read | WRITE, inherit=all_rights, error=DENIED),
                   self.op('file', go_read, oflags=TRUNC, inherit=all_rights, error=DENIED),
                   self.op('dir', go_read, inherit=all_rights),
                   f'(local.set $dir {FD})',
                   self.op('file', WRITE, fd='(local.get $dir)', error=DENIED))
        self.cli('--mapdir-ro=/src::src', 'app.wasm')

    def test_no_escape(self):
        (self.out / 'up').symlink_to('../src')
        (self.out / 'abs').symlink_to(self.src / 'file')
        (self.out / 'next').symlink_to('up/file')
        self.build(*(self.op(name, WRITE, oflags=TRUNC, error=DENIED)
                     for name in ('../src/file', 'up/file', 'abs', 'next', 'up/', '/src/file')),
                   *(check('path_symlink', *self.path(name), 3, *self.path('new'), error=DENIED)
                     for name in ('../src/file', '/src/file', 'dir/../file')))
        self.cli('--mapdir=/save::src-out', '--mapdir-ro=/src::src', 'app.wasm')
        self.assertEqual((self.src / 'file').read_bytes(), b'hello')

    def test_worker_inherits_directory_rights(self):
        worker = f'''(func (export "wasi_thread_start") (param i32 i32)
          {self.op('file', READ)}
          {self.op('file', WRITE, oflags=TRUNC, error=DENIED)}
          {self.op('file', WRITE, fd=4, oflags=CREATE)}
          {check('fd_write', FD, 0, 1, 8)}
          (i32.atomic.store (i32.const 64) (i32.const 1))
          (drop (memory.atomic.notify (i32.const 64) (i32.const 1))))'''
        self.build('''(if (i32.lt_s (call $spawn (i32.const 0)) (i32.const 1)) (then unreachable))
                      (drop (memory.atomic.wait32 (i32.const 64) (i32.const 0) (i64.const 2000000000)))
                      (if (i32.eqz (i32.atomic.load (i32.const 64))) (then unreachable))''',
                   worker=worker)
        self.cli('--threads=1', '--dir-ro=src', '--mapdir=/out::src-out', 'app.wasm')
        self.assertEqual((self.src / 'file').read_bytes(), b'hello')
        self.assertEqual((self.out / 'file').read_bytes(), b'hello')

    def test_invalid_grants_and_option_boundary(self):
        self.build(check('fd_write', 1, 0, 1, 8))
        invalid = ['--dir-ro=', '--dir-rw=', '--dir-ro=src/file', '--mapdir=/src::missing',
                   '--mapdir=src', '--mapdir=src::src', '--mapdir-ro=::src', '--mapdir-ro=/x::',
                   '--mapdir=/a/../x::src', '--mapdir=/a/.::src', '--mapdir=/a//x::src',
                   '--mapdir=/a/::src', '--mapdir=/a::src::src-out']
        for flag in invalid:
            with self.subTest(flag=flag):
                self.cli(flag, 'app.wasm', fail=True)
        for flags in [('--dir-ro=src', '--mapdir=/src::src-out'),
                      ('--dir-rw=./src/', '--mapdir-ro=/src::src-out'),
                      ('--dir-ro=src', '--dir-rw=alias'), ('--dir=.', '--dir-ro=src'),
                      ('--dir=src/dir', '--mapdir-ro=/a::alias'),
                      ('--mapdir-ro=/a::src', '--mapdir=/b::src/dir/..')]:
            with self.subTest(flags=flags):
                self.cli(*flags, 'app.wasm', fail=True)
        self.build(check('fd_prestat_get', 3, 32, error=8))  # EBADF
        self.cli('app.wasm', '--dir-ro=src', '--dir-rw=src-out', '--mapdir=/a::src')


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    CLI = Path(sys.argv.pop()).resolve(strict=True)
    unittest.main()

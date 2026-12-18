"""Linux: test the actual packaged compiler under the project WAMR CLI."""

from pathlib import Path
import os
import subprocess
import sys
import tarfile
import tempfile
import unittest


class Compiler(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory(prefix='test wasm-cc ')
        cls.addClassCleanup(tmp.cleanup)
        root = Path(tmp.name)
        cls.work = root / 'project'
        cls.work.mkdir()
        cls.tools = root / 'bin'
        with tarfile.open(ARCHIVE) as archive:
            for item in archive:
                if not item.isfile() or item.uid or item.gid or item.mtime:
                    raise ValueError(item.name)
            archive.extractall(root, filter='data')
        (cls.tools / 'wasm').symlink_to(WASM)
        cls.env = dict(os.environ, TMPDIR=str(root), PATH=str(cls.tools))

    def command(self, *cmd, ok=True):
        p = subprocess.run(cmd, cwd=self.work, env=self.env, timeout=240, capture_output=True)
        self.assertNotIn(b'Could not find platform dependent libraries <exec_prefix>', p.stderr)
        if ok:
            self.assertEqual(p.returncode, 0, p)
        else:
            self.assertGreater(p.returncode, 0, p)
            self.assertNotIn(b'Traceback', p.stderr)
        return p

    def test_c(self):
        include = self.work.parent / 'my includes'
        include.mkdir()
        (include / 'answer.h').write_text('#define ANSWER 40\n')
        (self.work / 'add.c').write_text('#include <answer.h>\nint add(void){return ANSWER + N;}\n')
        (self.work / 'hello world.c').write_text(
            '#include <stdio.h>\nint add(void);\nint main(void){printf("%d\\n", add());}\n')
        self.command('wasm-cc', '-std=c17', '-O2', '-Wall', '-Werror', '-I', include,
                     '-DN=2', '-c', 'add.c')
        self.command('wasm-cc', 'add.o', 'hello world.c', '-o', 'hello.wasm')
        self.assertEqual(self.command('wasm', 'hello.wasm').stdout, b'42\n')

    def test_cpp(self):
        (self.work / 'app.cpp').write_text(
            '#include <iostream>\n#include <vector>\n'
            'int main(){std::vector<int> v{1,2,3};std::cout << v.size() << std::endl;}\n')
        self.command('wasm-c++', '-std=c++20', 'app.cpp')
        self.assertEqual(self.command('wasm', 'a.wasm').stdout, b'3\n')

    def test_reject(self):
        (self.work / 'bad.c').write_text('intentional syntax error;\n')
        (self.work / 'not-wasm.o').write_bytes(b'\x7fELF')
        saved = self.work / 'saved.wasm'
        saved.write_bytes(b'old')
        for args in [('bad.c',), ('--target=aarch64-linux-ohos', 'bad.c'), ('not-wasm.o',)]:
            self.command('wasm-cc', *args, '-o', 'saved.wasm', ok=False)
            self.assertEqual(saved.read_bytes(), b'old')
        self.command('wasm-cc', 'bad.c', '-o', 'bad.c', ok=False)


if __name__ == '__main__':
    ARCHIVE, WASM = [Path(arg).absolute() for arg in sys.argv[1:]]
    unittest.main(argv=sys.argv[:1])

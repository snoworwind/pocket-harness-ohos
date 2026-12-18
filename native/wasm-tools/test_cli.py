"""Exercise IEC's six two-argument DSO entries in individual host processes."""
import ctypes
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


WAT = b'''(module
  (func $answer (export "answer") (result i32)
    (i32.add (i32.const 40) (i32.const 2))))'''


def invoke(library, command, *args):
    func = getattr(ctypes.CDLL(library), 'iec_' + command.replace('-', '_') + '_main')
    func.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_char_p)]
    argv = [value.encode() for value in (command, *args)]
    return func(len(argv), (ctypes.c_char_p * (len(argv) + 1))(*argv))


class WasmTools(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)

    def cli(self, *args, stdin=b'', success=True):
        p = subprocess.run([sys.executable, str(Path(__file__).resolve()), '--invoke', SO, *args],
                           input=stdin, cwd=self.work, timeout=20, capture_output=True)
        if success:
            self.assertEqual(p.returncode, 0, p)
        else:
            self.assertGreater(p.returncode, 0, p)
            self.assertTrue(p.stderr, p)
        return p.stdout

    def test_versions(self):
        for tool in ['wat2wasm', 'wasm2wat', 'wasm-objdump', 'wasm-validate', 'wasm-strip']:
            self.assertIn(b'1.0.42', self.cli(tool, '--version'))
        self.assertIn(b'134', self.cli('wasm-opt', '--version'))

    def test_round_trip(self):
        module = self.cli('wat2wasm', '-', '-o', '-', stdin=WAT)
        self.assertTrue(module.startswith(b'\0asm'))
        self.cli('wasm-validate', '-', stdin=module)
        text = self.cli('wasm2wat', '-', stdin=module)
        self.assertIn(b'"answer"', text)
        self.assertEqual(module, self.cli('wat2wasm', '-', '-o', '-', stdin=text))

    def test_optimize_strip_dump(self):
        (self.work / 'raw.wat').write_bytes(WAT)
        self.cli('wat2wasm', '--debug-names', 'raw.wat', '-o', 'raw.wasm')
        self.assertIn(b'Custom', self.cli('wasm-objdump', '-h', 'raw.wasm'))
        self.cli('wasm-strip', 'raw.wasm', '-o', 'clean.wasm')
        self.assertNotIn(b'Custom', self.cli('wasm-objdump', '-h', 'clean.wasm'))
        self.assertIn(b'i32.add', self.cli('wasm-objdump', '-d', 'clean.wasm'))
        self.cli('wasm-opt', '-Oz', 'clean.wasm', '-o', 'opt.wasm')
        self.cli('wasm-validate', 'opt.wasm')
        result = self.cli('wasm2wat', 'opt.wasm')
        self.assertIn(b'i32.const 42', result)
        self.assertNotIn(b'i32.add', result)

    def test_invalid(self):
        self.cli('wat2wasm', '-', stdin=b'(invalid)', success=False)
        self.cli('wasm-validate', '-', stdin=b'bad', success=False)
        self.cli('wasm-opt', '--extra-fuzz-command', 'false', success=False)
        self.assertNotIn(b'--fuzz-exec', self.cli('wasm-opt', '--help'))


if __name__ == '__main__':
    if sys.argv[1] == '--invoke':
        sys.exit(invoke(*sys.argv[2:]))
    SO = str(Path(sys.argv.pop()).resolve(strict=True))
    unittest.main()

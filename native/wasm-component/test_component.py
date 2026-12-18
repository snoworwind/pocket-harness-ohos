"""Host tests: NODE=... WASM_TOOLS=... python3 test_component.py STAGE WASM_NODE_CJS"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


EXAMPLES = Path(__file__).parent / 'examples'
NODE = os.getenv('NODE', 'node')
TOOLS = os.getenv('WASM_TOOLS', 'wasm-tools')
CLI = '''(component
  (import "wasi:random/random@0.2.0" (instance $host (export "get-random-u64" (func (result u64)))))
  (core func $rng (canon lower (func $host "get-random-u64")))
  (core module $m
    (import "host" "rng" (func $random (result i64)))
    (func (export "run") (result i32) call $random drop i32.const 0))
  (core instance $i (instantiate $m (with "host" (instance (export "rng" (func $rng))))))
  (func $run (result (result)) (canon lift (core func $i "run")))
  (instance $cli (export "run" (func $run)))
  (export "wasi:cli/run@0.2.0" (instance $cli)))'''

ENV = '''(component
 (import "wasi:cli/environment@0.2.0" (instance $env
   (export "get-environment" (func (result (list (tuple string string)))))
   (export "get-arguments" (func (result (list string))))))
 (core module $memory
   (memory (export "memory") 1)
   (global $heap (mut i32) (i32.const 1024))
   (func (export "cabi_realloc") (param i32 i32 i32 i32) (result i32)
     global.get $heap global.get $heap local.get 3 i32.add global.set $heap)
   (func (export "length") (result i32) i32.const 4 i32.load))
 (core instance $mem (instantiate $memory))
 (core func $env-list (canon lower (func $env "get-environment") (memory $mem "memory") (realloc (func $mem "cabi_realloc"))))
 (core func $args (canon lower (func $env "get-arguments") (memory $mem "memory") (realloc (func $mem "cabi_realloc"))))
 (core module $code
   (import "host" "env" (func $env-list (param i32)))
   (import "host" "args" (func $args (param i32)))
   (import "host" "length" (func $length (result i32)))
   (func (export "run") (result i32)
      i32.const 0 call $env-list call $length if unreachable end
      i32.const 0 call $args call $length i32.const 3 i32.ne))
 (core instance $main (instantiate $code (with "host" (instance
   (export "env" (func $env-list)) (export "args" (func $args)) (export "length" (func $mem "length"))))))
 (func $run (result (result)) (canon lift (core func $main "run")))
 (instance $cli (export "run" (func $run)))
 (export "wasi:cli/run@0.2.0" (instance $cli)))'''


class Components(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.work = Path(tmp.name)

    def build(self, name, wat):
        path = self.work / f'{name}.wasm'
        subprocess.run([TOOLS, 'parse', '-o', path], input=wat, text=True, check=True)
        subprocess.run([TOOLS, 'validate', path], check=True)
        return path

    def cli(self, *args, status=0, bridge=True):
        cmd = [NODE, '--jitless', '--disallow-code-generation-from-strings']
        if bridge:
            cmd += ['-r', PRELOAD]
        p = subprocess.run([*cmd, STAGE / 'component.mjs', *args], timeout=10,
                           env={**os.environ, 'IEC_WASM_NODE': '1'}, capture_output=True)
        self.assertEqual(p.returncode, status, p)
        return p

    def test_wit(self):
        path = self.build('add', (EXAMPLES / 'add.wat').read_text())
        self.assertEqual(json.loads(self.cli('--list', path).stdout), {'imports': [], 'exports': ['add']})
        self.assertEqual(self.cli('--invoke', 'add', path, '20', '22').stdout, b'42\n')
        self.assertIn(b'missing component entry', self.cli('--invoke', 'constructor', path, status=1).stderr)

    def test_cli_result_and_import(self):
        self.cli(self.build('cli', CLI))
        self.cli(self.build('err', CLI.replace('i32.const 0', 'i32.const 1')), status=1)

    def test_interface_method(self):
        src = (EXAMPLES / 'add.wat').read_text().strip()
        src = src.replace('(func (export "add") (param "x"', '(func $sum (param "x"')
        path = self.build('interface', src[:-1] + '''
          (instance $api (export "add" (func $sum)))
          (export "demo:math/api@1.0.0" (instance $api)))''')
        self.assertEqual(self.cli('--invoke', 'demo:math/api@1.0.0#add', path, '21', '21').stdout, b'42\n')
        self.assertIn(b'missing WIT interface method',
                      self.cli('--invoke', 'demo:math/api@1.0.0#constructor', path, status=1).stderr)

    def test_utf8(self):
        path = self.build('echo', (EXAMPLES / 'echo.wat').read_text())
        text = '你好，WIT 👋'
        self.assertEqual(json.loads(self.cli('--invoke', 'echo', path, json.dumps(text)).stdout), text)

    def test_args_and_empty_environment(self):
        path = self.build('env', ENV)
        self.cli(path, '--dir=.', '--env=KEY=VAL')
        self.cli(path, 'one', status=1)

    def test_reject_memory_import(self):
        path = self.build('shared', '''(component
         (core module $m (memory (export "memory") 1))
         (core instance $i (instantiate $m))
         (core module $m2 (import "ext" "memory" (memory 1))
            (func (export "id") (param i32) (result i32) local.get 0))
         (core instance $i2 (instantiate $m2 (with "ext" (instance $i))))
         (func (export "id") (param "x" u32) (result u32)
            (canon lift (core func $i2 "id"))))''')
        self.assertIn(b'unsupported core import kind: memory', self.cli('--invoke', 'id', path, '3', status=1).stderr)

    def test_stdout(self):
        text = (EXAMPLES / 'hello.wat').read_text()
        self.assertEqual(self.cli(self.build('hello', text)).stdout, b'hello, WASI 0.2!\n')
        err = self.cli(self.build('stderr', text.replace('stdout', 'stderr')))
        self.assertEqual(err.stdout, b'')
        self.assertIn(b'hello, WASI 0.2!\n', err.stderr)

    def test_denied_imports(self):
        for i, bad in enumerate(('sockets/network', 'http/types', 'filesystem/preopens', 'cli/stdin')):
            path = self.build(f'deny-{i}', CLI.replace('random/random', bad))
            self.assertIn(b'unsupported component import', self.cli(path, status=1).stderr)
        self.assertIn(b'unsupported component import', self.cli(self.build('p3', CLI.replace('@0.2.', '@0.3.')), status=1).stderr)

    def test_require_interpreter_and_component(self):
        path = self.build('core', '(module)')
        self.assertIn(b'requires the WAMR', self.cli(path, bridge=False, status=1).stderr)
        self.assertIn(b'use wasm for core', self.cli(path, status=1).stderr)
        self.assertIn(b'Usage:', self.cli('--dir=.', path, status=1).stderr)

    def test_list_does_not_instantiate(self):
        path = self.build('trap', CLI.replace('(func (export "run")',
                          '(func $trap unreachable) (start $trap) (func (export "run")'))
        self.assertIn(b'wasi:cli/run', self.cli('--list', path).stdout)
        self.cli(path, status=1)

    def test_invalid_embedded_module(self):
        path = self.work / 'bad.wasm'
        path.write_bytes(b'\0asm\r\0\1\0\1\x08badmagic')
        p = self.cli('--list', path, status=1)
        self.assertEqual(p.stdout, b'')
        self.assertIn(b'wasm-component:', p.stderr)

    def test_count_limit(self):
        instances = '(core module $empty)' + '(core instance (instantiate $empty))' * 8
        path = self.build('many', CLI.replace('(core module $m', instances + '(core module $m'))
        self.assertIn(b'at most 8 core instances', self.cli(path, status=1).stderr)


if __name__ == '__main__':
    STAGE, PRELOAD = map(Path, sys.argv[1:])
    unittest.main(argv=sys.argv[:1])

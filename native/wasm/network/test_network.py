#!/usr/bin/env python3
"""Linux host: python3 test_network.py /path/to/wasm [WAMR_ROOT_DIR]. No external traffic."""

import socket
import subprocess
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


IMPORTS = '''
  (import "pocket_net_v1" "connect" (func $connect (param i32 i32 i32) (result i32)))
  (import "pocket_net_v1" "read" (func $read (param i32 i32 i32) (result i32)))
  (import "pocket_net_v1" "write" (func $write (param i32 i32 i32) (result i32)))
  (import "pocket_net_v1" "close" (func $close (param i32) (result i32)))
  (memory (export "memory") 2)
  (data (i32.const 0) "127.0.0.1")
  (data (i32.const 32) "X")
  (func $dial (param i32) (result i32)
    (call $connect (i32.const 0) (i32.const 9) (local.get 0)))
'''


class Network(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.file = Path(work.name) / 'test.wasm'

    def compile(self, wat):
        subprocess.run(['wat2wasm', '-', '-o', self.file], input=wat, text=True, check=True)

    def run_cli(self, *options, args=(), success=True):
        result = subprocess.run([CLI, *options, self.file, *args], capture_output=True, timeout=10)
        if success:
            self.assertEqual(result.returncode, 0, result)
        else:
            self.assertGreater(result.returncode, 0, result)
            self.assertTrue(result.stderr, result)
        return result

    def test_no_implicit_grant(self):
        self.compile(f'(module {IMPORTS} (func (export "_start")))')
        self.run_cli(success=False)
        self.run_cli(args=['--allow-net=127.0.0.1:80'], success=False)

    def test_no_socket_dns_or_alias(self):
        for namespace, name, params in [
                ('wasi_snapshot_preview1', 'sock_open', 'i32 i32 i32 i32'),
                ('wasi_snapshot_preview1', 'sock_addr_resolve', 'i32 i32 i32 i32 i32 i32'),
                ('wasi_unstable', '_sock_open', 'i32 i32 i32 i32'),
                ('pocket_net_v1', '_connect', 'i32 i32 i32'),
                ('pocket_net_v1', 'connect', 'i32 i32'),
                ('pocket_net_v1', 'listen', 'i32')]:
            with self.subTest(namespace=namespace, name=name):
                self.compile(f'''(module (import "{namespace}" "{name}"
                  (func (param {params}) (result i32)))
                  (memory (export "memory") 1) (func (export "_start")))''')
                self.run_cli('--allow-net=127.0.0.1:80', success=False)
        self.compile('''(module (import "pocket_net_v1" "close" (func (param i32) (result i32 i32)))
                        (func (export "_start")))''')
        self.run_cli('--allow-net=127.0.0.1:80', success=False)

    def test_reject_malformed_grants(self):
        self.compile('(module (func (export "_start")))')
        for endpoint in ['', '*', '*:80', ':80', 'example.org', 'host:1', 'localhost:80',
                         'x.localhost:80', 'example.org.:1', 'example..org:1', 'a-.org:1',
                         'https://example.org:443', 'user@example.org:1', 'a.org:1/path',
                         'a.org:0', 'a.org:-1', 'a.org:65536', 'a.org:01', 'a.org:80:90',
                         'a.org:80 ', '0.0.0.0:1', '255.255.255.255:1', '[::1]:80',
                         '127.1:80', '0177.0.0.1:80', '2130706433:80', '0x7f000001:80']:
            with self.subTest(endpoint=endpoint):
                self.run_cli('--allow-net=' + endpoint, success=False)
        self.run_cli(*(['--allow-net=127.0.0.1:80'] * 17), success=False)

    def test_exact_host_and_port(self):
        self.compile(f'''(module {IMPORTS}
          (func (export "_start")
            (if (i32.ne (call $dial (i32.const 8081)) (i32.const -1)) (then unreachable))
            (if (i32.ne (call $dial (i32.const 73616)) (i32.const -1)) (then unreachable))
            (if (i32.ne (call $connect (i32.const 0) (i32.const 10) (i32.const 8080))
                        (i32.const -1)) (then unreachable))
            (if (i32.ne (call $close (i32.const 0)) (i32.const -2)) (then unreachable))
            (if (i32.ne (call $close (i32.const 1)) (i32.const -2)) (then unreachable))))''')
        self.run_cli('--allow-net=127.0.0.1:8080', '--allow-net=example.org:8081')

    def test_bounds_before_host_call(self):
        self.compile(f'''(module {IMPORTS} (func (export "_start")
          (drop (call $connect (i32.const 131071) (i32.const 9) (i32.const 80)))))''')
        self.run_cli('--allow-net=127.0.0.1:80', success=False)

    def test_explicit_loopback_round_trip(self):
        with socket.socket() as server, ThreadPoolExecutor(max_workers=1) as pool:
            server.bind(('127.0.0.1', 0))
            server.listen()
            server.settimeout(5)
            port = server.getsockname()[1]
            self.compile(f'''(module {IMPORTS}
              (func (export "_start") (local $h i32)
                (local.set $h (call $dial (i32.const {port})))
                (if (i32.le_s (local.get $h) (i32.const 0)) (then unreachable))
                (if (i32.ne (call $write (local.get $h) (i32.const 0) (i32.const 65537))
                            (i32.const -4)) (then unreachable))
                (if (i32.ne (call $write (local.get $h) (i32.const 32) (i32.const 1))
                            (i32.const 1)) (then unreachable))
                (if (i32.ne (call $read (local.get $h) (i32.const 40) (i32.const 1))
                            (i32.const 1)) (then unreachable))
                (if (i32.ne (i32.load8_u (i32.const 40)) (i32.const 89)) (then unreachable))
                (if (call $close (local.get $h)) (then unreachable))
                (if (i32.ne (call $close (local.get $h)) (i32.const -2)) (then unreachable))))''')

            def serve():
                conn, _ = server.accept()
                with conn:
                    conn.settimeout(5)
                    self.assertEqual(conn.recv(1), b'X')
                    conn.sendall(b'Y')
                    self.assertEqual(conn.recv(1), b'')

            exchange = pool.submit(serve)
            self.run_cli('--allow-net=example.org:443', f'--allow-net=127.0.0.1:{port}')
            exchange.result()

    def test_dns_policy(self):
        if WAMR is None:
            self.skipTest('pass WAMR_ROOT_DIR to run the resolver policy test')
        source = Path(__file__).with_name('test_dns.c')
        out = self.file.with_suffix('.bin')
        subprocess.run(['cc', '-Wall', '-Wextra', '-Werror', '-ffunction-sections',
                        '-Wl,--gc-sections', '-I', WAMR / 'core/iwasm/include',
                        source, '-o', out], check=True)
        subprocess.run([out], check=True, timeout=5)


if __name__ == '__main__':
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    CLI = Path(sys.argv.pop(1)).resolve(strict=True)
    WAMR = Path(sys.argv.pop(1)).resolve(strict=True) if len(sys.argv) == 2 else None
    unittest.main()

#!/bin/python3 -I
"""Compile C/C++ to WASI Preview 1 with the bundled interpreter. No native targets."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
TOOLS = ROOT / 'wasm-cc'
SDK = TOOLS / 'sysroot'
LIB = '/sdk/lib/wasm32-wasip1'
BUILTINS = '/sdk/lib/wasm32-unknown-wasip1/libclang_rt.builtins.a'
CPP_SUFFIXES = {'.cpp', '.cxx', '.cc', '.C', '.c++'}


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument('--version', action='version', version='YoWASP Clang 21.1.4-3 (wasm32-wasip1)')
    parser.add_argument('inputs', nargs='+', type=Path, metavar='SOURCE_OR_OBJECT')
    parser.add_argument('-o', type=Path, metavar='OUTPUT', help='default: a.wasm or SOURCE.o (-c)')
    parser.add_argument('-c', action='store_true', help='compile a single source to a Wasm object')
    parser.add_argument('-I', type=Path, action='append', default=[], metavar='DIR', help='read-only include directory')
    parser.add_argument('-O', choices=list('0123sz'), default='0')
    parser.add_argument('-std', metavar='STANDARD', help='language standard, e.g. c17 or c++20')
    for key in ('D', 'U'):
        parser.add_argument('-' + key, action='append', default=[], metavar='MACRO')
    for flag in ('Wall', 'Wextra', 'Werror', 'pedantic', 'lm'):
        parser.add_argument('-' + flag, action='store_true')
    args = parser.parse_args()
    if args.std and not re.fullmatch(r'(?:gnu|c)(?:\+\+)?[0-9a-z]+', args.std):
        parser.error('invalid -std')
    if args.c and (len(args.inputs) != 1 or args.inputs[0].suffix == '.o'):
        parser.error('-c requires one C or C++ source')
    if not args.o:
        args.o = Path(args.inputs[0].stem + '.o' if args.c else 'a.wasm')
    if args.o.suffix != ('.o' if args.c else '.wasm') or args.o.is_symlink():
        parser.error('expected a .wasm output (.o with -c), not a symbolic link')
    for path in args.inputs:
        if not path.is_file() or path.suffix not in CPP_SUFFIXES | {'.c', '.o'}:
            parser.error(f'expected C/C++ source or Wasm object: {path}')
    for path in args.I:
        if not path.is_dir():
            parser.error(f'not an include directory: {path}')
    return args


def check_wasm(path):
    with path.open('rb') as stream:
        if stream.read(8) != b'\0asm\x01\0\0\0':
            raise ValueError(f'expected a wasm32 module or object: {path}')


def compile_program(args, temp):
    # WASI cannot spawn the linker. Invoke clang -c and wasm-ld as separate
    # commands, never forwarding raw driver options or user-controlled targets.
    runtime = [ROOT / 'bin/wasm', '--max-module=80M', f'--mapdir-ro=/sdk::{SDK}',
               f'--mapdir=/build::{temp}']
    module = TOOLS / 'llvm.wasm'
    flags = ['--target=wasm32-wasip1', '--sysroot=/sdk', '-resource-dir=/sdk', '-O' + args.O]
    if args.std:
        flags.append('-std=' + args.std)
    flags.extend('-' + key + value for key in ('D', 'U') for value in getattr(args, key))
    flags.extend('-' + key for key in ('Wall', 'Wextra', 'Werror', 'pedantic') if getattr(args, key))
    cpp_driver = Path(sys.argv[0]).name == 'wasm-c++'
    link_cpp = cpp_driver
    objects = []
    for index, path in enumerate(args.inputs):
        obj = f'unit{index}.o'
        objects.append('/build/' + obj)
        if path.suffix == '.o':
            check_wasm(path)
            shutil.copyfile(path, temp / obj)
            continue
        cpp = cpp_driver or path.suffix in CPP_SUFFIXES
        link_cpp |= cpp
        driver = ['clang++', '-fno-exceptions', '-x', 'c++'] if cpp else ['clang', '-x', 'c']
        grants = {path.parent.resolve(): '/src'}
        includes = []
        for directory in args.I:
            guest = grants.setdefault(directory.resolve(), f'/inc{len(grants)}')
            includes.append('-I' + guest)
        mounts = [f'--mapdir-ro={guest}::{host}' for host, guest in grants.items()]
        subprocess.run([*runtime, *mounts, module, *driver, *flags, *includes,
                        '-c', '/src/' + path.name, '-o', objects[-1]],
                       stdin=subprocess.DEVNULL, check=True)
        check_wasm(temp / obj)
    if args.c:
        return temp / 'unit0.o'
    libs = ['-lc++', '-lc++abi'] if link_cpp else []
    subprocess.run([*runtime, module, 'wasm-ld', '-L' + LIB, LIB + '/crt1.o', *objects,
                    *libs, '-lc', BUILTINS, '-o', '/build/app.wasm'],
                   stdin=subprocess.DEVNULL, check=True)
    result = temp / 'app.wasm'
    check_wasm(result)
    return result


def main():
    args = parse_args()
    # Keep the source, SDK, and output directories out of the writable grant.
    # Install only the verified result, atomically, even if TMPDIR is on a
    # different volume. A compiler/linker failure leaves older output intact.
    with tempfile.TemporaryDirectory(prefix='wasm-cc-') as work:
        result = compile_program(args, Path(work).resolve())
        staged = None
        try:
            with tempfile.NamedTemporaryFile(dir=args.o.parent, delete=False) as dst:
                staged = Path(dst.name)
                with result.open('rb') as src:
                    shutil.copyfileobj(src, dst)
            os.replace(staged, args.o)
        finally:
            if staged is not None:
                staged.unlink(missing_ok=True)


if __name__ == '__main__':
    try:
        main()
    except subprocess.CalledProcessError as exc:
        sys.exit(exc.returncode if exc.returncode > 0 else 128 - exc.returncode)
    except (ValueError, OSError) as exc:
        sys.exit(f'{Path(sys.argv[0]).name}: {exc}')

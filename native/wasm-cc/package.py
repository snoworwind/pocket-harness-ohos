"""Repack only the pinned WASI core module, target libraries and headers."""

import io
import sys
import tarfile
from pathlib import Path, PurePosixPath


BUILD_PREFIX = b'/home/runner/work/clang/clang/'
MAPPED_PREFIX = b'/build/yowasp/llvm-project-ci/'
LIBS = {
    'lib/wasm32-unknown-wasip1/libclang_rt.builtins.a',
    'lib/wasm32-wasip1/crt1.o',
    'lib/wasm32-wasip1/libc.a',
    'lib/wasm32-wasip1/libc++.a',
    'lib/wasm32-wasip1/libc++abi.a',
}


def add(archive, name, data, mode=0o644):
    # Preserve archive offsets and lengths when redacting upstream CI __FILE__
    # strings. The input package (including binary layouts) is SHA-256 pinned.
    if len(MAPPED_PREFIX) != len(BUILD_PREFIX):
        raise ValueError('build prefix replacements must have identical lengths')
    data = data.replace(BUILD_PREFIX, MAPPED_PREFIX)
    if b'/home/' in data:
        raise ValueError(f'unexpected build path in {name}')
    info = tarfile.TarInfo(name)
    info.mode, info.size = mode, len(data)
    # TarInfo defaults to uid/gid/mtime=0, no owner or group names.
    archive.addfile(info, io.BytesIO(data))


def package(source, dest):
    with tarfile.open(source, 'r:gz') as npm, tarfile.open(dest, 'w', format=tarfile.GNU_FORMAT) as out:
        compiler = npm.extractfile('package/gen/llvm.core.wasm').read()
        if not compiler.startswith(b'\0asm\1\0\0\0') or len(compiler) > 80 << 20:
            raise ValueError('expected WASI compiler module up to 80 MiB')
        add(out, 'wasm-cc/llvm.wasm', compiler)
        del compiler
        with tarfile.open(fileobj=npm.extractfile('package/gen/llvm-resources.tar'), mode='r|') as sdk:
            selected = set()
            for item in sdk:
                name = item.name
                if item.isdir() or not (name.startswith('include/') or name in LIBS):
                    continue
                if not item.isfile() or '..' in PurePosixPath(name).parts or name in selected:
                    raise ValueError(f'invalid sysroot entry: {name}')
                add(out, 'wasm-cc/sysroot/' + name, sdk.extractfile(item).read())
                selected.add(name)
            required = LIBS | {'include/c++/v1/iostream', 'include/wasm32-wasip1/stdio.h'}
            if required - selected:
                raise ValueError(f'missing resources: {required - selected}')
        script = Path(__file__).with_name('driver.py').read_bytes().replace(b'\r\n', b'\n')
        for name in ('wasm-cc', 'wasm-c++'):
            add(out, 'bin/' + name, script, 0o755)


if __name__ == '__main__':
    package(*sys.argv[1:])

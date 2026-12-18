"""Build a bytes-only jsco resolver. Never run npm or extract arbitrary entries."""
import hashlib
import io
from pathlib import Path
import re
import sys
import tarfile


SHA256 = 'bd1fb9e22a0fd6119cffc190a331c12242ad1077b31fca46250df041cb9132de'


def trim(src):
    # All names below belong to this exact pinned release. Fail on upstream drift.
    def replace(start, end, replacement):
        nonlocal src
        a = src.index(start)
        b = src.index(end, a)
        src = src[:a] + replacement + src[b:]

    # The stock bundle imports cli.js as a side effect even for library consumers.
    replace('"undefined"!=typeof process&&null!=process.versions&&null!=process.versions.node&&import("./cli.js")',
            '//# sourceMappingURL=', 'export{Nn as createComponent};\n')
    src = src.split('//# sourceMappingURL=')[0]
    replace('function br(e){', 'async function jn(',
            'function br(){throw new Error("jsco: URLs and paths disabled")}')
    # Remove all six optional adapter loads, including the network and filesystem hosts.
    src, n = re.subn(r'import\("\./wasip[\w.-]+\.js"\)',
                     'Promise.reject(new Error("jsco: host disabled"))', src)
    if n != 6 or re.search(r'\b(?:import|eval|Function|require)\s*\(|globalThis\.fetch', src):
        raise ValueError('unexpected jsco loading or code generation path')
    # This release mangles the public wasmInstantiate option to pi. Restore its
    # public spelling so we can enforce import kinds and instance limits.
    if src.count('pi:t.pi??') != 1:
        raise ValueError('unexpected jsco instantiation hook')
    src = src.replace('pi:t.pi??', 'pi:t.wasmInstantiate??')
    return src.replace('\nconst Cn=', '\n// Pocket Harness: bytes-only resolver, no CLI or dynamic hosts; restored wasmInstantiate.\nconst Cn=', 1)


def stage(archive, out):
    data = archive.read_bytes()
    if hashlib.sha256(data).hexdigest() != SHA256:
        raise ValueError('jsco archive checksum mismatch')
    with tarfile.open(fileobj=io.BytesIO(data), mode='r:gz') as pkg:
        src = trim(pkg.extractfile('package/index.js').read().decode())
        out.mkdir(parents=True, exist_ok=True)
        (out / 'jsco.mjs').write_text(src, encoding='utf-8')
        for name in ('LICENSE', 'THIRD-PARTY-NOTICES.TXT'):
            (out / name).write_bytes(pkg.extractfile('package/' + name).read())


if __name__ == '__main__':
    stage(Path(sys.argv[1]), Path(sys.argv[2]))

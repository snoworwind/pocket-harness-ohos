"""Read HAP runtime archives without extracting or executing their contents."""

from contextlib import contextmanager
import gzip
import json
from pathlib import Path
import re
import subprocess
import tarfile

from inventory import require

PYTHON_LINK = "lib/python3.12"
WASM_ADDON = "harmony/harmony_wasm.node"
# NativeRuntime unpacks these concurrently. Each archive owns disjoint paths
# under the runtime root, except for the three explicit bin/ scripts.
ROOTS = {"npm.tar.gz": "npm/", "python-stdlib.tar": "python/", "vim-runtime.tar.gz": "runtime/",
         "wasm-cc.tar.zst": "wasm-cc/", "wasm-bridge.tar.zst": "harmony/component/"}
ENTRIES = {
    "npm.tar.gz": {"npm/package.json", "npm/bin/npm-cli.js", "npm/bin/npx-cli.js", "npm/lib/cli.js"},
    "python-stdlib.tar": {"python/lib/python3.12/" + n for n in
                          ("os.py", "encodings/__init__.py", "venv/__init__.py", "ensurepip/__init__.py")},
    "vim-runtime.tar.gz": {"runtime/defaults.vim", "runtime/filetype.vim"},
    "wasm-cc.tar.zst": {"bin/wasm-cc", "bin/wasm-c++", "wasm-cc/llvm.wasm"},
    "wasm-bridge.tar.zst": {WASM_ADDON, "harmony/wasm-node.cjs", "bin/wasm-component",
                            "harmony/component/component.mjs", "harmony/component/jsco.mjs"},
}
FOREIGN_BINARY = re.compile(r"\.(?:so(?:\.\d+)*|dll|exe|dylib)$", re.I)
# pip and setuptools ship these as data for generating Windows launchers.
PYTHON_TEMPLATES = re.compile(
    r"python/lib/python3\.12/site-packages/(?:pip/_vendor/distlib/[tw](?:32|64|64-arm)"
    r"|setuptools/(?:cli|gui)(?:-32|-64|-arm64)?)\.exe")


def patched_packages(root):
    # Mirror the private dependency trees installed by security-deps.py.
    paths = ["tar", "glob", "minimatch", "glob/node_modules/path-scurry",
             "minimatch/node_modules/@isaacs/nonrecursive-glob-match",
             "minimatch/node_modules/brace-expansion",
             "minimatch/node_modules/brace-expansion/node_modules/balanced-match"]
    if root != "npm":
        paths.extend(["cross-spawn", "semver"])
    return {f"{root}/node_modules/{p}/package.json": p.split("node_modules/")[-1] for p in paths}


def check_patches(packages, metadata, nonempty):
    pins = json.loads(Path("scripts/security-deps.json").read_bytes())

    def exported(value):
        if isinstance(value, dict):
            for child in value.values():
                yield from exported(child)
        elif isinstance(value, list):
            for child in value:
                yield from exported(child)
        elif isinstance(value, str) and value.endswith((".js", ".mjs", ".cjs")):
            yield value

    for path, name in packages.items():
        meta = metadata.get(path, {})
        require(meta.get("name") == name and meta.get("version") == pins[name]["version"],
                f"Missing or stale patched package: {path}")
        entries = set(exported([meta.get(k) for k in ("main", "module", "exports")]))
        require(entries, f"Missing JS entry points: {path}")
        for entry in entries:
            target = path.removesuffix("package.json") + entry.removeprefix("./")
            require(target in nonempty, f"Missing or empty patched JS entry: {target}")


@contextmanager
def decoded(path):
    # The legacy .tar.gz filenames may contain zstd. Detect the stream by magic.
    with path.open("rb") as src:
        magic = src.read(4)
        src.seek(0)
        if magic == b"\x28\xb5\x2f\xfd":
            with subprocess.Popen(["zstd", "-dc", path], stdout=subprocess.PIPE) as proc:
                with proc.stdout:
                    yield proc.stdout
                require(proc.wait() == 0, f"Cannot decode {path.name}")
        elif magic.startswith(b"\x1f\x8b"):
            with gzip.GzipFile(fileobj=src) as stream:
                yield stream
        else:
            require(path.name == "python-stdlib.tar", f"Unexpected archive format: {path.name}")
            yield src


@contextmanager
def read_tree(path):
    with decoded(path) as stream, tarfile.open(fileobj=stream, mode="r|", bufsize=1 << 18) as tree:
        yield tree
        # tarfile stops at the first zero block. Read through its own buffer
        # so even a small appended archive cannot hide in the read-ahead.
        tail = 0
        while data := tree.fileobj.read(1 << 18):
            require(not data.strip(b"\0"), f"Data after tar end: {path.name}")
            tail += len(data)
        require(tail >= 512 and tail % 512 == 0, f"Missing tar end blocks: {path.name}")


def members(tree, label, links=None, allowed=None):
    links = links or {}
    seen, leaves, directories = set(), set(), set()
    for item in tree:
        path = item.name.removeprefix("./")
        if path in ("", ".") and item.isdir():
            path = "."
        else:
            parts = path.split("/")
            require(not {"", ".", ".."}.intersection(parts) and not re.search(r"[\\\x00-\x1f]", path),
                    f"Invalid {label} member: {item.name}")
            if allowed:
                require(allowed(path, item.isdir()), f"Unexpected path in {label}: {path}")
            parents = {"/".join(parts[:i]) for i in range(1, len(parts))}
            require(not leaves & parents and (item.isdir() or path not in directories),
                    f"File and directory conflict in {label}: {path}")
            directories.update(parents)
        require(path not in seen, f"Invalid {label} member: duplicate {path}")
        seen.add(path)
        if item.isdir():
            directories.add(path)
            continue
        leaves.add(path)
        if path in links:
            require(item.issym() and item.linkname == links[path], f"Invalid {label} link: {path}")
            continue
        require(item.isfile(), f"Invalid {label} member: {path}")
        yield path, item
    require(links.keys() <= leaves, f"Missing {label} links: {sorted(links.keys() - leaves)}")


def inspect_runtime(tools, check_addon, commands=()):
    for name, required in ENTRIES.items():
        if name == "python-stdlib.tar" and "wasm" in commands:
            required = required | {"python/lib/python3.12/pocket_wasm.py"}
        nonempty = set()
        patches = patched_packages("npm") if name == "npm.tar.gz" else {}
        metadata = {}
        links = {PYTHON_LINK: "../python/lib/python3.12"} if name == "python-stdlib.tar" else {}

        def allowed(path, directory):
            if directory:
                return ((path + "/").startswith(ROOTS[name]) or ROOTS[name].startswith(path + "/")
                        or any(p.startswith(path + "/") for p in required | links.keys()))
            return path.startswith(ROOTS[name]) or path in required or path in links

        with read_tree(tools / name) as tree:
            for path, item in members(tree, name, links, allowed):
                if item.size:
                    nonempty.add(path)
                if path.startswith("bin/"):
                    require(path[4:] not in commands, f"Runtime script would overwrite launcher: {path}")
                if path in patches:
                    require(item.size <= 1024 * 1024, f"Oversized {path}")
                    metadata[path] = json.load(tree.extractfile(item))
                if path.endswith(".node"):
                    require(name == "wasm-bridge.tar.zst" and path == WASM_ADDON and item.size <= 64 * 1024 * 1024,
                            f"Unexpected native module in {name}: {path}")
                    check_addon(path, tree.extractfile(item).read())
                require(not FOREIGN_BINARY.search(path) or PYTHON_TEMPLATES.fullmatch(path),
                        f"Unexpected binary in {name}: {path}")
                if path == "wasm-cc/llvm.wasm":
                    require(tree.extractfile(item).read(8) == b"\0asm\x01\0\0\0", "Invalid LLVM wasm module")
        require(required <= nonempty, f"Missing or empty {name} entries: {sorted(required - nonempty)}")
        if patches:
            check_patches(patches, metadata, nonempty)

"""Validate DSH installation inputs and the actual runtime, including reused files."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

from inventory import require

LOCK = "scripts/engine-install-lock.json"
SHIP = "scripts/engine-ship-files.txt"
NATIVE_PACKAGES = ("node-pty", "node-addon-require-builtin", "@deepseek-ai/node-addon-system")
# Digest of the three verified source packages used by the pre-lock Release.
LEGACY_ADDONS = "e2431aaa911dd3a68fb664d6fa16aa9e31335a7e8ba748d8a8aaab378e06066f"
ADDONS = {
    "node_modules/node-pty/build/Release/pty.node",
    "node_modules/@pocket-harness/harmony-image/harmony_image.node",
    *("node_modules/@deepseek-ai/node-addon-system-linux-arm64/bin/" + abi + "/system.node"
      for abi in ("gnu", "musl")),
    *("node_modules/node-addon-require-builtin/build/napi/napi-v9-linux-arm64-" + abi + "/require_builtin.node"
      for abi in ("gnu", "musl")),
}
ROOT_META = "package.json"
DSH_META = "node_modules/@deepseek-ai/dsh/package.json"
REQUIRED = {ROOT_META, DSH_META, "package-lock.json", "node_modules/@deepseek-ai/dsh/lib/bin.js",
            "harmony/node-preload.mjs", "harmony/terminal-host.cjs", "node_modules/pnpm/bin/pnpm.cjs",
            "libreoffice/program/bootstraprc", "libreoffice/program/sofficerc",
            "node_modules/@pocket-harness/harmony-image/index.cjs",
            "node_modules/@deepseek-ai/node-addon-system-linux-arm64/package.json"}


def recipe_version(recipe):
    versions = re.findall(r'^ENGINE_VERSION="([\w.+-]+)"\s*$', recipe, re.M)
    require(len(versions) == 1, "Expected exactly one ENGINE_VERSION in pack-native.sh")
    return versions[0]


def validate_lock(lock, version):
    packages = lock["packages"]
    require(lock["lockfileVersion"] == 3 and packages[""]["dependencies"]["@deepseek-ai/dsh"] ==
            packages["node_modules/@deepseek-ai/dsh"]["version"] == version,
            f"Update {LOCK} for DSH {version} before building")
    for name, entry in packages.items():
        if not name:
            continue
        require(name.startswith("node_modules/") and ".." not in name.split("/")
                and entry.get("resolved", "").startswith("https://registry.npmjs.org/")
                and re.fullmatch(r"sha512-[A-Za-z0-9+/]{86}==", entry.get("integrity", "")),
                f"Expected npm registry and SHA-512 for {name}")
    native = {"node_modules/" + name for name in NATIVE_PACKAGES}
    require(native <= packages.keys(), f"Review removed DSH native packages: {sorted(native - packages.keys())}")
    return {name: packages[name]["integrity"] for name in native}


def prepare(root, version, kit):
    lock = json.loads(Path(LOCK).read_bytes())
    validate_lock(lock, version)
    require(lock["packages"]["node_modules/@deepseek-ai/libreoffice-kit"]["version"] == kit,
            "LibreOffice kit and DSH installation lock disagree")
    # The published lock describes patched dependencies. npm ci must get the
    # original installation lock, never a lock extracted from the runtime.
    root.mkdir(parents=True, exist_ok=True)
    require(not (root / "node_modules").exists(), "Expected a fresh DSH dependency directory")
    (root / "package.json").write_text(json.dumps(dict(lock["packages"][""], private=True)))
    shutil.copyfile(LOCK, root / "package-lock.json")


def check_ship(root):
    """Derive the entire package closure, even for packages absent from the old list."""
    with tempfile.TemporaryDirectory() as tmp:
        profiles = []
        for profile in ("sdk", "web"):
            output = Path(tmp) / (profile + ".yml")
            with output.open("wb") as dump:
                subprocess.run(["node", "node_modules/@deepseek-ai/dsh/lib/bin.js", "--profile", profile,
                                "--dump-config"], cwd=root, env={**os.environ, "DSH_HOME": str(Path(tmp) / profile)},
                               stdout=dump, check=True)
            require(b"name: '@deepseek-ai/dsh-" in output.read_bytes(), f"Incomplete {profile} profile")
            profiles.append(output)
        candidate = Path(tmp) / "candidate"
        subprocess.run(["bash", "scripts/engine-prune/regenerate-ship-list.sh", *profiles], check=True,
                       env={**os.environ, "NODE": "node", "NM": str(root / "node_modules"), "OUT": str(candidate)})
        expected, actual = candidate.read_bytes().splitlines(), Path(SHIP).read_bytes().splitlines()
        require(expected == actual, f"Regenerate {SHIP} using --refresh-ship-list "
                f"(missing {len(set(expected)-set(actual))}, stale {len(set(actual)-set(expected))})")


def inspect_tree(archive, version):
    files, sums, seen, metadata = {}, {}, set(), {}
    for item in archive:
        path = item.name.removeprefix("./")
        if path in ("", ".") and item.isdir():
            continue
        require(path not in seen and not {"", ".", ".."}.intersection(path.split("/"))
                and "\\" not in path and (item.isdir() or item.isfile()), f"Invalid DSH member: {item.name}")
        seen.add(path)
        if item.isdir():
            continue
        stream = archive.extractfile(item)
        if path == "ENGINE-MANIFEST.sha256":
            for raw in stream:
                line = raw.decode("utf-8").removesuffix("\n")
                entry = re.fullmatch(r"([0-9a-f]{64})  \./(.+)", line)
                require(entry and entry[2] not in sums, "Invalid or duplicate DSH checksum")
                sums[entry[2]] = entry[1]
            continue
        if path in (ROOT_META, DSH_META):
            require(item.size <= 1024 * 1024, f"Oversized {path}")
            data = stream.read()
            metadata[path] = json.loads(data)
            files[path] = hashlib.sha256(data).hexdigest()
        elif path.endswith(".node"):
            header = stream.read(20)
            require(header[:6] == b"\x7fELF\x02\x01" and header[16:20] == b"\x03\x00\xb7\x00",
                    f"Expected an ARM64 DSH native addon: {path}")
            h = hashlib.sha256(header)
            for chunk in iter(lambda: stream.read(1 << 18), b""):
                h.update(chunk)
            files[path] = h.hexdigest()
        else:
            files[path] = hashlib.file_digest(stream, "sha256").hexdigest()
    require(sums and files == sums, "DSH per-file SHA-256 inventory mismatch")
    require(REQUIRED <= files.keys(), f"Missing DSH files: {sorted(REQUIRED - files.keys())}")
    addons = {path for path in files if path.endswith(".node")}
    require(addons == ADDONS, f"Review DSH addon set: {sorted(addons ^ ADDONS)}")
    require(metadata[DSH_META]["name"] == "@deepseek-ai/dsh" and
            metadata[ROOT_META]["version"] == metadata[DSH_META]["version"] == version,
            f"DSH package version mismatch, expected {version}")
    return {name: value for name, value in files.items()
            if name.startswith(("libreoffice/", "node_modules/@pocket-harness/harmony-image/",
                                "node_modules/@deepseek-ai/node-addon-system-linux-arm64/")) or name in ADDONS}


def inspect_archive(path, version):
    with subprocess.Popen(["zstd", "-dc", path], stdout=subprocess.PIPE) as proc:
        try:
            with tarfile.open(fileobj=proc.stdout, mode="r|", bufsize=1 << 18) as tree:
                result = inspect_tree(tree, version)
            require(not proc.stdout.read().strip(b"\0") and proc.wait() == 0, "Invalid DSH archive stream")
        finally:
            proc.stdout.close()
    return result


def check_reuse(old, current, components):
    for component in ("office", "addons"):
        if component not in components:
            def select(files):
                return {n: h for n, h in files.items() if n.startswith("libreoffice/") == (component == "office")}
            require(select(old) == select(current), f"Unplanned DSH {component} changes")


if __name__ == "__main__":
    step, root, *args = sys.argv[1:]
    if step == "prepare":
        prepare(Path(root), *args)
    elif step == "check":
        check_ship(Path(root))
    else:
        raise SystemExit(f"Unexpected engine step {step}")

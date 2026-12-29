"""Validate DSH installation inputs and the actual runtime, including reused files."""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

from inventory import exact, require
from runtime import FOREIGN_BINARY, check_patches, members, patched_packages, read_tree

LOCK = "scripts/engine-install-lock.json"
SHIP = "scripts/engine-ship-files.txt"
PINS = "scripts/engine-versions.sh"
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
PATCHED = ("@modelcontextprotocol/client", "@modelcontextprotocol/server", "@modelcontextprotocol/core", "tar")
FFLATE = "node_modules/@deepseek-ai/libreoffice-kit/node_modules/fflate/package.json"
PATCH_META = {**patched_packages("node_modules/pnpm/dist"), FFLATE: "fflate",
              **{f"node_modules/{name}/package.json": name for name in PATCHED}}
ROOT_META = "package.json"
DSH_META = "node_modules/@deepseek-ai/dsh/package.json"
REQUIRED = {ROOT_META, DSH_META, "package-lock.json", "node_modules/pnpm/package.json",
            "node_modules/@vscode/ripgrep/lib/index.js", "node_modules/@pocket-harness/harmony-image/package.json",
            FFLATE, "node_modules/@deepseek-ai/dsh/lib/bin.js",
            "harmony/node-preload.mjs", "harmony/terminal-host.cjs", "node_modules/pnpm/bin/pnpm.cjs",
            "node_modules/pnpm/dist/pnpm.cjs",
            "node_modules/@vscode/ripgrep/package.json",
            "libreoffice/program/bootstraprc", "libreoffice/program/sofficerc",
            "node_modules/@pocket-harness/harmony-image/index.cjs",
            "node_modules/@deepseek-ai/node-addon-system-linux-arm64/package.json"}


def recipe_version(recipe):
    versions = re.findall(r'^ENGINE_VERSION="([\w.+-]+)"\s*$', recipe, re.M)
    require(len(versions) == 1, "Expected exactly one ENGINE_VERSION in pack-native.sh")
    return versions[0]


def tool_versions(content):
    values = {}
    for name in ("LO_KIT_VER", "PNPM_VER", "PNPM_SHA256"):
        matches = re.findall(r'^' + name + r'="\$\{' + name + r':-([^}]+)\}"$', content, re.M)
        pattern = r"[0-9a-f]{64}" if name == "PNPM_SHA256" else r"[0-9]+\.[0-9]+\.[0-9]+(?:-[\w.-]+)?"
        require(len(matches) == 1 and re.fullmatch(pattern, matches[0]), f"Invalid {name} in {PINS}")
        values[name] = matches[0]
    return values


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
    name = "@deepseek-ai/libreoffice-kit"
    key = "node_modules/" + name
    require(lock["packages"][key]["version"] == kit,
            "LibreOffice kit and DSH installation lock disagree")
    require(not any(path.endswith("/" + key) for path in lock["packages"]),
            "Nested LibreOffice kit would bypass the OHOS patch")
    # The published lock describes patched dependencies. npm ci must get the
    # original installation lock, never a lock extracted from the runtime.
    root.mkdir(parents=True, exist_ok=True)
    require(not (root / "node_modules").exists(), "Expected a fresh DSH dependency directory")
    # npm does not persist overrides in its lock. DSH's exact dependency must
    # resolve to the one top-level Kit whose two entry points we patch.
    manifest = dict(lock["packages"][""], private=True, overrides={name: kit})
    (root / "package.json").write_text(json.dumps(manifest))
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


def check_files(files):
    shipped = {"node_modules/" + n for n in Path(SHIP).read_text().splitlines() if n}
    # The packer replaces whole packages after pruning and stages pnpm,
    # Office and the explicitly listed native addons separately.
    replaced = (*("node_modules/" + n + "/" for n in PATCHED), FFLATE.removesuffix("package.json"))
    missing = {n for n in shipped - files.keys() if not n.startswith(replaced)}
    require(not missing, f"Files missing from DSH distribution: {sorted(missing)[:10]}")
    extra = {n for n in files.keys() - shipped - ADDONS - REQUIRED
             if not n.startswith((*replaced, "node_modules/pnpm/", "libreoffice/"))}
    require(not extra, f"Unexpected files in DSH distribution: {sorted(extra)[:10]}")
    return shipped


def check_distribution(files, metadata, version):
    # The release lock is produced after security-deps.py replaces four
    # top-level packages. Everything else retains its installation identity.
    install = json.loads(Path(LOCK).read_bytes())
    validate_lock(install, version)
    pins = json.loads(Path("scripts/security-deps.json").read_bytes())
    published = metadata["package-lock.json"]["packages"]
    packages = install["packages"]
    exact(published.keys(), packages.keys(), "DSH locked packages")
    require(packages[""]["dependencies"] == published[""]["dependencies"], "DSH root dependencies changed")
    for key, src in packages.items():
        if not key:
            continue
        name = key.removeprefix("node_modules/")
        if name in PATCHED:
            src = pins[name]
            integrity = "sha512-" + base64.b64encode(bytes.fromhex(src["sha512"])).decode()
        else:
            integrity = src["integrity"]
        require((published[key]["version"], published[key]["integrity"]) == (src["version"], integrity),
                f"DSH package version or integrity mismatch: {name}")

    shipped = check_files(files)
    special = {"@vscode/ripgrep", "@pocket-harness/harmony-image", "pnpm",
               "@deepseek-ai/node-addon-system-linux-arm64"}
    pattern = re.compile(r"node_modules/((?:@[^/]+/)?[^/]+)/package\.json")
    top = {m[1]: meta for n, meta in metadata.items() if (m := pattern.fullmatch(n))}
    expected = {m[1] for n in shipped if (m := pattern.fullmatch(n))}
    exact(top.keys(), expected | special, "DSH distributed packages")
    for name, meta in top.items():
        require(meta["name"] == name, f"Wrong DSH package at {name}")
        if name in expected:
            require(meta["version"] == published["node_modules/" + name]["version"],
                    f"DSH installed version differs from lock: {name}")
    empty = hashlib.sha256(b"").hexdigest()
    check_patches(PATCH_META, metadata, {n for n, h in files.items() if h != empty})
    require(top["@deepseek-ai/node-addon-system-linux-arm64"]["version"] ==
            top["@deepseek-ai/node-addon-system"]["version"], "DSH system addon version mismatch")
    versions = tool_versions(Path(PINS).read_text())
    require(versions["PNPM_VER"] == top["pnpm"]["version"], "Bundled pnpm differs from PNPM_VER")
    require(versions["LO_KIT_VER"] == top["@deepseek-ai/libreoffice-kit"]["version"],
            "Bundled LibreOffice kit differs from LO_KIT_VER")
    for name in ("node-preload.mjs", "terminal-host.cjs"):
        require(files["harmony/" + name] == hashlib.sha256((Path("native") / name).read_bytes()).hexdigest(),
                f"Stale DSH helper: {name}")


def inspect_tree(archive, version, *, check_addon=None, target=False):
    files, sums, metadata = {}, {}, {}
    for path, item in members(archive, "DSH"):
        require(not FOREIGN_BINARY.search(path), f"Unexpected binary in DSH: {path}")
        stream = archive.extractfile(item)
        require(path not in REQUIRED or item.size, f"Empty DSH entry: {path}")
        if path == "ENGINE-MANIFEST.sha256":
            for raw in stream:
                line = raw.decode("utf-8").removesuffix("\n")
                entry = re.fullmatch(r"([0-9a-f]{64})  \./(.+)", line)
                require(entry and entry[2] not in sums, "Invalid or duplicate DSH checksum")
                sums[entry[2]] = entry[1]
            continue
        if path in (ROOT_META, DSH_META) or (target and (
                path in PATCH_META or path == "package-lock.json" or
                re.fullmatch(r"node_modules/(?:@[^/]+/)?[^/]+/package\.json", path))):
            require(item.size <= 1024 * 1024, f"Oversized {path}")
            data = stream.read()
            metadata[path] = json.loads(data)
            files[path] = hashlib.sha256(data).hexdigest()
        elif path.endswith(".node"):
            require(path in ADDONS and item.size <= 64 * 1024 * 1024, f"Invalid DSH addon set: {path}")
            data = stream.read()
            require(data[:6] == b"\x7fELF\x02\x01" and data[16:20] == b"\x03\x00\xb7\x00",
                    f"Expected an ARM64 DSH native addon: {path}")
            if check_addon:
                check_addon(path, data)
            files[path] = hashlib.sha256(data).hexdigest()
        else:
            files[path] = hashlib.file_digest(stream, "sha256").hexdigest()
    require(sums and files == sums, "DSH per-file SHA-256 inventory mismatch")
    require(REQUIRED <= files.keys(), f"Missing DSH files: {sorted(REQUIRED - files.keys())}")
    addons = {path for path in files if path.endswith(".node")}
    require(addons == ADDONS, f"Review DSH addon set: {sorted(addons ^ ADDONS)}")
    for path in addons:
        if "/musl/" in path or "-musl/" in path:
            require(files[path] == files[path.replace("musl/", "gnu/")], f"Inconsistent DSH addon copies: {path}")
    require(metadata[DSH_META]["name"] == "@deepseek-ai/dsh" and
            metadata[ROOT_META]["version"] == metadata[DSH_META]["version"] == version,
            f"DSH package version mismatch, expected {version}")
    if target:
        check_distribution(files, metadata, version)
    return {name: value for name, value in files.items()
            if name.startswith(("libreoffice/", "node_modules/@pocket-harness/harmony-image/",
                                "node_modules/@deepseek-ai/node-addon-system-linux-arm64/")) or name in ADDONS}


def inspect_archive(path, version, **checks):
    with read_tree(path) as tree:
        return inspect_tree(tree, version, **checks)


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

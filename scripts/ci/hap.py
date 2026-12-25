"""Stage only Release binaries in an isolated git archive and inspect unsigned HAPs."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import stat
import struct
import sys
from zipfile import ZipFile

import engine
from inventory import (HAR_LIBS, LIB_NAME, check_elf, exact, launchers, office_from_build,
                       office_group, require, write_office_group)
from runtime import inspect_runtime

NATIVE = "pocket-harness-native-arm64-v8a.zip"
HAR = Path("native/iec/platform/ohos/har")
ABI = "arm64-v8a"
RAW = "resources/rawfile/tools/"
RUNTIME = Path("entry/src/main") / RAW
ARCHIVES = ("official-engine.tar.gz", "official-engine.sha256", "npm.tar.gz",
            "python-stdlib.tar", "vim-runtime.tar.gz", "wasm-cc.tar.zst", "wasm-bridge.tar.zst")
TOOLCHAIN = json.loads(Path(__file__).with_name("sdk.json").read_bytes())
SDK = TOOLCHAIN["sdk"]


def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def app():
    config = json.loads(Path("AppScope/app.json5").read_bytes())["app"]
    require(re.fullmatch(r"[0-9]+(?:\.[0-9]+){3}", config["versionName"]), "Invalid versionName")
    require(type(config["versionCode"]) is int and config["versionCode"] > 0, "Invalid versionCode")
    return config


def hap_name(version):
    return f"PocketHarness-{version}-arm64-unsigned.hap"


def manifest():
    return json.loads((RUNTIME / "runtime-manifest.json").read_bytes())


def libraries(z, runtime=None):
    names = set()
    for info in z.infolist():
        name = info.filename
        require(LIB_NAME.fullmatch(name)
                and name not in names and not stat.S_ISLNK(info.external_attr >> 16)
                and info.file_size > 64, f"Invalid native asset entry: {name}")
        names.add(name)
    required = HAR_LIBS | {"libarchive.so.13"} | {c["library"] for c in (runtime or manifest())["commands"]}
    require(required <= names, f"Missing libraries: {sorted(required - names)}")
    return names


def read_runtime(z):
    require(len(z.namelist()) == len(set(z.namelist())), "Duplicate HAP entries")
    return json.loads(z.read(RAW + "runtime-manifest.json"))


def copy_member(z, member, path):
    with z.open(member) as src, path.open("xb") as dst:
        shutil.copyfileobj(src, dst)


def stage(base):
    require(not Path(".git").exists() and not Path("build-profile.json5").exists(),
            "Use a clean git archive, never the local signing workspace")
    with ZipFile(next(base.glob("PocketHarness-*-arm64-unsigned.hap"))) as z:
        previous = read_runtime(z)
        for name in ARCHIVES:
            copy_member(z, RAW + name, RUNTIME / name)
    require(sha(RUNTIME / ARCHIVES[0]) == (RUNTIME / "official-engine.sha256").read_text().split()[0],
            "Engine checksum mismatch")
    if "engine" in read_plan(base)["components"]:
        engine.inspect_archive(RUNTIME / ARCHIVES[0], previous["engineVersion"])
    # A previous CI build can have a generated manifest newer than the tagged
    # checkout. Carry it forward until a source change requests regeneration.
    if not read_plan(base).get("source_manifest"):
        (RUNTIME / "runtime-manifest.json").write_text(json.dumps(previous, indent=2) + "\n")


def read_plan(base):
    return json.loads((base / "plan.json").read_bytes())


def merge(base, root):
    """Import explicitly selected outputs. No prebuilt file enters a compiler output directory."""
    plan = read_plan(base)
    rebuilt = set(plan["libraries"])
    harvested = HAR / "libs" / ABI
    if harvested.exists():
        # The source archive is a bind mount. The scratch tree is on overlayfs.
        shutil.move(harvested, root / "built")
    direct = root / "iec/platform/ohos/har/libs" / ABI
    direct.mkdir(parents=True, exist_ok=True)
    generated_names = {p.name for folder in (root / "built", direct) for p in folder.glob("*.so*")}
    unknown = generated_names - plan["target"].keys()
    require(not unknown, f"Unregistered native build outputs: {sorted(unknown)}")
    for name in rebuilt:
        generated = root / "built" / name
        if generated.is_file():
            shutil.copyfile(generated, direct / name)
        require((direct / name).is_file(), f"Missing rebuilt {name}")
    with ZipFile(base / NATIVE) as z, ZipFile(next(base.glob("*.hap"))) as old:
        libraries(z, read_runtime(old))
        office = office_group(z, plan["previous"])
        names = set(plan["target"])
        require(not names & office, "Fixed output collides with an Office library")
        if "office" not in plan["components"]:
            names.update(office)
        require(rebuilt <= names and names - rebuilt <= set(z.namelist()), "Missing planned native build")
        for name in sorted(names):
            target = (HAR if name in HAR_LIBS else Path("entry")) / "libs" / ABI / name
            target.parent.mkdir(parents=True, exist_ok=True)
            if name in rebuilt:
                shutil.copyfile(direct / name, target)
            else:
                copy_member(z, name, target)
                if name not in HAR_LIBS:
                    shutil.copyfile(target, direct / name)
    profile = HAR / "build-profile.json5"
    config = json.loads(profile.read_bytes())
    del config["buildOption"]["externalNativeOptions"]
    profile.write_text(json.dumps(config, indent=2) + "\n")
    print(f"Staged {len(names)} libraries, runtime {manifest()['version']}")


def loadable_sections(data):
    # Hvigor strips debug information. Compare addresses, flags and contents of
    # every allocated ELF64 section, including the size of zero-filled BSS.
    require(len(data) >= 64 and data[:6] == b"\x7fELF\x02\x01" and struct.unpack_from("<HH", data, 16) == (3, 183),
            "Expected AArch64 shared library")
    table, = struct.unpack_from("<Q", data, 40)
    stride, count = struct.unpack_from("<HH", data, 58)
    require(stride == 64 and table + count * stride <= len(data), "Invalid ELF section table")
    sections = []
    view = memoryview(data)
    for i in range(count):
        kind, flags, addr, offset, size = struct.unpack_from("<IQQQQ", data, table + i * stride + 4)
        if flags & 2:  # SHF_ALLOC
            require(kind == 8 or offset + size <= len(data), "Truncated ELF section")
            digest = None if kind == 8 else hashlib.sha256(view[offset:offset + size]).digest()
            sections.append((kind, flags, addr, size, digest))
    require(sections, "Missing ELF loadable sections")
    return sections


def verify_native(z, native, names, inspect=None):
    prefix = f"libs/{ABI}/"
    exact({p for p in z.namelist() if p.startswith("libs/")}, {prefix + n for n in names},
          "Packaged libraries vs Release ZIP")
    for name in sorted(names):
        packaged = z.read(prefix + name)
        require(loadable_sections(native.read(name)) == loadable_sections(packaged),
                f"Packaged library changed: {name}")
        if inspect:
            inspect(name, packaged)


def build_zip(dest, base):
    # Info-ZIP copies untouched compressed entries exactly. Only changed files
    # are compressed; even a requested rebuild may be byte-identical.
    shutil.copyfile(base / NATIVE, dest)
    paths = [p for folder in (HAR, Path("entry")) for p in (folder / "libs" / ABI).glob("*.so*")]
    files = {p.name: p for p in paths}
    require(len(files) == len(paths), "Duplicate staged library")
    plan = read_plan(base)
    fixed = set(plan["target"])
    with ZipFile(dest) as z:
        office = office_group(z, plan["previous"])
        if "office" in plan["components"]:
            office = office_from_build()
        require(not (fixed | plan["previous"].keys()) & office, "Duplicate LibreOffice output")
        exact(files.keys(), fixed | office, "Staged libraries")
        old = set(z.namelist())
        replace = {n for n in old & files.keys() if z.read(n) != files[n].read_bytes()}
    remove = (old - files.keys()) | replace
    add = (files.keys() - old) | replace
    if remove:
        subprocess.run(["zip", "-qd", dest, *sorted(remove)], check=True)
    if add:
        subprocess.run(["zip", "-qj", dest, *[files[n] for n in sorted(add)]], check=True)
    if "office" in plan["components"] and (remove or add):
        with ZipFile(dest, "a") as z:
            write_office_group(z, office)
    with ZipFile(dest) as z:
        exact(office_group(z, fixed), office, "LibreOffice ZIP group")
        require(libraries(z) == files.keys(), "Native ZIP file list mismatch")
        for name, path in files.items():
            require(z.read(name) == path.read_bytes(), f"ZIP differs from {name}")


def changes(hap, native, base):
    plan = read_plan(base)
    with ZipFile(base / NATIVE) as old, ZipFile(native) as new:
        previous = office_group(old, plan["previous"])
        current = office_group(new, plan["target"])
        require(not (previous & plan["target"].keys() or current & plan["previous"].keys()),
                "Fixed and LibreOffice outputs overlap across versions")
        if "office" not in plan["components"]:
            exact(current, previous, "Unplanned LibreOffice changes")
        before, after = set(old.namelist()), set(new.namelist())
        modified = {n for n in before & after if old.read(n) != new.read(n)}
        allowed = set(plan["libraries"])
        if "office" in plan["components"]:
            allowed.update(current)
        require(modified <= allowed, f"Unplanned library changes: {modified - allowed}")
        changed = (before ^ after) | modified
        require(changed or sha(native) == sha(base / NATIVE),
                "Native ZIP was repacked without a library change")
        delta = {"added": sorted(after - before), "removed": sorted(before - after),
                 "modified": sorted(modified), "unchanged": sorted(after - changed),
                 "renamed": plan["delta"]["renamed"]}
    with ZipFile(next(base.glob("*.hap"))) as old, ZipFile(hap) as new:
        runtime = read_runtime(new)
        archives = [n for n in ARCHIVES if old.read(RAW + n) != new.read(RAW + n)]
        require(set(archives) <= set(plan["archives"]), f"Unplanned runtime changes: {archives}")
        previous_runtime = read_runtime(old)
        if "manifest" not in plan["components"]:
            require(runtime["commands"] == previous_runtime["commands"], "Unplanned launcher change")
        if not plan["archives"] and "manifest" not in plan["components"]:
            require(runtime == previous_runtime, "Unplanned runtime manifest change")
    return {"libraries": sorted(changed), "archives": archives, "delta": delta}


def verify(hap, base, native_path):
    source = app()
    with ZipFile(hap) as z, ZipFile(native_path) as native:
        actual = json.loads(z.read("module.json"))["app"]
        expected = {key: source[key] for key in ("versionName", "versionCode", "bundleName")}
        expected.update(debug=True, buildMode="debug", compileSdkType="HarmonyOS",
                        compileSdkVersion=SDK, apiReleaseType="Release",
                        minAPIVersion=50100018, targetAPIVersion=60101024)
        for key, value in expected.items():
            require(actual.get(key) == value, f"{key}: expected {value}, got {actual.get(key)}")
        modules = json.loads(z.read("pack.info"))["summary"]["modules"]
        require(modules and all(m["apiVersion"]["releaseType"] == "Release" for m in modules),
                "Non-Release SDK in pack.info")
        runtime = read_runtime(z)
        plan = read_plan(base)
        entries = launchers(runtime["commands"])
        require({"node", "bash"} <= entries.keys(), "Missing launchers required by NativeRuntime")
        require(entries == launchers(manifest()["commands"]), "Packaged launchers differ from source")
        pins = re.findall(r"^NODE_VERSION=([0-9.]+)$",
                          Path("native/iec/scripts/lib/node-version.sh").read_text(), re.M)
        require(pins == [runtime["nodeVersion"]], "Packaged Node version differs from node-version.sh")
        names = libraries(native, runtime)
        office_group(native, plan["target"])
        # Recompute the manifest from the exact bytes in the artifact, also
        # during drafting when the SDK and the original Docker tree are gone.
        with tempfile.TemporaryDirectory() as tmp:
            tools = Path(tmp) / RUNTIME
            tools.mkdir(parents=True)
            for n in (*ARCHIVES, "runtime-manifest.json"):
                copy_member(z, RAW + n, tools / n)
            script = Path(tmp) / "scripts/runtime-manifest.mjs"
            script.parent.mkdir()
            shutil.copyfile(Path(__file__).resolve().parents[1] / "runtime-manifest.mjs", script)
            subprocess.run(["node", script, "check"], check=True, env={"PATH": os.environ["PATH"]})
            version = engine.recipe_version(Path("scripts/pack-native.sh").read_text())
            require(runtime["engineVersion"] == version, "DSH launcher and recipe versions disagree")
            def check_addon(name, data):
                check_elf(name, data, Path(tmp) / "addon.node", names, {"napi_register_module_v1"})

            inspect_runtime(tools, check_addon, entries)
            current = engine.inspect_archive(tools / ARCHIVES[0], version, check_addon=check_addon, target=True)
            if "engine" in plan["components"]:
                with ZipFile(next(base.glob("*.hap"))) as previous:
                    old_path = Path(tmp) / "previous.tar.zst"
                    copy_member(previous, RAW + ARCHIVES[0], old_path)
                    old = engine.inspect_archive(old_path, read_runtime(previous)["engineVersion"])
                engine.check_reuse(old, current, plan["components"])
            def check_library(name, packaged):
                required = {symbol for lib, symbol, _ in entries.values() if lib == name}
                check_elf(name, packaged, Path(tmp) / "library.so", names, required)

            verify_native(z, native, names, check_library)
    print(f"Verified {hap.name}, SDK {SDK} Release, debug=true, {len(names)} libraries, "
          f"runtime {runtime['version']}, SHA-256 {sha(hap)}")


if __name__ == "__main__":
    base = Path("/work/base")
    if sys.argv[1] == "stage":
        stage(base)
    elif sys.argv[1] == "merge":
        merge(base, Path(sys.argv[2]))
    elif sys.argv[1] == "zip":
        build_zip(Path.cwd() / NATIVE, base)
    else:
        raise SystemExit("Expected stage, merge or zip")

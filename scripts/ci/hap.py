"""Stage only Release binaries in an isolated git archive and inspect unsigned HAPs."""

import hashlib
import json
from pathlib import Path
import re
import shutil
import stat
import struct
import sys
from zipfile import ZipFile

NATIVE = "pocket-harness-native-arm64-v8a.zip"
HAR = Path("native/iec/platform/ohos/har")
HAR_LIBS = {"libc++_shared.so", "libdsh_terminal.so", "libiec_server.so", "libncploader.so"}
ABI = "arm64-v8a"
RAW = "resources/rawfile/tools/"
RUNTIME = Path("entry/src/main") / RAW
ARCHIVES = ("official-engine.tar.gz", "official-engine.sha256", "npm.tar.gz",
            "python-stdlib.tar", "vim-runtime.tar.gz", "wasm-cc.tar.zst", "wasm-bridge.tar.zst")
SDK = "6.1.1.125"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def app():
    config = json.loads(Path("AppScope/app.json5").read_bytes())["app"]
    require(re.fullmatch(r"\d+\.\d+\.\d+\.\d+", config["versionName"]), "Invalid versionName")
    return config


def hap_name(version):
    return f"PocketHarness-{version}-arm64-unsigned.hap"


def manifest():
    return json.loads((RUNTIME / "runtime-manifest.json").read_bytes())


def libraries(z):
    names = set()
    for info in z.infolist():
        name = info.filename
        require(re.fullmatch(r"lib[A-Za-z0-9_.+-]+\.so(?:\.[0-9]+)*", name)
                and name not in names and not stat.S_ISLNK(info.external_attr >> 16)
                and info.file_size > 64, f"Invalid native asset entry: {name}")
        names.add(name)
    required = HAR_LIBS | {"libarchive.so.13"} | {c["library"] for c in manifest()["commands"]}
    require(required <= names, f"Missing libraries: {sorted(required - names)}")
    return names


def check_runtime(z):
    require(len(z.namelist()) == len(set(z.namelist())), "Duplicate HAP entries")
    require(json.loads(z.read(RAW + "runtime-manifest.json")) == manifest(),
            "Runtime manifest differs from source. Rebuild native assets first.")


def copy_member(z, member, path):
    with z.open(member) as src, path.open("xb") as dst:
        shutil.copyfileobj(src, dst)


def stage(base):
    require(not Path(".git").exists() and not Path("build-profile.json5").exists(),
            "Use a clean git archive, never the local signing workspace")
    with ZipFile(next(base.glob("PocketHarness-*-arm64-unsigned.hap"))) as z:
        check_runtime(z)
        for name in ARCHIVES:
            copy_member(z, RAW + name, RUNTIME / name)
    require(sha(RUNTIME / ARCHIVES[0]) == (RUNTIME / "official-engine.sha256").read_text().split()[0],
            "Engine checksum mismatch")
    with ZipFile(base / NATIVE) as z:
        names = libraries(z)
        for name in names:
            folder = (HAR if name in HAR_LIBS else Path("entry")) / "libs" / ABI
            folder.mkdir(parents=True, exist_ok=True)
            copy_member(z, name, folder / name)
    profile = HAR / "build-profile.json5"
    config = json.loads(profile.read_bytes())
    del config["buildOption"]["externalNativeOptions"]
    profile.write_text(json.dumps(config, indent=2) + "\n")
    print(f"Staged {len(names)} libraries, runtime {manifest()['version']}")


def loadable_sections(data):
    # Hvigor strips debug information. Compare addresses, flags and contents of
    # every allocated ELF64 section, including the size of zero-filled BSS.
    require(data[:6] == b"\x7fELF\x02\x01" and struct.unpack_from("<HH", data, 16) == (3, 183),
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


def verify(hap, base):
    source = app()
    with ZipFile(hap) as z, ZipFile(base / NATIVE) as native:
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
        check_runtime(z)
        with ZipFile(next(base.glob("PocketHarness-*-arm64-unsigned.hap"))) as old:
            check_runtime(old)
            for name in ARCHIVES:
                path = RAW + name
                require(z.read(path) == old.read(path), f"Runtime changed: {name}")
        names = libraries(native)
        prefix = f"libs/{ABI}/"
        require({p for p in z.namelist() if p.startswith("libs/")} == {prefix + n for n in names},
                "Packaged library names differ from the Release ZIP")
        for name in sorted(names):
            require(loadable_sections(native.read(name)) == loadable_sections(z.read(prefix + name)),
                    f"Packaged library changed: {name}")
    print(f"Verified {hap.name}, SDK {SDK} Release, debug=true, {len(names)} libraries, "
          f"runtime {manifest()['version']}, SHA-256 {sha(hap)}")


if __name__ == "__main__":
    stage(Path(sys.argv[1]))

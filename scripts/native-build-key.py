"""Content keys for the native stages of build-all-native-linux.sh."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys

stage, recipe = sys.argv[1:]
root = Path(os.environ["NATIVE_ROOT"])
state = root / ".build-all-state"
libs = root / "iec/platform/ohos/har/libs/arm64-v8a"
iec = Path("native/iec")
har = iec / "platform/ohos/har"
out = har / "libs/arm64-v8a"
tools = har / "src/main/resources/rawfile/tools"
entry = Path("entry/libs/arm64-v8a")
digest = hashlib.sha256()


def field(value):
    digest.update(str(value).encode() + b"\0")


def add(path):
    field(path)
    if not path.is_file():
        field("missing")
        return
    content = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            content.update(chunk)
    digest.update(content.digest())


def files(base, patterns):
    for pattern in patterns.split():
        for path in sorted(base.glob(pattern)):
            if path.is_file() and "__pycache__" not in path.parts:
                add(path)


def dependencies(*names):
    for name in names:
        add(state / (name + ".done"))


field(stage)
field(recipe)
add(Path(__file__))
# The isolated linuxuser build receives the SDK and explicit build inputs.
# Host compiler overrides and command-specific defaults never enter Docker.
if stage != "linuxuser":
    for var in ("OHOS_SDK", "CFLAGS", "CXXFLAGS", "CPPFLAGS", "LDFLAGS", "IEC_PREFIX_MAP_FLAGS",
                "CLANG", "CLANGXX", "LIBCXX22_INCLUDE", "PY_VER", "PY_RECONFIGURE",
                "BASH_TARBALL_SHA256", "TOYBOX_COMMIT", "TOYBOX_CC", "LIBARCHIVE_SHARED",
                "GO_TOOLCHAIN_VERSION", "GOFLAGS", "RUSTFLAGS", "CGO_CFLAGS", "CGO_LDFLAGS"):
        field((var, os.getenv(var)))
    files(iec, "scripts/env.sh scripts/env.sh.example scripts/lib/ohos-toolchain.sh "
               "scripts/lib/node-version.sh scripts/lib/common.sh")
sdk = Path(os.environ["OHOS_SDK"]) / "native"
add(sdk / "oh-uni-package.json")
add(sdk / "sdk-pkg.json")

if stage in ("engine-deps", "addons"):
    for name in ("REQUIRE_BUILTIN_REF", "NODE_ADDON_API_REF"):
        field((name, os.environ[name]))
    for folder in ("repo", "napi/node-addon-api"):
        path = Path(os.environ["ADDON_SRC"]) / folder
        if (path / ".git").exists():
            field(subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=path))
            field(subprocess.check_output(["git", "status", "--porcelain", "--untracked-files=all"], cwd=path))
        else:
            field("missing " + folder)
if stage in ("engine-deps", "pack"):
    for name in ("PNPM_VER", "PNPM_SHA256", "LO_KIT_VER"):
        field((name, os.environ[name]))
    add(Path("scripts/engine-versions.sh"))
    add(root / "pnpm-pack" / ("pnpm-" + os.environ["PNPM_VER"] + ".tgz"))

if stage in ("linuxuser", "sync-libs", "pack"):
    # --from-step can bypass linuxuser. Never skip validation after a patch change.
    field(subprocess.check_output(["bash", "native/iec/scripts/lib/linuxuser-id.sh"]))
if stage == "go-ohos":
    add(iec / "scripts/optional/fetch_go_ohos.sh")
    add(iec / "scripts/optional/go-ohos/openharmony.patch")
    add(iec / "build/go-ohos/.go-ohos-source")
    add(iec / "build/go-ohos/bin/go")
elif stage == "linuxuser":
    files(iec, "scripts/optional/build_linuxuser.sh scripts/optional/linuxuser/*.sh "
               "scripts/test_linuxuser_host.sh scripts/test_exec_session.sh tools/exec_session_selftest.cpp "
               "CMakeLists.txt main.cpp exec/* tty/* common/* loader/* logger/* misc/* "
               "platform/ohos/har/src/main/cpp/**/*")
    files(Path("."), "tests/linux-user/* scripts/check-linuxuser.sh")
    if os.getenv("LINUXUSER_PREBUILT"):
        add(Path(os.environ["LINUXUSER_PREBUILT"]))
    else:
        field("source")
    add(libs / "libqemu-aarch64.so")
elif stage == "sync-libs":
    files(Path("scripts"), "check-linuxuser.sh check-iec-libs.sh ci/native.json ci/inventory.py")
    dependencies("node", "core-libs", "shell-and-archive", "python-and-editors",
                 "cli-c-tools", "go-tools", "rust-tools", "linuxuser")
    files(out, "*.so*")
    files(libs, "*.so*")
elif stage == "engine-deps":
    if os.getenv("ENGINE_LOCKFILE"):
        add(Path(os.environ["ENGINE_LOCKFILE"]))
    files(root / "official-engine", "package*.json node_modules/@deepseek-ai/dsh/package.json "
                                    "node_modules/@deepseek-ai/libreoffice-kit/package.json")
    files(Path("scripts"), "pack-native.sh engine-ship-files.txt engine-prune/*")
elif stage == "pack":
    dependencies("sync-libs", "addons", "libreoffice", "engine-deps")
    files(Path("scripts"), "pack-native.sh ci/native.json ci/inventory.py check-*.sh runtime-manifest.mjs "
                           "engine-ship-files.txt engine-prune/* engine-patch/* security-deps.* audit-release-assets.mjs")
    files(Path("native"), "node-preload.mjs terminal-host.cjs")
    files(entry, "*.so*")
    files(libs, "*.so*")
    files(tools, "*.tar*")
    files(root / "addon-stage", "**/*.node")
    files(Path("entry/src/main/resources/rawfile/tools"), "*.tar* runtime-manifest.json")
else:
    files(iec, "common/* compat/* exec/* fs/* tty/* loader/* misc/*")
    scripts = {
        "iec-tests": "test_iec_native_host.sh test_exec_session.sh",
        "node": "optional/build_node.sh optional/node-ohos/**/* optional/*relink* optional/ninja_dedup.py",
        "addons": "",
        "core-libs": "build_extra_commands.sh optional/cmd_*.c " + " ".join(
            f"optional/build_{name}.sh" for name in
            "zlib bzip2 pcre2 openssl gnutls curl xz zstd sqlite3".split()),
        "shell-and-archive": "build_libarchive.sh build_toybox.sh toybox-ohos/**/* libarchive-ohos/**/*",
        "python-and-editors": "optional/build_python.sh optional/python-ohos/**/* optional/build_lib*.sh "
                              "optional/python_entry.c optional/build_pillow_deps.sh "
                              "optional/build_vim.sh optional/build_less.sh",
        "cli-c-tools": "optional/build_*.sh optional/compat_*.c optional/grep_entry.c optional/openssh/*",
        "go-tools": "optional/fetch_go_ohos.sh optional/build_gh.sh optional/build_gitlfs.sh optional/build_shfmt.sh "
                    "optional/build_yq.sh optional/*-ohos/*.go",
        "rust-tools": "optional/build_bat.sh",
    }
    files(iec / "scripts", scripts[stage])
    if stage == "iec-tests":
        files(iec, "CMakeLists.txt main.cpp logger/* tools/* assets/cacert.pem")
    elif stage == "node":
        add(Path("native/toolchain/build-node24.sh"))
        add(libs / "libnode.so")
    elif stage == "addons":
        dependencies("node")
        files(root / "official-engine/node_modules", "node-pty/src/unix/* node-pty/package.json "
                                                   "@deepseek-ai/node-addon-system/src/* "
                                                   "@deepseek-ai/node-addon-system/package.json")
        files(Path("."), "native/toolchain/build-addons.sh native/image-addon/* scripts/pty/*")
        files(root / "addon-stage", "**/*.node **/package.json")
    elif stage == "shell-and-archive":
        dependencies("core-libs")
        files(Path("native"), "build-bash.sh patches/bash-*")
        for name in ("libbash.so", "libtoybox.so", "libbsdtar.so", "libarchive.so.13"):
            add(out / name)
    elif stage == "python-and-editors":
        dependencies("core-libs")
        add(Path("native/wasm/python/pocket_wasm.py"))
        add(out / "libpython.so")
        add(tools / "python-stdlib.tar")
    elif stage == "cli-c-tools":
        dependencies("node", "core-libs")
        files(Path("native"), "wasm-node/* wasm/*")
    elif stage == "rust-tools":
        dependencies("node", "core-libs")
        files(Path("scripts/rg"), "*.sh")
    elif stage == "go-tools":
        dependencies("go-ohos")
        files(iec, "tools/iec_fork_exec.*")
    for name in {
        "core-libs": "nc hexdump diff xzcmd zstdcmd sqlite3cmd",
        "shell-and-archive": "bsdcpio bsdunzip zipcmd",
        "python-and-editors": "lesscmd vimcmd",
        "cli-c-tools": "git git-remote-http curlcmd jqcmd bccmd openssh opensslcmd "
                       "treecmd rsynccmd bzip2cmd grepcmd wasmcmd wasmtools",
        "go-tools": "ghcmd gitlfscmd shfmtcmd yqcmd",
        "rust-tools": "batcmd rg",
    }.get(stage, "").split():
        add((libs if stage == "rust-tools" else out) / f"lib{name}.so")
print(digest.hexdigest())

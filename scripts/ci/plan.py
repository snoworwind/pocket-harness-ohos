"""Plan ARM64 builds from the last published tag, including static link inputs."""

import json
import re
import subprocess

from hap import ARCHIVES, HAR, RUNTIME, TOOLCHAIN, require

# Only final outputs are installed. A helper may also build its CLI while
# preparing a static dependency, but that must not replace the previous CLI.
OUTPUTS = {
    "bash": "bash", "toybox": "toybox", "libarchive": "bsdtar bsdcpio bsdunzip zipcmd",
    "node": "node", "python": "python", "rg": "rg", "git": "git git-remote-http",
    "gitlfs": "gitlfscmd", "curlcmd": "curlcmd", "jq": "jqcmd", "bc": "bccmd",
    "extra_commands": "nc hexdump diff", "openssh": "openssh", "less": "lesscmd",
    "vim": "vimcmd", "gh": "ghcmd", "opensslcmd": "opensslcmd", "tree": "treecmd",
    "sqlite3": "sqlite3cmd", "rsync": "rsynccmd", "xz": "xzcmd", "zstd": "zstdcmd",
    "bzip2cmd": "bzip2cmd", "shfmt": "shfmtcmd", "yq": "yqcmd", "bat": "batcmd",
    "grep": "grepcmd", "wasm": "wasmcmd", "wasm_tools": "wasmtools", "linuxuser": "qemu-aarch64",
    "server": "iec_server", "ncploader": "ncploader", "terminal": "dsh_terminal", "cxx": "c++_shared",
}
LIBS = {k: {"lib" + n + ".so" for n in v.split()} for k, v in OUTPUTS.items()}
LIBS["libarchive"].add("libarchive.so.13")
RUNTIMES = {"engine": ARCHIVES[:2], "npm": [ARCHIVES[2]], "python": [ARCHIVES[3]],
            "vim": [ARCHIVES[4]], "wasm_cc": [ARCHIVES[5]], "bridge": [ARCHIVES[6]]}
GO = {"gh", "gitlfs", "shfmt", "yq"}
HAR_TARGETS = {"server", "ncploader", "terminal", "cxx"}
# Changing a dependency invalidates its consumers. Selecting a consumer only
# compiles the prerequisites it needs in a clean container.
DEPS = {
    "curl": "zlib openssl gnutls", "git": "curl pcre2", "curlcmd": "curl",
    "openssh": "openssl zlib", "opensslcmd": "openssl", "grep": "pcre2", "rg": "pcre2",
    "bzip2cmd": "bzip2", "libarchive": "zlib bzip2 xz zstd",
    "libxml2": "zlib", "libxslt": "libxml2", "pillow_deps": "zlib",
    "python": "libxslt pillow_deps openssl sqlite3 bzip2 xz ncurses",
    "vim": "ncurses", "less": "ncurses",
    "bridge": "wasm_node", "engine": "addons office", "wasm_node": "wasm",
}
PACKAGES = set(LIBS) | set(RUNTIMES) | {"manifest", "office", "addons", "wasm_node"}
COMMANDS = set(LIBS) - HAR_TARGETS - {"linuxuser"}
PREREQS = {name: deps.split() for name, deps in DEPS.items()}
KNOWN = PACKAGES | {name for group in PREREQS.values() for name in group}
QEMU = re.compile(r"native/iec/(?:scripts/(?:lib/(?:linuxuser-(?:id|source)|ohos-toolchain)\.sh|"
                  r"optional/(?:linuxuser/|build_linuxuser\.sh))|common/(?:[^/]+\.h|rpc\.c|sock_client\.c)|"
                  r"exec/shim\.c|fs/[^/]+\.[ch]$)")


def affected(paths):
    targets = set()
    for path in paths:
        if path.endswith(".md") or re.search(r"/(?:tests?|docs|examples)/|/test_[^/]+$", path):
            continue
        if QEMU.match(path):
            targets.add("linuxuser")
        if path.startswith("native/iec/scripts/optional/linuxuser/") or "/lib/linuxuser-" in path:
            continue
        if path.startswith("native/iec/scripts/"):
            name = path[len("native/iec/scripts/"):]
            if name.startswith("optional/"):
                name = name[len("optional/"):]
            tool = re.fullmatch(r"build_(\w+)\.sh", name)
            if tool:
                target = tool[1]
                if target in {"fakesh", "mksh", "helloworld", "client", "mbedtls", "qemu"}:
                    continue  # Not shipped in the ARM64 build.
                require(target in KNOWN, f"Register the outputs of {path} in scripts/ci/plan.py")
                targets.add(target)
            elif name in ("lib/node-version.sh",):
                targets.update(("node", "addons", "npm", "wasm_node"))
            elif name.startswith("lib/ohos-toolchain"):
                targets.update(COMMANDS | {"addons", "wasm_node", "wasm_cc"})
            elif name.startswith(("lib/common", "env.sh")):
                targets.update(COMMANDS | {"wasm_node", "wasm_cc"})
            elif name.startswith("fetch_go"):
                targets.update(GO)
            elif name.startswith(("node", "ninja_dedup")):
                targets.add("node")
            elif name.startswith(("cmd_", "grep_entry")):
                targets.add("grep" if name.startswith("grep") else "extra_commands")
            elif name.startswith("compat_"):
                targets.update(COMMANDS)
            elif name.startswith("stress_"):
                continue
            else:
                tool = name.split("/")[0].split("-ohos")[0].split("_entry")[0]
                require(tool in KNOWN, f"Unmapped build input: {path}")
                targets.add(tool)
        elif path.startswith(("native/terminal/", "scripts/build-terminal-")):
            targets.add("terminal")
        elif path.startswith(str(HAR) + "/"):
            if "/ncploader/" in path:
                targets.add("ncploader")
            elif path.endswith(("CMakeLists.txt", "build-profile.json5")):
                targets.update(HAR_TARGETS)
            elif "/cpp/" in path:
                targets.add("server")
        elif path.startswith(("native/iec/common/archive_extract.cpp", "native/iec/common/ca_bundle.cpp",
                              "native/iec/common/sock_server.cpp", "native/iec/exec/", "native/iec/loader/", "native/iec/assets/",
                              "native/iec/tty/", "native/iec/tools/embed_file")) and not path.endswith("/shim.c"):
            targets.add("server")
        elif path.startswith("native/iec/tools/iec_fork_exec"):
            targets.update(("gh", "gitlfs"))
        elif path.startswith(("native/iec/tools/", "native/iec/thirdparty/", "native/iec/logger/")):
            continue
        elif path.startswith(("native/iec/common/", "native/iec/fs/", "native/iec/exec/", "native/iec/tty/",
                              "native/iec/misc/", "native/iec/compat/")):
            targets.update(COMMANDS | {"server", "addons"})
        elif path.startswith("native/iec/"):
            if path.endswith(("CMakeLists.txt", ".cmake")):
                targets.update(HAR_TARGETS)
        elif path.startswith(("native/libreoffice/", "scripts/stage-libreoffice", "scripts/prepare-libreoffice",
                              "scripts/build-libreoffice", "scripts/configure-libreoffice")):
            targets.add("office")
        elif path.startswith(("native/image-addon/", "native/toolchain/build-addons", "scripts/pty/")):
            targets.add("addons")
        elif path.startswith(("native/toolchain/", "scripts/rebuild-node", "scripts/relink-libnode",
                              "scripts/strip-libnode", "scripts/patch-node", "scripts/patch-build-node")):
            targets.update(("node", "addons", "wasm_node"))
        elif path.startswith(("native/wasm-node/", "native/wasm-component/", "scripts/pack-wasm-bridge")):
            targets.add("bridge" if "wasm-node/" not in path else "wasm_node")
        elif path.startswith("native/wasm/python/pocket_wasm"):
            targets.add("python")
        elif path.startswith("native/wasm"):
            targets.add(path.split("/")[1].replace("-", "_"))
        elif path.startswith(("native/build-bash", "native/patches/bash")):
            targets.add("bash")
        elif path.startswith(("native/node-preload", "native/terminal-host", "scripts/engine-")):
            targets.add("engine")
        elif path.startswith("scripts/rg/"):
            targets.add("rg")
        elif path.startswith("scripts/security-deps"):
            targets.update(("engine", "npm"))
        elif path.startswith("scripts/stage-npm"):
            targets.add("npm")
        elif path.startswith("scripts/normalize-tar"):
            targets.update(("npm", "python", "vim"))
        elif path in (str(RUNTIME / "runtime-manifest.json"), "scripts/runtime-manifest.mjs"):
            targets.add("manifest")
        elif path.startswith("native/") and not path.endswith("LICENSE"):
            raise SystemExit(f"Unmapped native input: {path}")
    return targets


def expand(targets):
    dirty = set(targets)
    for _ in range(len(DEPS)):
        more = {name for name, deps in PREREQS.items() if dirty.intersection(deps)}
        if more <= dirty:
            break
        dirty.update(more)
    components = dirty & PACKAGES
    build = []
    def visit(name):
        for dep in PREREQS.get(name, ()):
            if dep not in ("addons", "office", "wasm_node") or dep in components:
                visit(dep)
        if name not in build:
            build.append(name)
    for name in sorted(components):
        visit(name)
    return {"components": sorted(components), "steps": build,
            "libraries": sorted(n for k in components for n in LIBS.get(k, ())),
            "archives": sorted(n for k in components for n in RUNTIMES.get(k, ()))}


def plan(tag):
    ref = "refs/tags/" + tag
    def git(*args):
        return subprocess.check_output(["git", *args], text=True)
    subprocess.run(["git", "merge-base", "--is-ancestor", ref, "HEAD"], check=True)
    changes = set(git("diff", "--no-renames", "--name-only", "-z", ref, "HEAD").split("\0")) - {""}
    targets = set()
    first_selection = not git("ls-tree", ref, "--", "scripts/ci/plan.py")
    source_manifest = str(RUNTIME / "runtime-manifest.json") in changes
    # The first CI release inherits the published native binaries. Later SDK
    # upgrades invalidate them, while moving identical bytes between hosts does not.
    lock = "scripts/ci/sdk.json"
    if lock in changes and not first_selection:
        if (not git("ls-tree", ref, "--", lock)
                or json.loads(git("show", f"{ref}:{lock}"))["sha256"] != TOOLCHAIN["sha256"]):
            targets.update(PACKAGES - {"manifest"})
    for path in ("scripts/build-all-native-linux.sh", "scripts/pack-native.sh",
                 "native/iec/scripts/optional/build_python.sh", "native/iec/scripts/env.sh.example"):
        if path not in changes:
            continue
        changes.remove(path)
        diff = git("diff", "--unified=0", ref, "HEAD", "--", path)
        lines = [s[1:].strip() for s in diff.splitlines() if s.startswith(("+", "-"))
                 and not s.startswith(("+++", "---")) and s[1:].strip()
                 and not s[1:].strip().startswith("#")
                 and not (first_selection and s.startswith("+") and s.endswith("# CI selection"))]
        if not lines:
            continue
        if path.endswith("pack-native.sh"):
            if all(s.startswith("ENGINE_VERSION=") for s in lines):
                targets.add("engine")
            elif all("|lib" in s or s.startswith(("COMMANDS=", "ARM64_COMMANDS=")) for s in lines):
                targets.add("manifest")
            else:
                targets.update(RUNTIMES)
        elif path.endswith("build_python.sh"):
            targets.add("python")
            if any("curses" in s or "NC_" in s for s in lines):
                targets.add("ncurses")
        elif path.endswith("env.sh.example"):
            for line in lines:
                match = re.match(r"(?:export )?IEC_(ZLIB|GNUTLS|GMP|NETTLE|OPENSSL|LIBARCHIVE|PCRE2|CURL|GIT|TOYBOX)_", line)
                if match:
                    targets.add({"gmp": "gnutls", "nettle": "gnutls"}.get(match[1].lower(), match[1].lower()))
                else:
                    targets.update(affected([path]))
        else:
            for line in lines:
                if re.match(r"(PNPM_VER|LO_KIT_VER|ENGINE_LOCKFILE)=", line):
                    targets.add("engine")
                elif re.match(r"(REQUIRE_BUILTIN_REF|NODE_ADDON_API_REF)=", line):
                    targets.add("addons")
                elif line.startswith("GO_BOOTSTRAP_VER="):
                    targets.update(GO)
                elif line.startswith(("JOBS=", "NODE_JOBS=", "LO_JOBS=", "CPU_COUNT=")):
                    continue
                else:
                    # Unknown changes to the shared build environment may
                    # affect every native ABI. Never silently ship stale bits.
                    targets.update(PACKAGES - {"manifest"})
    targets.update(affected(changes))
    require(targets <= KNOWN, f"Unknown targets: {targets - KNOWN}")
    result = expand(targets)
    result["source_manifest"] = source_manifest
    return result

"""Plan ARM64 builds from the last published tag, including static link inputs."""

import ast
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import tarfile

from hap import ARCHIVES, HAR, RUNTIME, require
import engine
from inventory import CATALOG, catalog, classify, launchers

# Only final outputs are installed. A helper may also build its CLI while
# preparing a static dependency, but that must not replace the previous CLI.
OWNERS = catalog(Path(__file__).with_name("native.json").read_bytes())


def group_outputs(owners):
    groups = {}
    for name, owner in owners.items():
        groups.setdefault(owner, set()).add(name)
    return groups


LIBS = group_outputs(OWNERS)
RUNTIMES = {"engine": ARCHIVES[:2], "npm": [ARCHIVES[2]], "python": [ARCHIVES[3]],
            "vim": [ARCHIVES[4]], "wasm_cc": [ARCHIVES[5]], "bridge": [ARCHIVES[6]]}
GO = {"gh", "gitlfs", "shfmt", "yq"}
HAR_TARGETS = {"server", "ncploader", "terminal", "cxx"}
# These recipes link the shim objects compiled by build_extra_commands.sh.
# Editing a command's own C file does not change any of those objects.
EXTRA_SHIM_USERS = {"bc", "bzip2cmd", "curlcmd", "grep", "jq", "less", "opensslcmd",
                    "rsync", "sqlite3", "tree", "vim", "xz", "zstd"}
# Changing a dependency invalidates its consumers. Selecting a consumer only
# compiles the prerequisites it needs in a clean container.
DEPS = {
    "curl": "zlib openssl gnutls", "git": "curl pcre2", "curlcmd": "curl",
    "openssh": "openssl zlib", "opensslcmd": "openssl", "grep": "pcre2", "rg": "pcre2",
    "bzip2cmd": "bzip2", "zstd": "zlib", "libarchive": "zlib bzip2 xz zstd",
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


MANIFEST = (RUNTIME / "runtime-manifest.json").as_posix()
SHELL_PLUGINS = tuple((RUNTIME / name).as_posix() + "/" for name in
                      ("harmony-browser", "harmony-compat", "harmony-terminal"))
BUILD_PATHS = ("native/", "scripts/", "entry/src/main/cpp/", "entry/libs/", RUNTIME.as_posix() + "/")
SDK_LOCK = "scripts/ci/sdk.json"
SHARED = {"scripts/ci/runner.sh", "scripts/ci/build-hap.sh", "scripts/ci/build-parts.sh",
          ".github/workflows/build-hap.yml", "scripts/build-all-native-linux.sh", SDK_LOCK}
# These files run checks, manage the build, or target other platforms. Keep this
# list explicit so a new helper under scripts/ cannot silently inherit old output.
NON_INPUTS = {
    CATALOG, "scripts/ci/inventory.py", "scripts/ci/runtime.py", "scripts/ci/plan.py",
    "scripts/ci/release.py", "scripts/ci/hap.py", "scripts/ci/download_sdk.py",
    "scripts/build.mjs", "scripts/build-x86-runtime.sh", "scripts/native-build-key.py",
    "scripts/final-evidence.sh", "scripts/list-settings-plugins.sh", "scripts/verify-device.ps1",
    "scripts/install-device-hooks.mjs", "scripts/install-hooks.mjs", "scripts/scan-sbom.sh",
    "scripts/sbom.py", "scripts/sbom-report.py", "scripts/patch-v8-drumbrake.sh",
    "native/iec/main.cpp", "native/iec/Makefile", "native/BETTERSH-LICENSE", "native/GUNCAT-LICENSE",
    "native/iec/thirdparty/fakesh/main.cpp", "native/iec/thirdparty/helloworld/main.cpp",
}
NCP_SHARED = {"native/iec/exec/exec_ncp_protocol.h", "native/iec/exec/exec_sigsys.h",
              "native/iec/common/constant.h", "native/iec/common/sigsys_compat.h"}
ALL_BUILDS = PACKAGES - {"manifest"}


def affected(paths, registered=KNOWN):
    targets = set()
    for path in paths:
        if (path in NON_INPUTS or path.startswith(SHELL_PLUGINS)
                or path.endswith((".md", "/LICENSE", "/.gitignore"))
                or re.search(r"/(?:tests?|docs|examples)/|/test_[^/]+$", path)
                or re.fullmatch(r"scripts/(?:test|audit|check|probe)(?:-[\w-]+)?\.(?:sh|cjs|mjs)", path)):
            continue
        if path in SHARED:
            targets.update(ALL_BUILDS)
            continue
        if QEMU.match(path):
            targets.add("linuxuser")
        if path in NCP_SHARED:
            targets.add("ncploader")
        if path.startswith("native/iec/scripts/optional/linuxuser/") or path in (
                "native/iec/scripts/lib/linuxuser-id.sh", "native/iec/scripts/lib/linuxuser-source.sh"):
            continue
        if path.startswith("native/iec/scripts/"):
            name = path.removeprefix("native/iec/scripts/").removeprefix("optional/")
            tool = re.fullmatch(r"build_(\w+)\.sh", name)
            if tool:
                target = tool[1]
                if target in {"fakesh", "mksh", "helloworld", "client", "mbedtls", "qemu"}:
                    continue
                require(target in registered, f"Register the outputs of {path} in scripts/ci/native.json")
                targets.add(target)
                if target == "extra_commands":
                    targets.update(EXTRA_SHIM_USERS & registered)
                if target == "node":
                    targets.add("npm")
            elif name == "lib/node-version.sh":
                targets.update(("node", "addons", "npm", "wasm_node"))
            elif name in ("lib/ohos-toolchain.sh", "lib/common.sh", "env.sh.example"):
                targets.update(COMMANDS | {"addons", "wasm_node", "wasm_cc", "npm"})
            elif name == "fetch_go_ohos.sh" or name.startswith("go-ohos/"):
                targets.update(GO)
            elif name in ("node_relink.py", "ninja_dedup.py"):
                targets.add("node")
            elif name in ("cmd_diff.c", "cmd_hexdump.c", "cmd_nc.c", "grep_entry.c"):
                targets.add("grep" if name == "grep_entry.c" else "extra_commands")
            elif name.startswith("compat_"):
                targets.update(COMMANDS)
            elif name == "stress_exec_session.sh":
                continue
            else:
                tool = name.split("/")[0].removesuffix("-ohos").removesuffix("_entry.c")
                require(tool in registered, f"Unmapped build input: {path}")
                targets.add(tool)
        elif path.startswith(("native/terminal/", "scripts/build-terminal-")):
            targets.add("terminal")
        elif path.startswith(HAR.as_posix() + "/"):
            if "/ncploader/" in path:
                targets.add("ncploader")
            elif path.endswith(("CMakeLists.txt", "build-profile.json5")):
                targets.update(HAR_TARGETS)
            elif "/cpp/" in path:
                targets.add("server")
            elif not path.endswith((".ets", "/hvigorfile.ts", "/oh-package.json5",
                                    "/oh-package-lock.json5", "/module.json5")):
                raise SystemExit(f"Unmapped HAR input: {path}")
        elif path.startswith(("native/iec/common/archive_extract.cpp", "native/iec/common/ca_bundle.cpp",
                              "native/iec/common/sock_server.cpp", "native/iec/exec/", "native/iec/loader/",
                              "native/iec/assets/", "native/iec/logger/", "native/iec/tty/",
                              "native/iec/tools/embed_file.py")) and not path.endswith("/shim.c"):
            targets.add("server")
        elif path == "native/iec/tools/iec_fork_exec.c":
            targets.update(("gh", "gitlfs"))
        elif re.fullmatch(r"native/iec/tools/(?:\w+_(?:selftest|stress|test)|iec_native_host_selftest)\.\w+", path):
            continue
        elif path.startswith(("native/iec/common/", "native/iec/fs/", "native/iec/exec/", "native/iec/tty/",
                              "native/iec/misc/", "native/iec/compat/", "native/iec/loader/")):
            targets.update(COMMANDS | {"server", "addons"})
        elif path.startswith("native/iec/") and path.endswith(("CMakeLists.txt", ".cmake")):
            targets.update(HAR_TARGETS)
        elif path.startswith(("native/libreoffice/", "scripts/stage-libreoffice", "scripts/prepare-libreoffice",
                              "scripts/build-libreoffice", "scripts/configure-libreoffice")):
            targets.add("office")
        elif path.startswith(("native/image-addon/", "native/toolchain/build-addons", "scripts/pty/")):
            targets.add("addons")
        elif path.startswith(("native/toolchain/", "scripts/rebuild-node", "scripts/relink-libnode",
                              "scripts/strip-libnode", "scripts/patch-node", "scripts/patch-build-node")):
            targets.update(("node", "addons", "wasm_node", "python", "rg", "bat", "wasm_tools"))
        elif path.startswith(("native/wasm-node/", "native/wasm-component/", "scripts/pack-wasm-bridge")):
            targets.add("bridge" if "wasm-node/" not in path else "wasm_node")
        elif path.startswith("native/wasm/python/pocket_wasm"):
            targets.add("python")
        elif path.startswith(("native/wasm/", "native/wasm-cc/", "native/wasm-tools/")):
            targets.add(path.split("/")[1].replace("-", "_"))
        elif path.startswith(("native/build-bash", "native/patches/bash")):
            targets.add("bash")
        elif path == "scripts/ci/engine.py" or path.startswith(("native/node-preload", "native/terminal-host", "scripts/engine-")):
            targets.add("engine")
        elif path.startswith("scripts/rg/"):
            targets.add("rg")
        elif path.startswith("scripts/security-deps"):
            targets.update(("engine", "npm"))
        elif path.startswith("scripts/stage-npm"):
            targets.add("npm")
        elif path.startswith("scripts/normalize-tar"):
            targets.update(("npm", "python", "vim"))
        elif path == "scripts/pack-native.sh":
            targets.update(RUNTIMES)
            targets.add("manifest")
        elif path in (MANIFEST, "scripts/runtime-manifest.mjs"):
            targets.add("manifest")
        elif path.startswith(BUILD_PATHS):
            raise SystemExit(f"Unmapped build input: {path}. Register it in scripts/ci/plan.py")
    return targets


def expand(targets, libs=None):
    libs = LIBS if libs is None else libs
    dirty = set(targets)
    for _ in range(len(DEPS)):
        more = {name for name, deps in PREREQS.items() if dirty.intersection(deps)}
        if more <= dirty:
            break
        dirty.update(more)
    components = dirty & ((PACKAGES - LIBS.keys()) | libs.keys() | RUNTIMES.keys())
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
            "libraries": sorted(n for k in components for n in libs.get(k, ())),
            "archives": sorted(n for k in components for n in RUNTIMES.get(k, ()))}


# These exact revisions were compared during the migration. The published
# pre-CI binaries have no SDK lock. Use the first verified private-SDK recipe
# as their input baseline, never the moving HEAD or any other unpinned tag.
PRE_CI = "5980a79f7ff85974ac9e162237a67ab51332ef35"
BOOTSTRAP = "be131165bb5787811f9d310b8bbff3e244edd384"


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def fragments(path, data, registered):
    """Split only well-defined fields of shared recipes. Keep all remaining bytes."""
    if path == SDK_LOCK:
        lock = json.loads(data)
        require(re.fullmatch("[a-f0-9]{64}", lock["sha256"]), "Invalid SDK digest")
        # The same signed ZIP can be hosted elsewhere or split into new parts.
        yield ALL_BUILDS, {k: lock[k] for k in ("tools", "sdk", "api", "sha256")}
        return
    targets = affected([path], registered)
    if not targets:
        return
    if path == ".github/workflows/build-hap.yml":
        # Only deployment bookkeeping differs from the original environment shorthand.
        # Keep every other job, environment field and build instruction byte-sensitive.
        data = re.sub(
            rb"(?m)^jobs:\n  build:\n    environment:\n      name: harmony-sdk\n"
            rb"(?:      deployment: (?:true|false)\n)?(?=    runs-on: )",
            b"jobs:\n  build:\n    environment: harmony-sdk\n", data, count=1)
    if path == "native/iec/scripts/lib/common.sh":
        # A retry after a connection reset fetches the same pinned bytes.
        # Keep every other part of the download and checksum recipe.
        data = data.replace(b"curl -fL --retry 3 --retry-all-errors --connect-timeout",
                            b"curl -fL --retry 3 --connect-timeout")
    if path == "scripts/ci/build-parts.sh":
        # Creating the empty downloads staging dir fixes incremental Go bootstrap
        # without changing any compiled output.
        data = data.replace(b'mkdir -p "$NATIVE_ROOT" "$NATIVE_ROOT/downloads" "$har/libs/arm64-v8a"',
                            b'mkdir -p "$NATIVE_ROOT" "$har/libs/arm64-v8a"')
        # Provisioning Cargo for Python's static extensions only affects Python.
        rust = b"  if any rg bat python; then step_rust_toolchain; fi\n"
        if rust in data:
            yield {"python"}, hashlib.sha256(rust).hexdigest()
            data = data.replace(rust, b"  if any rg bat; then step_rust_toolchain; fi\n", 1)
        # Only the two engine-specific checks are scoped to DSH. All other
        # changes to this shared recipe still invalidate every builder.
        checks = re.compile(rb"^    python3 scripts/ci/engine\.py (?:check|prepare) [^\n]*\n", re.M)
        if lines := checks.findall(data):
            yield {"engine"}, hashlib.sha256(b"".join(lines)).hexdigest()
            data = checks.sub(b"", data)
    if path == "native/iec/scripts/optional/build_python.sh":
        # The ncurses-only phase is shared by Python, Vim and less.
        text = data.decode()
        if "--ncurses-only" in text:
            setup, end = text.find('TIC_BIN='), text.find('if [[ ${1:-} == --ncurses-only')
            require(0 <= setup < end, f"Check ncurses phase boundaries in {path}")
            # The marked Python-only block (Pillow, libffi, etc.) is skipped
            # by --ncurses-only. Keep the full script in Python's own digest.
            python_only = re.compile(r"(?ms)^if \[\[ \$\{1:-\} != --ncurses-only \]\]; then  # CI selection\n"
                                     r".*?^fi  # CI selection\n")
            yield {"ncurses"}, python_only.sub("", text[setup:end])
    if path not in ("scripts/build-all-native-linux.sh", "scripts/pack-native.sh",
                    "native/iec/scripts/env.sh.example"):
        yield targets, hashlib.sha256(data).hexdigest()
        return
    # Hash shared flags independently from package-specific version pins.
    text = data.decode()
    # CI has its own stage planner and synchronization logic.
    if path == "scripts/build-all-native-linux.sh":
        text = re.sub(r"(?ms)^(?:stage_key|step_sync_libs)\(\) \{.*?^\}\n", "", text)
        # The JS tree supplies native addon sources. Hash the whole preparation
        # and compilation recipe here, including checkout validation.
        checkout = re.compile(r"(?ms)^(?:clone_or_pin_repo|prepare_addon_sources|step_engine_deps|step_addons)"
                              r"\(\) \{.*?^\}\n+")
        if blocks := checkout.findall(text):
            yield {"addons"}, blocks
            text = checkout.sub("", text)
        # Only Go commands consume these stages and the dedicated fetch destination.
        # Keep other exports (including shared PATH changes) in the common digest.
        go = re.compile(r'(?ms)^step_go_(?:ohos|tools)\(\) \{.*?^\}\n|^  export GO_OHOS_DEST="\$GO_OHOS"\n')
        if blocks := go.findall(text):
            yield GO, blocks
            text = go.sub("", text)
        # Pin descriptions do not change build inputs.
        text = re.sub(r"(?m)^(?:# [^\n]*\n)+(?=ENGINE_LOCKFILE=)", "", text)
    if path == "scripts/pack-native.sh":
        # The packer labels the end of each incremental branch explicitly.
        # Match the indentation as well, since the Office branch is nested.
        blocks = re.compile(r"(?ms)^( *)if pack_part engine; then  # CI selection\n.*?^\1fi  # CI selection\n")
        if recipes := [m[0] for m in blocks.finditer(text)]:
            yield {"engine"}, recipes
            text = blocks.sub("", text)
    groups = {}
    for line in text.splitlines(keepends=True):
        key = line.partition("=")[0].strip()
        owners = targets
        if line.strip() == 'source "$PROJECT/scripts/engine-versions.sh"':
            owners = {"engine"}
        elif path.endswith("env.sh.example"):
            dep = re.fullmatch(r"IEC_(ZLIB|GNUTLS|GMP|NETTLE|OPENSSL|LIBARCHIVE|PCRE2|CURL|GIT|TOYBOX)_\w+", key)
            if dep:
                name = dep[1].lower()
                owners = {"gnutls" if name in ("gmp", "nettle") else name}
        elif path.endswith("pack-native.sh"):
            if key == "LIBS":
                # ARM64 now uses native.json, including for full builds.
                continue
            if key == "ENGINE_VERSION":
                owners = {"engine"}
            elif key in ("COMMANDS", "ARM64_COMMANDS") or re.match(r"^[\w.-]+\|lib[\w.+-]+\|", line):
                owners = {"manifest"}
        elif key in ("PNPM_VER", "LO_KIT_VER", "ENGINE_LOCKFILE"):
            owners = {"engine"}
        elif key in ("REQUIRE_BUILTIN_REF", "NODE_ADDON_API_REF"):
            owners = {"addons"}
        elif key.startswith("GO_BOOTSTRAP_"):
            owners = GO
        groups.setdefault(tuple(sorted(owners)), []).append(line)
    for owners, lines in groups.items():
        yield owners, hashlib.sha256("".join(lines).encode()).hexdigest()


def read_catalog(tree, ref):
    if CATALOG in tree.getnames():
        return catalog(tree.extractfile(CATALOG).read())
    # Only the verified migration snapshot used the old inline OUTPUTS map.
    # Parse the literal as data without importing or running historical code.
    require(ref == BOOTSTRAP, f"Missing native catalog {CATALOG} at {ref}")
    parsed = ast.parse(tree.extractfile("scripts/ci/plan.py").read())
    outputs = next(ast.literal_eval(n.value) for n in parsed.body if isinstance(n, ast.Assign)
                   and isinstance(n.targets[0], ast.Name) and n.targets[0].id == "OUTPUTS")
    groups = {k: ["lib" + n + ".so" for n in v.split()] for k, v in outputs.items()}
    groups["libarchive"].append("libarchive.so.13")
    return catalog(json.dumps(groups))


def fingerprints(ref):
    """Hash the exact Git archive used by the runner, independent of the worktree."""
    archive = subprocess.check_output(["git", "archive", "--format=tar", ref])
    source_manifest = None
    with tarfile.open(fileobj=io.BytesIO(archive), mode="r:") as tree:
        owners = read_catalog(tree, ref)
        groups = group_outputs(owners)
        registered = KNOWN | groups.keys()
        inputs = {k: {} for k in registered}
        addon_sources = engine.LEGACY_ADDONS
        if engine.LOCK in tree.getnames():
            version = engine.recipe_version(tree.extractfile("scripts/pack-native.sh").read().decode())
            lock = json.load(tree.extractfile(engine.LOCK))
            addon_sources = digest(engine.validate_lock(lock, version))
            if engine.PINS in tree.getnames():
                pins = engine.tool_versions(tree.extractfile(engine.PINS).read().decode())
                require(lock["packages"]["node_modules/@deepseek-ai/libreoffice-kit"]["version"] == pins["LO_KIT_VER"],
                        "LibreOffice kit and DSH installation lock disagree")
        elif engine.SHIP in tree.getnames():
            require(ref == BOOTSTRAP, f"Missing DSH installation lock: {engine.LOCK}")
        inputs["addons"][engine.LOCK] = addon_sources
        commands = {}
        for member in tree:
            path = member.name
            if member.isdir() or not (path.startswith(BUILD_PATHS) or path in SHARED):
                continue
            require(member.isfile(), f"Unsupported build input: {path}")
            data = tree.extractfile(member).read()
            if path == MANIFEST:
                entries = launchers(json.loads(data)["commands"])
                commands = {name: values[0] for name, values in entries.items()}
                unknown = set(commands.values()) - owners.keys() - {"libdshoffice.so"}
                require(not unknown, f"Register command libraries in scripts/ci/native.json: {sorted(unknown)}")
                source_manifest = hashlib.sha256(data).hexdigest()
            for names, value in fragments(path, data, registered):
                for owner in names:
                    require(owner in registered, f"Unknown component {owner} for {path}")
                    # A file can supply both shared flags and a private version pin.
                    inputs[owner].setdefault(path, []).append((member.mode & 0o111, value))
    results = {}

    def visit(name):
        if name not in results:
            deps = {dep: visit(dep) for dep in PREREQS.get(name, ())}
            results[name] = digest([name, sorted(groups.get(name, ())), inputs[name], deps])
        return results[name]

    for name in sorted(registered):
        visit(name)
    return results, source_manifest, owners, commands


def output_fingerprints(keys, names, owners=OWNERS):
    """Record one input digest per shipped file, including dynamically staged Office libraries."""
    archives = {n: digest([n, keys[k]]) for k, files in RUNTIMES.items() for n in files}
    return {"libraries": {n: digest([n, keys[owners.get(n, "office")]]) for n in sorted(names)},
            "archives": archives, "manifest": digest([keys["manifest"], archives])}


def plan(tag):
    ref = "refs/tags/" + tag
    commit = subprocess.check_output(["git", "rev-parse", "--verify", ref + "^{commit}"], text=True).strip()
    subprocess.run(["git", "merge-base", "--is-ancestor", commit, "HEAD"], check=True)
    baseline = BOOTSTRAP if commit == PRE_CI else commit
    before, previous_manifest, previous, old_commands = fingerprints(baseline)
    after, current_manifest, current, commands = fingerprints("HEAD")
    changed = {k for k, key in after.items() if before.get(k) != key}
    result = expand(changed, group_outputs(current))
    result["source_manifest"] = previous_manifest != current_manifest
    result["inputs"] = after
    result["previous"] = previous
    result["target"] = current
    result["delta"] = classify(previous, current, set(result["libraries"]), old_commands, commands)
    require(set(result["delta"]["added"]) <= set(result["libraries"]), "Unplanned new native output")
    return result

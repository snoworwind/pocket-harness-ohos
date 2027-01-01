"""Build a CycloneDX inventory without running any project or archive code."""
import argparse
import hashlib
import json
import re
import subprocess
import tarfile
import tempfile
import zipfile
from email.parser import BytesParser
from pathlib import Path
from urllib.parse import quote

ROOT = Path(__file__).resolve().parents[1]
IEC = "native/iec/scripts/"
OPT = IEC + "optional/"
PY = OPT + "python-ohos/"
BUILD = OPT + "build_python.sh"
# Source path, shell variable, CPE vendor and product. Read only literal defaults.
NATIVE = {
    IEC + "lib/node-version.sh": "NODE_VERSION nodejs node.js",
    IEC + "lib/linuxuser-source.sh": "QEMU_VERSION qemu qemu",
    IEC + "env.sh.example": """
        IEC_ZLIB_VER zlib zlib
        IEC_OPENSSL_VER openssl openssl
        IEC_LIBARCHIVE_VER libarchive libarchive
        IEC_CURL_VER haxx curl
        IEC_GNUTLS_VER gnutls gnutls
        IEC_MBEDTLS_VER mbed mbed_tls
        IEC_NETTLE_VER nettle_project nettle
        IEC_GMP_VER gmplib gmp""",
    BUILD: "PY_VER python python\nRL_VER gnu readline",
    "native/image-addon/build.sh": """
        ZLIB_VER zlib zlib
        LIBPNG_VER libpng libpng
        LIBJPEG_VER libjpeg-turbo libjpeg-turbo
        LIBWEBP_VER webmproject libwebp""",
    OPT + "build_bc.sh": "VER gnu bc",
    OPT + "build_pillow_deps.sh": """
        LIBJPEG_VER libjpeg-turbo libjpeg-turbo
        LIBWEBP_VER webmproject libwebp
        FREETYPE_VER freetype freetype""",
    OPT + "build_jq.sh": "JQ_VER jqlang jq\nONIG_VER oniguruma_project oniguruma",
    OPT + "build_sqlite3.sh": "SQLITE_VER sqlite sqlite",
    OPT + "build_git.sh": "GIT_VER git-scm git",
    OPT + "build_libxml2.sh": "LIBXML2_VER xmlsoft libxml2",
    OPT + "build_libxslt.sh": "LIBXSLT_VER xmlsoft libxslt",
    OPT + "build_zstd.sh": "ZSTD_VER facebook zstandard",
    OPT + "build_xz.sh": "XZ_VER tukaani xz",
    OPT + "build_vim.sh": "VIM_VER vim vim",
    OPT + "build_rsync.sh": "RSYNC_VER samba rsync",
    OPT + "build_bzip2.sh": "BZ2_VER bzip bzip2",
    OPT + "build_grep.sh": "VER gnu grep",
    OPT + "build_less.sh": "LESS_VER gnu less",
    OPT + "build_openssh.sh": "VER openbsd openssh",
}
PY_PACKAGES = dict(LXML="lxml", DOCX="python-docx", TYPING_EXT="typing-extensions",
                   PILLOW="pillow", OPENPYXL="openpyxl", ET_XMLFILE="et-xmlfile",
                   XLSXWRITER="xlsxwriter", PPTX="python-pptx", PYPDF="pypdf",
                   PIP="pip", WHEEL="wheel")


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def source_value(path, pattern):
    values = re.findall(pattern, read(path), re.M)
    if len(values) != 1:
        raise ValueError(f"Missing or ambiguous pin: {path} {pattern}")
    return values[0]


def pin(path, key):
    return source_value(path, r'^' + re.escape(key) + r'="?(?:\$\{\w+:-)?([0-9a-zA-Z.+_-]+)\}?"?\s*$')


def digest(stream):
    h = hashlib.sha256()
    for data in iter(lambda: stream.read(1024 * 1024), b""):
        h.update(data)
    return [{"alg": "SHA-256", "content": h.hexdigest()}]


class Inventory:
    def __init__(self):
        self.items = {}

    def add(self, kind, name, version, source, vendor=None, role="runtime"):
        if not name or not version or not isinstance(version, str):
            raise ValueError(f"Missing name or version in {source}")
        if kind == "pypi":
            name = re.sub(r"[-_.]+", "-", name.lower())
        uid = f"pkg:{kind}/{quote(name)}@{quote(version, safe='.+-')}"
        item = self.items.setdefault(uid, {"type": "library", "name": name, "version": version,
                                          "bom-ref": uid, "purl": uid, "properties": []})
        if vendor:
            item["cpe"] = f"cpe:2.3:a:{vendor}:{name}:{version}:*:*:*:*:*:*:*"
        prop = {"name": "pocket:" + role, "value": source}
        if prop not in item["properties"]:
            item["properties"].append(prop)
        return item

    def python_patches(self, item):
        path = PY + "cpython-security.lock"
        lock = read(path)
        # build_python.sh reads one complete line per patch, in application order.
        if not lock.endswith("\n"):
            raise ValueError(f"Empty or incomplete patch lock: {path}")
        seen = set()
        for line in lock.splitlines():
            match = re.fullmatch(r"([0-9a-f]{40}) ([0-9a-f]{64})", line)
            if not match or match[1] in seen:
                raise ValueError(f"Invalid or duplicate patch in {path}")
            seen.add(match[1])
            prop = {"name": "pocket:cpython-patch", "value": line}
            if prop not in item["properties"]:
                item["properties"].append(prop)

    def engine_install(self):
        # The installer runs before profile pruning and security replacements.
        path = "scripts/engine-install-lock.json"
        lock = json.loads(read(path))
        if lock["lockfileVersion"] != 3 or "node_modules/@deepseek-ai/dsh" not in lock["packages"]:
            raise ValueError(f"Invalid installation lock: {path}")
        for location, entry in lock["packages"].items():
            if not location:
                continue
            name = entry.get("name", location.rsplit("node_modules/", 1)[-1])
            if not location.startswith("node_modules/") or not re.fullmatch(r"(?:@[^/]+/)?[^/]+", name):
                raise ValueError(f"Invalid npm package in {path}")
            self.add("npm", name, entry["version"], path, role="install")

    def static_dependencies(self):
        bash = "native/build-bash.sh"
        version = source_value(bash, r"https://ftp\.gnu\.org/gnu/bash/bash-(\d+(?:\.\d+)+)\.tar\.gz\s")
        self.add("generic", "bash", version, bash, "gnu")
        toybox = IEC + "build_toybox.sh"
        revision = source_value(toybox, r"iec_sha_or IEC_TOYBOX_COMMIT ([0-9a-f]{40})\)")
        self.add("github", "landley/toybox", revision, toybox)
        image = "native/image-addon/build.sh"
        self.add("github", "nothings/stb", pin(image, "STB_COMMIT"), image)

        # The host bootstrap and the patched cross compiler have separate pins.
        host = "scripts/build-all-native-linux.sh"
        cross = OPT + "fetch_go_ohos.sh"
        self.add("generic", "go", pin(host, "GO_BOOTSTRAP_VER"), host, "golang", role="build")
        self.add("generic", "go", pin(cross, "readonly VERSION"), cross, "golang", role="build")

        terminal = "native/terminal/scripts/build-libghostty-vt-container.sh"
        self.add("generic", "libghostty-vt", pin(terminal, "GHOSTTY_VT_VERSION"), terminal)
        self.add("generic", "zig", pin(terminal, "ZIG_VERSION"), terminal, role="build")

        # Linux User builds its own copies, independent of the IEC and Python pins.
        linux = OPT + "linuxuser/sources.sh"
        for name, vendor in (("libffi", "libffi"), ("pcre2", "pcre"), ("glib", "gnome")):
            version = source_value(linux, rf"^fetch https://\S+/{name}-(\d+(?:\.\d+)+)\.tar\.")
            self.add("generic", name, version, linux, vendor)
        proxy = source_value(linux, r"^fetch https://\S+/frida/proxy-libintl/tar\.gz/refs/tags/(\d+(?:\.\d+)+)\s")
        self.add("github", "frida/proxy-libintl", proxy, linux)

        for name, key in (("libffi/libffi", "IEC_LIBFFI_COMMIT"), ("mirror/ncurses", "IEC_NCURSES_COMMIT")):
            revision = source_value(BUILD, rf'^\s*"\$\(iec_sha_or {key} ([0-9a-f]{{40}})\)"$')
            self.add("github", name, revision, BUILD)

        tls = OPT + "build_gnutls.sh"
        self.add("generic", "libtasn1", source_value(tls, r"^\s*TASN1=libtasn1-(\d+(?:\.\d+)+)$"), tls, "gnu")
        self.add("github", "smuellerdd/leancrypto", source_value(tls, r"^\s*LC_COMMIT=([0-9a-f]{40})$"), tls)

    def wasm_dependencies(self):
        wasm = OPT + "build_wasm.sh"
        self.add("github", "wasm-micro-runtime/wasm-micro-runtime", pin(wasm, "WAMR_COMMIT"), wasm)
        tools = OPT + "build_wasm_tools.sh"
        for name in ("wabt", "binaryen"):
            revision = source_value(tools, rf"^iec_fetch_verified https://\S+/WebAssembly/{name}/tar\.gz/([0-9a-f]{{40}})\s")
            self.add("github", "webassembly/" + name, revision, tools)
        simde = "native/wasm/proposals/prepare.sh"
        tag = source_value(simde, r"^iec_fetch_verified 'https://\S+/simd-everywhere/simde/tar\.gz/refs/tags/(v\d+(?:\.\d+)+)'")
        self.add("github", "simd-everywhere/simde", tag, simde)
        component = "native/wasm-component/stage.sh"
        version = source_value(component, r"^\s*https://registry\.npmjs\.org/@pavelsavara/jsco/-/jsco-([\w.+-]+)\.tgz$")
        self.add("npm", "@pavelsavara/jsco", version, component)

    def tiktoken_dependencies(self):
        # rust.sh installs this generated Cargo v4 lock before cargo rustc --locked.
        # Accept only its literal crates.io records, including on Python 3.10.
        path = PY + "tiktoken.lock"
        header, *records = read(path).split("[[package]]")
        if not re.fullmatch(r"(?:#[^\n]*\n)*version = 4\s*", header):
            raise ValueError(f"Unsupported Cargo lock: {path}")
        root = None
        crates = set()
        for record in records:
            match = re.fullmatch(
                r'name = "([\w-]+)"\nversion = "([\w.+-]+)"'
                r'(?:\nsource = "registry\+https://github\.com/rust-lang/crates\.io-index"'
                r'\nchecksum = "([0-9a-f]{64})")?'
                r'(?:\ndependencies = \[\n(?: "[\w.+ -]+",\n)*\])?', record.strip(), re.ASCII)
            if not match:
                raise ValueError(f"Invalid Cargo record: {path}")
            name, version, checksum = match.groups()
            if checksum:
                crates.add((name, version))
            elif name == "tiktoken" and root is None:
                root = version
            else:
                raise ValueError(f"Unexpected local package: {path}")
        if not crates or f"pkg:pypi/tiktoken@{root}" not in self.items:
            raise ValueError(f"Missing dependencies or mismatched tiktoken version: {path}")
        for name, version in sorted(crates):
            self.add("cargo", name, version, path, role="locked")

    def sources(self):
        self.static_dependencies()
        self.wasm_dependencies()
        sdk = "scripts/ci/sdk.json"
        tools = json.loads(read(sdk))
        for key, name in (("tools", "deveco-command-line-tools"), ("sdk", "harmonyos-sdk")):
            if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){3}", tools[key]):
                raise ValueError(f"Invalid {key} version in {sdk}")
            self.add("generic", name, tools[key], sdk, role="build")
        self.add("npm", "typescript", json.loads(read("package.json"))["devDependencies"]["typescript"],
                 "package.json", role="build")
        scanner = "scripts/scan-sbom.sh"
        self.add("github", "anchore/grype", pin(scanner, "version"), scanner, role="build")
        for path, pins in NATIVE.items():
            for line in pins.strip().splitlines():
                key, vendor, name = line.split()
                version = pin(path, key)
                if key == "SQLITE_VER":
                    if not re.fullmatch(r"\d{7}", version):
                        raise ValueError("Invalid SQLite archive version")
                    version = f"{version[0]}.{int(version[1:3])}.{int(version[3:5])}"
                item = self.add("generic", name, version, path, vendor)
                if key == "PY_VER":
                    self.python_patches(item)
        for name, path, key in [
            ("deepseek-ai/dsh-node-addon-require-builtin", "scripts/build-all-native-linux.sh", "REQUIRE_BUILTIN_REF"),
            ("nodejs/node-addon-api", "scripts/build-all-native-linux.sh", "NODE_ADDON_API_REF"),
            ("LibreOffice/core", "native/libreoffice/fetch-sources.sh", "LO_CORE_REVISION"),
            ("cli/cli", OPT+"build_gh.sh", "GH_REF"),
            ("git-lfs/git-lfs", OPT+"build_gitlfs.sh", "GITLFS_REF"),
            ("BurntSushi/ripgrep", "scripts/rg/fetch-ripgrep.sh", "RIPGREP_VERSION"),
            ("sharkdp/bat", OPT+"build_bat.sh", "BAT_REF"),
            ("mvdan/sh", OPT+"build_shfmt.sh", "SHFMT_REF"),
            ("mikefarah/yq", OPT+"build_yq.sh", "YQ_REF"),
        ]:
            self.add("github", name.lower(), pin(path, key), path)
        pcre = OPT + "build_pcre2.sh"
        self.add("generic", "pcre2", pin(pcre, "PCRE2_REF").removeprefix("pcre2-"), pcre, "pcre")
        tree = OPT + "build_tree.sh"
        self.add("generic", "tree", pin(tree, "TREE_VER"), tree)
        for name, path, key in [("pnpm", "scripts/engine-versions.sh", "PNPM_VER"),
                                ("@yowasp/clang", OPT + "build_wasm_cc.sh", "VERSION")]:
            self.add("npm", name, pin(path, key), path)
        self.engine_install()
        self.add("npm", "@deepseek-ai/dsh", pin("scripts/pack-native.sh", "ENGINE_VERSION"),
                 "scripts/pack-native.sh")
        js_lock = "scripts/security-deps.json"
        for name, spec in json.loads(read(js_lock)).items():
            if not re.fullmatch(r"[a-f0-9]{128}", spec["sha512"]):
                raise ValueError(f"Invalid SHA-512 in {js_lock}: {name}")
            self.add("npm", name, spec["version"], js_lock)
        for key, name in PY_PACKAGES.items():
            self.add("pypi", name, pin(BUILD, key+"_VER"), BUILD)
        req = PY + "build-requirements.txt"
        for line in read(req).splitlines():
            if line.strip() and not line.startswith("#"):
                name, version = line.split("==")
                self.add("pypi", name, version, req, role="build")
                if name == "setuptools":
                    self.add("pypi", name, version, BUILD)
        ext = PY + "extensions.sh"
        calls = re.findall(r"^\s*python_ext_source\s+(\S+)\s+(\S+)", read(ext), re.M)
        if not calls:
            raise ValueError("Missing Python source pins")
        for name, version in calls:
            self.add("pypi", name, version, ext)
        lock = PY + "packages.lock"
        for line in read(lock).splitlines():
            if not line.strip() or line.startswith("#"):
                continue
            name, sha, url = line.split()
            if not re.fullmatch("[a-f0-9]{64}", sha):
                raise ValueError(f"Invalid hash in {lock}: {name}")
            filename = url.split("/")[-1]
            if name == "qhull":
                self.add("generic", name, filename.removeprefix("v"), lock)
            elif name == "libyaml":
                self.add("generic", name, filename.removeprefix("yaml-").removesuffix(".tar.gz"),
                         lock, "pyyaml")
            else:
                match = re.fullmatch(re.escape(name) + r"-([^-]+?)(?:\.tar\.gz|-[^-]+-none-any\.whl)", filename)
                if not match:
                    raise ValueError(f"Unknown pinned distribution: {filename}")
                self.add("pypi", name, match[1], lock)
        self.tiktoken_dependencies()

    def archive(self, hap, filename):
        # Stream decompressed members; never extract untrusted paths or follow links.
        count = 0
        with tempfile.TemporaryFile() as compressed:
            with hap.open("resources/rawfile/tools/" + filename) as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    compressed.write(chunk)
            compressed.seek(0)
            with subprocess.Popen(["zstd", "-dc"], stdin=compressed, stdout=subprocess.PIPE) as proc:
                with tarfile.open(fileobj=proc.stdout, mode="r|") as tar:
                    for m in tar:
                        if not m.isfile():
                            continue
                        path = m.name.removeprefix("./")
                        py = re.fullmatch(r"python/lib/python3\.12/site-packages/[^/]+\.dist-info/METADATA", path)
                        js = re.fullmatch(r"(?:npm/|(?:.*/)?node_modules/(?:@[^/]+/)?[^/]+/)?package\.json", path)
                        if not (py or js):
                            continue
                        if m.size > 8 * 1024 * 1024:
                            raise ValueError("Oversized package metadata")
                        data = tar.extractfile(m).read()
                        if py:
                            meta = BytesParser().parsebytes(data, headersonly=True)
                            self.add("pypi", meta["Name"], meta["Version"], filename, role="bundled")
                        else:
                            meta = json.loads(data)
                            if not meta.get("name") or not meta.get("version"):
                                continue
                            self.add("npm", meta["name"], meta["version"], filename, role="bundled")
                        count += 1
                while proc.stdout.read(1024 * 1024):
                    pass
                if proc.wait():
                    raise ValueError("zstd failed: " + filename)
        if not count:
            raise ValueError("No package metadata: " + filename)

    def hap(self, path):
        with zipfile.ZipFile(path) as hap:
            libs = [n for n in hap.namelist() if n.startswith("libs/arm64-v8a/") and not n.endswith("/")]
            if not libs or len(set(libs)) != len(libs):
                raise ValueError("Missing or duplicate native libraries")
            for n in libs:
                with hap.open(n) as stream:
                    self.items[n] = {"type": "file", "name": n, "bom-ref": n, "hashes": digest(stream)}
            for archive in ("python-stdlib.tar", "official-engine.tar.gz", "npm.tar.gz"):
                self.archive(hap, archive)
            return json.loads(hap.read("module.json"))["app"]

    def document(self, path=None):
        self.sources()
        app = self.hap(path) if path else json.loads(read("AppScope/app.json5"))["app"]
        root = {"type": "application", "name": app["bundleName"], "version": app["versionName"],
                "bom-ref": "pocket-harness"}
        if path:
            with path.open("rb") as stream:
                root["hashes"] = digest(stream)
        return {"bomFormat": "CycloneDX", "specVersion": "1.6", "version": 1,
                "metadata": {"component": root},
                "components": [self.items[k] for k in sorted(self.items)]}


if __name__ == "__main__":
    cli = argparse.ArgumentParser()
    cli.add_argument("--hap", type=Path)
    cli.add_argument("--output", type=Path, default=Path("dist/security/sbom.cdx.json"))
    args = cli.parse_args()
    bom = Inventory().document(args.hap)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(bom, indent=2) + "\n", encoding="utf-8")
    print(f"{args.output}: {len(bom['components'])} components")

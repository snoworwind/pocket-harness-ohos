"""Offline regression tests for the source and release inventories."""
import io
import json
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import sbom


class InventoryTests(unittest.TestCase):
    def test_sdk_and_tools_are_build_inputs(self):
        path = "scripts/ci/sdk.json"
        pins = json.loads(sbom.read(path))
        items = {x["name"]: x for x in sbom.Inventory().document()["components"]}
        for key, name in (("tools", "deveco-command-line-tools"), ("sdk", "harmonyos-sdk")):
            self.assertEqual(items[name]["version"], pins[key])
            self.assertEqual(items[name]["properties"], [{"name": "pocket:build", "value": path}])

    def test_python_patch_order_and_digests(self):
        lock = sbom.read(sbom.PY + "cpython-security.lock")
        python = next(x for x in sbom.Inventory().document()["components"] if x["name"] == "python")
        self.assertEqual([p["value"] for p in python["properties"] if p["name"] == "pocket:cpython-patch"],
                         lock.splitlines())
        first = lock.splitlines()[0]
        for invalid in ("", first, first[:-1] + "\n", first[1:] + "\n", lock + first + "\n"):
            with patch.object(sbom, "read", return_value=invalid), self.assertRaises(ValueError):
                sbom.Inventory().python_patches({"properties": []})

    def test_source_pins(self):
        doc = sbom.Inventory().document()
        self.assertEqual(doc, sbom.Inventory().document())
        items = {x["name"]: x for x in doc["components"]
                 if any(prop["name"] == "pocket:runtime" for prop in x["properties"])}
        installed = {(x["name"], x["version"]) for x in doc["components"]
                     if any(prop["name"] == "pocket:install" for prop in x["properties"])}
        lock = json.loads(sbom.read("scripts/engine-install-lock.json"))
        self.assertEqual(installed, {(entry.get("name", path.split("node_modules/")[-1]), entry["version"])
                                     for path, entry in lock["packages"].items() if path})
        for name in ("openssl", "node.js", "python", "sqlite", "libarchive", "libxml2", "qemu",
                     "pcre2", "libpng", "bc", "bash"):
            self.assertIn("cpe", items[name])
        for name in ("tree", "mvdan/sh", "sharkdp/bat", "mikefarah/yq", "pnpm", "@yowasp/clang"):
            self.assertIn(name, items)
        self.assertIn({"name": "pocket:runtime", "value": "native/image-addon/build.sh"},
                      items["libwebp"]["properties"])
        self.assertRegex(items["sqlite"]["version"], r"^\d+\.\d+\.\d+")
        for name in ("tar", "@modelcontextprotocol/server", "fflate", "glob"):
            self.assertIn({"name": "pocket:runtime", "value": "scripts/security-deps.json"},
                          items[name]["properties"])
        for name in ("pydantic-core", "numpy", "pyahocorasick", "libreoffice/core", "wheel"):
            self.assertIn(name, items)
        self.assertEqual({p["name"] for p in items["setuptools"]["properties"]},
                         {"pocket:build", "pocket:runtime"})

    def test_static_and_host_pins(self):
        inventory = sbom.Inventory()
        inventory.sources()
        items = inventory.items
        for ref in ("generic/zig", "github/anchore/grype", "npm/typescript"):
            matches = [item for key, item in items.items() if key.startswith("pkg:" + ref + "@")]
            self.assertEqual(len(matches), 1)
            self.assertEqual({p["name"] for p in matches[0]["properties"]}, {"pocket:build"})
        linux = sbom.OPT + "linuxuser/sources.sh"
        for ref in ("generic/libffi@3.4.6", "generic/pcre2@10.50", "generic/glib@2.90.3",
                    "github/frida/proxy-libintl@0.5"):
            self.assertIn({"name": "pocket:runtime", "value": linux}, items["pkg:" + ref]["properties"])
        self.assertIn({"name": "pocket:runtime", "value": sbom.OPT + "build_pcre2.sh"},
                      items["pkg:generic/pcre2@10.50"]["properties"])
        for ref in ("generic/libghostty-vt@1.1.0", "generic/libtasn1@4.21.0",
                    "github/simd-everywhere/simde@v0.8.2", "npm/%40pavelsavara/jsco@0.2.0-preview.0"):
            self.assertIn("pkg:" + ref, items)
        for repo in ("landley/toybox", "nothings/stb", "libffi/libffi", "mirror/ncurses", "smuellerdd/leancrypto", "webassembly/wabt",
                     "webassembly/binaryen", "wasm-micro-runtime/wasm-micro-runtime",
                     "deepseek-ai/dsh-node-addon-require-builtin", "nodejs/node-addon-api"):
            versions = [item["version"] for item in items.values() if item["name"] == repo]
            self.assertEqual(len(versions), 1, repo)
            self.assertRegex(versions[0], r"^[0-9a-f]{40}$")

    def test_go_toolchains(self):
        host = "scripts/build-all-native-linux.sh"
        cross = sbom.OPT + "fetch_go_ohos.sh"
        original = sbom.read
        for version in ("1.27.5", "1.27.6"):
            with self.subTest(version=version), patch.object(
                sbom, "read", side_effect=lambda p: original(p).replace("readonly VERSION=1.27.5",
                    "readonly VERSION=" + version) if p == cross else original(p)
            ):
                inventory = sbom.Inventory()
                inventory.static_dependencies()
                roles = {(x["version"], p["name"], p["value"]) for x in inventory.items.values()
                         if x["name"] == "go" for p in x["properties"]}
                self.assertEqual(roles, {("1.27.5", "pocket:build", host), (version, "pocket:build", cross)})

    def test_ambiguous_static_pin(self):
        path = sbom.OPT + "linuxuser/sources.sh"
        original = sbom.read
        with patch.object(sbom, "read", side_effect=lambda p: original(p) * (2 if p == path else 1)):
            with self.assertRaisesRegex(ValueError, "ambiguous pin.*libffi"):
                sbom.Inventory().static_dependencies()

    def test_install_versions_and_origins(self):
        packages = {
            "": {"name": "staging"},
            "node_modules/@deepseek-ai/dsh": {"version": "1"},
            "node_modules/a/node_modules/@test/b": {"version": "2"},
            "node_modules/@test/b": {"version": "3"},
            "node_modules/alias": {"name": "@test/b", "version": "3"},
        }
        inventory = sbom.Inventory()
        with patch.object(sbom, "read", return_value=json.dumps({"lockfileVersion": 3, "packages": packages})):
            inventory.engine_install()
        inventory.add("npm", "@test/b", "3", "fixture", role="bundled")
        self.assertEqual(len(inventory.items), 3)
        for version, roles in [("2", ["pocket:install"]), ("3", ["pocket:install", "pocket:bundled"])]:
            item = inventory.items["pkg:npm/%40test/b@" + version]
            self.assertEqual([p["name"] for p in item["properties"]], roles)

    def test_tiktoken_crates(self):
        inventory = sbom.Inventory()
        inventory.sources()
        path = sbom.PY + "tiktoken.lock"
        crates = {key: item for key, item in inventory.items.items() if key.startswith("pkg:cargo/")}
        self.assertEqual(len(crates), sbom.read(path).count('checksum = "'))
        self.assertFalse(any(item["name"] == "tiktoken" for item in crates.values()))
        for ref in ("syn@2.0.119", "syn@3.0.10", "pyo3@0.29.3"):
            self.assertEqual(crates["pkg:cargo/" + ref]["properties"],
                             [{"name": "pocket:locked", "value": path}])

    def test_invalid_tiktoken_lock(self):
        inventory = sbom.Inventory()
        inventory.sources()
        lock = sbom.read(sbom.PY + "tiktoken.lock")
        for bad in (lock.replace("version = 4", "version = 5"),
                    lock.replace("crates.io-index", "other"),
                    lock.replace('checksum = "', 'checksum = "0', 1),
                    lock.replace('name = "tiktoken"', 'name = "other"'),
                    lock.replace('version = "0.14.0"', 'version = "0.0.0"')):
            with patch.object(sbom, "read", return_value=bad):
                with self.assertRaises(ValueError):
                    inventory.tiktoken_dependencies()

    def test_bad_pin(self):
        with patch.object(sbom, "read", return_value='VAR="$(unknown)"'):
            with self.assertRaises(ValueError):
                sbom.pin("fixture", "VAR")

    @unittest.skipUnless(shutil.which("zstd"), "release test requires zstd")
    def test_hap(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "test.hap"
            with zipfile.ZipFile(path, "w") as hap:
                hap.writestr("module.json", json.dumps({"app": {"bundleName": "test", "versionName": "1"}}))
                hap.writestr("libs/arm64-v8a/libtest.so", b"fixture")
                for archive, name, content in [
                    ("python-stdlib.tar", "python/lib/python3.12/site-packages/foo-1.dist-info/METADATA",
                     b"Name: foo\nVersion: 1\n"),
                    ("npm.tar.gz", "npm/package.json", b'{"name":"npm","version":"2"}'),
                    ("official-engine.tar.gz", "./node_modules/@test/bar/package.json",
                     b'{"name":"@test/bar","version":"3"}'),
                ]:
                    data = io.BytesIO()
                    with tarfile.open(fileobj=data, mode="w") as tar:
                        member = tarfile.TarInfo(name)
                        member.size = len(content)
                        tar.addfile(member, io.BytesIO(content))
                    compressed = subprocess.check_output(["zstd", "-qc"], input=data.getvalue())
                    hap.writestr("resources/rawfile/tools/" + archive, compressed)
            doc = sbom.Inventory().document(path)
            refs = {x["bom-ref"]: x for x in doc["components"]}
            for uid in ("pkg:npm/%40test/bar@3", "pkg:pypi/foo@1", "pkg:npm/npm@2"):
                self.assertIn(uid, refs)
            self.assertEqual(len(refs["libs/arm64-v8a/libtest.so"]["hashes"][0]["content"]), 64)
            self.assertEqual(doc["metadata"]["component"]["version"], "1")


if __name__ == "__main__":
    unittest.main()

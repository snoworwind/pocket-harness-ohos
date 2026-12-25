"""Offline regression tests for the two GitHub Actions workflows (Python 3.11+)."""

from contextlib import chdir
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/ci"))
import hap
import download_sdk
import release
import plan

REPO = "example/pocket"
COMMIT = "a" * 40
RUN = dict(path=".github/workflows/build-hap.yml", event="push", head_repository={"full_name": REPO},
           head_branch="v0.2.3.6", head_sha=COMMIT, status="completed", conclusion="success", run_attempt=2)
BASE = dict(tag="v0.2.3.5", versionCode=30)
APP = dict(versionName="0.2.3.6", versionCode=31, bundleName="example.app")


class SdkDownload(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, RUNNER_TEMP=str(self.root), GH_TOKEN="test"))
        name = f"commandline-tools-linux-x64-{hap.TOOLCHAIN['tools']}.zip"
        self.part = name + ".part000"
        self.assets = {self.part: b"one", name + ".part001": b"two",
                       "huawei-software-signing.gpg": b"key", name + ".asc": b"signature"}
        def digest(data):
            return hashlib.sha256(data).hexdigest()
        manifest = "".join(f"{digest(v)}  {k}\n" for k, v in self.assets.items() if ".part" in k).encode()
        self.assets["PARTS.sha256"] = manifest
        self.enterContext(patch.dict(hap.TOOLCHAIN, parts=2, partsSha256=digest(manifest),
                                     sha256=digest(b"onetwo"), keySha256=digest(b"key")))
        def fetch(argv, **kwargs):
            self.assertEqual(argv[argv.index("--repo") + 1], hap.TOOLCHAIN["repository"])
            argv[argv.index("--output") + 1].write_bytes(self.assets[argv[argv.index("--pattern") + 1]])
        self.fetch = self.enterContext(patch("download_sdk.subprocess.run", side_effect=fetch))
        self.gpg = self.enterContext(patch("download_sdk.subprocess.check_output",
                                    return_value=f"[GNUPG:] VALIDSIG {hap.TOOLCHAIN['fingerprint']} date"))
        self.dest = self.root / "sdk-download" / "cli.zip"

    def test_only_verified_archive_enters_mount(self):
        with patch("sys.stdout", new_callable=io.StringIO):
            download_sdk.main()
        self.assertEqual(self.dest.read_bytes(), b"onetwo")
        self.assertEqual(list(self.dest.parent.iterdir()), [self.dest])
        self.assertEqual(self.gpg.call_args.args[0][0], "gpgv")
        self.assertNotIn("GH_TOKEN", self.gpg.call_args.kwargs["env"])

    def test_missing_credential(self):
        os.environ["GH_TOKEN"] = ""
        with self.assertRaisesRegex(SystemExit, "HARMONY_SDK_TOKEN"):
            download_sdk.main()
        self.fetch.assert_not_called()

    def test_corrupt_part(self):
        self.assets[self.part] = b"corrupted"
        with self.assertRaisesRegex(SystemExit, "checksum"):
            download_sdk.main()
        self.gpg.assert_not_called()
        self.assertFalse(self.dest.exists())

    def test_wrong_zip_hash(self):
        hap.TOOLCHAIN["sha256"] = "0" * 64
        with self.assertRaisesRegex(SystemExit, "ZIP checksum"):
            download_sdk.main()
        self.assertFalse(self.dest.exists())

    def test_unexpected_signer(self):
        self.gpg.return_value = "[GNUPG:] VALIDSIG unknown date"
        with self.assertRaisesRegex(SystemExit, "signing key"):
            download_sdk.main()
        self.assertFalse(self.dest.exists())

    def test_bad_signature(self):
        self.gpg.side_effect = subprocess.CalledProcessError(1, "gpgv")
        with self.assertRaises(subprocess.CalledProcessError):
            download_sdk.main()
        self.assertFalse(self.dest.exists())


class Safeguards(unittest.TestCase):
    def test_run_must_be_a_successful_same_repo_tag_build(self):
        release.validate_run(RUN, REPO, COMMIT, "v0.2.3.6")
        for key, value in dict(path="other.yml", head_repository={"full_name": "fork/pocket"},
                               head_sha="b" * 40, status="queued", conclusion="failure",
                               head_branch="main", event="pull_request").items():
            with self.subTest(key=key), self.assertRaises(SystemExit):
                release.validate_run(dict(RUN, **{key: value}), REPO, COMMIT, "v0.2.3.6")

    def test_version_must_increase_both_fields(self):
        release.check_version(APP, BASE)
        release.check_version(dict(APP, versionName="0.2.3.10"), BASE)
        for config in (dict(APP, versionName="0.2.3.5"), dict(APP, versionCode=30)):
            with self.assertRaises(SystemExit):
                release.check_version(config, BASE)

    def test_version_tag_must_equal_source(self):
        release.check_tag("v0.2.3.6", APP)
        with self.assertRaises(SystemExit):
            release.check_tag("v0.2.3.7", APP)

    def test_real_tag_diff_and_annotated_tag(self):
        with tempfile.TemporaryDirectory() as directory:
            before = Path.cwd()
            try:
                os.chdir(directory)
                def git(*args):
                    subprocess.run(["git", "-c", "user.name=CI", "-c", "user.email=ci@example.org",
                                    *args], check=True, stdout=subprocess.DEVNULL)
                git("init", "-q")
                Path("scripts").mkdir()
                recipe = Path("scripts/pack-native.sh")
                recipe.write_text('ENGINE_VERSION="1.0"\n')
                git("add", ".")
                git("commit", "-qm", "previous")
                git("tag", "v0.2.3.5")
                recipe.write_text('ENGINE_VERSION="1.1"\n')
                git("commit", "-qam", "engine")
                git("tag", "-a", "v0.2.3.6", "-m", "build")
                with patch.dict(os.environ, GITHUB_REF="refs/tags/v0.2.3.6",
                                GITHUB_REF_NAME="v0.2.3.6"), patch("release.app", return_value=APP):
                    self.assertEqual(release.build_tag(), "v0.2.3.6")
                self.assertEqual(plan.plan("v0.2.3.5")["components"], ["engine"])
                self.assertEqual(plan.plan("v0.2.3.6")["components"], [])
                lock = Path("scripts/ci/sdk.json")
                lock.parent.mkdir()
                (lock.parent / "plan.py").touch()
                lock.write_text(json.dumps(dict(hap.TOOLCHAIN, repository="example/previous")))
                git("add", ".")
                git("commit", "-qm", "initial SDK pin")
                git("tag", "v0.2.3.7")
                lock.write_text(json.dumps(hap.TOOLCHAIN))
                git("commit", "-qam", "relocate identical SDK")
                self.assertEqual(plan.plan("v0.2.3.7")["components"], [])
                lock.write_text(json.dumps(dict(hap.TOOLCHAIN, sha256="0" * 64)))
                git("commit", "-qam", "new SDK binary")
                self.assertEqual(set(plan.plan("v0.2.3.7")["components"]), plan.ALL_BUILDS)
            finally:
                os.chdir(before)

    def test_select_only_affected_outputs(self):
        for path, targets in {
            "entry/src/main/ets/pages/Index.ets": set(),
            "scripts/ci/runner.sh": plan.ALL_BUILDS,
            "scripts/ci/build-parts.sh": plan.ALL_BUILDS,
            "scripts/ci/build-hap.sh": plan.ALL_BUILDS,
            "native/iec/README.md": set(),
            "native/iec/scripts/optional/openssh/patch.py": {"openssh"},
            "native/iec/scripts/optional/build_linuxuser.sh": {"linuxuser"},
            "native/iec/scripts/optional/build_vim.sh": {"vim"},
            "native/iec/scripts/optional/build_python.sh": {"python"},
            "native/iec/scripts/lib/node-version.sh": {"node", "addons", "engine", "wasm_node", "bridge", "npm"},
            "native/iec/exec/exec_server.cpp": {"server"},
            "native/iec/logger/logger.cpp": {"server"},
            "native/iec/logger/logger.h": {"server"},
            "native/iec/exec/exec_ncp_protocol.h": {"server", "ncploader"},
            "native/iec/exec/exec_sigsys.h": {"server", "ncploader"},
            "native/iec/scripts/optional/build_node.sh": {"node", "npm"},
            "native/terminal/terminal_core.cpp": {"terminal"},
            "scripts/engine-ship-files.txt": {"engine"},
            "native/wasm-component/stage.sh": {"bridge"},
            "native/wasm-cc/driver.py": {"wasm_cc"},
            "native/iec/scripts/optional/build_openssl.sh": {"git", "curlcmd", "python", "opensslcmd", "openssh"},
        }.items():
            with self.subTest(path=path):
                self.assertEqual(set(plan.expand(plan.affected([path]))["components"]), targets)
        ssh = plan.expand({"openssh"})
        self.assertEqual(ssh["libraries"], ["libopenssh.so"])
        self.assertEqual(ssh["archives"], [])
        self.assertEqual(set(ssh["steps"][:-1]), {"zlib", "openssl"})
        self.assertIn("linuxuser", plan.affected(["native/iec/exec/shim.c"]))
        with self.assertRaisesRegex(SystemExit, "Register"):
            plan.affected(["native/iec/scripts/optional/build_unknown.sh"])

    def test_reject_non_flat_native_entry_and_bad_checksum(self):
        with ZipFile(io.BytesIO(), "w") as z:
            z.writestr("../liboutside.so", b"x" * 100)
            with self.assertRaisesRegex(SystemExit, "Invalid native"):
                hap.libraries(z)
        path = Path(__file__)
        with self.assertRaisesRegex(SystemExit, "checksum"):
            release.check_asset(dict(size=path.stat().st_size, digest="sha256:" + "0" * 64), path)


class Incremental(unittest.TestCase):
    native = "native/iec/scripts/optional/cmd_hexdump.c"
    runtime = "native/wasm-component/component.mjs"
    openssl = "native/iec/scripts/optional/build_openssl.sh"
    env = "native/iec/scripts/env.sh.example"
    flags = "scripts/ci/build-parts.sh"

    def git(self, *args):
        subprocess.run(["git", "-c", "user.name=CI", "-c", "user.email=ci@example.org",
                        *args], check=True, stdout=subprocess.DEVNULL)

    def commit(self, changes):
        for name, content in changes.items():
            path = Path(name)
            path.parent.mkdir(parents=True, exist_ok=True)
            if content is None:
                path.unlink()
            else:
                path.write_text(content)
        self.git("add", "--", *changes)
        self.git("commit", "-qm", "fixture")

    def setUp(self):
        self.enterContext(chdir(self.enterContext(tempfile.TemporaryDirectory())))
        self.git("init", "-q")
        self.commit({self.native: "old C", self.runtime: "old JS", self.openssl: "CFLAGS=-O2",
                     self.env: "IEC_OPENSSL_VER=1\nIEC_ZLIB_VER=1\n", self.flags: "CFLAGS=-Os",
                     "scripts/ci/sdk.json": json.dumps(hap.TOOLCHAIN)})
        self.git("tag", BASE["tag"])
        self.names = set().union(*plan.LIBS.values()) | {"libdshoffice.so", "libsofficeapp.so"}
        self.old = self.outputs(plan.plan(BASE["tag"]))

    def outputs(self, selected):
        return plan.output_fingerprints(selected["inputs"], self.names)

    def check(self, changes, components, libraries, archives):
        self.commit(changes)
        selected = plan.plan(BASE["tag"])
        self.assertEqual(set(selected["components"]), set(components))
        current = self.outputs(selected)
        for key, names in (("libraries", libraries), ("archives", archives)):
            self.assertEqual({n for n, v in current[key].items() if self.old[key][n] != v}, set(names))
            self.assertEqual(set(selected[key]), set(names))
        self.assertEqual(self.old["manifest"] != current["manifest"], bool(archives))

    def test_native_only(self):
        self.check({self.native: "new C"}, ["extra_commands"], plan.LIBS["extra_commands"], [])

    def test_runtime_only(self):
        self.check({self.runtime: "new JS"}, ["bridge"], [], ["wasm-bridge.tar.zst"])

    def test_native_and_runtime(self):
        self.check({self.native: "new C", self.runtime: "new JS"}, ["extra_commands", "bridge"],
                   plan.LIBS["extra_commands"], ["wasm-bridge.tar.zst"])

    def test_missing_rebuild_cannot_use_an_old_library(self):
        self.commit({"native/iec/logger/logger.cpp": "changed"})
        selected = plan.plan(BASE["tag"])
        base = Path("base")
        base.mkdir()
        (base / "plan.json").write_text(json.dumps(selected))
        with ZipFile(base / hap.NATIVE, "w") as z:
            z.writestr("libiec_server.so", b"previous version" * 10)
        with self.assertRaisesRegex(SystemExit, "Missing rebuilt libiec_server.so"):
            hap.merge(base, Path("build-root"))

    def test_source_deletion(self):
        self.check({self.runtime: None}, ["bridge"], [], ["wasm-bridge.tar.zst"])

    def test_static_library_flag_propagation(self):
        consumers = {"git", "curlcmd", "openssh", "opensslcmd", "python"}
        self.check({self.openssl: "CFLAGS=-O3"}, consumers,
                   set().union(*(plan.LIBS[k] for k in consumers)), ["python-stdlib.tar"])

    def test_dependency_pin_and_shared_flags(self):
        self.commit({self.env: "IEC_OPENSSL_VER=2\nIEC_ZLIB_VER=1\n"})
        self.assertEqual(set(plan.plan(BASE["tag"])["components"]),
                         {"git", "curlcmd", "openssh", "opensslcmd", "python"})
        self.commit({self.flags: "CFLAGS=-O3"})
        selected = plan.plan(BASE["tag"])
        self.assertEqual(set(selected["components"]), plan.ALL_BUILDS)
        self.assertNotEqual(self.outputs(selected)["libraries"]["libdshoffice.so"],
                            self.old["libraries"]["libdshoffice.so"])

    def test_only_committed_inputs(self):
        Path(self.native).write_text("uncommitted bytes")
        self.check({"entry/src/main/ets/pages/Index.ets": "new UI",
                    plan.SHELL_PLUGINS[0] + "index.js": "plugin"}, [], [], [])

    def test_bootstrap_is_fixed_to_one_commit(self):
        base = release.output("git", "rev-parse", "HEAD")
        self.commit({self.flags: "CI recipe"})
        bootstrap = release.output("git", "rev-parse", "HEAD")
        with patch("plan.PRE_CI", base), patch("plan.BOOTSTRAP", bootstrap):
            self.assertEqual(plan.plan(BASE["tag"])["components"], [])
            self.commit({self.flags: "CFLAGS=-O3"})
            self.assertEqual(set(plan.plan(BASE["tag"])["components"]), plan.ALL_BUILDS)

    def test_unknown_launcher_library_aborts(self):
        self.commit({plan.MANIFEST: json.dumps({"commands": [{"library": "libunknown.so"}]})})
        with self.assertRaisesRegex(SystemExit, "libunknown.so"):
            plan.plan(BASE["tag"])

    def test_npm_packaging_and_protocol(self):
        self.check({"native/iec/scripts/optional/build_node.sh": "pack_npm",
                    "native/iec/exec/exec_ncp_protocol.h": "payload"},
                   ["node", "npm", "server", "ncploader"],
                   ["libnode.so", "libiec_server.so", "libncploader.so"], ["npm.tar.gz"])

    def test_unknown_files_abort_even_with_known_changes(self):
        for path in ("native/iec/new/feature.c", "native/iec/tools/unknown.py",
                     "scripts/ci/build-new.sh", "scripts/new-recipe.py", "entry/src/main/cpp/new.cpp",
                     (hap.RUNTIME / "new/pack.js").as_posix()):
            with self.subTest(path=path), self.assertRaisesRegex(SystemExit, path):
                plan.affected([self.native, path])
        self.commit({self.native: "new C", "native/iec/new/feature.c": "new file"})
        with self.assertRaisesRegex(SystemExit, "native/iec/new/feature.c"):
            plan.plan(BASE["tag"])


class Draft(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)
        self.enterContext(patch.dict(os.environ, GITHUB_REF="refs/heads/main", GITHUB_REPOSITORY=REPO,
                                     GITHUB_SHA=COMMIT, BUILD_RUN_ID="42", RELEASE_CHANGES="example",
                                     GITHUB_STEP_SUMMARY=str(self.work / "summary")))
        self.enterContext(patch("release.app", return_value=APP))
        self.enterContext(patch("release.fetch_base", return_value=BASE))
        self.enterContext(patch("release.verify"))
        self.enterContext(patch("release.tag_commit", return_value=COMMIT))
        self.api = self.enterContext(patch("release.api", side_effect=[json.dumps(RUN), BASE["tag"], COMMIT, BASE["tag"]]))
        self.calls = self.enterContext(patch("release.subprocess.run"))
        out = self.work / "artifact"
        out.mkdir()
        self.hap = out / hap.hap_name(APP["versionName"])
        with ZipFile(self.hap, "w") as z:
            z.writestr(hap.RAW + "runtime-manifest.json", json.dumps(hap.manifest()))
            for name in hap.ARCHIVES:
                z.writestr(hap.RAW + name, name)
        self.zip = out / hap.NATIVE
        with ZipFile(self.zip, "w") as z:
            z.writestr("libexample.so", "fixture")
        self.base = self.work / "base"
        self.base.mkdir()
        for path in (self.hap, self.zip):
            (self.base / path.name).write_bytes(path.read_bytes())
        selected = dict(plan.expand(set()), inputs={k: plan.digest(k) for k in plan.KNOWN})
        (self.base / "plan.json").write_text(json.dumps(selected))
        self.record = release.metadata(self.hap, self.zip, self.base, BASE, COMMIT, RUN["head_branch"])
        (out / "build.json").write_text(json.dumps(self.record))
        assets = [dict(name=p.name, size=p.stat().st_size, digest="sha256:" + hap.sha(p))
                  for p in (self.hap, self.zip)]
        result = dict(isDraft=True, targetCommitish=COMMIT, assets=assets, url="draft")
        self.enterContext(patch("release.output", return_value=json.dumps(result)))

    def test_only_drafts_from_selected_attempt_with_two_verified_assets(self):
        release.draft(self.work)
        download, create = (call.args[0] for call in self.calls.call_args_list if call.args[0][0] == "gh")
        self.assertIn("--verify-tag", create)
        self.assertIn("hap-42-2", download)
        self.assertEqual(create[:5], ["gh", "release", "create", "v0.2.3.6", "--draft"])
        self.assertEqual(create[create.index("--target") + 1], COMMIT)
        self.assertEqual(create[-2:], [self.hap, self.zip])
        notes = (self.work / "notes.md").read_text()
        for path in (self.hap, self.zip):
            self.assertIn(hap.sha(path), notes)

    def test_changed_input_fingerprint_stops_draft(self):
        self.record["inputFingerprints"]["archives"]["npm.tar.gz"] = "0" * 64
        (self.work / "artifact/build.json").write_text(json.dumps(self.record))
        with self.assertRaisesRegex(SystemExit, "modified artifact"):
            release.draft(self.work)

    def test_modified_hap_stops_before_creation(self):
        with ZipFile(self.hap, "a") as z:
            z.writestr("extra", "changed")
        with self.assertRaisesRegex(SystemExit, "modified artifact"):
            release.draft(self.work)
        self.assertFalse(any(c.args[0][:3] == ["gh", "release", "create"] for c in self.calls.call_args_list))

    def test_unplanned_library_changes_are_rejected(self):
        with ZipFile(self.zip, "w") as z:
            z.writestr("libexample.so", "different")
        with self.assertRaisesRegex(SystemExit, "Unplanned library"):
            release.draft(self.work)

    def test_unplanned_runtime_changes_are_rejected(self):
        with ZipFile(self.hap, "w") as z:
            z.writestr(hap.RAW + "runtime-manifest.json", json.dumps(hap.manifest()))
            for name in hap.ARCHIVES:
                z.writestr(hap.RAW + name, "unexpected" if name == "npm.tar.gz" else name)
        with self.assertRaisesRegex(SystemExit, "Unplanned runtime"):
            release.draft(self.work)

    def test_existing_release_stops_before_download(self):
        self.api.side_effect = [json.dumps(RUN), RUN["head_branch"]]
        with self.assertRaisesRegex(SystemExit, "already exists"):
            release.draft(self.work)
        self.assertFalse(any(c.args[0][0] == "gh" for c in self.calls.call_args_list))

    def test_preview_cannot_create_a_draft(self):
        self.api.side_effect = [json.dumps(dict(RUN, head_branch="main", event="workflow_dispatch"))]
        with self.assertRaisesRegex(SystemExit, "version-tag"):
            release.draft(self.work)
        self.calls.assert_not_called()


if __name__ == "__main__":
    unittest.main()

"""Offline regression tests for the two GitHub Actions workflows (Python 3.11+)."""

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
import release
import plan

REPO = "example/pocket"
COMMIT = "a" * 40
RUN = dict(path=".github/workflows/build-hap.yml", event="push", head_repository={"full_name": REPO},
           head_branch="v0.2.3.6", head_sha=COMMIT, status="completed", conclusion="success", run_attempt=2)
BASE = dict(tag="v0.2.3.5", versionCode=30)
APP = dict(versionName="0.2.3.6", versionCode=31, bundleName="example.app")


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
            finally:
                os.chdir(before)

    def test_select_only_affected_outputs(self):
        for path, targets in {
            "entry/src/main/ets/pages/Index.ets": set(),
            "scripts/ci/runner.sh": set(),
            "native/iec/README.md": set(),
            "native/iec/scripts/optional/openssh/patch.py": {"openssh"},
            "native/iec/scripts/optional/build_linuxuser.sh": {"linuxuser"},
            "native/iec/scripts/optional/build_vim.sh": {"vim"},
            "native/iec/scripts/optional/build_python.sh": {"python"},
            "native/iec/scripts/lib/node-version.sh": {"node", "addons", "engine", "wasm_node", "bridge", "npm"},
            "native/iec/exec/exec_server.cpp": {"server"},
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
        (self.base / "plan.json").write_text(json.dumps(plan.expand(set())))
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

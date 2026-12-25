"""Offline regression tests for the two GitHub Actions workflows (Python 3.11+)."""

import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/ci"))
import hap
import release

REPO = "example/pocket"
COMMIT = "a" * 40
RUN = dict(path=".github/workflows/build-hap.yml", event="push", head_repository={"full_name": REPO},
           head_branch="main", head_sha=COMMIT, status="completed", conclusion="success", run_attempt=2)
BASE = dict(tag="v0.2.3.5", versionCode=30)
APP = dict(versionName="0.2.3.6", versionCode=31, bundleName="example.app")


class Safeguards(unittest.TestCase):
    def test_run_must_be_a_successful_same_repo_main_build_at_head(self):
        release.validate_run(RUN, REPO, COMMIT)
        for key, value in dict(path="other.yml", head_repository={"full_name": "fork/pocket"},
                               head_sha="b" * 40, status="queued", conclusion="failure",
                               head_branch="test", event="pull_request").items():
            with self.subTest(key=key), self.assertRaises(SystemExit):
                release.validate_run(dict(RUN, **{key: value}), REPO, COMMIT)

    def test_version_must_increase_both_fields(self):
        release.check_version(APP, BASE)
        release.check_version(dict(APP, versionName="0.2.3.10"), BASE)
        for config in (dict(APP, versionName="0.2.3.5"), dict(APP, versionCode=30)):
            with self.assertRaises(SystemExit):
                release.check_version(config, BASE)

    @patch("release.subprocess.run")
    @patch("release.output")
    def test_native_changes_require_new_binaries(self, output, run):
        output.return_value = "scripts/ci/build-hap.sh\nnative/iec/README.md"
        release.check_source(BASE["tag"])
        for path in ("native/iec/exec/shim.c", "scripts/pack-native.sh", "scripts/rg/build-ripgrep.sh"):
            output.return_value = path
            with self.subTest(path=path), self.assertRaises(SystemExit):
                release.check_source(BASE["tag"])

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
        self.enterContext(patch("release.api", side_effect=[json.dumps(RUN), BASE["tag"], COMMIT, BASE["tag"]]))
        self.calls = self.enterContext(patch("release.subprocess.run"))
        out = self.work / "artifact"
        out.mkdir()
        self.hap = out / hap.hap_name(APP["versionName"])
        self.hap.write_bytes(b"example")
        (out / "build.json").write_text(json.dumps(release.metadata(self.hap, BASE)))
        self.zip = self.work / "base" / hap.NATIVE
        self.zip.parent.mkdir()
        with ZipFile(self.zip, "w") as z:
            z.writestr("libexample.so", "fixture")
        assets = [dict(name=p.name, size=p.stat().st_size, digest="sha256:" + hap.sha(p))
                  for p in (self.hap, self.zip)]
        result = dict(isDraft=True, targetCommitish=COMMIT, assets=assets, url="draft")
        self.enterContext(patch("release.output", side_effect=["", json.dumps(result)]))

    def test_only_drafts_from_selected_attempt_with_two_verified_assets(self):
        release.draft(self.work)
        download, create = (call.args[0] for call in self.calls.call_args_list)
        self.assertIn("hap-42-2", download)
        self.assertEqual(create[:5], ["gh", "release", "create", "v0.2.3.6", "--draft"])
        self.assertEqual(create[create.index("--target") + 1], COMMIT)
        self.assertEqual(create[-2:], [self.hap, self.zip])
        notes = (self.work / "notes.md").read_text()
        for path in (self.hap, self.zip):
            self.assertIn(hap.sha(path), notes)

    def test_modified_hap_stops_before_creation(self):
        self.hap.write_bytes(b"changed")
        with self.assertRaisesRegex(SystemExit, "modified artifact"):
            release.draft(self.work)
        self.assertEqual(self.calls.call_count, 1)

    def test_existing_tag_stops_before_download(self):
        with patch("release.output", return_value="v0.2.3.6"), self.assertRaisesRegex(SystemExit, "already exists"):
            release.draft(self.work)
        self.calls.assert_not_called()


if __name__ == "__main__":
    unittest.main()

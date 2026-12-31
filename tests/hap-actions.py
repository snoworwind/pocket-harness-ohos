"""Offline regression tests for the two GitHub Actions workflows (Python 3.11+)."""

from contextlib import chdir
import base64
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/ci"))
import hap
import download_sdk
import release
import plan
import inventory
import engine
import runtime

CATALOG = {k: sorted(names) for k, names in plan.LIBS.items()}
ENGINE_LOCK = (Path(__file__).resolve().parents[1] / engine.LOCK).read_text()
OFFICE = {"libdshoffice.so", "libsofficeapp.so", "libpdfiumlo.so"}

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
    def test_upload_must_be_unique_current_and_bound_to_commit(self):
        artifact = dict(name="hap-42-2", expired=False, id=21, size_in_bytes=42,
                        digest="sha256:" + "a" * 64, workflow_run=dict(id=42, head_sha=COMMIT))
        def lookup(items):
            with patch("release.api", return_value=json.dumps(dict(total_count=len(items), artifacts=items))) as api:
                result = release.build_artifact("42", 2, COMMIT)
                api.assert_called_once_with("actions/runs/42/artifacts?name=hap-42-2")
                return result
        self.assertEqual(lookup([artifact]), dict(id=21, size=42, digest=artifact["digest"]))
        for items in ([], [artifact, artifact], [dict(artifact, expired=True)], [dict(artifact, digest=None)],
                      [dict(artifact, name="hap-42-1")], [dict(artifact, workflow_run=dict(id=41, head_sha=COMMIT))],
                      [dict(artifact, workflow_run=dict(id=42, head_sha="b" * 40))]):
            with self.subTest(items=items), self.assertRaises(SystemExit):
                lookup(items)

    def test_archive_is_verified_before_unpacking(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        out = root / "out"
        expected = {"example.hap", hap.NATIVE, "build.json"}
        def download(argv, stdout, check):
            self.assertEqual(argv, ["gh", "api", "repos/example/pocket/actions/artifacts/21/zip"])
            stdout.write(archive.getvalue())
        self.enterContext(patch.dict(os.environ, GITHUB_REPOSITORY=REPO))
        self.enterContext(patch("release.subprocess.run", side_effect=download))
        for bad in ("corrupt", "duplicate", "empty", "symlink", "extra", None):
            archive = io.BytesIO()
            with ZipFile(archive, "w") as z:
                for name in expected:
                    item = ZipInfo(name)
                    if bad == "symlink" and name == "build.json":
                        item.external_attr = (stat.S_IFLNK | 0o777) << 16
                    z.writestr(item, b"" if bad == "empty" else b"ok")
                if bad == "duplicate":
                    with self.assertWarns(UserWarning):
                        z.writestr("build.json", b"duplicate")
                if bad == "extra":
                    z.writestr("../extra", b"extra")
            digest = hashlib.sha256(archive.getvalue() if bad != "corrupt" else b"other").hexdigest()
            record = dict(id=21, size=len(archive.getvalue()), digest="sha256:" + digest)
            if bad:
                with self.subTest(bad=bad), self.assertRaises(SystemExit):
                    release.download_artifact(record, out, expected)
                self.assertFalse(out.exists())
            else:
                release.download_artifact(record, out, expected)
                self.assertEqual({p.name for p in out.iterdir()}, expected)

    def test_run_must_be_a_successful_same_repo_tag_build(self):
        release.validate_run(RUN, REPO, COMMIT, "v0.2.3.6")
        for key, value in dict(path="other.yml", head_repository={"full_name": "fork/pocket"},
                               head_sha="b" * 40, status="queued", conclusion="failure",
                               head_branch="main", event="pull_request", run_attempt=0).items():
            with self.subTest(key=key), self.assertRaises(SystemExit):
                release.validate_run(dict(RUN, **{key: value}), REPO, COMMIT, "v0.2.3.6")

    def test_version_must_increase_both_fields(self):
        release.check_version(APP, BASE)
        release.check_version(dict(APP, versionName="0.2.3.10"), BASE)
        for config in (dict(APP, versionName="0.2.3.5"), dict(APP, versionCode=30)):
            with self.assertRaises(SystemExit):
                release.check_version(config, BASE)

    def test_baseline_assets_must_be_complete_unique_and_immutable(self):
        items = [dict(name=n, id=i, state="uploaded", size=45, digest="sha256:" + "a" * 64)
                 for i, n in enumerate([hap.hap_name("0.2.3.5"), hap.NATIVE], start=1)]
        record = dict(tag_name=BASE["tag"], id=8, assets=items, draft=False, prerelease=False)
        original = release.baseline_identity(record)
        for invalid in (items[:1], items + items, [items[0], dict(items[1], state="new")],
                        [items[0], dict(items[1], size=0)], [items[0], dict(items[1], digest=None)]):
            with self.subTest(assets=invalid), self.assertRaisesRegex(SystemExit, "complete Release asset"):
                release.baseline_identity(dict(record, assets=invalid))
        items[0]["id"] += 10
        self.assertNotEqual(original, release.baseline_identity(record))

    def test_baseline_tag_must_still_point_at_checkout(self):
        with patch("release.baseline_identity", return_value={"tag": BASE["tag"]}), \
                patch("release.tag_commit", return_value=COMMIT), patch("release.api", side_effect=["{}", "b"*40]):
            with self.assertRaisesRegex(SystemExit, "Baseline tag moved"):
                release.current_baseline()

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
                Path("scripts/ci").mkdir()
                Path(plan.CATALOG).write_text(json.dumps(CATALOG))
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

    def test_shim_consumers_track_the_build_recipe(self):
        scripts = Path("native/iec/scripts/optional")
        linked = {path.stem.removeprefix("build_") for path in scripts.glob("build_*.sh")
                  if "build/extra-cmds" in path.read_text()}
        self.assertEqual(linked, plan.EXTRA_SHIM_USERS)
        self.assertEqual(plan.affected(["native/iec/scripts/build_extra_commands.sh"]),
                         linked | {"extra_commands"})
        self.assertEqual(plan.affected(["native/iec/scripts/optional/cmd_nc.c"]), {"extra_commands"})

    def test_zstd_directly_links_zlib(self):
        self.assertEqual(plan.expand({"zlib"})["steps"].count("zlib"), 1)
        self.assertIn("zstd", plan.expand({"zlib"})["components"])
        self.assertIn("zlib", plan.PREREQS["zstd"])
        self.assertNotIn("zstd", plan.expand({"xz"})["components"])

    def test_addon_source_checkout_rejects_stale_and_modified_trees(self):
        source = Path("scripts/build-all-native-linux.sh").read_text()
        function = source[source.index("clone_or_pin_repo() {"):source.index("engine_version() {")]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "upstream"
            subprocess.run(["git", "init", "-q", repo], check=True)
            def commit(content):
                (repo / "source").write_text(content)
                subprocess.run(["git", "add", "source"], cwd=repo, check=True)
                subprocess.run(["git", "-c", "user.email=test@example.org", "-c", "user.name=CI",
                                "commit", "-qm", content], cwd=repo, check=True)
                return release.output("git", "-C", repo, "rev-parse", "HEAD")
            def checkout(ref):
                cmd = 'set -eu\ndie() { exit 2; }\n' + function + '\nclone_or_pin_repo "$1" checkout "$2" source'
                return subprocess.run(["bash", "-c", cmd, "test", str(repo), ref], cwd=root,
                                      capture_output=True).returncode
            first = commit("first")
            second = commit("second")
            self.assertEqual(checkout(first), 0)
            self.assertEqual(checkout(first), 0)
            self.assertNotEqual(checkout(second), 0)
            (root / "checkout/source").write_text("modified")
            self.assertNotEqual(checkout(first), 0)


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
        self.commit({plan.CATALOG: json.dumps(CATALOG), self.native: "old C", self.runtime: "old JS", self.openssl: "CFLAGS=-O2",
                     self.env: "IEC_OPENSSL_VER=1\nIEC_ZLIB_VER=1\n", self.flags: "CFLAGS=-Os",
                     "scripts/ci/sdk.json": json.dumps(hap.TOOLCHAIN)})
        self.git("tag", BASE["tag"])
        self.names = set(plan.OWNERS) | OFFICE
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

    def test_pillow_recipe_does_not_rebuild_ncurses_consumers(self):
        path = "native/iec/scripts/optional/build_python.sh"
        recipe = ("TIC_BIN=tic\nif [[ ${1:-} != --ncurses-only ]]; then  # CI selection\n"
                  "build_pillow_deps\nfi  # CI selection\nbuild_ncurses\n"
                  "if [[ ${1:-} == --ncurses-only ]]; then exit 0; fi  # CI selection\n")
        self.commit({path: recipe})
        self.git("tag", "python-base")
        self.commit({path: recipe.replace("build_pillow_deps", "refresh_pillow_deps")})
        self.assertEqual(plan.plan("python-base")["components"], ["python"])
        self.commit({path: recipe.replace("build_ncurses", "refresh_ncurses")})
        self.assertEqual(set(plan.plan("python-base")["components"]), {"python", "vim", "less"})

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

    def test_go_patch_changes_only_go_commands(self):
        self.commit({"native/iec/scripts/optional/go-ohos/openharmony.patch": "patch"})
        self.assertEqual(set(plan.plan(BASE["tag"])["components"]), {"gh", "gitlfs", "shfmt", "yq"})

    def test_go_stages_and_destination_are_not_shared_flags(self):
        path = "scripts/build-all-native-linux.sh"
        recipe = ('  export GO_OHOS="/go"\n  export PATH="/bin"\n'
                  'step_go_ohos() {\n  fetch\n}\nstep_go_tools() {\n  build\n}\n')
        self.commit({path: recipe})
        self.git("tag", "go-base")
        for old, new in [('  export PATH', '  export GO_OHOS_DEST="$GO_OHOS"\n  export PATH'),
                         ('  fetch', '  verify'), ('  build', '  verify && build')]:
            with self.subTest(change=new):
                self.commit({path: recipe.replace(old, new)})
                self.assertEqual(set(plan.plan("go-base")["components"]), {"gh", "gitlfs", "shfmt", "yq"})
        self.commit({path: recipe.replace('/bin', '/other/bin')})
        self.assertEqual(set(plan.plan("go-base")["components"]), plan.ALL_BUILDS)

    def test_only_transport_retry_policy_can_change_without_recompiling(self):
        path = "native/iec/scripts/lib/common.sh"
        old = "curl -fL --retry 3 --connect-timeout 20\niec_verify_sha256 old\n"
        self.commit({path: old})
        self.git("tag", "before-retry")
        self.commit({path: old.replace("--retry 3", "--retry 3 --retry-all-errors")})
        self.assertEqual(plan.plan("before-retry")["steps"], [])
        self.commit({path: old.replace("old", "new")})
        self.assertIn("zstd", plan.plan("before-retry")["components"])

    def test_python_provisions_rust_without_rebuilding_other_components(self):
        path = "scripts/ci/build-parts.sh"
        recipe = (Path(__file__).resolve().parents[1] / path).read_text()
        guard = "  if any rg bat python; then step_rust_toolchain; fi"
        self.assertIn(guard, recipe)
        self.commit({path: recipe.replace(guard, guard.replace(" bat python", " bat"))})
        self.git("tag", "before-python-rust")
        self.commit({path: recipe})
        self.assertEqual(plan.plan("before-python-rust")["components"], ["python"])

    def test_only_downloads_staging_dir_creation_is_ignored(self):
        path = "scripts/ci/build-parts.sh"
        old = 'mkdir -p "$NATIVE_ROOT" "$har/libs/arm64-v8a"\nrun_build old\n'
        self.commit({path: old})
        self.git("tag", "before-downloads-dir")
        self.commit({path: old.replace('"$NATIVE_ROOT" "$har/libs/arm64-v8a"',
                                       '"$NATIVE_ROOT" "$NATIVE_ROOT/downloads" "$har/libs/arm64-v8a"')})
        self.assertEqual(plan.plan("before-downloads-dir")["steps"], [])
        self.commit({path: old.replace("old", "new")})
        self.assertEqual(set(plan.plan("before-downloads-dir")["components"]), plan.ALL_BUILDS)

    def test_scoped_engine_steps_and_shared_packer(self):
        pack = "scripts/pack-native.sh"
        recipe = "if pack_part engine; then  # CI selection\n  old\nfi  # CI selection\ncommon\n"
        self.commit({pack: recipe})
        self.git("tag", "old-pack")
        self.commit({pack: recipe.replace("old", "new")})
        self.assertEqual(plan.plan("old-pack")["components"], ["engine"])
        self.commit({pack: recipe.replace("common", "changed")})
        self.assertEqual(set(plan.plan("old-pack")["components"]), set(plan.RUNTIMES) | {"manifest"})

    def test_only_harmony_sdk_deployment_tracking_is_ignored(self):
        path = ".github/workflows/build-hap.yml"
        original = "jobs:\n  build:\n    environment: harmony-sdk\n    runs-on: linux\n    steps:\n      - run: build\n"
        expanded = original.replace("environment: harmony-sdk", "environment:\n      name: harmony-sdk")
        disabled = expanded.replace("    runs-on:", "      deployment: false\n    runs-on:")
        self.commit({path: original})
        self.git("tag", "workflow-base")
        for workflow in (expanded, disabled, disabled.replace("false", "true")):
            self.commit({path: workflow})
            self.assertEqual(plan.plan("workflow-base")["components"], [])
        for workflow in (disabled.replace("harmony-sdk", "another-sdk"),
                         disabled.replace("deployment: false", "deployment: dynamic"),
                         disabled.replace("deployment: false", "deployment: false\n      url: example"),
                         disabled.replace("linux", "other-runner"),
                         disabled.replace("run: build", "run: other-build")):
            self.commit({path: workflow})
            self.assertEqual(set(plan.plan("workflow-base")["components"]), plan.ALL_BUILDS)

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
        self.commit({plan.MANIFEST: json.dumps({"commands": [
            {"name": "unknown", "library": "libunknown.so", "entry": "main"}]})})
        with self.assertRaisesRegex(SystemExit, "libunknown.so"):
            plan.plan(BASE["tag"])

    def test_npm_packaging_and_protocol(self):
        self.check({"native/iec/scripts/optional/build_node.sh": "pack_npm",
                    "native/iec/exec/exec_ncp_protocol.h": "payload"},
                   ["node", "npm", "server", "ncploader"],
                   ["libnode.so", "libiec_server.so", "libncploader.so"], ["npm.tar.gz"])

    def test_catalog_addition_forces_a_build_without_other_source_changes(self):
        self.commit({plan.CATALOG: json.dumps(dict(CATALOG, demo=["libdemo.so"]))})
        selected = plan.plan(BASE["tag"])
        self.assertEqual(selected["libraries"], ["libdemo.so"])
        self.assertEqual(selected["steps"], ["demo"])
        self.assertEqual(selected["delta"]["added"], ["libdemo.so"])

    def test_engine_lock_changes_propagate_only_to_consumers(self):
        data = json.loads(ENGINE_LOCK)
        packages = data["packages"]
        version = packages["node_modules/@deepseek-ai/dsh"]["version"]
        self.commit({engine.LOCK: ENGINE_LOCK, "scripts/pack-native.sh": f'ENGINE_VERSION="{version}"\n'})
        self.git("tag", "locked")
        packages["node_modules/node-pty"]["integrity"] = "sha512-" + "A" * 86 + "=="
        self.commit({engine.LOCK: json.dumps(data)})
        self.assertEqual(plan.plan("locked")["components"], ["addons", "engine"])
        self.git("tag", "new-addons")
        self.commit({engine.SHIP: "new-package/index.js\n"})
        self.assertEqual(plan.plan("new-addons")["components"], ["engine"])
        self.commit({"scripts/pack-native.sh": 'ENGINE_VERSION="unmatched"\n'})
        with self.assertRaisesRegex(SystemExit, "installation lock|Update scripts/engine-install-lock"):
            plan.plan("locked")

    def test_deleted_command_uses_its_own_baseline_catalog(self):
        old = dict(CATALOG, retired=["libretired.so"])
        recipe = "native/iec/scripts/optional/build_retired.sh"
        self.commit({plan.CATALOG: json.dumps(old), recipe: "old",
                     plan.MANIFEST: json.dumps({"commands": [
                         {"name": "retired", "library": "libretired.so", "entry": "main"}]})})
        self.git("tag", "old")
        self.commit({plan.CATALOG: json.dumps(CATALOG), recipe: None,
                     plan.MANIFEST: json.dumps({"commands": []})})
        selected = plan.plan("old")
        self.assertEqual(selected["delta"]["removed"], ["libretired.so"])
        self.assertEqual(selected["steps"], ["manifest"])
        self.assertNotIn("libretired.so", selected["target"])

    def test_catalog_rename_rebuilds_the_new_file(self):
        self.commit({plan.CATALOG: json.dumps(dict(CATALOG, demo=["libdemo.so"]))})
        self.git("tag", "old")
        self.commit({plan.CATALOG: json.dumps(dict(CATALOG, demo=["libdemo-v2.so"]))})
        selected = plan.plan("old")
        self.assertEqual(selected["delta"]["renamed"], {"libdemo.so": "libdemo-v2.so"})
        self.assertEqual(selected["libraries"], ["libdemo-v2.so"])
        self.assertNotIn("libdemo.so", selected["target"])

    def test_command_merge_is_not_a_one_to_one_rename(self):
        changes = inventory.classify({"liba.so": "a", "libb.so": "b"}, {"libboth.so": "a"},
                                     {"libboth.so"}, {"a": "liba.so", "b": "libb.so"},
                                     {"a": "libboth.so", "b": "libboth.so"})
        self.assertEqual(changes["renamed"], {})
        self.assertEqual(changes["removed"], ["liba.so", "libb.so"])

    def test_duplicate_or_unsafe_library_names(self):
        for name in ("../libunsafe.so", "libnode.so", "file.a", "libx*.so"):
            with self.subTest(name=name), self.assertRaises(SystemExit):
                inventory.catalog(json.dumps(dict(CATALOG, demo=[name])))

    def test_unknown_files_abort_even_with_known_changes(self):
        for path in ("native/iec/new/feature.c", "native/iec/tools/unknown.py",
                     "scripts/ci/build-new.sh", "scripts/new-recipe.py", "entry/src/main/cpp/new.cpp",
                     (hap.RUNTIME / "new/pack.js").as_posix()):
            with self.subTest(path=path), self.assertRaisesRegex(SystemExit, path):
                plan.affected([self.native, path])
        self.commit({self.native: "new C", "native/iec/new/feature.c": "new file"})
        with self.assertRaisesRegex(SystemExit, "native/iec/new/feature.c"):
            plan.plan(BASE["tag"])


class EngineInventory(unittest.TestCase):
    def setUp(self):
        self.files = dict.fromkeys(engine.REQUIRED, b"content")
        self.files[engine.ROOT_META] = b'{"version":"1"}'
        self.files[engine.DSH_META] = b'{"name":"@deepseek-ai/dsh","version":"1"}'
        self.files.update(dict.fromkeys(engine.ADDONS, b"\x7fELF\x02\x01" + b"\0" * 10 + b"\x03\0\xb7\0"))

    def inspect(self, version="1", extra=()):
        sums = "".join(hashlib.sha256(data).hexdigest() + "  ./" + name + "\n"
                       for name, data in self.files.items()).encode()
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode="w") as tar:
            for name, data in [("ENGINE-MANIFEST.sha256", sums), *self.files.items(), *extra]:
                item = tarfile.TarInfo("./" + name)
                item.size = len(data)
                tar.addfile(item, io.BytesIO(data))
        stream.seek(0)
        with tarfile.open(fileobj=stream, mode="r|") as tar:
            return engine.inspect_tree(tar, version)

    def test_inner_manifest_and_package_versions(self):
        self.inspect()
        with self.assertRaisesRegex(SystemExit, "version mismatch"):
            self.inspect("2")
        with self.assertRaisesRegex(SystemExit, "inventory mismatch"):
            self.inspect(extra=[("extra.js", b"x")])
        for name in ("../escape", "package.json", "/absolute"):
            with self.subTest(name=name), self.assertRaisesRegex(SystemExit, "Invalid DSH member"):
                self.inspect(extra=[(name, b"x")])

    def test_duplicate_addon_paths_must_hold_identical_ohos_builds(self):
        for name in engine.ADDONS:
            if "musl/" in name:
                original = self.files[name]
                self.files[name] += b"stale"
                with self.subTest(name=name), self.assertRaisesRegex(SystemExit, "Inconsistent DSH addon"):
                    self.inspect()
                self.files[name] = original

    def test_pnpm_pin_cannot_be_replaced_by_a_local_checksum(self):
        source = Path(engine.PINS).read_text()
        pins = engine.tool_versions(source)
        with self.assertRaisesRegex(SystemExit, "Invalid PNPM_SHA256"):
            engine.tool_versions(source.replace(pins["PNPM_SHA256"], "missing"))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "pnpm.tgz"
            path.write_bytes(b"wrong tarball")
            Path(str(path) + ".sha256").write_text(hap.sha(path) + "  pnpm.tgz\n")
            cmd = ["bash", "-c", 'source scripts/engine-versions.sh && verify_pnpm "$1"', "test", path]
            env = {k: v for k, v in os.environ.items() if k != "PNPM_SHA256"}
            self.assertNotEqual(subprocess.run(cmd, env=env, capture_output=True).returncode, 0)
            env["PNPM_SHA256"] = hap.sha(path)
            subprocess.run(cmd, env=env, check=True, capture_output=True)

    def test_missing_entry_and_wrong_or_stale_addons(self):
        name = next(iter(engine.ADDONS))
        good = self.files[name]
        self.files[name] = b"not an ARM64 module"
        with self.assertRaisesRegex(SystemExit, "ARM64"):
            self.inspect()
        del self.files[name]
        with self.assertRaisesRegex(SystemExit, "addon set"):
            self.inspect()
        self.files[name] = self.files["stale.node"] = good
        with self.assertRaisesRegex(SystemExit, "addon set"):
            self.inspect()
        del self.files["stale.node"], self.files["node_modules/@deepseek-ai/dsh/lib/bin.js"]
        with self.assertRaisesRegex(SystemExit, "Missing DSH files"):
            self.inspect()

    def test_reuse_is_checked_separately_for_each_group(self):
        before = self.inspect()
        for name, group in (("libreoffice/program/sofficerc", "office"), (next(iter(engine.ADDONS)), "addons")):
            after = {**before, name: "different"}
            with self.assertRaisesRegex(SystemExit, "Unplanned DSH"):
                engine.check_reuse(before, after, ["engine"])
            engine.check_reuse(before, after, ["engine", group])

    def test_install_lock_source_and_integrity(self):
        data = json.loads(ENGINE_LOCK)
        package = data["packages"]["node_modules/@deepseek-ai/dsh"]
        for key in ("integrity", "resolved"):
            with patch.dict(package, {key: "invalid"}), self.assertRaisesRegex(SystemExit, "SHA-512"):
                engine.validate_lock(data, package["version"])

    def test_kit_override_is_restored_without_shadowing_the_ohos_patch(self):
        data = json.loads(ENGINE_LOCK)
        version = data["packages"][""]["dependencies"]["@deepseek-ai/dsh"]
        kit = engine.tool_versions(Path(engine.PINS).read_text())["LO_KIT_VER"]
        name = "@deepseek-ai/libreoffice-kit"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine.prepare(root, version, kit)
            self.assertEqual(json.loads((root / "package.json").read_bytes())["overrides"][name], kit)
            self.assertEqual(json.loads((root / "package-lock.json").read_bytes()), data)
            data["packages"][f"node_modules/@deepseek-ai/dsh-office-kit/node_modules/{name}"] = \
                data["packages"][f"node_modules/{name}"]
            nested = root / "nested.json"
            nested.write_text(json.dumps(data))
            with patch.object(engine, "LOCK", str(nested)), self.assertRaisesRegex(SystemExit, "Nested LibreOffice"):
                engine.prepare(root, version, kit)

    def test_published_lock_and_ship_list_are_independent_of_internal_checksums(self):
        published = json.loads(ENGINE_LOCK)
        pins = json.loads(Path("scripts/security-deps.json").read_bytes())
        for name in engine.PATCHED:
            value = published["packages"]["node_modules/" + name]
            value["version"] = pins[name]["version"]
            value["integrity"] = "sha512-" + base64.b64encode(bytes.fromhex(pins[name]["sha512"])).decode()
        version = published["packages"][""]["dependencies"]["@deepseek-ai/dsh"]
        with self.assertRaisesRegex(SystemExit, "Files missing"):
            engine.check_distribution({}, {"package-lock.json": published}, version)
        for name in ("tar", "node-pty", "@modelcontextprotocol/client"):
            with self.subTest(name=name), patch.dict(published["packages"]["node_modules/" + name],
                                                    integrity="wrong"), self.assertRaisesRegex(SystemExit, name):
                engine.check_distribution({}, {"package-lock.json": published}, version)

    def test_stale_file_in_a_valid_package_is_rejected(self):
        files = dict.fromkeys(("node_modules/" + n for n in Path(engine.SHIP).read_text().splitlines() if n), "ok")
        engine.check_files(files)
        files["node_modules/@deepseek-ai/dsh/lib/old-bundle.js"] = "unexpected"
        with self.assertRaisesRegex(SystemExit, "Unexpected files.*old-bundle"):
            engine.check_files(files)

    def test_empty_required_file_fails_even_with_recomputed_checksums(self):
        self.files["harmony/node-preload.mjs"] = b""
        with self.assertRaisesRegex(SystemExit, "Empty DSH entry"):
            self.inspect()

    def test_hidden_shared_object_fails_even_when_in_inventory(self):
        self.files["node_modules/custom/libold.so.2"] = b"ELF"
        with self.assertRaisesRegex(SystemExit, "Unexpected binary"):
            self.inspect()

    def test_nested_security_patches_need_the_correct_version_and_both_entry_points(self):
        pins = json.loads(Path("scripts/security-deps.json").read_bytes())
        for root in ("npm", "node_modules/pnpm/dist"):
            packages = runtime.patched_packages(root)
            metadata = {path: dict(name=name, version=pins[name]["version"], main="index.js",
                                   exports={".": {"import": "./index.mjs", "require": "./index.js"}})
                        for path, name in packages.items()}
            files = {path.removesuffix("package.json") + entry
                     for path in packages for entry in ("index.js", "index.mjs")}
            runtime.check_patches(packages, metadata, files)
            nested = next(path for path in packages if "balanced-match" in path)
            with patch.dict(metadata[nested], version="old"), self.assertRaisesRegex(SystemExit, "stale patched"):
                runtime.check_patches(packages, metadata, files)
            files.remove(nested.removesuffix("package.json") + "index.mjs")
            with self.assertRaisesRegex(SystemExit, "index.mjs"):
                runtime.check_patches(packages, metadata, files)


class RuntimeArchives(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))

    @staticmethod
    def archive(entries):
        buf = io.BytesIO()
        with tarfile.open(fileobj=buf, mode="w") as tar:
            for path, value in entries:
                item = tarfile.TarInfo(path)
                if isinstance(value, str):
                    item.type, item.linkname = tarfile.SYMTYPE, value
                    tar.addfile(item)
                else:
                    item.size = len(value)
                    tar.addfile(item, io.BytesIO(value))
        return buf.getvalue()

    def test_only_the_expected_python_link_is_accepted(self):
        path = self.root / "python-stdlib.tar"
        data = [(n, b"test") for n in runtime.ENTRIES[path.name]]
        data.append(("python/lib/python3.12/site-packages/pip/_vendor/distlib/t64-arm.exe", b"template"))
        link = (runtime.PYTHON_LINK, "../python/lib/python3.12")
        with patch("runtime.ENTRIES", {path.name: runtime.ENTRIES[path.name]}):
            path.write_bytes(self.archive([*data, link]))
            runtime.inspect_runtime(self.root, None)
            with self.assertRaisesRegex(SystemExit, "pocket_wasm"):
                runtime.inspect_runtime(self.root, None, {"wasm"})
            for entries in (data, [*data, (link[0], "../wrong")], [*data, link, ("other", "/tmp")],
                            [*data, link, ("python/stale.so.3", b"elf")], [*data, link, ("python/stale.node", b"elf")],
                            [*data, link, ("python/other/t64-arm.exe", b"unexpected")],
                            [*data, link, (link[0] + "/child", b"x")]):
                with self.subTest(entries=entries), self.assertRaises(SystemExit):
                    path.write_bytes(self.archive(entries))
                    runtime.inspect_runtime(self.root, None)

    def test_runtime_scripts_and_concurrent_archives_cannot_overwrite_each_other(self):
        name = "wasm-bridge.tar.zst"
        path = self.root / name
        entries = [(n, b"x") for n in runtime.ENTRIES[name]]
        with patch("runtime.ENTRIES", {name: runtime.ENTRIES[name]}):
            path.write_bytes(gzip.compress(self.archive(entries)))
            with self.assertRaisesRegex(SystemExit, "overwrite launcher"):
                runtime.inspect_runtime(self.root, lambda *_: None, {"wasm-component"})
            for extra in ("bin/wasm-cc", "npm/package.json", "python/extra", "engine/package.json",
                          "harmony/node-preload.mjs"):
                path.write_bytes(gzip.compress(self.archive([*entries, (extra, b"x")])))
                with self.subTest(extra=extra), self.assertRaisesRegex(SystemExit, "Unexpected path"):
                    runtime.inspect_runtime(self.root, lambda *_: None)

    def test_trailing_archive_and_short_tar_are_not_hidden_by_readahead(self):
        path = self.root / "npm.tar.gz"
        first = self.archive([("npm/package.json", b"{}")])
        for malformed in (first[:1536], first + self.archive([("extra", b"trailing")])):
            path.write_bytes(gzip.compress(malformed))
            with self.assertRaisesRegex(SystemExit, "tar end"), runtime.read_tree(path) as tree:
                list(tree)

    def test_entry_points_cannot_be_empty_or_masquerade_as_wasm(self):
        for name, required in runtime.ENTRIES.items():
            path = self.root / name
            if name == "python-stdlib.tar":
                continue
            entries = [(n, b"x") for n in sorted(required)]
            if name != "wasm-cc.tar.zst":
                entries[0] = (entries[0][0], b"")
            path.write_bytes(gzip.compress(self.archive(entries)))
            with self.subTest(name=name), patch("runtime.ENTRIES", {name: required}), \
                    self.assertRaisesRegex(SystemExit, "Missing or empty|Invalid LLVM"):
                runtime.inspect_runtime(self.root, lambda *_: None)


class NativeInventory(unittest.TestCase):
    def setUp(self):
        self.enterContext(chdir(self.enterContext(tempfile.TemporaryDirectory())))
        self.base = Path("base")
        self.base.mkdir()
        self.old = {"libold.so": "demo", "libgone.so": "obsolete", "libkeep.so": "keep"}
        self.current = {"libnew.so": "demo", "libadded.so": "extra", "libkeep.so": "keep"}
        for name in hap.HAR_LIBS | {"libarchive.so.13"}:
            self.old[name] = self.current[name] = "fixed"
        rebuilt = {"libnew.so", "libadded.so"}
        self.selected = dict(previous=self.old, target=self.current, libraries=sorted(rebuilt),
                             components=["demo", "extra", "manifest"], archives=[],
                             delta=inventory.classify(self.old, self.current, rebuilt))
        (self.base / "plan.json").write_text(json.dumps(self.selected))
        (hap.HAR / "libs" / hap.ABI).mkdir(parents=True)
        (hap.HAR / "build-profile.json5").write_text('{"buildOption":{"externalNativeOptions":{}}}')
        hap.RUNTIME.mkdir(parents=True)
        with ZipFile(self.base / hap.NATIVE, "w") as z:
            for n in self.old.keys() | OFFICE:
                z.writestr(n, b"previous" * 16)
            inventory.write_office_group(z, OFFICE)
        for name in rebuilt:
            (hap.HAR / "libs" / hap.ABI / name).write_bytes(b"new" * 32)
        for path, lib in ((self.base / "old.hap", "libold.so"), (Path("new.hap"), "libnew.so")):
            runtime = json.dumps({"commands": [{"name": "cmd", "library": lib, "entry": "main"}], "version": "test"})
            with ZipFile(path, "w") as z:
                z.writestr(hap.RAW + "runtime-manifest.json", runtime)
                for name in hap.ARCHIVES:
                    z.writestr(hap.RAW + name, name)
        Path(plan.MANIFEST).write_text(runtime)
        Path("root").mkdir()
        hap.merge(self.base, Path("root"))
        self.dest = Path(hap.NATIVE).resolve()

    def test_real_zip_mixed_changes(self):
        hap.build_zip(self.dest, self.base)
        with ZipFile(self.dest) as z:
            self.assertEqual(set(z.namelist()), self.current.keys() | OFFICE)
            self.assertEqual(z.read("libkeep.so"), b"previous" * 16)
            self.assertEqual(z.read("libnew.so"), b"new" * 32)
        delta = hap.changes(Path("new.hap"), self.dest, self.base)["delta"]
        self.assertEqual(delta["added"], ["libadded.so", "libnew.so"])
        self.assertEqual(delta["removed"], ["libgone.so", "libold.so"])
        self.assertEqual(delta["renamed"], {"libold.so": "libnew.so"})
        self.assertEqual(delta["modified"], [])

    def test_archive_rebuild_cannot_silently_change_launchers(self):
        self.selected.update(components=["engine"], archives=["official-engine.tar.gz"])
        (self.base / "plan.json").write_text(json.dumps(self.selected))
        hap.build_zip(self.dest, self.base)
        with self.assertRaisesRegex(SystemExit, "Unplanned launcher"):
            hap.changes(Path("new.hap"), self.dest, self.base)

    def test_stale_file_in_staging_is_rejected(self):
        (Path("entry/libs") / hap.ABI / "libgone.so").write_bytes(b"residue" * 16)
        with self.assertRaisesRegex(SystemExit, "unexpected.*libgone.so"):
            hap.build_zip(self.dest, self.base)

    def test_unregistered_compiler_output_is_rejected(self):
        (hap.HAR / "libs" / hap.ABI / "libsurprise.so").write_bytes(b"unexpected" * 16)
        Path("another-root").mkdir()
        with self.assertRaisesRegex(SystemExit, "Unregistered.*libsurprise.so"):
            hap.merge(self.base, Path("another-root"))

    def test_office_inventory_from_installation_survives_repack(self):
        program = Path("instdir/program")
        program.mkdir(parents=True)
        for name in (OFFICE - {"libdshoffice.so"}) | {"liboffice-extra.so.2"}:
            (program / name).write_bytes(b"office" * 20)
        (Path("entry/libs") / hap.ABI / "liboffice-extra.so.2").write_bytes(b"office" * 20)
        self.selected["components"].append("office")
        (self.base / "plan.json").write_text(json.dumps(self.selected))
        with patch.dict(os.environ, OFFICE_NATIVE_INSDIR="instdir"):
            hap.build_zip(self.dest, self.base)
        with ZipFile(self.dest) as z:
            self.assertEqual(inventory.office_group(z, self.current), OFFICE | {"liboffice-extra.so.2"})
        self.assertIn("liboffice-extra.so.2", hap.changes(Path("new.hap"), self.dest, self.base)["delta"]["added"])

    def test_office_changes_only_allowed_on_office_build(self):
        hap.build_zip(self.dest, self.base)
        with ZipFile(self.dest, "a") as z:
            z.writestr("liboffice-extra.so", b"office" * 20)
            inventory.write_office_group(z, OFFICE | {"liboffice-extra.so"})
        with self.assertRaisesRegex(SystemExit, "Unplanned LibreOffice"):
            hap.changes(Path("new.hap"), self.dest, self.base)
        self.selected["components"].append("office")
        (self.base / "plan.json").write_text(json.dumps(self.selected))
        self.assertIn("liboffice-extra.so", hap.changes(Path("new.hap"), self.dest, self.base)["delta"]["added"])

    def test_missing_provider_is_caught_even_without_any_removal(self):
        info = "(NEEDED) Shared library: [libc.so]\n(NEEDED) Shared library: [libextra.so]"
        inventory.check_dynamic("new.so", info, {"libextra.so"}, set())
        with self.assertRaisesRegex(SystemExit, "libextra.so"):
            inventory.check_dynamic("new.so", info, set(), set())

    def test_export_must_be_a_defined_callable_symbol(self):
        valid = "   7: 0000030 23 FUNC GLOBAL DEFAULT 13 command_main"
        for suffix in ("", "@@OHOS_1"):
            inventory.check_dynamic("new.so", valid + suffix, set(), {"command_main"})
        for wrong in ("FUNC GLOBAL DEFAULT UND", "OBJECT GLOBAL DEFAULT 13",
                      "FUNC LOCAL DEFAULT 13", "FUNC GLOBAL HIDDEN 13"):
            with self.subTest(wrong=wrong), self.assertRaisesRegex(SystemExit, "command_main"):
                inventory.check_dynamic("new.so", valid.replace("FUNC GLOBAL DEFAULT 13", wrong), set(),
                                        {"command_main"})

    def test_duplicate_stale_or_invalid_launchers(self):
        command = dict(name="demo", library="libnew.so", entry="demo_main")
        for rows in ([command, command], [dict(command, name="../demo")], [dict(command, entry="")],
                     [dict(command, arity="3")], [dict(command, elfStub=True)], [dict(command, entry="iec_bash_main")]):
            with self.subTest(rows=rows), self.assertRaises(SystemExit):
                inventory.launchers(rows)
        with ZipFile(self.base / hap.NATIVE) as z, self.assertRaisesRegex(SystemExit, "libnew.so"):
            hap.libraries(z, {"commands": [command]})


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
        self.latest = self.enterContext(patch("release.current_baseline", return_value={"tag": BASE["tag"]}))
        self.upload = self.enterContext(patch("release.build_artifact", return_value={"id": 21}))
        self.download = self.enterContext(patch("release.download_artifact"))
        self.api = self.enterContext(patch("release.api", side_effect=[
            json.dumps(RUN), BASE["tag"], json.dumps(RUN), COMMIT, BASE["tag"]]))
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
            for name in OFFICE:
                z.writestr(name, "fixture")
            inventory.write_office_group(z, OFFICE)
        self.base = self.work / "base"
        self.base.mkdir()
        for path in (self.hap, self.zip):
            (self.base / path.name).write_bytes(path.read_bytes())
        owners = {"libexample.so": "tree"}
        selected = dict(plan.expand(set()), inputs={k: plan.digest(k) for k in plan.KNOWN},
                        previous=owners, target=owners, delta=inventory.classify(owners, owners, set()))
        (self.base / "plan.json").write_text(json.dumps(selected))
        self.record = release.metadata(self.hap, self.zip, self.base, BASE, COMMIT, RUN["head_branch"], "42", 2)
        (out / "build.json").write_text(json.dumps(self.record))
        assets = [dict(name=p.name, size=p.stat().st_size, digest="sha256:" + hap.sha(p))
                  for p in (self.hap, self.zip)]
        result = dict(isDraft=True, targetCommitish=COMMIT, assets=assets, url="draft")
        self.enterContext(patch("release.output", return_value=json.dumps(result)))

    def test_only_drafts_from_selected_attempt_with_two_verified_assets(self):
        release.draft(self.work)
        create, = (call.args[0] for call in self.calls.call_args_list if call.args[0][0] == "gh")
        self.assertIn("--verify-tag", create)
        self.upload.assert_called_with("42", 2, COMMIT)
        self.download.assert_called_once_with({"id": 21}, self.hap.parent, {self.hap.name, hap.NATIVE, "build.json"})
        self.assertEqual(create[:5], ["gh", "release", "create", "v0.2.3.6", "--draft"])
        self.assertEqual(create[create.index("--target") + 1], COMMIT)
        self.assertEqual(create[-2:], [self.hap, self.zip])
        notes = (self.work / "notes.md").read_text()
        for path in (self.hap, self.zip):
            self.assertIn(hap.sha(path), notes)

    def assert_stopped(self, message):
        with self.assertRaisesRegex(SystemExit, message):
            release.draft(self.work)
        self.assertFalse(any(c.args[0][:3] == ["gh", "release", "create"] for c in self.calls.call_args_list))

    def test_record_from_another_attempt(self):
        self.record["runAttempt"] = 1
        (self.work / "artifact/build.json").write_text(json.dumps(self.record))
        self.assert_stopped("modified artifact")

    def test_rerun_while_verifying(self):
        self.api.side_effect = [json.dumps(RUN), BASE["tag"], json.dumps(dict(RUN, run_attempt=3))]
        self.assert_stopped("rerun")

    def test_baseline_replaced_while_verifying(self):
        self.latest.return_value = {"tag": BASE["tag"], "releaseId": 99}
        self.assert_stopped("Baseline Release or assets changed")

    def test_competing_draft(self):
        self.api.side_effect = [json.dumps(RUN), BASE["tag"], json.dumps(RUN), COMMIT, RUN["head_branch"]]
        self.assert_stopped("already exists")

    def test_moved_candidate_tag(self):
        self.api.side_effect = [json.dumps(RUN), BASE["tag"], json.dumps(RUN), "b" * 40]
        self.assert_stopped("Version tag moved")

    def test_artifact_replaced_while_verifying(self):
        self.upload.side_effect = [{"id": 21}, {"id": 22}]
        self.assert_stopped("Build artifact changed")

    def test_zip_repacked_without_actual_changes(self):
        with ZipFile(self.base / hap.NATIVE) as old, ZipFile(self.zip, "w", compression=ZIP_DEFLATED) as z:
            for name in old.namelist():
                z.writestr(name, old.read(name))
            z.comment = old.comment
        self.assert_stopped("repacked")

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
            for name in OFFICE:
                z.writestr(name, "fixture")
            inventory.write_office_group(z, OFFICE)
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

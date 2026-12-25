"""GitHub-side HAP build handoff and manual draft creation. No SDK runs here."""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from zipfile import ZipFile

from hap import NATIVE, SDK, app, hap_name, manifest, require, sha, verify


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def api(endpoint, *options):
    repo = os.environ["GITHUB_REPOSITORY"]
    return output("gh", "api", f"repos/{repo}/{endpoint}", *options)


def check_source(tag):
    subprocess.run(["git", "merge-base", "--is-ancestor", f"refs/tags/{tag}", "HEAD"], check=True)
    files = output("git", "diff", "--no-renames", "--name-only", f"refs/tags/{tag}", "HEAD",
                   "--", "native/", "scripts/")
    for name in files.splitlines():
        if not name.endswith(".md") and re.match(
                r"native/|scripts/(?:build-.*\.sh|configure-|engine-|native-build-key|normalize-tar|"
                r"pack-|patch-|prepare-|pty/|rebuild-|relink-|rg/|security-deps|stage-|strip-)", name):
            raise SystemExit(f"Native or runtime input changed since {tag}: {name}. Rebuild assets first.")


def check_asset(asset, path):
    require(asset["size"] == path.stat().st_size and asset["digest"] == "sha256:" + sha(path),
            f"Release checksum or size mismatch: {path.name}")


def fetch_base(base):
    release = json.loads(api("releases/latest"))
    tag = release["tag_name"]
    require(not release["draft"] and not release["prerelease"] and re.fullmatch(r"v\d+\.\d+\.\d+\.\d+", tag),
            "Expected a published stable Pocket Harness release")
    check_source(tag)
    names = [hap_name(tag[1:]), NATIVE]
    assets = {a["name"]: a for a in release["assets"]}
    require(all(n in assets and assets[n].get("digest") for n in names), "Missing Release asset or SHA-256")
    base.mkdir()
    subprocess.run(["gh", "release", "download", tag, "--repo", os.environ["GITHUB_REPOSITORY"],
                    "--pattern", names[0], "--pattern", names[1], "--dir", base], check=True)
    for name in names:
        check_asset(assets[name], base / name)
    with ZipFile(base / names[0]) as z:
        previous = json.loads(z.read("module.json"))["app"]
        require(previous["versionName"] == tag[1:] and previous["bundleName"] == app()["bundleName"],
                "Baseline HAP does not match Release or bundleName")
    info = {"tag": tag, "versionCode": previous["versionCode"],
            "assets": {n: assets[n]["digest"] for n in names}}
    (base / "base.json").write_text(json.dumps(info))
    print(f"Verified base Release {tag}", info["assets"])
    return info


def metadata(hap, baseline):
    return {"commit": os.environ["GITHUB_SHA"], "base": baseline, "sdk": SDK,
            "version": app()["versionName"], "versionCode": app()["versionCode"],
            "runtime": manifest()["version"], "hap": hap.name, "sha256": sha(hap)}


def collect(work):
    base = work / "base"
    out = work / "artifact"
    out.mkdir()
    source = work / "src/entry/build/default/outputs/default/entry-default-unsigned.hap"
    dest = out / hap_name(app()["versionName"])
    require(source.is_file() and not source.is_symlink(), "Missing unsigned HAP")
    shutil.copyfile(source, dest)
    verify(dest, base)
    info = metadata(dest, json.loads((base / "base.json").read_bytes()))
    (out / "build.json").write_text(json.dumps(info, indent=2) + "\n")
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        summary.write(f"**{dest.name}** · SDK {SDK} Release · Debug · 未签名\n\n"
                      f"运行时和原生库来自 {info['base']['tag']}。SHA-256 `{info['sha256']}`\n\n"
                      f"创建草稿时填写构建 run_id `{os.environ['GITHUB_RUN_ID']}`。\n")


def validate_run(run, repo, commit):
    require(run["path"] == ".github/workflows/build-hap.yml" and run["event"] in ("push", "workflow_dispatch")
            and run["head_repository"]["full_name"] == repo and run["head_branch"] == "main"
            and run["head_sha"] == commit and run["status"] == "completed" and run["conclusion"] == "success",
            "Choose a successful Build HAP run for the current main commit")


def check_version(config, baseline):
    version = config["versionName"]
    require(tuple(map(int, version.split("."))) > tuple(map(int, baseline["tag"][1:].split(".")))
            and config["versionCode"] > baseline["versionCode"],
            "Increase both versionName and versionCode before creating a draft")


def release_notes(hap, native, baseline, changes):
    config, runtime = app(), manifest()
    version = config["versionName"]
    with ZipFile(native) as z:
        count = len(z.namelist())
    def size(path):
        length = path.stat().st_size
        return f"{length:,} B，{length / 2**20:.2f} MiB"
    return f"""## Pocket Harness {version}

版本 `{version}`（versionCode {config['versionCode']}），包名 `{config['bundleName']}`，运行时清单 `{runtime['version']}`，引擎 `@deepseek-ai/dsh {runtime['engineVersion']}`。

> HAP **未签名**，安装前请使用自己的证书签名。本版使用 HarmonyOS SDK {SDK} Release，沿用 **debug 构建模式**（`BuildProfile.DEBUG = true`），支持 ArkWeb 远程调试。

### 资源说明

- **{hap.name}**（{size(hap)}）内置 {len(runtime['commands'])} 个命令，复用 {baseline['tag']} 的运行时归档。
- **{native.name}**（{size(native)}）包含 {count} 个原生库，与 {baseline['tag']} 的 ZIP 完全一致。

### 本版更新内容（相对上一公开版 {baseline['tag']}）

{changes}

### 产物校验

- `{hap.name}`
  - SHA-256 `{sha(hap)}`
- `{native.name}`
  - SHA-256 `{sha(native)}`

第三方组件及许可证见 [THIRD_PARTY_NOTICES.md](https://github.com/{os.environ['GITHUB_REPOSITORY']}/blob/v{version}/THIRD_PARTY_NOTICES.md)。本项目原创代码以 MIT 发布。
"""


def draft(work):
    repo, commit = os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_SHA"]
    run_id = os.environ["BUILD_RUN_ID"]
    require(os.environ["GITHUB_REF"] == "refs/heads/main" and re.fullmatch("[1-9][0-9]*", run_id),
            "Select main and supply a numeric build run ID")
    run = json.loads(api(f"actions/runs/{run_id}"))
    validate_run(run, repo, commit)
    version = app()["versionName"]
    tag = "v" + version
    tags = api("releases", "--paginate", "--jq", ".[].tag_name").splitlines()
    require(tag not in tags and not output("git", "tag", "--list", tag), f"Release or tag {tag} already exists")
    base = work / "base"
    baseline = fetch_base(base)
    check_version(app(), baseline)
    out = work / "artifact"
    subprocess.run(["gh", "run", "download", run_id, "--repo", repo, "--dir", out,
                    "--name", f"hap-{run_id}-{run['run_attempt']}"], check=True)
    hap, native = out / hap_name(version), base / NATIVE
    require(json.loads((out / "build.json").read_bytes()) == metadata(hap, baseline),
            "Stale baseline, wrong commit or modified artifact. Run Build HAP again.")
    verify(hap, base)
    changes = os.environ.get("RELEASE_CHANGES", "").strip() or output(
        "git", "log", "--no-merges", "--format=- %s", f"{baseline['tag']}..HEAD")
    notes = work / "notes.md"
    notes.write_text(release_notes(hap, native, baseline, changes))
    require(api("commits/main", "--jq", ".sha") == commit
            and api("releases/latest", "--jq", ".tag_name") == baseline["tag"],
            "Main or latest Release changed during verification")
    subprocess.run(["gh", "release", "create", tag, "--draft", "--repo", repo, "--target", commit,
                    "--title", f"Pocket Harness {version}", "--notes-file", notes, hap, native], check=True)
    result = json.loads(output("gh", "release", "view", tag, "--repo", repo, "--json",
                               "isDraft,targetCommitish,assets,url"))
    assets = {asset["name"]: asset for asset in result["assets"]}
    require(result["isDraft"] and result["targetCommitish"] == commit and set(assets) == {hap.name, NATIVE},
            "Unexpected draft release state")
    for path in (hap, native):
        check_asset(assets[path.name], path)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        summary.write(f"[查看并编辑 {tag} 草稿]({result['url']}) · 两个附件的 SHA-256 已核对。\n")


if __name__ == "__main__":
    root = Path(os.environ["RUNNER_TEMP"])
    if sys.argv[1] == "fetch":
        fetch_base(root / "base")
    elif sys.argv[1] == "collect":
        collect(root)
    elif sys.argv[1] == "draft":
        draft(root)
    else:
        raise SystemExit("Expected fetch, collect or draft")

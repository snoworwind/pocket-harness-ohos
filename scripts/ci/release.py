"""GitHub-side HAP build handoff and manual draft creation. No SDK runs here."""

import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from hap import (NATIVE, SDK, TOOLCHAIN, app, copy_member, hap_name, libraries, read_plan, read_runtime,
                 changes as asset_changes, verify_native, require, sha, verify)
from inventory import exact, office_group
from plan import output_fingerprints, plan


def output(*args):
    return subprocess.check_output(args, encoding="utf-8").strip()


def api(endpoint, *options):
    repo = os.environ["GITHUB_REPOSITORY"]
    return output("gh", "api", f"repos/{repo}/{endpoint}", *options)


def check_tag(tag, config):
    expected = "v" + config["versionName"]
    require(tag == expected, f"Tag {tag} does not match AppScope/app.json5 ({expected}). Update versionName and versionCode first.")


def tag_commit(tag):
    return output("git", "rev-parse", "--verify", f"refs/tags/{tag}^{{commit}}")


def check_asset(asset, path):
    require(asset["size"] == path.stat().st_size and asset["digest"] == "sha256:" + sha(path),
            f"Release checksum or size mismatch: {path.name}")


def baseline_identity(release):
    tag = release["tag_name"]
    require(not release["draft"] and not release["prerelease"] and re.fullmatch(r"v[0-9]+(?:\.[0-9]+){3}", tag),
            "Expected a published stable Pocket Harness release")
    assets = {}
    for name in (hap_name(tag[1:]), NATIVE):
        found = [a for a in release["assets"] if a["name"] == name]
        require(len(found) == 1 and found[0]["state"] == "uploaded" and found[0]["size"] > 0
                and re.fullmatch(r"sha256:[0-9a-f]{64}", found[0].get("digest") or ""),
                f"Expected one complete Release asset with SHA-256: {name}")
        assets[name] = {k: found[0][k] for k in ("id", "digest", "size")}
    return {"releaseId": release["id"], "tag": tag, "assets": assets}


def current_baseline():
    identity = baseline_identity(json.loads(api("releases/latest")))
    tag = identity["tag"]
    commit = tag_commit(tag)
    require(api(f"commits/refs/tags/{tag}", "--jq", ".sha") == commit, "Baseline tag moved during checkout")
    return dict(identity, commit=commit)


def fetch_base(base):
    identity = current_baseline()
    tag = identity["tag"]
    selected = plan(tag)
    names = [hap_name(tag[1:]), NATIVE]
    base.mkdir()
    subprocess.run(["gh", "release", "download", tag, "--repo", os.environ["GITHUB_REPOSITORY"],
                    "--pattern", names[0], "--pattern", names[1], "--dir", base], check=True)
    for name in names:
        check_asset(identity["assets"][name], base / name)
    with ZipFile(base / names[0]) as z, ZipFile(base / NATIVE) as native:
        fixed = selected["previous"]
        old_names = libraries(native, read_runtime(z))
        office_group(native, fixed)
        verify_native(z, native, old_names)
        previous = json.loads(z.read("module.json"))["app"]
        require(previous["versionName"] == tag[1:] and previous["bundleName"] == app()["bundleName"],
                "Baseline HAP does not match Release or bundleName")
    info = dict(identity, versionCode=previous["versionCode"])
    (base / "plan.json").write_text(json.dumps(selected, indent=2))
    print("Build plan:", {k: v for k, v in selected.items() if k not in ("inputs", "previous", "target")})
    (base / "base.json").write_text(json.dumps(info))
    print(f"Verified base Release {tag}", info["assets"])
    return info


def metadata(hap, native, base, baseline, commit, tag, run_id, attempt):
    with ZipFile(hap) as z:
        runtime = read_runtime(z)
    selected = read_plan(base)
    with ZipFile(native) as z:
        fingerprints = output_fingerprints(selected["inputs"], z.namelist(), selected["target"])
    return {"runId": run_id, "runAttempt": attempt, "commit": commit, "tag": tag, "base": baseline, "sdk": SDK,
            "commandLineTools": TOOLCHAIN["tools"], "toolsSha256": TOOLCHAIN["sha256"],
            "version": app()["versionName"], "versionCode": app()["versionCode"],
            "runtime": runtime["version"], "hap": hap.name, "sha256": sha(hap),
            "nativeSha256": sha(native), "plan": selected, "inputFingerprints": fingerprints,
            "changed": asset_changes(hap, native, base)}


def build_tag():
    if os.environ["GITHUB_REF"] == "refs/heads/main" and os.environ["GITHUB_EVENT_NAME"] == "workflow_dispatch":
        return None  # Preview only, never accepted for a release.
    require(os.environ["GITHUB_REF"].startswith("refs/tags/"), "Select a version tag or preview main")
    tag = os.environ["GITHUB_REF_NAME"]
    check_tag(tag, app())
    require(tag_commit(tag) == output("git", "rev-parse", "HEAD"), "Tag moved during checkout")
    return tag


def collect(work):
    base = work / "base"
    out = work / "artifact"
    out.mkdir()
    source = work / "src/entry/build/default/outputs/default/entry-default-unsigned.hap"
    dest = out / hap_name(app()["versionName"])
    require(source.is_file() and not source.is_symlink(), "Missing unsigned HAP")
    shutil.copyfile(source, dest)
    native = out / NATIVE
    built = work / "src" / NATIVE
    require(built.is_file() and not built.is_symlink(), "Missing native asset")
    shutil.copyfile(built, native)
    verify(dest, base, native)
    info = metadata(dest, native, base, json.loads((base / "base.json").read_bytes()),
                    output("git", "rev-parse", "HEAD"), build_tag(),
                    os.environ["GITHUB_RUN_ID"], int(os.environ["GITHUB_RUN_ATTEMPT"]))
    (out / "build.json").write_text(json.dumps(info, indent=2) + "\n")
    delta = info["changed"]["delta"]
    renames = [f"{src} → {dest}" for src, dest in delta["renamed"].items()]
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        summary.write(f"**{dest.name}** · SDK {SDK} Release · Debug · 未签名\n\n"
                      f"基线 {info['base']['tag']} · 重建组件 {', '.join(info['plan']['components']) or '无'}\n\n"
                      f"变化的库 {len(info['changed']['libraries'])} 个 · 变化的归档 {', '.join(info['changed']['archives']) or '无'}\n\n"
                      f"新增 {', '.join(delta['added']) or '无'} · 移除 {', '.join(delta['removed']) or '无'} · "
                      f"替换 {len(delta['modified'])} 个 · 未变 {len(delta['unchanged'])} 个\n\n"
                      f"其中重命名 {', '.join(renames) or '无'}\n\n"
                      f"HAP SHA-256 `{info['sha256']}`\n\n原生 ZIP SHA-256 `{info['nativeSha256']}`\n\n")
        if info["tag"]:
            summary.write(f"创建 {info['tag']} 草稿时填写构建 run_id `{os.environ['GITHUB_RUN_ID']}`。\n")
        else:
            summary.write("main 预览构建不能用于创建草稿。\n")


def validate_run(run, repo, commit, tag):
    require(run["path"] == ".github/workflows/build-hap.yml" and run["event"] in ("push", "workflow_dispatch")
            and run["head_repository"]["full_name"] == repo and run["head_branch"] == tag
            and run["head_sha"] == commit and run["status"] == "completed" and run["conclusion"] == "success"
            and type(run.get("run_attempt")) is int and run["run_attempt"] > 0,
            "Choose a successful Build HAP run for the matching version tag")


def check_version(config, baseline):
    version = config["versionName"]
    require(tuple(map(int, version.split("."))) > tuple(map(int, baseline["tag"][1:].split(".")))
            and config["versionCode"] > baseline["versionCode"],
            "Increase both versionName and versionCode before creating a draft")


def release_notes(hap, native, baseline, changes, info):
    config = app()
    with ZipFile(hap) as z:
        runtime = read_runtime(z)
    archives = info["changed"]["archives"]
    libraries = info["changed"]["libraries"]
    runtime_note = ("更新 " + "、".join(archives)) if archives else f"复用 {baseline['tag']} 的运行时归档"
    delta = info["changed"]["delta"]
    zip_note = (f"相对 {baseline['tag']} 新增 {len(delta['added'])} 个、移除 {len(delta['removed'])} 个、"
                f"更新 {len(delta['modified'])} 个" if libraries else
                f"与 {baseline['tag']} 的 ZIP 完全一致")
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

- **{hap.name}**（{size(hap)}）内置 {len(runtime['commands'])} 个命令，{runtime_note}。
- **{native.name}**（{size(native)}）包含 {count} 个原生库，{zip_note}。

### 本版更新内容（相对上一公开版 {baseline['tag']}）

{changes}

### 产物校验

- `{hap.name}`
  - SHA-256 `{sha(hap)}`
- `{native.name}`
  - SHA-256 `{sha(native)}`

第三方组件及许可证见 [THIRD_PARTY_NOTICES.md](https://github.com/{os.environ['GITHUB_REPOSITORY']}/blob/v{version}/THIRD_PARTY_NOTICES.md)。本项目原创代码以 MIT 发布。
"""


def check_available(tag):
    tags = api("releases", "--paginate", "--jq", ".[].tag_name").splitlines()
    require(tag not in tags, f"Release {tag} already exists")


def build_artifact(run_id, attempt, commit):
    name = f"hap-{run_id}-{attempt}"
    result = json.loads(api(f"actions/runs/{run_id}/artifacts?name={name}"))
    require(result["total_count"] == len(result["artifacts"]) == 1,
            f"Expected one {name} artifact. Run Build HAP again.")
    artifact = result["artifacts"][0]
    source = artifact["workflow_run"]
    require(artifact["name"] == name and artifact["expired"] is False and
            type(artifact["id"]) is int and artifact["id"] > 0 and artifact["size_in_bytes"] > 0 and
            str(source["id"]) == run_id and source["head_sha"] == commit and
            re.fullmatch(r"sha256:[0-9a-f]{64}", artifact.get("digest") or ""),
            f"Expired, incomplete or mismatched artifact {name}. Run Build HAP again.")
    return dict(id=artifact["id"], digest=artifact["digest"], size=artifact["size_in_bytes"])


def download_artifact(artifact, out, expected):
    # Fetch by immutable ID. Verify the complete upload against GitHub before
    # opening it, then copy precisely the three known files without extractall.
    repo = os.environ["GITHUB_REPOSITORY"]
    with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
        path = Path(tmp) / "artifact.zip"
        with path.open("xb") as stream:
            subprocess.run(["gh", "api", f"repos/{repo}/actions/artifacts/{artifact['id']}/zip"],
                           stdout=stream, check=True)
        check_asset(artifact, path)
        with ZipFile(path) as archive:
            exact(set(archive.namelist()), expected, "Build artifact")
            require(len(archive.infolist()) == len(expected), "Duplicate build artifact entry")
            for item in archive.infolist():
                kind = stat.S_IFMT(item.external_attr >> 16)
                require(kind in (0, stat.S_IFREG) and item.file_size > 0,
                        f"Expected nonempty regular build artifact: {item.filename}")
            out.mkdir()
            for name in expected:
                copy_member(archive, name, out / name)


def recheck_draft(run_id, attempt, tag, commit, baseline, artifact):
    latest = json.loads(api(f"actions/runs/{run_id}"))
    validate_run(latest, os.environ["GITHUB_REPOSITORY"], commit, tag)
    require(latest["run_attempt"] == attempt, "Build was rerun during verification")
    require(build_artifact(run_id, attempt, commit) == artifact, "Build artifact changed during verification")
    require(api(f"commits/refs/tags/{tag}", "--jq", ".sha") == commit, "Version tag moved during verification")
    require(dict(current_baseline(), versionCode=baseline["versionCode"]) == baseline,
            "Baseline Release or assets changed during verification")
    check_available(tag)


def draft(work):
    repo = os.environ["GITHUB_REPOSITORY"]
    run_id = os.environ["BUILD_RUN_ID"]
    require(os.environ["GITHUB_REF"] == "refs/heads/main" and re.fullmatch("[1-9][0-9]*", run_id),
            "Select main and supply a numeric build run ID")
    run = json.loads(api(f"actions/runs/{run_id}"))
    tag = run["head_branch"]
    require(tag and re.fullmatch(r"v\d+\.\d+\.\d+\.\d+", tag), "A successful version-tag build is required")
    commit = tag_commit(tag)
    validate_run(run, repo, commit, tag)
    subprocess.run(["git", "merge-base", "--is-ancestor", commit, "HEAD"], check=True)
    # Read the version from the tagged checkout even if main has advanced.
    # The publishing code remains the trusted copy from main.
    subprocess.run(["git", "checkout", "--detach", commit], check=True)
    check_tag(tag, app())
    version = app()["versionName"]
    check_available(tag)
    artifact = build_artifact(run_id, run["run_attempt"], commit)
    base = work / "base"
    baseline = fetch_base(base)
    check_version(app(), baseline)
    out = work / "artifact"
    hap, native = out / hap_name(version), out / NATIVE
    download_artifact(artifact, out, {hap.name, native.name, "build.json"})
    info = metadata(hap, native, base, baseline, commit, tag, run_id, run["run_attempt"])
    require(json.loads((out / "build.json").read_bytes()) == info,
            "Stale baseline, wrong commit or modified artifact. Run Build HAP again.")
    verify(hap, base, native)
    changes = os.environ.get("RELEASE_CHANGES", "").strip() or output(
        "git", "log", "--no-merges", "--format=- %s", f"{baseline['tag']}..HEAD")
    notes = work / "notes.md"
    notes.write_text(release_notes(hap, native, baseline, changes, info))
    recheck_draft(run_id, run["run_attempt"], tag, commit, baseline, artifact)
    subprocess.run(["gh", "release", "create", tag, "--draft", "--verify-tag", "--repo", repo, "--target", commit,
                    "--title", f"Pocket Harness {version}", "--notes-file", notes, hap, native], check=True)
    result = json.loads(output("gh", "release", "view", tag, "--repo", repo, "--json",
                               "isDraft,targetCommitish,assets,url"))
    assets = {asset["name"]: asset for asset in result["assets"]}
    require(result["isDraft"] and result["targetCommitish"] == commit
            and len(result["assets"]) == 2 and set(assets) == {hap.name, NATIVE},
            "Unexpected draft release state")
    for path in (hap, native):
        check_asset(assets[path.name], path)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        summary.write(f"[查看并编辑 {tag} 草稿]({result['url']}) · 两个附件的 SHA-256 已核对。\n")


if __name__ == "__main__":
    root = Path(os.environ["RUNNER_TEMP"])
    if sys.argv[1] == "fetch":
        candidate = build_tag()
        baseline = fetch_base(root / "base")
        if candidate:
            check_version(app(), baseline)
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
            summary.write("计划重建 " + (", ".join(read_plan(root / "base")["components"]) or "无，全量复用上版资产") + "\n\n")
    elif sys.argv[1] == "collect":
        collect(root)
    elif sys.argv[1] == "draft":
        draft(root)
    else:
        raise SystemExit("Expected fetch, collect or draft")

# Build, sign and test Pocket Harness

[Home](../README.en.md) · [简体中文](BUILD.md)

## 1. Native runtime (WSL / Linux)

Use a separate Ubuntu 24.04 x86_64 container or VM. Run the [build script](../scripts/build-all-native-linux.sh) from a Linux checkout with LF line endings and no spaces in the path, such as `/build/pocket-harness-ohos`. It uses root or sudo to install packages, add LLVM and NodeSource repositories, download the SDK and toolchains, and configure IEC. Budget 150 GiB of disk, 16 GiB of memory and additional swap. Keep signing materials out of this checkout.

**Host Node for the engine.** Preinstall Node 26.15.1 on the Linux build host. The bootstrap script accepts Node 22+ and may install 22.x, but DSH 0.4.0-rc.2 declares `^24.22.3 || >=26.13.1` for the Node process used to dump the SDK and Web profiles. The target version comes from `native/iec/scripts/lib/node-version.sh`. The Node 18+ requirement below applies to the HAP script.

```bash
bash scripts/build-all-native-linux.sh -j 4
```

The 22 stages build Node, native addons, CLI libraries, QEMU and LibreOffice, then check the manifest, SDK and Web profiles, and release assets. They do not build or sign a HAP. To build the HAP elsewhere, transfer `entry/libs/arm64-v8a/` and the generated files in `entry/src/main/resources/rawfile/tools/` together, including all six ARM64 archives, `official-engine.sha256` and `runtime-manifest.json`. Keep the plugin sources. Prepare the terminal files separately as described below.

The `linuxuser` step runs the [isolated Docker build](LINUX-USER-MVP.md#build-linuxuser) with the local SDK. If Docker is unavailable inside your build container, run the script outside it with the same SDK, copy the resulting library into the container and set `LINUXUSER_PREBUILT=/path/to/libqemu-aarch64.so`. Both paths check the architecture, both entry points and a source fingerprint. Rebuild older libraries that lack this fingerprint. Set `LINUXUSER_TEST_ALPINE=1` for an extended regression run when building QEMU from source. See [Linux User](LINUX-USER-MVP.md).

The `iec-tests` stage runs terminal, cancellation and session tests after host Node is ready. Run it separately with `--only-step iec-tests`. The command library, QEMU, sync and packaging stages track key sources, build flags and outputs. Old timestamp markers trigger a rerun of these stages. Use a clean tree when changing the SDK or toolchain. Start from the beginning for upgrades affecting multiple libraries because `--from-step` skips earlier stages.

Sync and packaging check function definitions in Node, Bash, Toybox and Python for signal forwarding, terminal reads, compression and SQLite support. Rebuild any library flagged by these checks.

- `--use-cn-mirror` switches LLVM, Go and Rustup mirrors. GitHub and npm access is still required. For separate job limits, use `JOBS=8 NODE_JOBS=4 LO_JOBS=4` instead of `-j 4`.
- To resume, rerun the same command in the same environment. Keep the container and its `/build` and `/var/tmp` data. Check `/var/tmp/deepseek-harmony-native/logs/build-all/master.log` and `/build/libreoffice/logs/make.log`.
- Use `--list-steps` to list stages or `--only-step pack` to repackage existing outputs. If transitive npm dependencies have changed, restore the previous versions first. To accept a change, rerun with `--refresh-ship-list` and review `git diff -- scripts/engine-ship-files.txt`. See `--help` for all options.

**High-parallelism example.** A full build completed on Windows with Ubuntu on WSL2 and an Ubuntu 24.04 Docker container. The host CPU had 16 cores and 32 threads. WSL2 had 32 logical processors, 15 GiB of memory and 19 GiB of swap.

```bash
JOBS=24 NODE_JOBS=10 LO_JOBS=10 \
  bash scripts/build-all-native-linux.sh --use-cn-mirror
```

This sets 24 general jobs and 10 each for Node and LibreOffice. Do not add `-j`: it overrides all three limits. Reduce `NODE_JOBS` and `LO_JOBS` first if memory is tight.

**Rebuilding individual components.** These examples assume an existing full build with a configured toolchain, the other command libraries, engine, addons, pnpm and LibreOffice outputs. Use the same `NATIVE_ROOT`, `LO_WORK` and SDK throughout. Some scripts write to the checkout’s HAR directory. Run `sync-libs` before `pack` to copy these libraries to `$NATIVE_ROOT/iec/platform/ohos/har/libs/arm64-v8a/`. Otherwise the packager may pick up old libraries or fail. `--only-step` does not build prerequisites.

```bash
bash scripts/build-all-native-linux.sh --only-step node  # Node 26.15.1 (--jitless)
bash native/build-bash.sh                    # Bash 5.3
bash native/iec/scripts/build_toybox.sh      # toybox
bash native/iec/scripts/build_libarchive.sh  # libarchive
bash native/iec/scripts/optional/build_git.sh # Git (with HTTPS)
bash native/iec/scripts/optional/build_wasm.sh # wasm (ARM64, WAMR interpreter)
bash native/wasm-node/build.sh                # jitless bridge, requires matching Node sources
bash native/iec/scripts/optional/build_wasm_tools.sh # WABT + Binaryen, requires LLVM 22 from the node step
bash native/iec/scripts/optional/build_wasm_cc.sh    # Wasm-target Clang/LLD and sysroot
bash scripts/build-all-native-linux.sh --only-step linuxuser
bash scripts/build-all-native-linux.sh --only-step sync-libs
bash scripts/build-all-native-linux.sh --only-step pack
```

**Testing or updating the interpreter.** In a fresh, isolated Ubuntu 24.04 Docker container under WSL, run `bash native/iec/scripts/optional/build_wasm.sh --host-test` for Linux tests (C compiler, CMake, patch, curl, Python 3 and wabt required). Set `OHOS_SDK` to the Linux SDK and omit `--host-test` to cross-compile. Copy `native/iec/platform/ohos/har/libs/arm64-v8a/libwasmcmd.so` to `entry/libs/arm64-v8a/` on its own only if the rest of the Wasm runtime already matches. `node scripts/runtime-manifest.mjs check` checks archives and the manifest, not the native ABI.

For the first upgrade from an older version, also update the Python archive from `build_python.sh` (including `pocket_wasm.py`), `libwasmcmd.so`, `libwasmtools.so`, `wasm-cc.tar.zst` and `wasm-bridge.tar.zst`. Make sure the `node` step is ready and rerun `python-and-editors`, `cli-c-tools`, `sync-libs` and `pack` in that order. Ignore stale completion markers. For a bridge-only update run `bash scripts/pack-wasm-bridge.sh` after building it. Run `node scripts/runtime-manifest.mjs sync` whenever archives change. See [Node](WASM-NODE.md), [Python](WASM-PYTHON.md), [components](WASM-COMPONENT.md), [tools](WASM-TOOLS.md) and [C/C++](WASM-CC.md) for host checks.

The [x86_64 emulator notes](X86_64-BUILD.md) require an existing build tree and describe gaps in the clean build process.

<a id="hap"></a>

## 2. Build, sign and install the HAP

### GitHub Actions

1. Increase both `versionName` and `versionCode` in `AppScope/app.json5`, update the version tables and merge the release commit into `main`. Push a tag such as `v0.3.0.1` pointing at that commit. The four-part version must match the tag exactly and both version fields must exceed the last stable release. CI never edits the version.
2. [Build HAP](https://github.com/snoworwind/pocket-harness-ohos/actions/workflows/build-hap.yml) runs on version tag pushes. Ordinary pushes to `main` run the regular checks. Manual runs support tags and a preview on `main` that cannot be released. The summary lists selected components and actual changes. Artifacts contain the **unsigned ARM64 Debug HAP**, matching native ZIP and `build.json` for seven days.
3. Manually run [Draft Release](https://github.com/snoworwind/pocket-harness-ohos/actions/workflows/draft-release.yml) on `main` with the successful tag build's `run_id`. Optional Markdown in `changes` replaces the default list of commit subjects since the last published release. The tag must still point at the same commit in the history of `main`. An existing draft or release, a changed baseline or mismatched digests stop the workflow. Review and publish manually.

**Incremental builds.** Both workflows verify the latest stable Release's GitHub digests. The [dependency map](../scripts/ci/plan.py) compares build inputs between that tag and the new commit. UI and plugin changes reuse every binary and runtime archive. An OpenSSH patch builds zlib and OpenSSL as prerequisites and replaces only `libopenssh.so`. Static dependency changes propagate to their consumers. Python includes its standard library. Engine repacks reuse unchanged LibreOffice resources and Node addons. Unchanged ZIP entries keep their compressed data.

New archives or launchers trigger a runtime manifest refresh. Subsequent builds inherit the actual manifest from the published HAP. Both workflows verify runtime hashes and allocated ELF sections. Failed builds, missing outputs and unexpected changes stop publication.

**How CI decides what to rebuild**

The draft job selects one unexpired artifact for the exact run and attempt. It downloads by GitHub artifact ID and verifies the size and SHA-256 of the complete ZIP before unpacking the three expected files. It checks the ID and digest again before creating the draft.

The planner computes SHA-256 fingerprints from Git archives of the previous tag and the current commit. Inputs include source paths, file contents, executable bits, build flags, pinned toolchain versions and transitive dependencies. Shared recipe changes conservatively rebuild all components. Relocating the same SDK preserves reuse. The exact pre-CI commit for `v0.2.3.5` uses the verified `be13116` recipe as its initial input baseline. Its binaries still come from the published release.

In `build.json`, `plan.inputs` records component fingerprints. The `inputFingerprints` field covers individual libraries, archives and the manifest. The `changed` field lists actual library and archive differences. Draft creation recomputes and compares these records. Commit version or digest changes for external dependencies so the planner can detect them.

`build.json` also records the run ID, attempt, baseline release ID, tag commit, and each asset's ID, size and SHA-256. The draft job rechecks GitHub immediately before creation. It stops on reruns, moved tags, replaced assets or competing drafts. Older build records require a new build from a version commit containing the updated workflow.

**Adding, removing or renaming ARM64 libraries**

1. Update the component's output filenames in [native.json](../scripts/ci/native.json) and its build script together. New components default to `native/iec/scripts/optional/build_<component>.sh`. Register custom steps in `scripts/ci/build-parts.sh` and new input paths or shared dependencies in [plan.py](../scripts/ci/plan.py). Delete obsolete recipes when retiring a standalone component.
2. For command libraries, update launchers in both `scripts/pack-native.sh` and the runtime manifest. Leave manifest versioning to the packer. Launcher and ELF `DT_NEEDED` checks block delivery if a command, library or native Node addon still depends on a removed library. Review dynamically constructed `dlopen` paths separately.
3. In `build.json`, compare `plan.delta` (fixed outputs and planned rebuilds) with `changed.delta` (actual ZIP differences by filename and content). A rename removes the old file and builds the new one. The `renamed` field also reports pairs inferred from a matching command or a one-for-one change within a component. Build and draft checks require identical library names in the HAP and ZIP.

LibreOffice builds derive their library set from the installation directory. When the set differs from the initial release, the ZIP comment stores the inventory and the archive stays flat. Legacy archives without a comment must match the verified initial digest of Office filenames.

Both jobs compare launchers against source and check command and Node addon exports along with every library's direct ELF dependencies. Before adding a system provider to `SYSTEM_LIBS` in [inventory.py](../scripts/ci/inventory.py), confirm availability at the minimum supported API level. Reuse the original ZIP whenever all library bytes are identical.

**Updating and reusing DSH**

- [engine-versions.sh](../scripts/engine-versions.sh) defines the LibreOffice Kit and pnpm versions and the pnpm digest. The DSH 0.4.0-rc.2 Office plugin pins an older Kit. When generating the lock manually, run `npm pkg set 'overrides.@deepseek-ai/libreoffice-kit=0.3.1'` in the engine directory first so the plugin and CLI share one version. Update the override and lock together. The two Git sources used by native addons have [pinned revisions](SOURCES.md). Use a new `ADDON_SRC` directory if a cached checkout has local edits or points at the wrong revision.
- Actions runs `npm ci --ignore-scripts` against the [installation lock](../scripts/engine-install-lock.json). This records the original npm packages and their SHA-512 digests. The packaged `package-lock.json` describes dependencies after security patches and cannot serve as the next installation lock.
- For upgrades, generate a clean installation lock in `official-engine` for the `ENGINE_VERSION` in `scripts/pack-native.sh`. Check the LibreOffice kit, Node and addon versions. Run the full build with `--refresh-ship-list` to derive `scripts/engine-ship-files.txt` from both SDK and Web profiles. Commit both inventories with the version changes. CI regenerates the candidate list and fails on omitted packages or stale entries.
- New source digests for `node-pty`, `node-addon-require-builtin` or `@deepseek-ai/node-addon-system` trigger addon rebuilds. Review the ARM64 list in `scripts/ci/engine.py` and the extraction paths in `build-parts.sh` when changing addon layout. Reused addons and Office resources must match the baseline file by file.
- Both the build and draft workflows check the DSH version, entry points, ARM64 addons and `ENGINE-MANIFEST.sha256` inside the HAP. Incremental repacks also check the old archive before reuse, rejecting unsafe paths, duplicates and missing or corrupt members.
- The final archive is checked against the installation lock and shipping list. Whole-package replacements, including nested npm and pnpm patches, are checked against [pinned versions](../scripts/security-deps.json) and their declared JS entry points. Update [engine.py](../scripts/ci/engine.py) and [runtime.py](../scripts/ci/runtime.py) when changing patch layouts.
- The device unpacks multiple archives concurrently. When changing layouts, check the destination directories, required startup files and Python compatibility link in `NativeRuntime.ets` and `runtime.py`. Bundled scripts cannot overwrite command launchers.

Unmapped build inputs stop the job before the SDK download. Run `python3 tests/hap-actions.py` with Python 3.11+, Git and Info-ZIP to check incremental plans, actual ZIP updates, missing outputs and draft validation. Pushes and pull requests also run these checks and classify the current commit's build inputs.

The default runner is `ubuntu-24.04`. For Node, LibreOffice or large shared dependency changes, set the Actions variable `HAP_BUILD_RUNNER` to a larger Linux x86_64 runner label with Docker, Git, Python 3.11+, Node, jq and gh. Prefer ephemeral runners and provision the resources listed in section 1.

**SDK source and verification**

The [downloader](../scripts/ci/download_sdk.py) retrieves Huawei's official Linux x64 Command Line Tools `26.0.1.450` from a private GitHub release. The [toolchain configuration](../scripts/ci/sdk.json) pins SHA-256 digests for the part list, original ZIP and public key, along with [Huawei's signing fingerprint](https://support.huaweicloud.com/intl/en-us/instg-cent-arm-atlas300app3000/atlasdca_03_0010.html). The runner checks each part, joins the ZIP and verifies the detached `.asc` with `gpgv`. Docker mounts the verified ZIP read-only and checks its digest again before extraction. The build uses JDK 21 and HarmonyOS SDK `26.0.1.130 Release` (API 26). The HAP retains minimum API 18, target API 24 and `app.debug=true`.

Set `HARMONY_SDK_TOKEN` in the `harmony-sdk` GitHub environment. Use a fine-grained token with read-only Contents access to the private SDK repository alone. Restrict the environment to the `main` branch and `v*.*.*.*` tags. Only the download step receives the token. Docker and the draft workflow require no SDK credentials. Forks must configure their own authorized private source and token. Relocating identical bytes preserves native asset reuse. Changing the pinned ZIP digest in subsequent releases triggers a rebuild.

### Local builds and signing

**Installing a release on a device**

1. Compare the unsigned HAP’s SHA-256 with the release notes. Sign that file directly in DevEco Studio.
2. Check that the debug profile names `com.snoworwind.phoh`, includes the device UDID and matches the signing certificate. For an upgrade, compare the signing identity with the previous installation. A profile for `dev.snoworwind.phoh` can pass local signature verification and still fail installation with `9568329`.
3. Run `hdc install -r "entry-default-signed.hap"` with the actual signed file path. Check `versionName` and `versionCode` in `hdc shell bm dump -n com.snoworwind.phoh`. If signature verification fails, check the profile and certificate before retrying. Uninstalling can erase app data.

**Terminal prerequisites.** A fresh checkout lacks `native/terminal/libghostty-vt/prebuilt/`. Reuse the complete directory from a matching build, including headers and static libraries. Rebuild only if the files are missing or unusable, or the native terminal sources, dependency versions or build flags changed. In WSL, check that Docker is accessible and the Linux OHOS SDK provides an executable `$OHOS_SDK/native/llvm/bin/clang++`. The default SDK path is `/build/ohos/sdk`. From the repository root in WSL, run the following script to build and test in a fresh Docker container.

```bash
bash scripts/build-terminal-libghostty-vt-docker.sh
```

**HAP host.** On Windows, macOS or Linux, install Node 18+ and DevEco Studio. If you built the [terminal](TERMINAL.md) elsewhere, copy the complete `prebuilt/` directory first. Set `DEVECO_HOME` or pass `--deveco-home`. Run the appropriate command from the repository root.

```bash
node scripts/build.mjs                    # regular build, syncs the manifest
node scripts/build.mjs --clean            # after changing native libraries or archives
node scripts/build.mjs --release --clean  # distribution build
```

Build mode, signing status and signing profile are separate. `--clean` clears build outputs. `--strict-runtime-manifest` checks the manifest without selecting release mode. `--release` (or `--build-mode release`) selects release mode, requires a matching manifest and runs the asset audit. For that local mode, check the version and verify `app.debug=false` in the `module.json` inside `entry/build/default/outputs/default/entry-default-unsigned.hap`.

- `build-profile.json5` is gitignored and generated from `build-profile.example.json5` on first build; configure local debug signing (including device UDID).
- **Release-signed HAPs cannot be installed with `hdc install`** (`9568322`); GitHub Releases ship an unsigned ARM64 HAP for self-signing with a debug certificate.

## Tests

Install test dependencies (including TypeScript) from the repository root. Full HTTPS redirect coverage requires OpenSSL and a usable configuration. Set `OPENSSL` and `OPENSSL_CONF` if needed. The release audit requires `zstd` on PATH for compressed archives. Use Linux or WSL if the Windows environment cannot handle the stream or create symlinks.

```bash
npm install --no-audit --no-fund
node scripts/test.cjs                  # host-side test suite
node scripts/test-fetch-polyfill.cjs   # fetch polyfill tests
node tests/fetch-redirect.cjs          # redirect security tests
node scripts/runtime-manifest.mjs check # requires all runtime archives
npm run secrets:scan                   # secret scan
npm run audit:release
```

Only for CI without build outputs, use `node scripts/runtime-manifest.mjs check --allow-missing`. It skips the check only when all required archives are absent. Partial sets fail. Keep the strict check for packaging and release.

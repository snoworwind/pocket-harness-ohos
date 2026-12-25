# Build, sign and test Pocket Harness

[Home](../README.en.md) · [简体中文](BUILD.md)

## 1. Native runtime (WSL / Linux)

Use a separate Ubuntu 24.04 x86_64 container or VM. Run the [build script](../scripts/build-all-native-linux.sh) from a Linux checkout with LF line endings and no spaces in the path, such as `/build/pocket-harness-ohos`. It uses root or sudo to install packages, add LLVM and NodeSource repositories, download the SDK and toolchains, and configure IEC. Budget 150 GiB of disk, 16 GiB of memory and additional swap. Keep signing materials out of this checkout.

**Host Node for the engine.** Preinstall Node 26.15.0 on the Linux build host. The bootstrap script accepts Node 22+ and may install 22.x, but DSH 0.3.0-rc.5 declares `^24.22.3 || >=26.13.1` for the Node process used to dump the SDK and Web profiles. The target version comes from `native/iec/scripts/lib/node-version.sh`. The Node 18+ requirement below applies to the HAP script.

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
bash scripts/build-all-native-linux.sh --only-step node  # Node 26.15.0 (--jitless)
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

1. [Build HAP](https://github.com/snoworwind/pocket-harness-ohos/actions/workflows/build-hap.yml) runs on pushes to `main` or by manual dispatch. It builds an **unsigned ARM64 Debug HAP** from a clean source archive in a fresh Ubuntu Docker container with read-only repository access. Copy the `run_id` from the run summary. The HAP and `build.json` stay in Artifacts for seven days. No signing credentials or personal token are needed.
2. For a new version, increase both `versionName` and `versionCode` and update the version tables before building. Manually run [Draft Release](https://github.com/snoworwind/pocket-harness-ohos/actions/workflows/draft-release.yml) on `main` with the successful build's `run_id`. Optional Markdown in `changes` replaces the default list of commit subjects since the last published release. Only a successful build of the current `main` commit is eligible. Existing tags, drafts and releases are rejected. The workflow verifies the HAP and native ZIP, attaches both files to a draft and records their SHA-256 digests. Review and publish manually on the Releases page.

Both workflows verify GitHub digests for the latest stable Release. The build reuses its six runtime archives, engine checksum and ARM64 libraries. Plugins, UI and the manifest come from the current commit. The checks compare all archives and allocated ELF sections after packaging. Changes to native sources, related build scripts or the manifest require a full asset rebuild as described in section 1. Rerun Build HAP if the baseline changes or the artifact expires.

The [build script](../scripts/ci/build-hap.sh) pins both part hashes from a [third-party mirror of Command Line Tools 6.1.1.280](https://github.com/ErBWs/ohos-sdk/releases/tag/6.1.1.280). The mirror hashes have no independent Huawei signature verification. The workflow checks HarmonyOS SDK `6.1.1.125 Release`, minimum API 18, target API 24 and `app.debug=true`. Only the source copy and read-only assets are mounted in Docker. GitHub credentials stay outside.

### Local builds and signing

**Already downloaded a release?** Skip compilation. Use the DevEco Studio signing tools to sign the unsigned HAP with a debug certificate for `com.snoworwind.phoh` and a debug profile that includes your device UDID. Connect the device and run `hdc install -r "entry-default-signed.hap"` with the actual path to the signed HAP.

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

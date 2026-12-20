# Build, sign and test Pocket Harness

[Home](../README.en.md) · [简体中文](BUILD.md)

## 1. Native runtime (WSL / Linux)

Use a separate Ubuntu 24.04 x86_64 container or VM. Run the [build script](../scripts/build-all-native-linux.sh) from a Linux checkout with LF line endings and no spaces in the path, such as `/build/pocket-harness-ohos`. It uses root or sudo to install packages, add LLVM and NodeSource repositories, download the SDK and toolchains, and configure IEC. Budget 150 GiB of disk, 16 GiB of memory and additional swap. Keep signing materials out of this checkout.

```bash
bash scripts/build-all-native-linux.sh -j 4
```

The 22 stages build Node, native addons, CLI libraries, QEMU and LibreOffice, then validate the manifest, SDK and Web profiles, and release assets. This **does not build or sign a HAP**. If building the HAP elsewhere, transfer the generated libraries in `entry/libs/arm64-v8a/` and the archives and generated manifest in `entry/src/main/resources/rawfile/tools/`. Keep the plugin source directories intact.

The `linuxuser` step runs the [isolated Docker build](LINUX-USER-MVP.md#build-linuxuser) with the local SDK. If Docker is unavailable inside your build container, run the script outside it with the same SDK, copy the resulting library into the container and set `LINUXUSER_PREBUILT=/path/to/libqemu-aarch64.so`. Both paths check the architecture, both entry points and a source fingerprint. Rebuild older libraries that lack this fingerprint. Set `LINUXUSER_TEST_ALPINE=1` for an extended regression run when building QEMU from source.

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

**Individual build steps** (with a configured toolchain):

```bash
bash native/toolchain/build-node24.sh        # Node 26.15.0 (--jitless)
bash native/build-bash.sh                    # Bash 5.3
bash native/iec/scripts/build_toybox.sh      # toybox
bash native/iec/scripts/build_libarchive.sh  # libarchive
bash native/iec/scripts/optional/build_git.sh # Git (with HTTPS)
bash native/iec/scripts/optional/build_wasm.sh # wasm (ARM64, WAMR interpreter)
bash native/wasm-node/build.sh                # jitless bridge, requires matching Node sources
bash native/iec/scripts/optional/build_wasm_tools.sh # WABT + Binaryen, requires LLVM 22 from the node step
bash native/iec/scripts/optional/build_wasm_cc.sh    # Wasm-target Clang/LLD and sysroot
# Additional tools: native/iec/scripts/optional/ ; ARM64 LibreOffice: docs/LIBREOFFICE-OHOS-BUILD.md
bash scripts/build-all-native-linux.sh --only-step linuxuser  # use the same NATIVE_ROOT
bash scripts/pack-native.sh                  # stage native libs + engine archive into entry/
```

**Testing or updating the interpreter:** In a fresh, isolated Ubuntu 24.04 Docker container under WSL, run `bash native/iec/scripts/optional/build_wasm.sh --host-test` for Linux tests (C compiler, CMake, patch, curl, Python 3 and wabt required). Set `OHOS_SDK` to the Linux SDK and omit `--host-test` to cross-compile. Copy `native/iec/platform/ohos/har/libs/arm64-v8a/libwasmcmd.so` to `entry/libs/arm64-v8a/` on its own only if the rest of the Wasm runtime already matches. `node scripts/runtime-manifest.mjs check` checks archives and the manifest, not the native ABI.

For the first upgrade from an older version, also update the Python archive from `build_python.sh` (including `pocket_wasm.py`), `libwasmtools.so`, `wasm-cc.tar.zst` and `wasm-bridge.tar.zst`. Make sure the `node` step is ready and rebuild the Python and `cli-c-tools` steps before `pack`, rather than reusing old completion markers. For a bridge-only update run `bash scripts/pack-wasm-bridge.sh` after building it. Run `node scripts/runtime-manifest.mjs sync` whenever archives change. See [Node](WASM-NODE.md), [Python](WASM-PYTHON.md), [components](WASM-COMPONENT.md), [tools](WASM-TOOLS.md) and [C/C++](WASM-CC.md) for host checks.

For x86_64 emulators, see [docs/X86_64-BUILD.md](X86_64-BUILD.md).

<a id="hap"></a>

## 2. Build, sign and install the HAP

**Already downloaded a release?** Skip compilation. Use the DevEco Studio signing tools to sign the unsigned HAP with a debug certificate for `com.snoworwind.phoh` and a debug profile that includes your device UDID. Connect the device and run `hdc install -r <signed-hap-path>`.

**Building from source?** Install Node 18+ and DevEco Studio on Windows, macOS or Linux, then run from the repository root:

```bash
# Rebuild only if terminal artifacts are missing or unusable, or native terminal sources, dependency versions or build flags changed
wsl -u root bash scripts/build-terminal-libghostty-vt-docker.sh
# Normally start here: the HAP build reuses the terminal static library and headers
node scripts/build.mjs --deveco-home "<DevEco install dir>"
node scripts/build.mjs --clean               # after changing native libs or archives
```

- `libdsh_terminal.so` is now built from `terminal_napi.cpp` + `terminal_core.cpp` and statically links `libghostty-vt.a`; if `native/terminal/libghostty-vt/prebuilt/` is missing, hvigor/CMake fails and prompts you to run the Docker script above first (see [Terminal docs](TERMINAL.md)).
- `build-profile.json5` is gitignored and generated from `build-profile.example.json5` on first build; configure local debug signing (including device UDID).
- **Release-signed HAPs cannot be installed with `hdc install`** (`9568322`); GitHub Releases ship an unsigned ARM64 HAP for self-signing with a debug certificate.

## Tests

```bash
node scripts/test.cjs                  # host-side test suite
node scripts/test-fetch-polyfill.cjs   # fetch polyfill tests
node tests/fetch-redirect.cjs          # redirect security tests
node scripts/runtime-manifest.mjs check # verify the manifest when archives are present
npm run secrets:scan                   # secret scan
npm run audit:release
```

# Pocket Harness · HarmonyOS Native Edition

English | [简体中文](README.md)

> **Unofficial project.** Maintained by the community; not affiliated with, sponsored by, or endorsed by DeepSeek. "DeepSeek", "DeepSeek Harness" and the whale logo belong to DeepSeek. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for licensing and third-party components.

This project packages the **official DeepSeek Harness** as a HarmonyOS app. The UI is the official web GUI (`dsh --profile web`), with the agent loop, tools, approvals, sessions and workspaces provided by `@deepseek-ai/dsh`. Node, Bash, Git, Python, ripgrep, LibreOffice and other CLI tools are cross-compiled for `aarch64-linux-ohos` and bundled inside the HAP — no adb, Termux or remote server required. The built-in terminal is rendered natively with libvterm in the right sidebar.

| Item | Value |
| --- | --- |
| App name | Pocket Harness |
| Bundle | `com.snoworwind.phoh` |
| Version | `0.1.2.2` (versionCode 13) |
| Min / target API | HarmonyOS 5.1.0 (API 18) / API 24 |
| Engine | `@deepseek-ai/dsh` 0.2.2-rc.5 (web profile) |
| Main runtime | Node 24.22.1 (`--jitless`), Bash 5.3, Git 2.56.0, CPython 3.12.14, ripgrep 14.1.1, LibreOffice (ARM64), toybox, libarchive, curl, jq, gh, Git LFS, Vim, etc. (full list in [docs/SOURCES.md](docs/SOURCES.md)) |
| Distribution | GitHub Release: unsigned ARM64 HAP + ARM64 native libraries (**no AppGallery release planned**) |

## Screenshots

| Home | Settings |
| :---: | :---: |
| <a href="docs/images/home.jpg"><img src="docs/images/home.jpg" width="320" alt="Home: workspace, mode switcher and prompt box"></a> | <a href="docs/images/settings.jpg"><img src="docs/images/settings.jpg" width="320" alt="Settings: general"></a> |

| Built-in terminal | File browser |
| :---: | :---: |
| <a href="docs/images/terminal.jpg"><img src="docs/images/terminal.jpg" width="320" alt="Built-in terminal in the right sidebar"></a> | <a href="docs/images/files.jpg"><img src="docs/images/files.jpg" width="320" alt="File browser in the right sidebar"></a> |

## Features

- **Official Web GUI**: agent loop, tool calls, approvals, sessions and workspaces run on the upstream engine, with port reuse and client state restoration across launches.
- **Native terminal**: closable right-sidebar PTY tab with job control (`Ctrl-Z`, `fg`, `bg`), libvterm rendering, and automatic working-directory tracking.
- **Built-in toolchain**: cross-compiled CLI tools and Python 3.12 runtime; ARM64 ships LibreOffice tools (`office` skill) by default, plus an isolated ArkWeb Agent browser (`dsh-harmony-browser`, available under `auto` / `danger-full-access` presets).
- **HarmonyOS integration**: priority-based back gesture, immersive/system bar toggle, selection quote positioning, main-thread attachment upload hook, and native image processing (`harmony_image.node`).
- **No-JIT & TLS trust**: pure-JS `fetch` polyfill for `--jitless` Node; full TLS verification with Mozilla roots plus optional `extra-ca.pem`.

## Layout

```text
entry/src/main/ets/   ArkTS shell, Web container, libvterm terminal view & runtime manager
plugins/              DSH plugins (terminal, Agent browser, HarmonyOS adaptation)
native/               IEC execution core, libvterm terminal, Node/addon cross-build scripts
scripts/              HAP build, native packaging, runtime manifest & test scripts
docs/                 Architecture, validation records, provenance & security docs
```

## Building & Signing

### 1. Native runtime (WSL / Linux)

```bash
bash native/toolchain/build-node24.sh        # Node 24.22.1 (--jitless)
bash native/build-bash.sh                    # Bash 5.3
bash native/iec/scripts/build_toybox.sh      # toybox
bash native/iec/scripts/build_libarchive.sh  # libarchive
bash native/iec/scripts/optional/build_git.sh # Git (with HTTPS)
# Additional tools: native/iec/scripts/optional/ ; ARM64 LibreOffice: docs/LIBREOFFICE-OHOS-BUILD.md
bash scripts/pack-native.sh                  # stage native libs + engine archive into entry/
```

For x86_64 emulators, see [docs/X86_64-BUILD.md](docs/X86_64-BUILD.md).

### 2. Build HAP (Windows / macOS / Linux, requires Node 18+ and DevEco Studio)

```bash
node scripts/build.mjs --deveco-home "<DevEco install dir>"
node scripts/build.mjs --clean               # after changing native libs or archives
```

- `build-profile.json5` is gitignored and generated from `build-profile.example.json5` on first build; configure local debug signing (including device UDID).
- **Release-signed HAPs cannot be installed with `hdc install`** (`9568322`); GitHub Releases ship an unsigned ARM64 HAP for self-signing with a debug certificate.

## Tests

```bash
node scripts/test.cjs                  # host-side test suite
node scripts/test-fetch-polyfill.cjs   # fetch polyfill tests
node tests/fetch-redirect.cjs          # redirect security tests
node scripts/runtime-manifest.mjs check # verify the manifest when archives are present
npm run secrets:scan                   # secret scan
```

## Known Limitations

- The app unpacks the runtime on first launch, when the runtime version changes, or if installation checks fail. Updates limited to native libraries (including the terminal) or shell plugins can reuse the existing runtime. Measured normal cold start (excluding unpacking) on Mate 80 Pro Max is about 6 s (down from 11–15 s previously); see the [validation notes](docs/VALIDATION.md) for current test coverage.
- `dsh web` binds `127.0.0.1` only; OS-level process sandboxing (bwrap / Landlock) is unavailable on HarmonyOS, so boundaries rely on permission presets and tool switches.
- No on-device `make`/`cc`/`gcc`; pip/npm packages with native extensions must be prebuilt on a build host.
- Background keep-alive uses a location continuous task (requires approximate-location permission; denying it only affects background survival).
- Not included: MCP console, voice, plugin marketplace, and persistent background execution.

## Docs & Licensing

- Architecture & runtime patches: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- Device validation log: [docs/VALIDATION.md](docs/VALIDATION.md)
- Component provenance & security: [docs/SOURCES.md](docs/SOURCES.md) · [docs/SECURITY.md](docs/SECURITY.md)
- License: original code under MIT ([LICENSE](LICENSE)); upstream and third-party notices in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and `LICENSES/`.

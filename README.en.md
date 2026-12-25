# Pocket Harness · HarmonyOS Native Edition

[简体中文](README.md) · English · [Download a release](https://github.com/snoworwind/pocket-harness-ohos/releases)

Run the official DeepSeek Harness web interface on HarmonyOS. The app includes a native terminal, Git, Python and LibreOffice. No separate runtime server is required.

> **Unofficial community project.** Not affiliated with, sponsored by or endorsed by DeepSeek. The DeepSeek and DeepSeek Harness names and the whale logo belong to DeepSeek.

## At a Glance

- **Official Harness runs locally on your phone** — Keep the official Web GUI, agent loop, tool calls, approvals, sessions and workspaces. No Termux, adb or remote server required.
- **Native tools keep everyday tasks responsive** — Harness runs on a native HarmonyOS build of Node.js. Git, Python 3.12 and ripgrep also run natively, so the agent can search code, review changes and run scripts without emulation overhead.
- **[Run Linux software with built-in QEMU](docs/USAGE.en.md#linux-user)** — On ARM64 devices, the QEMU compatibility layer lets you use supported ARM64 Linux command-line tools without recompiling them for HarmonyOS. Dynamically linked programs require matching musl or glibc libraries.
- **A ready-to-use toolchain** — The app also includes Bash, Git LFS, OpenSSH, jq, gh, LibreOffice and more for working with code, files and documents on your device.
- **[On-device Wasm development](docs/USAGE.en.md#wasm)** (ARM64): Compile C/C++ or WAT to Wasm, inspect, optimize and run modules in the terminal, or call exported functions from Python or Node.js.
- **Native terminals**: Each chat session has its own set of sidebar tabs for running multiple independent Bash shells. Each shell starts in the current workspace, uses libghostty-vt for rendering and supports job control with `Ctrl-Z`, `fg` and `bg`.
- **Agent tools for documents and the web**: Convert, recalculate and render documents with the bundled LibreOffice tools, and use the isolated ArkWeb browser for forms, keyboard input, scrolling, screenshots, uploads, downloads, iframes and Shadow DOM. XLSX and PPTX charts may appear blank even after a successful export. [Check the output visually](docs/USAGE.en.md#office-charts).
- **Tuned for HarmonyOS**: Back gestures, keyboard insets, system bars, selection quoting and native image handling are integrated so the official interface feels natural on a phone.
- **Background continuity**: The agent browser keeps running independently of the sidebar, with a top status bar to inspect or stop it. Optional background keepalive lets long-running tasks continue without staying in the foreground.

| Version | Minimum / target API | Engine |
| --- | --- | --- |
| `0.2.3.6` (versionCode 31) | HarmonyOS 5.1.0 (API 18) / API 24 | `@deepseek-ai/dsh` 0.3.0-rc.5 |

## Building & Signing

- **Install on a device:** [Download the unsigned ARM64 HAP](https://github.com/snoworwind/pocket-harness-ohos/releases) and [sign it](docs/BUILD.en.md#hap) with a debug certificate and a profile containing your device UDID. No AppGallery release is planned.
- **Build from source:** [One-command ARM64 build, recovery and tests](docs/BUILD.en.md) · [LibreOffice](docs/LIBREOFFICE-OHOS-BUILD.md) · [x86_64 emulator prerequisites and gaps](docs/X86_64-BUILD.md)

## Documentation

| Topic | Links |
| --- | --- |
| Using the app | [Features and limitations](docs/USAGE.en.md) · [Terminal](docs/TERMINAL.md) · [Browser](docs/BROWSER.md) |
| Permissions and compatibility | [Security](docs/SECURITY.md) · [Device validation](docs/VALIDATION.md) |
| Supply chain | [SBOM generation and vulnerability reports](docs/SBOM.md) |
| Contributing | [Architecture](docs/ARCHITECTURE.md) · [Project conventions](AGENTS.md) · [Component sources](docs/SOURCES.md) |
| Source code | [ArkTS UI](entry/src/main/ets/) · [Plugins](plugins/) · [Native runtime](native/) · [Build scripts](scripts/) |

## Screenshots

| Home | Settings | File preview |
| :---: | :---: | :---: |
| <a href="docs/images/home.jpg"><img src="docs/images/home.jpg" width="240" alt="Workspace and prompt"></a> | <a href="docs/images/settings.jpg"><img src="docs/images/settings.jpg" width="240" alt="HarmonyOS settings"></a> | <a href="docs/images/files.jpg"><img src="docs/images/files.jpg" width="240" alt="Sidebar file preview"></a> |

Original code: [MIT](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [Component licenses](LICENSES/)

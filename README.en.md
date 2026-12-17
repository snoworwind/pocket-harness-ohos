# Pocket Harness · HarmonyOS Native Edition

[简体中文](README.md) · English · [Download a release](https://github.com/snoworwind/pocket-harness-ohos/releases)

Run the official DeepSeek Harness web interface on HarmonyOS. The app includes a native terminal, Git, Python and LibreOffice. No separate runtime server is required.

> **Unofficial community project.** Not affiliated with, sponsored by or endorsed by DeepSeek. The DeepSeek and DeepSeek Harness names and the whale logo belong to DeepSeek.

| Version | Minimum / target API | Engine |
| --- | --- | --- |
| `0.2.2.1` (versionCode 21) | HarmonyOS 5.1.0 (API 18) / API 24 | `@deepseek-ai/dsh` 0.3.0-rc.2 |

## Building & Signing

- **Install on a device:** [Download the unsigned ARM64 HAP](https://github.com/snoworwind/pocket-harness-ohos/releases) and [sign it](docs/BUILD.en.md#hap) with a debug certificate and a profile containing your device UDID. No AppGallery release is planned.
- **Build from source:** [One-command ARM64 build, recovery and tests](docs/BUILD.en.md) · [LibreOffice](docs/LIBREOFFICE-OHOS-BUILD.md) · [x86_64 emulator](docs/X86_64-BUILD.md)

## Documentation

| Topic | Links |
| --- | --- |
| Using the app | [Features and limitations](docs/USAGE.en.md) · [Terminal](docs/TERMINAL.md) · [Browser](docs/BROWSER.md) |
| Permissions and compatibility | [Security](docs/SECURITY.md) · [Device validation](docs/VALIDATION.md) · [Browser checks](docs/BROWSER-VERIFY.md) |
| Contributing | [Architecture](docs/ARCHITECTURE.md) · [Project conventions](AGENTS.md) · [Component sources](docs/SOURCES.md) |
| Source code | [ArkTS UI](entry/src/main/ets/) · [Plugins](plugins/) · [Native runtime](native/) · [Build scripts](scripts/) |

## Screenshots

| Home | Settings | File preview |
| :---: | :---: | :---: |
| <a href="docs/images/home.jpg"><img src="docs/images/home.jpg" width="240" alt="Workspace and prompt"></a> | <a href="docs/images/settings.jpg"><img src="docs/images/settings.jpg" width="240" alt="HarmonyOS settings"></a> | <a href="docs/images/files.jpg"><img src="docs/images/files.jpg" width="240" alt="Sidebar file preview"></a> |

Original code: [MIT](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [Component licenses](LICENSES/)

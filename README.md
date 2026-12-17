# Pocket Harness · HarmonyOS 原生版

简体中文 · [English](README.en.md) · [下载发行版](https://github.com/snoworwind/pocket-harness-ohos/releases)

在鸿蒙设备上运行官方 DeepSeek Harness Web 界面。应用内置原生终端、Git、Python 和 LibreOffice，无需另搭运行服务器。

> **非官方社区项目**，与 DeepSeek 无隶属、赞助或背书关系。DeepSeek、DeepSeek Harness 名称及鲸鱼标识归 DeepSeek 所有。

| 版本 | 最低 / 目标系统 API | 引擎 |
| --- | --- | --- |
| `0.2.2.1`（versionCode 21） | HarmonyOS 5.1.0（API 18）/ API 24 | `@deepseek-ai/dsh` 0.3.0-rc.2 |

## 构建与签名

- **安装到真机**：[下载 ARM64 未签名 HAP](https://github.com/snoworwind/pocket-harness-ohos/releases)，按[签名说明](docs/BUILD.md#hap)使用包含设备 UDID 的调试证书和 Profile。暂不计划上架应用市场。
- **从源码构建**：[一键编译 ARM64、断点续跑与测试](docs/BUILD.md) · [LibreOffice 专项构建](docs/LIBREOFFICE-OHOS-BUILD.md) · [x86_64 模拟器](docs/X86_64-BUILD.md)

## 文档导航

| 我想了解 | 入口 |
| --- | --- |
| 日常使用 | [功能与限制](docs/USAGE.md) · [终端](docs/TERMINAL.md) · [浏览器](docs/BROWSER.md) |
| 权限与兼容性 | [安全边界](docs/SECURITY.md) · [真机验收](docs/VALIDATION.md) · [浏览器验证](docs/BROWSER-VERIFY.md) |
| 参与开发 | [架构](docs/ARCHITECTURE.md) · [工程约定](AGENTS.md) · [组件来源](docs/SOURCES.md) |
| 阅读源码 | [ArkTS 界面](entry/src/main/ets/) · [插件](plugins/) · [原生运行时](native/) · [构建脚本](scripts/) |

## 截图

| 主界面 | 通用设置 | 文件预览 |
| :---: | :---: | :---: |
| <a href="docs/images/home.jpg"><img src="docs/images/home.jpg" width="240" alt="工作区与输入框"></a> | <a href="docs/images/settings.jpg"><img src="docs/images/settings.jpg" width="240" alt="鸿蒙适配开关"></a> | <a href="docs/images/files.jpg"><img src="docs/images/files.jpg" width="240" alt="侧栏文件预览"></a> |

原创代码采用 [MIT 许可证](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md) · [组件许可证](LICENSES/)

# Pocket Harness · HarmonyOS 原生版

简体中文 · [English](README.en.md) · [下载发行版](https://github.com/snoworwind/pocket-harness-ohos/releases)

在鸿蒙设备上运行官方 DeepSeek Harness Web 界面。应用内置原生终端、Git、Python 和 LibreOffice，无需另搭运行服务器。

> **非官方社区项目**，与 DeepSeek 无隶属、赞助或背书关系。DeepSeek、DeepSeek Harness 名称及鲸鱼标识归 DeepSeek 所有。

## 亮点概览

- **官方 Harness 在手机上本地运行**　保留官方 Web GUI、Agent Loop、工具调用、审批与会话工作区，无需 Termux、adb 或远程服务器。
- **核心工具原生运行，日常操作更流畅**　Harness 使用专为鸿蒙编译的 Node.js 运行时。Git、Python 3.12 和 ripgrep 也采用鸿蒙原生版本，让 Agent 在搜索代码、查看变更和运行脚本时省去模拟执行的开销。
- **[内置 QEMU 兼容层，按需运行 Linux 软件](docs/USAGE.md#linux-user)**　ARM64 版还能运行同架构的 Linux 命令行工具，无需为鸿蒙重新编译。动态链接程序需另备匹配的 musl 或 glibc 运行库。
- **开箱即用的工具链**　应用还自带 Bash、Git LFS、[OpenSSH](docs/USAGE.md#openssh)、jq、gh、LibreOffice 等工具，可直接在设备上处理代码、文件和文档。
- **[在设备上开发 Wasm](docs/USAGE.md#wasm)**（ARM64）：把 C/C++ 或 WAT 编译成 Wasm，在终端检查、优化和运行模块，也可从 Python 或 Node.js 调用导出函数。
- **原生终端**：每个聊天会话都有自己的侧栏终端标签，可同时打开多个独立的 Bash。新终端从当前工作区启动，由 libghostty-vt 绘制，支持 `Ctrl-Z` / `fg` / `bg` 作业控制。
- **Agent 可处理文档与网页**：通过 LibreOffice 工具转换、重算和渲染文档；隔离的 ArkWeb 浏览器支持表单、键盘、滚动、截图、上传下载、iframe 和 Shadow DOM 等操作。XLSX、PPTX 转换成功时图表仍可能空白，请[目视检查输出](docs/USAGE.md#office-charts)。
- **为鸿蒙操作习惯适配**：处理返回手势、输入法、系统栏、选区引用和原生图片，让官方界面在手机上更自然。
- **后台也能继续工作**：Agent 浏览器独立于侧栏在后台运行，顶部状态条可随时查看或停止；可选后台保活让长任务不必一直停留在前台。

| 版本 | 最低 / 目标系统 API | 引擎 |
| --- | --- | --- |
| `0.2.3.6`（versionCode 31） | HarmonyOS 5.1.0（API 18）/ API 24 | `@deepseek-ai/dsh` 0.3.0-rc.5 |

## 构建与签名

- **安装到真机**：[下载 ARM64 未签名 HAP](https://github.com/snoworwind/pocket-harness-ohos/releases)，按[签名说明](docs/BUILD.md#hap)使用包含设备 UDID 的调试证书和 Profile。暂不计划上架应用市场。
- **从源码构建**：[一键编译 ARM64、断点续跑与测试](docs/BUILD.md) · [LibreOffice 专项构建](docs/LIBREOFFICE-OHOS-BUILD.md) · [x86_64 模拟器前提与缺口](docs/X86_64-BUILD.md)

## 文档导航

| 我想了解 | 入口 |
| --- | --- |
| 日常使用 | [功能与限制](docs/USAGE.md) · [终端](docs/TERMINAL.md) · [浏览器](docs/BROWSER.md) |
| 权限与兼容性 | [安全边界](docs/SECURITY.md) · [真机验收](docs/VALIDATION.md) |
| 供应链安全 | [生成 SBOM 与查看漏洞扫描结果](docs/SBOM.md) |
| 参与开发 | [架构](docs/ARCHITECTURE.md) · [工程约定](AGENTS.md) · [组件来源](docs/SOURCES.md) |
| 阅读源码 | [ArkTS 界面](entry/src/main/ets/) · [插件](plugins/) · [原生运行时](native/) · [构建脚本](scripts/) |

## 截图

| 主界面 | 通用设置 | 文件预览 |
| :---: | :---: | :---: |
| <a href="docs/images/home.jpg"><img src="docs/images/home.jpg" width="240" alt="工作区与输入框"></a> | <a href="docs/images/settings.jpg"><img src="docs/images/settings.jpg" width="240" alt="鸿蒙适配开关"></a> | <a href="docs/images/files.jpg"><img src="docs/images/files.jpg" width="240" alt="侧栏文件预览"></a> |

原创代码采用 [MIT 许可证](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md) · [组件许可证](LICENSES/)

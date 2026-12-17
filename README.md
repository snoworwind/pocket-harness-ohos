# Pocket Harness · HarmonyOS 原生版

[English](README.en.md) | 简体中文

> **非官方项目**：由社区维护，与 DeepSeek 没有隶属、赞助或背书关系。"DeepSeek"、"DeepSeek Harness" 名称及鲸鱼标识归 DeepSeek 所有。许可与第三方组件声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

把**官方 DeepSeek Harness** 搬进鸿蒙应用：界面直接使用官方 Web GUI（`dsh --profile web`），Agent Loop、工具调用、审批、会话与工作区由 `@deepseek-ai/dsh` 提供；Node、Bash、Git、Python、ripgrep、LibreOffice 等交叉编译为 `aarch64-linux-ohos` 原生库随 HAP 安装，无需 adb、Termux 或远程服务器。右侧栏内置基于 libvterm 原生绘制的 PTY 终端。

| 项目 | 值 |
| --- | --- |
| 应用名 | Pocket Harness |
| 包名 | `com.snoworwind.phoh` |
| 版本 | `0.2.2.1`（versionCode 21） |
| 最低 / 目标 API | HarmonyOS 5.1.0（API 18）/ API 24 |
| 引擎 | `@deepseek-ai/dsh` 0.3.0-rc.2（web profile） |
| 主要运行时 | Node 26.15.0（`--jitless`）、Bash 5.3、Git 2.56.0、CPython 3.12.14、ripgrep 14.1.1、LibreOffice（ARM64）、toybox、libarchive、curl、jq、gh、Git LFS、Vim 等（完整清单见 [docs/SOURCES.md](docs/SOURCES.md)） |
| 分发方式 | GitHub Release：未签名 arm64 HAP + arm64 原生库（**暂不计划上架华为应用市场**） |

## 截图

| 主界面 | 通用设置 | 文件预览 |
| :---: | :---: | :---: |
| <a href="docs/images/home.jpg"><img src="docs/images/home.jpg" width="240" alt="主界面：工作区、模式选择与输入框"></a> | <a href="docs/images/settings.jpg"><img src="docs/images/settings.jpg" width="240" alt="设置：通用设置与鸿蒙适配开关"></a> | <a href="docs/images/files.jpg"><img src="docs/images/files.jpg" width="240" alt="右侧栏文件预览"></a> |

## 核心功能

- **官方 Web GUI**：Agent Loop、工具调用、审批、会话与工作区全部走官方引擎，端口跨启动复用并恢复客户端状态。
- **原生终端**：右侧栏可关闭 PTY 终端，支持作业控制（`Ctrl-Z`/`fg`/`bg`）、libvterm 绘制及工作目录随会话自动跟随。
- **内置工具链**：交叉编译原生命令行工具与 Python 3.12 运行时；ARM64 默认内置 LibreOffice 文档工具（`office` skill），并提供隔离 ArkWeb 的 Agent 浏览器（`dsh-harmony-browser`，`auto` / `danger-full-access` 预设可用）。
- **鸿蒙交互适配**：按浮层优先级响应返回手势、沉浸式/系统栏切换、选区引用避让、主线程附件上传及原生图片处理（`harmony_image.node`）。
- **无 JIT 与 TLS 信任**：注入纯 JS `fetch` 补丁适配 `--jitless` Node；使用 Mozilla 根证书 + 可选 `extra-ca.pem` 校验 TLS。

## 目录结构

```text
entry/src/main/ets/   ArkTS 壳层、Web 容器、libvterm 终端视图与运行时管理
plugins/              DSH 侧插件（终端集成、Agent 浏览器、鸿蒙适配）
native/               IEC 执行核、libvterm 终端、Node/原生插件交叉编译脚本
scripts/              HAP 构建、原生打包、运行时清单校验与测试脚本
docs/                 架构说明、真机验收、组件来源与安全边界文档
```

## 构建与签名

### 1. 原生运行时（WSL / Linux）

**从源码一键构建 ARM64**：在独立的 Ubuntu 24.04 x86_64 容器或虚拟机中，进入本仓库的 Linux 工作副本（建议 `/build/pocket-harness-ohos`，使用 LF、路径不含空格）。[构建脚本](scripts/build-all-native-linux.sh) 会使用 root 或 sudo 安装系统依赖、添加 LLVM 和 NodeSource 等软件源、下载 SDK 和工具链，并写入本地 IEC 配置。建议预留 150 GiB 磁盘、16 GiB 内存和额外交换空间。不要直接在存放签名材料的工作副本中运行。

```bash
bash scripts/build-all-native-linux.sh -j 4
```

脚本按 20 个阶段构建 Node、原生插件、命令库及 LibreOffice，再打包到 `entry/libs/arm64-v8a/` 和 `entry/src/main/resources/rawfile/tools/`，检查清单、SDK/Web 引擎配置和发布资产。**不生成或签名 HAP**。在另一台机器构建 HAP 时，同步这两处的构建产物和生成的运行时清单，保留源码插件。

- 网络受限时可加 `--use-cn-mirror`（LLVM、Go、Rustup；仍需访问 GitHub 和 npm）。可分别设置 `JOBS=8 NODE_JOBS=4 LO_JOBS=4` 代替 `-j 4`。
- 中断后在同一环境重跑原命令。默认日志在 `/var/tmp/deepseek-harmony-native/logs/build-all/master.log`，LibreOffice 详细进度在 `/build/libreoffice/logs/make.log`。容器需保留自身及 `/build`、`/var/tmp` 数据。
- `--list-steps` 列出阶段，`--only-step pack` 在已有完整产物上重新打包。若引擎清单因 npm 传递依赖变化而不匹配，优先还原依赖；确认接受变化后在原命令追加 `--refresh-ship-list`，检查 `git diff -- scripts/engine-ship-files.txt`。更多选项见 `--help`。

**高并行构建示例**：以下参数在 Windows + WSL2 Ubuntu + Docker（Ubuntu 24.04）环境中完成过全量构建。宿主机 CPU 为 16 核 32 线程，WSL2 可用 32 个逻辑处理器、15 GiB 内存和 19 GiB Swap。

```bash
JOBS=24 NODE_JOBS=10 LO_JOBS=10 \
  bash scripts/build-all-native-linux.sh --use-cn-mirror
```

通用任务使用 24 路并行，Node 和 LibreOffice 分别设为 10。不要同时传 `-j`，否则会覆盖这三个值。内存紧张时优先降低 `NODE_JOBS` 和 `LO_JOBS`。

**手动分步构建**（已配置工具链时）：

```bash
bash native/toolchain/build-node24.sh        # Node 26.15.0（--jitless）
bash native/build-bash.sh                    # Bash 5.3
bash native/iec/scripts/build_toybox.sh      # toybox
bash native/iec/scripts/build_libarchive.sh  # libarchive
bash native/iec/scripts/optional/build_git.sh # Git（含 HTTPS）
# 其它可选工具见 native/iec/scripts/optional/；ARM64 LibreOffice 见 docs/LIBREOFFICE-OHOS-BUILD.md
bash scripts/pack-native.sh                  # 打包原生库与引擎归档到 entry/
```

x86_64 模拟器运行时构建见 [docs/X86_64-BUILD.md](docs/X86_64-BUILD.md)。

### 2. 构建 HAP（Windows / macOS / Linux，需 Node 18+ 与 DevEco Studio）

```bash
node scripts/build.mjs --deveco-home "<DevEco 安装目录>"
node scripts/build.mjs --clean               # 改动原生库或归档后使用
```

- `build-profile.json5` 已由 `.gitignore` 忽略，首次构建由 `build-profile.example.json5` 生成；需在本地配置调试签名（含设备 UDID）。
- **release 签名的 HAP 无法通过 `hdc install` 安装**（会报 `9568322`）；GitHub Release 提供未签名 arm64 HAP，需自行用调试证书签名安装。

## 测试与校验

```bash
node scripts/test.cjs                  # 宿主侧自动化测试
node scripts/test-fetch-polyfill.cjs   # fetch 补丁测试
node tests/fetch-redirect.cjs          # 重定向安全测试
node scripts/runtime-manifest.mjs check # 有运行时归档时校验清单
npm run secrets:scan                   # 敏感信息扫描
```

## 已知边界

- 首次启动、运行时版本变化或安装校验失败时会解包。只更新原生库（如终端）或壳层插件时，覆盖安装后可复用已有运行时。Mate 80 Pro Max 实测普通冷启动（不含解包）约 6 秒，详细测量范围见[验证说明](docs/VALIDATION.md)。
- `dsh web` 仅监听 `127.0.0.1`；进程级沙箱（bwrap / Landlock）在鸿蒙不可用，能力边界依赖 permission preset 与工具开关。
- 设备端无 `make`/`cc`/`gcc`，带原生扩展的 pip/npm 包需在构建机预编译。
- 后台保活采用定位连续任务（需授权模糊定位，拒绝仅影响后台存活）。
- 暂不包含 MCP 控制台、语音、插件市场与后台常驻执行。

## 文档与许可证

- 架构与运行时补丁：[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- 真机验收记录：[docs/VALIDATION.md](docs/VALIDATION.md)
- 组件来源与安全边界：[docs/SOURCES.md](docs/SOURCES.md) · [docs/SECURITY.md](docs/SECURITY.md)
- 许可证：原创代码采用 MIT（[LICENSE](LICENSE)）；上游与第三方组件声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 `LICENSES/`。

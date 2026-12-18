# 功能与使用限制

[项目首页](../README.md) · [English](USAGE.en.md)

把**官方 DeepSeek Harness** 搬进鸿蒙应用：界面直接使用官方 Web GUI（`dsh --profile web`），Agent Loop、工具调用、审批、会话与工作区由 `@deepseek-ai/dsh` 提供；Node、Bash、Git、Python、ripgrep、LibreOffice 等交叉编译为 `aarch64-linux-ohos` 原生库随 HAP 安装，无需 adb、Termux 或远程服务器。右侧栏内置基于 libghostty-vt 原生绘制的 PTY 终端。

主要运行时: Node 26.15.0（`--jitless`）、Bash 5.3、Git 2.56.0、CPython 3.12.14、ripgrep 14.1.1、LibreOffice（ARM64）、toybox、libarchive、curl、jq、gh、Git LFS、Vim 等（完整清单见 [docs/SOURCES.md](SOURCES.md)）

## 核心功能

- **官方 Web GUI**：Agent Loop、工具调用、审批、会话与工作区全部走官方引擎，端口跨启动复用并恢复客户端状态。
- **原生终端**：右侧栏可关闭 PTY 终端，支持作业控制（`Ctrl-Z`/`fg`/`bg`）、libghostty-vt 绘制及工作目录随会话自动跟随。
- **内置工具链**：交叉编译原生命令行工具与 Python 3.12 运行时；ARM64 默认内置 LibreOffice 文档工具（`office` skill），并提供隔离 ArkWeb 的 Agent 浏览器（`dsh-harmony-browser`，`auto` / `danger-full-access` 预设可用）。
- **鸿蒙交互适配**：按浮层优先级响应返回手势、沉浸式/系统栏切换、选区引用避让、主线程附件上传及原生图片处理（`harmony_image.node`）。
- **无 JIT 与 TLS 信任**：注入纯 JS `fetch` 补丁适配 `--jitless` Node；使用 Mozilla 根证书 + 可选 `extra-ca.pem` 校验 TLS。

<a id="wasm"></a>

## 在终端运行 WebAssembly（ARM64）

在标准模式下，可以让 Agent 用 `pocket-harness-wasm` 技能运行工作区中的 `.wasm` 文件。聊天模式不提供本地 Wasm 执行或 Agent 浏览器，不影响手动使用终端。

手动运行时，在终端切到文件所在目录。`wasm` 是独立的 WAMR 解释器，不需要启动 Node，也不会给 Node 增加 `WebAssembly` 全局对象。没有现成的 `.wasm` 文件时，可按[设备复测示例](VALIDATION.md#wasm-smoke-test)生成并运行一个加法模块，无需编译器。

```bash
wasm --version
wasm app.wasm --help                         # --help 传给程序
wasm filter.wasm < input.txt > output.txt    # 流式读写不需要授权目录
wasm --dir=data --env=LANG=zh_CN app.wasm data/input.txt
wasm --invoke add math.wasm 10 20            # 若导出 add(i32,i32) → i32，输出 30
```

- 程序默认调用 `_start`，支持 WASI Preview 1（如 Rust `wasm32-wasip1`）。模块名之后的参数原样传入程序，退出码可用 `echo $?` 查看。没有 `_start` 的库可用 `--invoke` 调用数值函数（`i32`、`i64`、`f32`、`f64`）。
- 默认只提供标准输入、输出和错误流，不传宿主环境变量，不开放目录或网络。`--env=键=值` 和 `--dir=路径` 均可重复，须放在模块名前。**目录授权允许修改和删除文件**；尽量只给专用子目录，`--dir=.` 会开放整个当前目录。只运行可信模块。
- 支持 wasm32 核心模块，单文件最多 64 MiB，线性内存最多 256 MiB。不支持需要 JS 胶水代码的网页模块、WASI Preview 2 组件、SIMD 或线程。设备端不提供编译器。

## 已知边界

- 首次启动、运行时版本变化或安装校验失败时会解包。只更新原生库（如终端）或壳层插件时，覆盖安装后可复用已有运行时。Mate 80 Pro Max 实测普通冷启动（不含解包）约 6 秒，详细测量范围见[验证说明](VALIDATION.md)。
- `dsh web` 仅监听 `127.0.0.1`；进程级沙箱（bwrap / Landlock）在鸿蒙不可用，能力边界依赖 permission preset 与工具开关。
- 设备端无 `make`/`cc`/`gcc`，带原生扩展的 pip/npm 包需在构建机预编译。
- 后台保活采用定位连续任务（需授权模糊定位，拒绝仅影响后台存活）。
- 暂不包含 MCP 控制台、语音、插件市场与后台常驻执行。

# 功能与使用限制

[项目首页](../README.md) · [English](USAGE.en.md)

把**官方 DeepSeek Harness** 搬进鸿蒙应用：界面直接使用官方 Web GUI（`dsh --profile web`），Agent Loop、工具调用、审批、会话与工作区由 `@deepseek-ai/dsh` 提供；Node、Bash、Git、Python、ripgrep、LibreOffice 等交叉编译为 `aarch64-linux-ohos` 原生库随 HAP 安装，无需 adb、Termux 或远程服务器。右侧栏内置基于 libghostty-vt 原生绘制的 PTY 终端。

主要运行时: Node 26.15.1（`--jitless`）、Bash 5.3、Git 2.98.0、CPython 3.12.16、ripgrep 14.1.1、LibreOffice（ARM64）、toybox、libarchive、curl、jq、gh、Git LFS、Vim 等（完整清单见 [docs/SOURCES.md](SOURCES.md)）

**从旧版本升级**时，请检查标题、时间线和翻译使用的辅助模型。DSH 0.4.0-rc.1 的自动选择可能改变接收内容的提供方和费用。使用自定义插件或预设时，另见[升级说明](DSH-0.4.0-rc.1-UPGRADE.md)。

## 核心功能

- **官方 Web GUI**：Agent Loop、工具调用、审批、会话与工作区全部走官方引擎，端口跨启动复用并恢复客户端状态。
- **原生终端**：在右侧栏多次新建「原生终端」即可并行运行多个 Bash。终端标签按聊天会话分开显示，切回原会话即可找到之前打开的标签。每个标签都有独立的 PTY 和工作目录，使用 libghostty-vt 绘制，支持作业控制（`Ctrl-Z`/`fg`/`bg`）。切换标签或收起侧栏时命令继续运行，点 × 只关闭对应终端。
- 启用 DSH 实验插件「持久终端」后，在右侧栏新建标签页，选 **Agent 终端**。从顶部列表切换当前会话的终端。和原生终端一样，长按可选取复制，轻触可打开键盘。首次键入或按快捷键时接管，点「交还 Agent」归还控制权。详见[侧栏终端](TERMINAL.md)。
  - 想保留任务时，可收起侧栏或关闭 Agent 终端标签。**禁用插件可能中断任务。** 在[真机测试](VALIDATION.md#agent-terminal-disable-ssh)中，禁用插件后，Agent 控制的终端及其空闲的 SSH 客户端均已退出。
- **内置工具链**：交叉编译原生命令行工具与 Python 3.12 运行时；ARM64 默认内置 LibreOffice 文档工具（`office` skill），并提供隔离 ArkWeb 的 Agent 浏览器（`dsh-harmony-browser`，`auto` / `danger-full-access` 预设可用）。
- **鸿蒙交互适配**：按浮层优先级响应返回手势、沉浸式/系统栏切换、选区引用避让、主线程附件上传及原生图片处理（`harmony_image.node`）。
- **无 JIT 与 TLS 信任**：注入纯 JS `fetch` 补丁适配 `--jitless` Node；使用 Mozilla 根证书 + 可选 `extra-ca.pem` 校验 TLS。

<a id="office-charts"></a>

**转换后请检查图表。** [真机对照测试](VALIDATION.md#office-charts)中，带图表的 XLSX、PPTX 转换和渲染成功，但图表区域空白。手工构造的 DOCX、ODS 样本转换和渲染失败，XLSX、ODS 样本重算也失败。请逐个核对输出中的图表。如只需保留外观，可插入静态图片，例如用 Pillow 生成的 PNG。

会话输入框默认按回车换行，点击发送按钮发送。可在「设置 → 通用设置 → 交互与快捷键」开启「回车发送」，开启后用 Shift+Enter 换行。

## OpenSSH

**升级到 10.7**　随包使用 10.7p1，`ssh -V` 显示 10.7p2。[上游说明](https://www.openssh.org/txt/release-10.7)确认两份归档相同。使用 `ControlPath` 的 `%C` 或 `%j` 时，请重新建立复用连接。若配置了 `KnownHostsCommand`，请确保它能成功运行，命令失败会终止连接。

应用终端提供 `ssh`、`scp`、`sftp`、`ssh-keygen`、`ssh-keyscan`、`ssh-agent` 和 `ssh-add`。Git 的 SSH 远端使用同一个客户端。配置、已信任主机和密钥保存在持久化的 `~/.ssh/` 中，更新运行时不会删除该目录。首次连接时请通过可信渠道核对服务器主机密钥指纹。

**从旧版升级**　旧版的 `dbclient`、`dropbear`、`dropbearkey` 和 `dropbearconvert` 命令已移除。请将脚本改为调用 OpenSSH 并检查选项，例如 OpenSSH 的 `-J` 指定跳板机。应用不会自动转换旧格式的私钥。仅有 Dropbear 格式私钥时，请在升级前转换，或另建 OpenSSH 密钥并在服务器上登记新公钥。应用不提供 `sshd`。

**私钥权限**　新版 `ssh-keygen` 保存私钥时会检查权限为 `0600`。已经存在的私钥不会被批量修改。若旧版生成的私钥仍为 `0644`，请对相应私钥执行一次 `chmod 600 ~/.ssh/id_ed25519`，将路径换成实际文件名。公钥文件无需修改。

**临时启用密钥代理**　在自己的交互终端手动运行以下命令。示例使用已有的 OpenSSH 私钥，授权期限为一小时。

```bash
eval "$(ssh-agent -s -t 1h)"
ssh-add ~/.ssh/id_ed25519
ssh-add -l
```

这个终端及其子进程会继承 `SSH_AUTH_SOCK`。应用不会自动启动代理，也不会把它全局注入其他会话。能访问套接字的同 UID 进程（包括插件和 AI 运行的命令）仍可能请求签名，详见[安全边界](SECURITY.md)。`ssh-add -D` 可清空代理里的密钥。用完执行 `eval "$(ssh-agent -k)"` 结束该代理，关闭终端不保证代理退出。

## Python 原生扩展

在应用终端用 `python3` 即可导入下列库。新建虚拟环境时，使用 `python3 -m venv --system-site-packages .venv` 让它也能访问随包的 Python 模块。

| 用途 | 导入方式 |
| --- | --- |
| Unicode 正则匹配、多关键词搜索 | `import regex, ahocorasick`（后者的包名为 `pyahocorasick`） |
| JSON 和 MessagePack 编解码、类型校验 | `import msgspec` |
| Brotli 和 LZ4 压缩 | `import brotli, lz4.frame, lz4.block` |
| 快速计算非加密哈希 | `import xxhash` |
| 数据校验和 JSON 解析 | `import pydantic_core, jiter, msgspec.json` |
| MessagePack | `import msgpack, ormsgpack` |
| 分词、模糊匹配 | `import tiktoken, rapidfuzz` |
| 加密和 C 接口 | `import cryptography, cffi` |
| 进程信息和协程 | `import psutil, greenlet` |
| YAML、Zstandard | `import yaml, zstandard`（使用 `yaml.CSafeLoader`） |
| 数值计算和无头绘图 | `import numpy as np`、`import matplotlib.pyplot as plt` |
| CSV、Excel、分组统计和时间序列 | `import pandas as pd` |
| 异步 HTTP 和 WebSocket | `import aiohttp, httptools, websockets` |
| URL、HTTP 多值字段、冻结列表和缓存属性 | `import yarl, multidict, frozenlist, propcache` |
| 密码哈希和数字签名 | `import bcrypt, nacl.signing`（后者的包名为 PyNaCl） |
| 文件监听、HTML 转义和对象包装 | `import watchfiles, markupsafe, wrapt` |

Matplotlib 默认使用 Agg，调用 `plt.savefig("chart.png")` 保存图像。tiktoken 首次加载预设编码时需要联网获取词表。进程信息受应用沙箱限制，`psutil.users()` 在鸿蒙上会抛出 `NotImplementedError`。

在终端提取中文片段可以运行 `python3 -c "import regex; print(regex.findall(r'\p{Han}+', '鸿蒙 OS 6'))"`。

可用 `pd.read_excel("data.xlsx", engine="openpyxl")` 读取工作表。监听工作区文件时，若系统事件不可用，可用 `watchfiles.watch(".", force_polling=True)` 轮询。仅监听需要的目录以减少耗电。

[0.2.3.1 真机复测](VALIDATION.md#python-0231)已验证 `numpy.testing` 数值断言、`from numpy import *`、`lib2to3` 代码转换，以及用 `pylab` 和 `matplotlib.pylab` 分别生成 PNG。依赖 Tk 窗口的 `tkinter`、`turtle` 和 IDLE 不可用。需要简单的本地键值存储时可用 `dbm.dumb` 新建数据库，生成 UUID 可用 `uuid.uuid4()`。

从运行时 `a4e2a91c8196` 起，内置 setuptools 84.2.1 不再提供顶层 `pkg_resources`。查询包版本可用 `importlib.metadata.version("numpy")`，读取包资源可用 `importlib.resources.files()`。依赖旧接口的第三方脚本需要更新。

<a id="linux-user"></a>

## 运行 ARM64 Linux 程序

在标准模式下，可以让 Agent “用 `pocket-harness-linux` 检查能否运行工作区里的 ARM64 Linux 程序 `./hello`”。技能会提示 Agent 先检查当前安装是否包含 `linux` 命令。聊天模式不加载本地技能。

ARM64 版默认内置 QEMU。静态非 PIE 程序用 `linux ./hello`，文件可读即可。动态程序需另备同一发行版的 ARM64 加载器和依赖库，例如 `linux --root ./alpine ./alpine/bin/busybox echo hello`。只运行可信程序，`--root` 指定库和客户命令的查找前缀，保留当前工作目录和应用的文件、网络访问权限。

[真机复测](VALIDATION.md#linux-user-device)已通过静态、musl 和 glibc 样例的显式调用与直接执行。有执行权限时可用 `./hello` 或 `IEC_LINUX_ROOT=./alpine ./alpine/bin/busybox echo hello`。运行 Linux 版 Node 或 Python 时，可用 `linux --clean-env --root ./alpine ./alpine/usr/bin/node --jitless app.js` 让本次命令不继承宿主的 Node 和 Python 路径配置。详见[用法和限制](LINUX-USER-MVP.md)。

用 Alpine 的 `apk --root "$sdk"` 安装带绝对链接的软件包时，在 `linux` 后加 `--link-root "$sdk" --map-root-owner`。加载 apk 的基础目录可另用 `linux --root "$base"` 指定。真机使用 `--no-scripts` 安装了 51 个包，在该 Alpine 环境中无需手工补链接即可运行 Make 和 GCC LTO。详见[安装、修复与审计](LINUX-USER-MVP.md#链接与软件包)。

**中断与取消**　在终端按 Ctrl+C 中断前台任务。提示符恢复后可立即用 `echo $?` 检查退出状态。Harness 后台任务用 `job_kill` 取消。0.2.3.3 已在真机验证嵌套脚本、Make 配方及后台子任务，详见[验证范围](VALIDATION.md#iec-termination)。

<a id="wasm"></a>

## 在终端编译和运行 WebAssembly（ARM64）

在标准模式下，可以让 Agent 用 `pocket-harness-wasm` 技能运行工作区中的 `.wasm` 文件。聊天模式不提供本地 Wasm 执行或 Agent 浏览器，不影响手动使用终端。

[0.2.3.0 真机测试](VALIDATION.md#v0-2-3-0)已跑通 C17、C++20 多文件编译和运行、SIMD、线程、跨模块调用、Python 与 Node.js。组件仅验证基本调用，TCP 未实测。真机复测确认运行时 `aede25e5e44f` 已消除旧版编译时的 [`<exec_prefix>` 警告](WASM-CC.md#exec-prefix)。

`wasm` 是独立的 WAMR 解释器，运行 wasm32 核心模块和 WASI Preview 1 程序（如 Rust `wasm32-wasip1`），不需要 Node。可在空目录中试运行以下加法示例，或用[已有的二进制示例](VALIDATION.md#wasm-smoke-test)：

```bash
wasm --version
echo '(module (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add))' > math.wat
wat2wasm math.wat -o math.wasm
wasm --inspect math.wasm
wasm --invoke add math.wasm 10 20            # 30
```

`--inspect`、`--features`、`--imports`、`--exports`、`--validate` 五选一，只由 WAMR 加载模块，不实例化或执行。`--features` 可看内存页数、启动段以及加载器识别到的 SIMD、原子和批量内存指令。通过检查不代表所有导入都可用。运行时默认调用 `_start`；`--invoke` 调用数值导出（`i32`、`i64`、`f32`、`f64`）。**解释器选项写在模块名前**，之后的参数交给程序。

```bash
wasm --timeout=30s app.wasm --help           # --help 传给程序
wasm filter.wasm < input.txt > output.txt    # 重定向不需要授权目录
wasm --dir-ro=data --env=LANG=zh_CN app.wasm data/input.txt
wasm --mapdir-ro=/in::data --mapdir=/out::results app.wasm /in/a.txt /out/b.txt
```

默认提供标准流，不继承宿主环境、目录或网络。用 `--env=键=值` 逐项传值。目录须已存在，优先用 `--dir-ro` 只读授权，或用 `--mapdir-ro=/模块路径::宿主目录` 改名。**`--dir`、`--dir-rw` 和 `--mapdir` 允许读写和删除文件**。只读与可写宿主目录不能重叠。只运行可信模块，详见[安全边界](SECURITY.md)。

### 执行限制与排错

| 选项示例 | 含义 |
| --- | --- |
| `--timeout=30s` 或 `--timeout=300ms` | 限制整个命令耗时，超时退出码为 124；用 `echo $?` 查看。 |
| `--fuel=1000000` | 限制解释器调度次数（含初始化），不是 CPU 时间，不能替代超时。 |
| `--max-memory=128M` | 线性内存上限，须为 64 KiB 的倍数，默认及最大值 256 MiB；不是进程总内存。 |
| `--max-module=80M` | 主模块文件大小上限，默认 64 MiB，最高 80 MiB。 |
| `--stack-size=2M` | Wasm 栈默认 512 KiB，可设 64 KiB 至 16 MiB，按 16 字节对齐。 |
| `--max-output=1M` | 合计所有 WASI 文件描述符的 `fd_write` / `fd_pwrite` 请求字节数，不是磁盘配额。 |
| `--trace`、`--stats` | `--trace` 在调用触发 trap 时尝试显示调用栈，不能与 `--threads` 或 `--link` 同用。`--stats` 报告耗时、内存等。诊断写到标准错误。 |

### 选择工具和运行方式

- [开发工具](WASM-TOOLS.md)：`wat2wasm` / `wasm2wat` 转换格式，`wasm-validate` 用 WABT 验证，`wasm-objdump` 查看反汇编，`wasm-strip` 和 `wasm-opt` 精简或优化。`wasm-strip` 不指定 `-o` 会覆盖原文件。
- [离线编译 C/C++](WASM-CC.md)：`wasm-cc hello.c -o hello.wasm && wasm hello.wasm`；C++ 用 `wasm-c++`。仅生成 Wasm 目标，编译时不要把密钥放在源码或头文件目录。
- [SIMD、线程和库](WASM-PROPOSALS.md)：固定宽度 SIMD 直接可用。`--threads=2` 允许最多两个 WASI 工作线程，`--link=math=math.wasm` 显式链接独立数值库。两者和[受控出站 TCP](WASM-NET.md) `--allow-net=主机:端口` 三选一，默认均关闭。网络要求模块适配 `pocket_net_v1`，不自动提供 TLS。
- [Python](WASM-PYTHON.md) 用 `import pocket_wasm` 复用实例；[Node.js](WASM-NODE.md) 用 `IEC_WASM_NODE=1 node app.js` 为该命令启用部分 `WebAssembly` API，不改变 V8 的 `--jitless`。两者都不是通用 WASI 命令运行器。
- [实验性组件运行器](WASM-COMPONENT.md)：`wasm-component --list hello.wasm` 先看接口，`wasm-component hello.wasm` 运行。使用 Node 桥，仅支持同步组件和部分 WASI 0.2 接口，不提供标准输入、文件系统或网络。

## 已知边界

- 首次启动、运行时版本变化或安装校验失败时会解包。只更新原生库（如终端）或壳层插件时，覆盖安装后可复用已有运行时。Mate 80 Pro Max 实测普通冷启动（不含解包）约 6 秒，详细测量范围见[验证说明](VALIDATION.md)。
- `dsh web` 仅监听 `127.0.0.1`；进程级沙箱（bwrap / Landlock）在鸿蒙不可用，能力边界依赖 permission preset 与工具开关。
- 默认鸿蒙工具集不含 GNU Make 和面向鸿蒙的 C/C++ 编译器。可在另备的 ARM64 Linux 环境中运行 Linux 构建工具。内置 `wasm-cc` 和 `wasm-c++` 只生成 Wasm。内置 Python、Node 使用的原生扩展仍需在构建机预编译。
- 后台保活采用定位连续任务（需授权模糊定位，拒绝仅影响后台存活）。
- 暂不包含 MCP 控制台、语音、插件市场与后台常驻执行。

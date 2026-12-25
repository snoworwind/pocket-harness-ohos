# 架构与扩展

```text
ArkUI Index（主 Web 视图、独立 Agent 浏览器、原生终端与启动状态）
  └─ NativeRuntime
      ├─ IEC HAR（libiec_server.so）── execStart/execPoll/execWrite/unpackResource
      │     └─ 原生子进程：bash / node / toybox / tar / unzip / rg / git / python / curl / ssh / jq / less / vim / gh / git-lfs 等
      └─ bin/node engine/node_modules/@deepseek-ai/dsh/lib/bin.js --profile web --patch <overlay> --port <port> --no-open
            ↕ HTTP + SSE/WebSocket（仅 127.0.0.1）
          Web 组件加载 dsh 打印的 http://127.0.0.1:<port>/?token=…
```

官方引擎和 Web GUI 负责 Agent 循环、工具注册、会话、审批、工作区浏览和设置。ArkUI 壳层准备运行时，启动回环 Web 服务，并用主 Web 视图加载界面。侧栏终端由 libghostty-vt 原生绘制，Agent 浏览器使用独立 ArkWeb 实例，详见[浏览器说明](BROWSER.md)。

## 启动时序

`Index.aboutToAppear()` → `NativeRuntime.startWebUI()`：

1. `ensure()`：读 `rawfile/tools/runtime-manifest.json`，校验每个命令的 `.so` 已随包安装；
2. `initIecResourceManager` + `probeCaps()`：确认设备允许创建原生子进程，不允许就直接报错，不做降级运行时；
3. `startIecServer()`：启动执行/终端服务；
4. 首次安装或校验未通过时，用 `onInstalling` 通知界面显示进度。NAPI 工作线程并行读取和解包引擎、npm、Python、Vim，清单含 `wasm` 时还解包编译工具链和桥接归档。
5. 解包期间准备 `#IECSOv2` 启动器、toybox 命令列表、CA 证书和预加载脚本。通过 `Promise.all` 等待归档任务完成。
6. 安装完成后将版本号、关键文件 SHA-256 和清单摘要写入 `.installed`，准备运行环境和 profile。
7. 启动上图中的 Node 进程。`--patch` 指向 `filesDir/pocket-loopback.patch.yml`，必须放在 `--port` 前。从 stdout 取得 `dsh web: <url>` 后停止解析启动地址，后续输出仍脱敏落盘。
8. 把这个 URL 交给 `Web` 组件。URL 带一次性 `?token=`，服务端用它换 cookie 后重定向到干净的 `./`；
9. **首屏门控**。URL 就绪后，`Index.startUiWatch()` 按 120 ms 间隔检查会话是否挂载。首屏就绪后改为每 500 ms 采样一次。
10. **启动后维护**。`markWebReady()` 确认本轮启动无需重启后，延迟一秒同步第三方声明并分批清理旧运行时。停止 Web 服务时取消尚未开始的维护任务。

优先复用上次端口以保留 ArkWeb 的同源存储。端口冲突时依次尝试候选端口，最后用 `0` 让内核分配。`--no-open` 阻止引擎拉起系统浏览器。

## 进程与文件

```text
filesDir/runtime-<engineVersion>-<内容摘要>/{bin,engine,certs,home,tmp}
filesDir/harness-home/          DSH_HOME：profile、会话 JSONL、设置、凭据都写在这里
```

- 运行时目录名、版本自动化和 `.installed` 校验见下文「启动页与阶段提示」「运行时版本自动化」两节。
- 复用运行时前先检查引擎 `lib/bin.js`、npm 的 `bin/npm-cli.js`、Python 的 `os.py` 和 Vim 的 `runtime/defaults.vim`，再校验安装记录。缺失或不一致会触发整棵重解。引擎启动报 `Cannot find module` / `failed to import` 时，`NativeRuntime.repair()` 自动重解一次，仍失败可在界面选择「重新解包运行时」。修复保留 `harness-home`。
- `harness-home` 永不被应用删除：覆盖升级保留会话与设置，卸载才清空。
- 启动时会往 `harness-home/AGENTS.md` 写入一份内置全局说明，并把 Pocket Harness 内置技能同步到 `harness-home/skills/pocket-harness-*/SKILL.md`（源文件是 `rawfile/agents/AGENTS.md` 与 `rawfile/agents/skills/`，启动时校验并覆盖，内容相同则不重写）。DSH 官方 `dsh-skill-filesystem` 默认发现 `$DSH_HOME/skills`，由 YAML frontmatter 的 `name`/`description` 告知模型何时加载，正文只在相关任务调用 `skill` 时读取。技能子目录有 Pocket Harness 归属标记；同名目录若已存在但不是本应用创建则跳过，不覆盖用户技能。用户规则应写在工作区的 `AGENTS.md`。
- `pocket-harness-wasm` 先同步 `references/` 内白名单中的参考页，再更新主技能。安装到磁盘不等于加入模型上下文：主技能保留快速用法、权限边界与相对路径索引，Agent 仅在需要时读取相关页。新增主题须同时更新索引、参考文件和 `NativeRuntime.installWasmReferences` 的清单。
- **按会话分隔能力**：标准预设加载 `AGENTS.md`、本地技能和 Shell；随包 `chat` 预设不加载这三项，因此不会获得 `pocket-harness-wasm`、`pocket-harness-browser` 或运行 `wasm` 的 Shell。`wasm` 不是全局 DSH 工具。浏览器插件通过 `tools.include` 按调用 Agent 的实际预设提供工具，详见[浏览器权限](BROWSER.md)。

- 解包用的是 HAR 里的 `unpackResource()`：先把 rawfile 读进内存，再用 libarchive 的 write-disk 解到目标目录。它是异步的（返回 `Promise<number>`）：rawfile 读取与解包都在 NAPI 工作线程，首解包约 11 秒也不会阻塞 UI 线程——同步做过一次，`THREAD_BLOCK_6S` 看门狗会在解包结束时把进程杀掉。`libarchive.so.13` 是运行期 `dlopen` 的共享库，必须随 HAP 打进 `libs/arm64-v8a/`。
- 解包失败会留下半棵树，所以失败时清掉 `engine/` 再抛出；`fs.mkdirSync` 在目录已存在时会抛 `13900015 File exists`（即使 `recursion=true`），所以所有建目录都先 `accessSync` 判断。

### 启动页与阶段提示

`Index` 用一个 `webReady` 状态控制原生启动页，按三段时间推进：

1. **运行时准备**。`NativeRuntime.ensure()` 检查 manifest、原生工具、IEC 能力和 `.installed`。需要解包时，先经 `onInstalling` 回调把「正在解包」状态交给界面，留出首帧渲染时间，再用 `Promise.all` 等待 NAPI 工作线程完成解包。
2. **Web 服务启动**：启动 Node、从 stdout 抓 `dsh web: <url>`，状态变为「正在启动官方 Web 服务」。
3. **首屏门控**：`onPageEnd` 只代表静态资源加载完，官方前端还在恢复工作区/会话，输入框此时是 `inert` 的「选择一个工作区开始」，右栏也还没渲染。启动页继续盖住 Web（`HitTestMode.Block`），`startUiWatch()` 每 120ms 检查 `[data-conversation-session]`，首个非空会话挂载后才撤掉启动页。兜底不能从 URL 就绪时开始计时：冷启动的 Node/JITless 与插件加载本身可能超过 20 秒，过早放行会露出「选择一个工作区开始」的半成品页。现在的兜底是「官方首页挂载后 60 秒仍无会话」才放行，另有 120 秒绝对兜底处理 WebView 完全挂死；`failed` 非空时都不放行。

| 场景 | 启动页表现 |
| --- | --- |
| 首次安装 / 清数据 / 运行时变化 / 安装校验失败 | UI 显示解包提示，NAPI 工作线程读取归档并解包 |
| 覆盖升级后 manifest 版本未变且校验通过 | 复用已有运行时，跳过解包 |
| 普通冷启动 | 「正在启动本地运行时…」→「正在启动官方 Web 服务」→「正在恢复上次会话与工作区…」，首个会话挂载后显示界面 |

Mate 80 Pro Max 真机实测普通冷启动（不含首次解包或运行时变化重解压）到可用约 **6 秒**（此前测得约 **11–15 秒**）。首次安装和运行时版本变化还要解包基础归档及清单要求的 Wasm 归档，这部分时间单独统计。Node CPU profile 曾显示 `process.report.getReport()` 占约 32 秒，短路后 `/api/session/create` 从 32.4 秒降到约 0.3 秒。

### 运行时版本自动化

`scripts/runtime-manifest.mjs` 是唯一的摘要实现：

- 输入包括 `engineVersion`、`nodeVersion`、按命令名排序的 `commands` 和随包归档的摘要。脚本还识别历史可选启动桩，当前命令使用文本启动器。
- 输出为 `<engineVersion>-<sha256 前 12 位>`，写回 `entry/src/main/resources/rawfile/tools/runtime-manifest.json` 的 `version`，各归档摘要不写入清单。
- 基础归档有 `official-engine.tar.gz`、`npm.tar.gz`、`python-stdlib.tar` 和 `vim-runtime.tar.gz`。清单含 `wasm` 时另计 `wasm-cc.tar.zst` 和 `wasm-bridge.tar.zst`，当前 ARM64 共 6 份。
- entry 里的这些归档都使用 zstd 压缩。为覆盖 HAR 同名资源而保留历史文件名，解包时 libarchive 按内容识别压缩格式。
- `entry/libs/<abi>/*.so` 不计入：`.so` 直接从 HAP 的 `libs` 加载，启动器每次
  `ensure()` 都检查缓存标记，必要时按 `commands` 重写，原生库变化不需要换运行时目录；而且 hvigor
  打包会 strip 它们，构建树里的字节本来就不是设备字节；
- 壳层插件（`plugins/harmony-compat`、终端插件）不计入：随 rawfile 分发、每次启动
  重新同步，`pack-native.sh` 也不再把它们打进引擎归档；
- `check` 默认要求归档齐全。仅无产物的 CI 使用 `node scripts/runtime-manifest.mjs check --allow-missing`，所有必需归档均缺失才跳过。部分缺失、引擎校验和错误或版本不匹配仍会失败。
- 不包含应用 `versionName`：只改 ArkTS/UI 时复用旧运行时；
- 不包含绝对路径：换构建目录或构建机不会误换版本。

例如，HAR 将 `native/terminal/terminal_napi.cpp`、`terminal_core.cpp` 与 `libghostty-vt/prebuilt/lib/<abi>/libghostty-vt.a` 链接为 `libdsh_terminal.so`，由 `Terminal.ets` 直接导入。libghostty-vt 静态库由 `scripts/build-terminal-libghostty-vt-docker.sh` 在 WSL 的全新 Docker 容器内生成（见 [docs/TERMINAL.md](TERMINAL.md)），不入库；缺失时 CMake 会直接失败并提示。修改终端实现后应干净构建并覆盖安装 HAP。验证更新时可对比 HAP 内的库与构建后已剥离符号的库，`runtime-manifest.json` 的版本只反映上述摘要输入的变化。发布时按实际库名和摘要核对原生 ZIP，更新发生变化的条目。

工作流：

```bash
# 生成归档后（pack-native.sh 末尾会自动调用）
node scripts/runtime-manifest.mjs sync

# 打包机只读校验，要求归档完整
node scripts/runtime-manifest.mjs check

# release 模式会同时启用严格清单检查和发布资产审计
node scripts/build.mjs --release --clean --deveco-home "<DevEco>"
```

`scripts/build.mjs` 默认在 hvigor 前执行 `sync`，指定 `--strict-runtime-manifest` 或 `--release` 时改为 `check`。`pack-native.sh` 在打包后执行 `sync`。宿主 Node 版本要求见[构建说明](BUILD.md)。

设备端 `ensure()` 校验 `.installed`（schema 2）的版本、随包清单摘要和以下文件的 SHA-256。

- 6 个基础文件包括 DSH 的 `lib/bin.js` 和 `package.json`、`bin/node`、`bin/bash`、`npm/bin/npm-cli.js`、`python/lib/python3.12/os.py`。
- 启用 Wasm 时另查 8 个文件，包括 `bin/` 下的 `wasm-cc`、`wasm-c++` 和 `wasm-component`，Python 的 `pocket_wasm.py`，`harmony/` 下的 `wasm-node.cjs`、`harmony_wasm.node`、`component/component.mjs` 和 `component/jsco.mjs`。

旧格式标记或任何不一致均触发重解。同 UID 的进程可以同时改写标记和文件，抽查能力的边界见[安全说明](SECURITY.md)。

注意：直接点 DevEco IDE 的 Build 不经过 `build.mjs`，不会自动 sync/check。发布流程应统一走命令行入口，或后续给 hvigor 增加预构建任务。

## 官方 Web 服务

- `--profile web` 首次运行会在 `$DSH_HOME/profiles/web/` 生成 `package.json`、`cordis.patch.yml` 和 `pnpm-workspace.yaml`，**不安装任何依赖**：bundle 从安装目录的 `node_modules` 解析。
- 引擎裁剪以 SDK 和 Web 两份配置为输入。打包后用 `scripts/check-engine-dump.sh` 对照完整依赖树核验两个 profile。DSH 0.3.0-rc.5 的记录为 SDK 126 项、Web 343 项，详见[裁剪说明](../scripts/engine-prune/README.md)。
- 服务只绑 `127.0.0.1`，浏览器信任围栏接受回环地址；不要改成 `0.0.0.0`，那会把执行能力暴露到网络。

## 原生执行

IEC 的 `execStart` 拿到的不是普通 `fork`：鸿蒙应用进程不能直接 `fork/exec`，`.so` 由原生子进程装载，`.so` 里导出 `iec_bash_main` / `iec_node_main` 之类的 C 入口。命令行启动器是一个文本包装文件，记录目标 `.so`、入口符号和启动方式（本工程统一用 `2`，即鸿蒙原生子进程）。

启动器默认是 `#IECSOv2` 文本文件。代码里还保留 sidecar 形态（`bin/<name>` 是 ELF、启动器放 `bin/<name>.iecso`）的识别，但真机证明平台拒绝应用进程 `execve` 任何 ELF（应用数据目录、bundle libs、甚至系统动态链接器全部返回 `EACCES`），所以没有任何命令使用它；Go 程序需要执行命令时走下面「Go 命令」一节的进程内执行桥。

符号链接也由服务端解析：真实链接用 `readlink`，沙箱里 fs shim 生成的 `<name>.IEC_SYMLINK` 标记文件按同样语义跟随（`exec/path_resolver.cpp` 的 `ResolveLaunchPath()`），所以 `ln -s <sysroot>/bin/ls myls` 和默认 venv 的 `bin/python` 都能执行。

`libnode.so` 重链接时用 `--wrap` 把 exec 家族换成了 IEC 的 RPC 版本（导出 64 个 `__wrap_*`），所以官方引擎里的 `child_process`（工具调用、终端、子代理）在设备上落到执行服务。`fork` 本身没有被拦截，是否允许由设备决定，`probeCaps().fork` 会先探测。`node-pty` 的 `pty.node` 用同一套 tty/exec shim 重新链接（`scripts/pty/build-node-pty.sh`）：`pty.cc` 里的 `forkpty/openpty/posix_openpt/execvp` 被 `--wrap` 换成服务端实现，因此它拿到的 master/slave 是 IEC 的虚拟 PTY，而不是沙箱里打不开的 `/dev/ptmx`。

**Git**：`libgit.so` 用同一套 `--wrap` shim 接管文件与进程调用，静态链接 zlib/PCRE2；`libgit-remote-http.so` 通过 libcurl 使用 TLS，`GIT_TLS_BACKEND` 默认 `gnutls`，脚本还支持 `mbedtls` 和 `openssl`。`GIT_EXEC_PATH` 指到 `<sysroot>/bin`，`GIT_SSL_CAINFO` 指到合并后的 CA bundle，HTTPS 不做任何证书放宽。`git init` 的模板目录由启动时创建的 `<sysroot>/git-templates` 提供（`GIT_TEMPLATE_DIR`），不再警告缺模板。`git-lfs` 自己不 `execve` `git`：`subprocess.Cmd` 对 `$IEC_SYSROOT/bin/*` 的启动走`native/iec/tools/iec_fork_exec.c` 的 fork + IEC 执行桥，所以 `git lfs install/track/env` 能正常拿到 `git version`/`git config`；`gh` 同理，`internal/run.PrepareCmd` 已接到 `internal/ghohos`（同一套桥），`git.Client.Command` 的 `Run`/`Output` 都走它。

**Python**：stdlib 装在 `<sysroot>/python/lib/python3.12`，`PYTHONHOME=<sysroot>/python`。venv 的子进程会主动删掉 `PYTHONHOME`，所以 `python-stdlib.tar` 里还带一个 `<sysroot>/lib/python3.12 -> ../python/lib/python3.12` 的兼容链接（设备上落成 `.IEC_SYMLINK`，由 fs shim 透明解析）；venv 默认改为复制启动器而不是建符号链接。`_bz2` 与其余静态扩展一起编进 `libpython.so`。

**libc++ ABI**：随 HAP 打包的 `libc++_shared.so` 来自 DevEco SDK，只导出 `std::__n1` 命名空间的符号。所以所有 C++ 产物（`libnode.so`、`pty.node`、`require_builtin.node`）都必须用「libc++ 22 头文件 + `_LIBCPP_ABI_NAMESPACE __n1`」编译：V8 需要 libc++ 22 的 `<ranges>`，而 SDK 自带那套 `__n1` 头文件太旧、没有 ranges。用默认 `__1` 头文件编出来的 `.so` 在真机上 dlopen 会报 `_ZNSt3__119__shared_weak_count14__release_weakEv: symbol not found`。

## 后台保活

后台保活默认关闭。`Index.syncUiFlags()` 通过 `NativeRuntime.readUiFlags()` 读取 `harmony-native.json`。只有 `keepAlive` 为真时，壳层才尝试请求模糊定位权限，订阅 `locationChange` 并启动 `BackgroundMode.LOCATION` 连续任务，降低后台冻结中断 Agent 的风险。关闭开关会停止任务。

需要三样东西，缺一不可：

- `module.json5` 的 `requestPermissions`：`ohos.permission.KEEP_BACKGROUND_RUNNING`、`ohos.permission.APPROXIMATELY_LOCATION`（带 reason/usedScene）、`ohos.permission.LOCATION_IN_BACKGROUND`；
- `abilities[].backgroundModes: ["location"]`；
- 用户授权模糊定位；被拒绝时保活直接跳过（`start()` 返回 false），不影响前台使用。

Windows 版的 DSH 退出时会停引擎；这里反过来——`aboutToDisappear` 才停 Web 服务与连续任务，切后台不停。

## 文件与安全边界

官方 Web GUI 直接暴露官方引擎的能力面：工作区选择、文件读写、终端、命令执行。真正的能力闸门仍是引擎的 permission preset / 工具开关（默认 `workspace-write + ask`）；引擎自带沙箱（bwrap / Landlock）在鸿蒙上大概率不可用，探测失败返回 `SANDBOX_UNAVAILABLE`。壳层在此之上收口 Web 侧入口：

1. 服务只监听回环地址；WebView 只加载本地 origin，主框架导航、文档起点脚本与 `javaScriptProxy.permission` 都限定在当前 `http://127.0.0.1:<port>`，`fileAccess`/`databaseAccess` 关闭；
2. 页面 → 壳层的终端/下载桥要求本次启动的 nonce（`window.__dshNonce`，随机 UUID），消息与下载任务 id 都校验；下载分片另有单分片/总字节/任务数/超时配额；
3. 执行服务校验调用者：`SO_PEERCRED` 不可用时拒绝，TTY 绑定创建者，延迟 kill 前比对进程 `starttime`；归档解包对越界硬链接/符号链接 fail-closed；
4. 日志（壳层 `dsh.log` 与原生 `iec-*.log`）写盘前脱敏并按大小轮转；`.installed` 抽查关键文件 SHA-256；
5. release 构建关闭 WebView 调试，`pages/KbTest` 调试页已移除。

**同 UID 即信任**：引擎、插件、Agent 命令与壳层同沙箱，能执行命令的一方可以读写运行时目录并改写 `.installed`；完整性抽查不抵御同 UID 主动攻击。第三方插件没有权限沙箱。完整信任假设与接受风险见 [SECURITY.md](SECURITY.md)。

## 客户端插件与返回手势

两个客户端插件，职责分开：

- `@local/dsh-harmony-terminal`（`plugins/dsh-harmony-terminal`）负责侧栏终端布局。两种终端复用 ArkUI `TerminalView` 和 libghostty-vt，各有独立屏幕。每个本地终端标签都通过 IEC 启动独立的 Bash 和 PTY，初始目录取自所属会话的 `cwd`。启用持久终端实验插件后，Agent 终端通过 DSH 的 `watch/retain/attach` 连接已有任务，原生键入和尺寸变化经同一连接提交，控制权由 DSH 管理。详见[侧栏终端](TERMINAL.md)。
- `@deepseek-ai/dsh-harmony-compat`（`plugins/harmony-compat`）：鸿蒙平台适配——用 `MutationObserver` 采样左抽屉（`aria-modal`）、设置对话框（`role=dialog`）、菜单（`role=menu`）、右栏（`收起右侧边栏` 是否可见），变化时立即用 `DSH_TERM:<nonce>:{op:'ui'}` 推给壳层；同时把选区「引用文本」浮层按 `offsetParent` 移到选区下方。两个插件的桥消息都只从主框架发出，并带文档起点注入的 nonce。

`Index.onBackPress()` 先取消待处理的浏览器确认，再收起可见的停靠浏览器，浮动浏览器跳过这一步。主 Web 视图若已跳到站外，先返回本地界面。界面状态仍有效时，依次处理菜单、对话框、右侧栏或终端、左侧抽屉。最后尝试回退主 Web 视图的历史，无法回退才交给系统。收起侧栏保留浏览器实例和会话。

## Linux User（ARM64）

`linux` 是 `#IECSOv2` 启动器，通过 `iec_linux_main` 解释可信的 AArch64 Linux ELF。直接执行时，[ResolveKind](../native/iec/exec/exec_route.cpp) 先检查脚本、启动器和 sidecar，再把 ARM64 鸿蒙上的普通 AArch64 ELF 交给 `SpawnQemu`。JIT 探测结果不改变这条路由。后者用 `qemu_entry` 保留原始 argv[0]。两个入口共用随包的 `libqemu-aarch64.so` 和相同的 ELF 校验，客户程序在 IEC 命令子进程内运行。

TCI 解释执行无需 JIT。动态程序的加载器和依赖库由调用者提供，目录前缀不提供文件隔离。嵌套执行经 IEC 转交给内置 `linux` 命令。详见[兼容范围](LINUX-USER-MVP.md)。

软件包安装时，`--root` 指定加载器和客户命令的目录，`--link-root` 单独指定安装目录。后者显式启用后，[客户文件系统适配层](../native/iec/scripts/optional/linuxuser/iec_fs.c)将允许的包内绝对链接转换为相对 IEC 链接。支持用户扩展属性时，标记文件可同时保存包内原文。客户 `readlink` 和 `lstat` 在确认原文与相对目标一致后使用原文，实际寻址始终使用相对目标。`--map-root-owner` 只转换属主请求，文件查询仍返回实际 UID/GID。

## Wasm 运行时与工具链（ARM64）

IEC 通过 `#IECSOv2` 启动器调用 `libwasmcmd.so` 的 `iec_wasm_main(argc, argv)`。独立的 [`wasm` 命令](USAGE.md#wasm) 使用 WAMR 快速解释器与 WASI Preview 1，不启用 JIT/AOT，不依赖 Node 或 ArkWeb。检查模式只加载核心模块，不实例化。执行时沿用 IEC 的工作目录和标准流，实例化前固定授权目录的文件描述符并设置访问权限；不经 IEC 仿真符号链接改写 `openat`。支持[固定宽度 SIMD、可选线程和显式库链接](WASM-PROPOSALS.md)；[受控 TCP](WASM-NET.md) 使用单独的 `pocket_net_v1` 导入，不开放通用 WASI Socket。

- **编译与检查**：[WABT 和 Binaryen 的六个命令](WASM-TOOLS.md)共用 `libwasmtools.so`。[`wasm-cc` / `wasm-c++`](WASM-CC.md) 由 Python 包装器分步调用 `wasm` 解释执行 Clang 和 wasm-ld，生成 `wasm32-wasip1` 目标，不生成鸿蒙 ELF。已有原生工具（如 LibreOffice）不再打包 Wasm 副本。
- **进程内调用**：[Python `pocket_wasm`](WASM-PYTHON.md) 通过 `libwasmcmd.so` 的 `iec_wasm_python_v1` 复用解释器。[Node 兼容层](WASM-NODE.md) 则由 `harmony_wasm.node` 独立链接 WAMR，`IEC_WASM_NODE=1` 时按需提供部分 JS `WebAssembly` API，不改变 V8 的 `--jitless` 或内置模块。实验性 [`wasm-component`](WASM-COMPONENT.md) 使用该桥处理同步组件与部分 WASI 0.2 接口，不走独立命令的 WASI Preview 1 路径。

## 运行时补丁

- **启动性能**：`node-addon-native-custom-loader` 在 OHOS 上无法从 ELF interpreter / `/proc/self/maps` 识别 libc，会退回 `process.report.getReport()` 判断 musl/glibc。该报告枚举 CPU/网络，真机上阻塞 Node 事件循环约 32 秒，连带把 `/api/session/create` 和 account 请求拖到同一时刻返回。`harmony/runtime-preload.cjs` 通过 `NODE_OPTIONS` 预加载，只对**无参** `getReport()` 返回最小报告（`header` 为空即按 musl），带 options 的调用仍走 Node 原实现；`DSH_LITE_REPORT=0` 可关闭。真机 CPU profile 确认该调用从 32 秒降到毫秒级，冷启动到可用从约 50–55 秒降到约 11–15 秒。
- **fetch**：鸿蒙上 Node 以 `--jitless` 运行，V8 不暴露 WebAssembly，undici 的 fetch 不可用。运行时把纯 JS 的 `harmony/fetch-polyfill.cjs` 通过 `NODE_OPTIONS=--require` 预加载到宿主和终端里的 node，覆盖 JSON、SSE、重定向、压缩、AbortSignal、FormData/Blob 等语义；它还在 `Module._load` 返回 CJS 导出之前把 `undici.fetch` 换成补丁实现，因为 `dsh-web-fetch-http` 用 `await import("undici")` 绕开了全局 `fetch`（undici 解析响应依赖 WASM，`--jitless` 下必然失败）。
- **Web 内核兼容性（PDF.js 6 渲染）**：ArkWeb 7.0（Chrome/144）缺少 ES2026 的 `Map/WeakMap.prototype.getOrInsert{,Computed}`（Chrome 145）与 `Math.sumPrecise`（Chrome 147），导致引擎内置的 PDF.js 6 现代构建在渲染 `.pdf` 及 LibreOffice 转出的 `.docx`/`.pptx` 时于 `WorkerTransport#cacheSimpleMethod` 等处抛 `TypeError`（issue #20）。`Index.ets` 在 `javaScriptOnDocumentStart` 首位注入 `WEB_COMPAT_DOCUMENT_SCRIPT`：按特征探测仅补齐缺失内置方法（Chrome 147+ 原生已具备时整体为 no-op），并在需要补丁时包装同源 `Worker`（含 `blob:` module/classic Worker 及立即 `revokeObjectURL` 场景），保证主线程与 Worker realm 在入口脚本执行前均具备这些 API（回归测试 `tests/web-compat-shim.cjs`）。
- **文档资源地址**：ArkWeb 把 `dsh-resource://file/…` 当 opaque URL，`new URL(...).hostname` 恒为空；官方 `@deepseek-ai/dsh-client-resources` 的 `protocolOf()` 用 `hostname` 当协议键，于是所有文件预览都被判成「没有 provider」，侧栏文件、聊天文件链接、交付物统一显示「文件资源服务不可用」。`Index.ets` 在文档起点注入 `RESOURCE_URL_DOCUMENT_SCRIPT`：只对 `dsh-resource:` 且原生 hostname 为空的 URL 补出 host，其它 scheme 与解析正常的引擎不受影响（回归测试 `tests/resource-url-shim.cjs`）。
- **附件上传**：`dsh-client-file-upload` 默认用 blob URL 建 Worker 上传，ArkWeb 上不可靠。`Index.ets` 通过 `javaScriptOnDocumentStart` 注入 `globalThis.__DSH_FILE_UPLOAD__ = { fetch }`，客户端启动时优先使用，把上传退回主线程同源 `fetch`；Blob 请求体被拒时退成 ArrayBuffer 重试一次。
- **图片附件**：随包引擎没有 sharp 原生模块，`--jitless` 也没有 WASM 兜底。`scripts/pack-native.sh` 在解包后的引擎树上给 `@deepseek-ai/dsh-attachment-local/lib/index.js` 追加 `scripts/engine-patch/attachment-pure-js.epilogue.js`：优先通过 `createLazyRequire` 加载随包交叉编译的纯 C N-API v9 原生插件 `@pocket-harness/harmony-image`（`native/image-addon/`，静态链接 `zlib` / `libjpeg-turbo` / `libpng` / `libwebp` / `stb`，仅依赖 `libc.so`），完整执行全解码校验、EXIF 自动旋转、8-bit sRGB 归一化、EXIF/ICC/XMP 元数据剥离以及 `[85, 75, 60]` 质量梯队缩放压缩；插件不可用时自动退回纯 JS 文件头解析 + 原字节透传。同时将 `ensureDurableDirectory` 改成在沙箱边界的 `EACCES`/`EPERM` 停止向上 fsync（`/data/storage/el2` 不可读）。补丁按函数名覆盖，升级引擎时名字不匹配会直接让打包失败。
- **TLS**：启动时把 `certs/cacert.pem`（Mozilla 根证书）与可选的 `rawfile/harmony/extra-ca.pem` 合并成 `certs/bundle.pem`，`SSL_CERT_FILE` / `NODE_EXTRA_CA_CERTS` 指向它；不做任何运行时放宽。附加 CA 不随仓库分发，仅供会拦截 HTTPS 的开发环境使用。
- **外链与新窗口**：账号页的「查询用量 / 充值 / 账号信息」都是 `<a target="_blank">`。ArkWeb 在 `multiWindowAccess(false)` 下拿不到新窗口处理器会把渲染进程挂住，表现就是点一下整页白屏、返回也退不出去（轮询停了，`webDialog`/`webMenu` 还停在 true，`onBackPress` 一直发 Escape）。`Index` 在文档起点注入的桥脚本里用捕获阶段拦下所有 `target=_blank`：站外的交给系统浏览器，站内的就地导航；另有 `onLoadIntercept` 兜底，主框架只允许留在本地 Web 服务。`onBackPress` 还会在页面状态超过 2.5 秒没采样时忽略残留浮层，并先把跑出站外的页面拉回本地，保证白屏时仍能退出。
- **下载**：官方 Web GUI 的「下载」是先把文件读成 `blob:` 再点一个 `<a download>` 锚点，ArkWeb 不会替页面保存 blob 下载（没设置下载委托时静默失败）。桥脚本在文档起点接管所有 `<a download>`（含脚本自己 `anchor.click()`、会话导出、预览下载）和 `onDownloadStart` 的 http(s) 下载：字节经 `javaScriptProxy`（`dshNative.put`）按 256 KB 分片交给 `Index`，壳层再弹系统保存框（`DocumentViewPicker`）写盘。**不要伪造 `window.dshDesktop`**：引擎里多处用 `"dshDesktop" in globalThis` 判断桌面版（onboarding、分析、拖拽等），塞假对象会改坏 Web 版行为。
- **缩放**：`Web` 组件设置 `zoomAccess(false)`，避免双指缩放破坏终端与侧栏的几何计算。
- **ripgrep 参数**：`librg.so` 由 IEC dlopen 进 shell 进程，`std::env::args()` 拿到的是宿主 argv（空），所以 `iec_rg_main` 必须用启动器传入的 `_argc/_argv` 重建命令行；否则引擎的代码搜索与 `grep` 工具会一直报 `ripgrep requires at least one pattern`。构建脚本已把 ripgrep 的 CLI 解析改走这份参数，见 `scripts/rg/build-ripgrep.sh`。
- **Go 命令（`gh`、`git-lfs`）**：stock Go 的 `c-shared` 用 initial-exec TLS，鸿蒙 musl 在 `dlopen` 时直接拒绝（`initial-exec TLS resolves to dynamic definition`，IEC 侧是退出码 125）。`GOOS=android` 也不行：它靠 bionic 的固定 TP 偏移/`pthread_key` 扫描找 goroutine 槽位，musl 的 `tsd` 是独立分配的。正确做法是 OpenHarmony 的 Go 工具链（`GOOS=openharmony`，c-shared 默认 TLSDESC）：先跑 `native/iec/scripts/optional/fetch_go_ohos.sh`，再设 `GO_TOOLCHAIN`；两个构建脚本都会检查产物不含 `R_AARCH64_TLS_TPREL64`。gh 固定在要求 go ≤ 1.26 的 tag（`GH_REF=v2.100.0`），并强制 `GOTOOLCHAIN=local`，否则 `go` 会自动下载官方新工具链、覆盖掉 openharmony 目标。

  **执行桥**：Go 的 `os/exec` 直接发 `execve`，IEC 的 shim 拦不到，而平台又拒绝执行任何 ELF，因此 `git-lfs` 在编译时打补丁（`native/iec/scripts/optional/gitlfs-ohos/`）：cgo 里 `fork()`，子进程只跑 C 代码并调用链接进来的 `exec/shim.c` 走 IEC 执行服务、成为替身；Go 侧照常 `waitpid`、读管道。`subprocess.Cmd`（git-lfs）与 `internal/run.PrepareCmd`（gh）对所有以 `$IEC_SYSROOT/bin/` 开头的命令（`git`、`ssh` 等）都走这条桥。
- **OpenSSL 配置**：`libcrypto` 的 `OPENSSLDIR` 编译为 `/etc/ssl`（绝不能再是构建机路径）。运行时的真实配置是随包的 `rawfile/harmony/openssl.cnf` → `<sysroot>/certs/openssl.cnf`，`OPENSSL_CONF` 指过去；`openssl req`/`ca` 找不到配置是致命错误，所以这一步不能省。
- **归档压缩后端**。`tar` 静态链入 bzip2、xz 和 zstd，`-j`、`-J`、`--zstd` 无需调用外部程序。ARM64 清单也提供独立的 `bzip2` 和 `xz` 命令。
- **node-pty**：`pty.node` 直接调 libc 的 `forkpty/openpty`，而 `/dev/ptmx` 在沙箱里打不开。构建脚本把 tty+exec shim 编进 `pty.node`，用 `--wrap` 把 `forkpty/openpty/posix_openpt/execvp`改到 IEC 的虚拟 PTY 与执行服务；真机上 `pty.spawn()` 已能启动子进程并回显。

## 扩展顺序

1. 真机验收 Web GUI 能加载、能连上引擎（`/api` 的 fetch 与 SSE 都通）。
2. 在 Web GUI 里发一条任务，确认工具调用落到 `__wrap_execvp` → IEC 执行服务。
3. 验证终端页与 PTY（`forkpty` 可用性、全屏程序）。
4. 验证工作区目录选择、文件上传、设置保存。
5. 之后再谈 Python、远程访问、MCP 与后台常驻执行。

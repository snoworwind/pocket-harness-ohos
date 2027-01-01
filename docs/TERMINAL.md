# 侧栏终端

右侧栏的「原生终端」提供交互式 Bash，画面由 ArkTS 原生绘制，PTY 走 IEC 的执行/终端服务，VT 状态机使用 **libghostty-vt 1.1.0**。启用 DSH 实验插件「持久终端」后，右侧栏还会显示「Agent 终端」入口。应用不会自动打开该插件。禁用插件会移除 Agent 终端入口，也可能结束正在运行的终端进程。原生 Bash 仍可使用。

## 在同一会话中打开多个原生终端

在右侧栏新建标签页，选择「原生终端」。重复这个操作就能再打开一个 Bash。例如，可以在第一个标签运行开发服务器，在第二个标签执行 Git 命令。

每个聊天会话只显示自己的终端标签。切换到另一个会话后，回到原会话即可继续使用之前打开的终端。收起侧栏会保留终端，点 × 只关闭对应标签。重新加载整个 Web 页面会结束所有本地终端。

## 查看和接管 Agent 终端

在右侧栏新建标签页，点「Agent 终端」。顶部列表只显示本会话中 Agent 创建且 DSH 仍保留的终端，包括已退出的终端。首次打开优先显示运行中的终端，可用下拉列表切换。隐藏标签页时保留当前连接。如果所选终端从列表消失，等标签页再次显示后才连接新选项，避免在后台接管输入。

**想让任务继续运行时，保持插件启用。** 收起侧栏后仍会接收输出。点标签上的 × 只停止查看，任务仍由 DSH 管理。

在一次[真机测试](VALIDATION.md#agent-terminal-disable-ssh)中，Agent 持有控制权，SSH 会话处于空闲状态。禁用插件后，终端进程退出，未发现残留的 SSH 客户端或私钥解密脚本进程。用户已接管终端或正在执行长时间命令时的清理行为仍待验证。

两个终端共用原生画布、键盘、快捷键栏和选区。Agent 终端顶部保留终端选择、控制权状态和交还按钮。

- 查看、滚动、复制、弹出键盘和调整窗口大小都不会接管终端。轻触画面后可直接键入，第一次输入文字、回车或使用快捷键时由 DSH 将控制权交给你。
- 需要 Agent 继续输入时，点「交还 Agent」。如果前台可能有其他程序，DSH 会要求再次确认。确认期间暂停键入，取消后可继续操作。失去输入权后，之前的交还确认失效。重新获得输入权即可键入，无需等待上次交还请求返回。Agent 已释放的终端无法交还。
- 已退出的终端只能查看。其他连接持有输入权时，可点「重新连接」重新取得写入权限。重连不会重发之前的输入。

插件通过侧栏插槽取得会话 ID，用 `remote.terminal.watch` 跟随列表。首次显示所选终端时，先用 `retain` 保留它，再用 `attach` 接收快照和连续输出。每次连接创建独立的 `TerminalView`，由 libghostty-vt 按 DSH 提供的行列数恢复快照，再适配画布。可写连接通过同一条流提交按键和尺寸变化，按顺序等待确认。重连从新快照开始。DSH 负责管理进程、保留历史和处理 `handBack`，壳层不另起 Bash。

## 两种终端的输入与复制

- 轻触终端打开键盘。命令只在终端里编辑，方向键移动后直接在光标处输入，回车保持编辑状态。横滑按键条可使用行首、行尾及 Ctrl 组合；回看历史时点「↓ 底部」返回。
- 长按选词，拖动任一手柄调整范围。手柄交叉时会自动切换起止端；也可以切换「调起点 / 调终点」，用左右箭头逐字微调。「整行」扩展至选中的逻辑行，「整屏」仅选择当前可见区域，不包含屏外历史。
- 选取期间固定可见画面，后台输出继续。复制时合并终端自动折行，保留程序实际输出的换行、行内空格和缩进，去掉行尾空白和末尾空行。复制或取消后恢复实时画面。窗口尺寸改变导致网格重排时会取消选区。

## 分工

- `plugins/dsh-harmony-terminal/`
  - 注册 `terminal-harmony` 类型的右侧栏 tab（`keepMounted: true`，收起侧栏时保留视图与会话）；
  - 渲染一块透明 stage，把 `getBoundingClientRect()` 上报给壳层（`bounds` 消息）；
  - 每个本地 Bash 标签按会话 ID 和标签 ID 分配独立的 `owner`，首次可见时创建对应的原生视图、PTY 和屏幕。切换、收起和重新停靠保留运行状态，点 × 只停止该标签的 Bash。重新加载整个 Web 页面会释放本地终端；
  - 实验插件开启时注册 `harmony-agent-terminal`，按连接标识上报位置、可见性、数据可读和关闭通知。控制台消息不含按键或终端输出。
- `entry/src/main/ets/platform/AgentTerminal.ts`
  - 从本地主页面分批读取原始 VT 数据，将用户输入和尺寸变化送回对应连接。关闭视图后丢弃迟到的回调。
- `entry/src/main/ets/pages/Terminal.ets`
  - `TerminalView` 绝对定位铺在 stage 矩形上，键盘弹出时压缩高度；
  - `libdsh_terminal.so` 负责屏幕单元、光标与回滚；
  - 仅本地 Bash 用 IEC `execStart` 启动 `bin/bash -i`（`pty: true`，保持 stdin）。可见时每 25 ms 轮询输出，隐藏且会话仍存活时每 300 ms 轮询。输入和窗口尺寸分别通过 `execWrite`、`execResize` 下发。
- `entry/src/main/ets/pages/Index.ets`
  - `onConsole` 解析 `DSH_TERM:<nonce>:` 桥消息（nonce 由文档起点脚本注入，每次启动随机生成，防止跨源页面伪造），维护 stage 矩形与浮层状态；
  - 返回手势：终端可见时先收起右侧栏，会话继续运行；只有原生终端 tab 的 × 才 `close` 并终止 Bash。

## 原生层

- `native/terminal/terminal_core.h` / `terminal_core.cpp`
  - 纯 C++ 的终端状态适配层，封装 `GhosttyTerminal`、`GhosttyRenderState` 与网格读取，不依赖 NAPI，可在宿主直接跑自测；
  - `create(cols, rows)`：`ghostty_terminal_new()` + render state；设置 `GHOSTTY_TERMINAL_OPT_WRITE_PTY` 回调收集 DSR/DA 等回复，`readOutput` 排空返回；回滚上限保持 2000 行（同时把默认 10 KB 字节上限放开，避免提前截断）；
  - `input`：`ghostty_terminal_vt_write()`；`resize`：`ghostty_terminal_resize()`（带 reflow）；
  - `copyScreen`：每帧 `ghostty_render_state_update()` 后遍历 dirty render state，按既有 16 字节 cell 格式（chars / fg / bg / attrs / width）写入，颜色 `0xFFFFFFFF` 仍表示默认色由 ArkTS 主题决定；
  - `scrollbackCount` 取 `GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS`，`copyScrollback(index)` 通过 `GHOSTTY_POINT_TAG_HISTORY` 网格引用读取历史物理行；
  - 屏幕和回滚区每行首个 cell 的偏移 14 保存 `GHOSTTY_ROW_DATA_WRAP`。`TerminalSelection.ts` 根据它判断下一行是否为续行，不以是否写满一行推测；
  - `cursor` 取终端光标 `visible/x/y` 并沿用 bit0 可见、bit1..15 列、bit16..31 行的打包格式。
- `native/terminal/terminal_napi.cpp`
  - 保留原有 NAPI 导出：`create` / `destroy` / `input` / `resize` / `copyScreen` / `scrollbackCount` / `copyScrollback` / `cursor` / `cellBytes` / `readOutput`；
  - 48 位不透明句柄（代数 + 槽位）与全局互斥锁逻辑不变；`Terminal.ets` 的调用点无需改动。
- `native/terminal/tests/terminal_core_selftest.cpp`
  - 宿主自测：纯文本、SGR 属性/真彩色、宽字符、回滚与 resize、终端回复、备用屏、非法输入/缓冲区。

## libghostty-vt 的构建（WSL 全新 Docker）

默认复用 `prebuilt/` 中目标 ABI 的静态库和头文件，普通升版或 HAP `--clean` 构建无需重编。仅当产物缺失或不可用，或终端原生源码、依赖版本、编译参数发生变化时，才运行以下脚本。重建必须在 WSL 全新隔离 Docker 容器中进行，**不在 Windows 或 WSL 宿主上直接编译**。

先确认 WSL 能运行 `docker info`，并已准备 Linux 版 OHOS SDK。`OHOS_SDK` 默认为 `/build/ohos/sdk`。从 WSL 仓库根目录执行以下命令，SDK 放在其他位置时先导出实际路径。

```bash
test -x "${OHOS_SDK:-/build/ohos/sdk}/native/llvm/bin/clang++" &&
  bash scripts/build-terminal-libghostty-vt-docker.sh
```

若 HAP 在其他机器打包，请同步完整 `prebuilt/` 目录。`build.mjs` 会先检查 ARM64 静态库，HAR 的 CMake 还会检查目标 ABI 的静态库和头文件。

- 每次启动并自动删除一个全新的 `ubuntu:24.04` 容器；容器内下载并校验 Zig `0.17.1`、libghostty-vt `1.1.0` 源码包与离线依赖包；
- 用 `aarch64-linux-musl` / `x86_64-linux-musl` 目标（`-Dcpu=baseline`、`ReleaseSmall`、默认开启 SIMD、`-Dvt-features=-all,+render-state,+grid-introspection`）生成静态库，再由容器内挂载的 OHOS SDK clang 交叉链接 `libdsh_terminal.so` 做符号验证；同时编译并运行宿主自测（ASan/UBSan）；
- 产物落在 `native/terminal/libghostty-vt/prebuilt/`（`include/`、`lib/<abi>/libghostty-vt.a`、`verify/`、`BUILDINFO`），被 `.gitignore` 忽略，不入库；HAP 构建时由 HAR CMake 链接。详见 `native/terminal/libghostty-vt/README.md`。
- 不要改回把 `.a`/`.so` 提交入库，也不要在 `build.mjs` 之外依赖宿主安装的 Zig。

## 关键修复/设计记录

- **bash 启动即 139**：`libbash.so` 的入口是 `main(argc, argv, envp)` 三参形状，而 `runtime-manifest.json` 里 bash/sh 没有声明 `arity`，启动器只传两个参数，`envp` 拿到寄存器垃圾值。给 bash/sh 补 `"arity": 3` 后修复。
- **命令库与执行核不匹配**：命令库内嵌的 tty/exec/fs shim 必须与 `libiec_server.so` 同源重建；终端 139 的另一半原因就是 arm64 命令库早于 PTY 相关提交，已按当前 `native/iec` 重编。
- **终端工作目录**：新终端优先使用所属会话的 `cwd`，其次使用 `projections.values.workingDirectory`。两者只接受不含 ASCII 控制字符的绝对路径。列表含 `sessionId` 时只匹配当前会话，找不到就回退到工作区根目录。只有旧版列表完全不含 `sessionId` 时才选最近更新的会话。查询失败或超过 2 秒也会回退。关闭标签会取消查询，切换标签保留各自的工作目录。
- **键盘**：Web 页面不处理软键盘，终端视图在 `keyboardHeightChange` 时把输入区抬到 IME 上方，横屏时压缩终端高度。
- **关闭语义**：收起侧栏只是隐藏视图，会话继续跑。原生终端的 × 会发 `close` 并释放 PTY，Agent 终端的 × 只释放订阅。
- **libghostty-vt 迁移**：libvterm 已无上游维护，Neovim 已将其替换为 libghostty-vt；本工程保留原 16 字节 cell 协议与 NAPI 接口，将状态机整体换成 libghostty-vt，获得原生回滚 reflow，并为后续补齐鼠标/剪贴板/彩色下划线留出空间。

## 已知边界

- 仅支持 arm64 与 x86_64 两种 OHOS ABI（HAP 默认只打包 arm64-v8a；x86_64 需按 `docs/X86_64-BUILD.md` 构建）；
- cell 仍沿用 libvterm 时代的单 `u32` 码点布局，组合字符/emoji grapheme 只绘制首个码点；属性位也暂未暴露 faint/invisible/overline/彩色下划线等新能力；
- 支持用户手动复制选区，未开放终端程序直接操作系统剪贴板；暂未接入同步输出（DEC 2026）渲染保持与鼠标上报编码；
- 终端会话不跨应用进程存活：应用被杀后会话结束；
- 输入法组合键、部分 Ctrl 组合在软键盘上不可用，需使用按键条；
- 真机 `0.2.2.3` 用户反馈终端复制修复通过，详见 [验证记录](VALIDATION.md)。

# x86_64 模拟器构建前提与已验证范围

模拟器使用 x86_64 OHOS ABI，不含 ARM64 LibreOffice。当前脚本只覆盖部分组件，依赖已有的 x86_64 构建产物。下面的步骤无法从空目录生成完整运行时。[2026-11-28 模拟器启动记录](VALIDATION.md#2026-11-28-x86_64-模拟器启动验证)复用了旧库，未验收完整命令链。

## 构建根

`scripts/build-x86-runtime.sh` 使用两个目录：

- `NATIVE_BASE`（默认 `/var/tmp/deepseek-harmony-native`）需已有 IEC 源码、Node 源码树和下载包、OHOS Linux SDK、LLVM 22、libc++ 22 的 `__n1` 头文件、Rust 工具链和 `official-engine` 依赖树。当前目标为 Node 26.15.1、DSH 0.4.0-rc.2。
- `X86_ROOT`（默认 `/var/tmp/deepseek-harmony-x86`）存放 x86_64 构建结果。`setup` 会链接到基础树的 SDK 和引擎目录，并在基础树内补建 CRT 和 LLVM 链接。两棵树需要匹配且可写。
- 两个根目录可分别设置，但 `setup` 另从脚本中写死的 Windows DevEco Studio 挂载路径复制 x86_64 C++ 库。先核对 `scripts/build-x86-runtime.sh` 的 `cp -a` 源目录和 SDK 中的 Clang 15.0.4 路径，单改根目录不能替换这些依赖。

**切换 ABI 前**，优先准备独立工作副本和构建树。共用工作副本时先保存 `entry/libs/`、HAR 的 ABI 配置、对应 ABI 的 HAR 库及生成的 rawfile 资源。完整保留 `entry/src/main/resources/rawfile/tools/` 下的生成文件，包括引擎、npm、Python、Vim、两份 Wasm 归档、`official-engine.sha256` 和 `runtime-manifest.json`。`pack` 会改写通用资源并移除两份 ARM64 Wasm 归档，Git 无法恢复未跟踪的产物。

## 构建

在 WSL 仓库根目录按需运行以下阶段。先确认源码、SDK 与预置产物齐全。

```bash
bash scripts/build-x86-runtime.sh setup
bash scripts/build-x86-runtime.sh node
bash scripts/build-x86-runtime.sh tools
bash scripts/build-x86-runtime.sh bash
bash scripts/build-x86-runtime.sh addons
bash scripts/build-x86-runtime.sh rg
```

- `scripts/patch-v8-drumbrake.sh` 是实验性的：Node 随包的 DrumBrake 源码落后于同版本 V8 API，打开后无法编译，因此默认不启用；无 JIT 下的 fetch 由 `harmony/fetch-polyfill.cjs` 提供。
- Node 中断后用 `node-resume` 复用对象文件；`JOBS` 控制并发（建议不超过 12，16 以上容易触发 OOM）。
- V8 的构建机辅助工具优先 `-O0`，强制内联不兼容时用 `-O2`；这些辅助程序不随应用分发。

### 打包前核对

- `tools` 只构建 zlib、libarchive 和 toybox。以上命令不会补齐 Python、Git、Vim 等命令库。对照 `scripts/pack-native.sh` 的 x86_64 `LIBS` 清单检查 `$X86_ROOT/iec/platform/ohos/har/libs/x86_64/` 中的库及其 ELF 架构。缺库会终止打包，不能混用 ARM64 文件。
- 确认 `$X86_ROOT/official-engine` 可解析到匹配的引擎，`addon-stage` 包含 x64 插件。准备 `$X86_ROOT/pnpm-pack/pnpm-10.34.10.tgz` 及 `.sha256`，或提供 `PNPM_TGZ` 与 `PNPM_SHA256`。还需匹配的 Node 构建输出 npm 归档，以及仓库 HAR 资源目录中的 Python 和 Vim 归档。
- 齐备后运行 `bash scripts/build-x86-runtime.sh pack`。该阶段会剥离目标库符号，调用 `pack-native.sh` 更新 entry 的库和资源。检查清单和实际产物后再构建 HAP。

HAR 的 `native/iec/platform/ohos/har/build-profile.json5` 应使用 `abiFilters: ["x86_64"]`。按[终端构建说明](TERMINAL.md)准备完整的 `prebuilt/` 目录。`build.mjs` 先检查 ARM64 的 `libghostty-vt.a`，CMake 还要求目标 x86_64 静态库和头文件。

在 Windows 构建模拟器 HAP。

```powershell
node scripts/build.mjs --deveco-home "<DevEco 安装目录>"
```

安装时用 `hdc -t <模拟器目标>` 显式选择模拟器。切回 ARM64 时，恢复原始 `abiFilters`、库目录和整套配对资源，或用完整 ARM64 构建树重新同步和打包。运行 `node scripts/runtime-manifest.mjs check` 后再干净构建 HAP。

## 新增装载器验证

```bash
bash native/iec/tests/elf_dl_x86/run.sh
```

覆盖 x86_64 的相对重定位、GOT/PLT、弱符号、宿主函数查找与构造函数。x86 装载器遇到未实现的重定位会明确失败；当前引擎插件没有 TLS 重定位。

## 2026-11-28 冷启动故障与历史验证

当时测试的 x86_64 `libnode.so` 使用 Node 24.22.1。首次浮点取模返回 NaN，之后同一表达式恢复正常。

`@js-temporal/polyfill` 在模块初始化第一行就执行 `Date.now() % 1e6` 计算纪元纳秒，
于是 11 个核心服务插件（session-persistence、subagent、session-controller、schedule…）
全部 `failed to import: RangeError: The number NaN cannot be converted to BigInt`，
Web UI 停在「Failed to load plugins」。

修复方式在 `entry/src/main/resources/rawfile/harmony/runtime-preload.cjs`：x64 上先做一次
**用变量参与**的浮点取模（纯字面量会被 V8 解析期折叠，消耗不掉这次冷启动），再让引擎
加载。该分支仅在 `process.arch === "x64"` 时执行，ARM64 不执行。

当时在 HarmonyOS 6.1.1（API 24）x86_64 模拟器上确认引擎正常启动、设置页出现两个鸿蒙适配开关、终端可打开并执行命令。当前目标 Node 26.15.1 尚需独立复测冷启动和完整命令链，再评估是否保留这项兼容处理。

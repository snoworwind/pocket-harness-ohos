# AGENTS.md

本文件面向在本仓库工作的自动化编码代理（以及第一次接手的人类开发者），记录**构建方式、必须遵守的架构约束、验证清单和发布流程**。README 讲“这是什么”，这里讲“改哪里、怎么验证、什么不能做”。

---

## 1. 项目形态

- HarmonyOS 应用（bundleName 见 `AppScope/app.json5`）：ArkUI 外壳 + 官方 DeepSeek Harness Web GUI。
- 进程模型：`Index` → `NativeRuntime` → 启动 IEC 原生执行/终端服务 → `bin/node engine/node_modules/@deepseek-ai/dsh/lib/bin.js --profile web --patch <overlay> --port <port> --no-open` → ArkWeb 加载 `http://127.0.0.1:<port>`；右侧栏终端由 libghostty-vt 原生绘制。
- 运行时目录：`filesDir/runtime-<manifest.version>/`，每次清单版本变化会在设备上整棵重解包并清理旧目录；`harness-home/` 保存会话/设置，升级不删。
- 命令不是 ELF：每个命令是 `runtime-<ver>/bin/<name>` 的 `#IECSOv2` 文本启动器，指向随 HAP 安装的 `.so` 与入口符号，由 IEC 执行服务装载。
- 应用启动时会往 `$DSH_HOME/AGENTS.md` 写入一份**内置全局说明**，并把 Pocket Harness 内置技能同步到 `$DSH_HOME/skills/pocket-harness-*/SKILL.md`（均校验并覆盖，内容相同则不重写）。`AGENTS.md` 只保留每次对话都需要的短信息和技能导航，详细用法放 `rawfile/agents/skills/`，由 DSH 官方 `$DSH_HOME/skills` 发现机制按需告知模型。用户/项目规则应写在工作区的 `AGENTS.md`，不要改这些内置文件。写说明时优先正写“能做什么、怎么做”；缺失项只在不说会导致踩坑时才点名。

关键目录：

| 路径 | 作用 |
| --- | --- |
| `entry/` | ArkTS 应用、HAP 资源（`resources/rawfile/tools/*` 运行时归档）、`libs/<abi>/*.so` |
| `entry/src/main/ets/platform/NativeRuntime.ets` | 运行时准备、命令启动器、环境变量、Web 服务启动 |
| `native/iec/` | IEC 原生执行核：exec/tty/fs shim、loader、服务端、OHOS HAR |
| `native/iec/platform/ohos/har/` | `libiec_server.so`、`libdsh_terminal.so`、`libncploader.so` 的构建与 rawfile |
| `native/terminal/` | libghostty-vt 终端（`terminal_core.*` 状态适配、`terminal_napi.cpp` NAPI 封装、`libghostty-vt/prebuilt/` 为 WSL 全新 Docker 生成的静态库与头文件，被 gitignore） |
| `plugins/` | DSH 侧插件（harmony-compat、终端、自动审核等） |
| `scripts/` | 构建、打包、清单、测试脚本 |
| `docs/` | ARCHITECTURE / VALIDATION / SOURCES / X86_64-BUILD 等 |
| `.githooks/` | 敏感信息扫描（`npm run hooks:install` 启用） |

---

## 2. 环境与构建

### 默认使用 GitHub Actions

**本项目默认通过 GitHub Actions 的 [Build HAP](.github/workflows/build-hap.yml) 工作流构建。** CI 使用正式版 SDK，在全新隔离 Docker 容器中按需重建原生库、运行时和 DSH 引擎，复用最新公开正式版中未变化的组件。每次都重新构建 HAP，保持 `app.debug=true`。

- **日常构建**　普通推送到 `main` 只触发常规检查。确认目标改动已在远程 `main` 上，再运行 `gh workflow run build-hap.yml --ref main`。预览无需升版或打标签，不能用于发布。
- **发版构建**　按第 5 节推送版本标签，构建成功后再单独运行 [Draft Release](.github/workflows/draft-release.yml)。详见[两步 Actions 流程](docs/BUILD.md#github-actions)。
- **验收与安装**　核对本次运行的提交 SHA、构建结果和重建清单。产物包含未签名 ARM64 Debug HAP、配套原生 ZIP 和 `build.json`。真机安装前在本地为该 HAP 做调试签名，无需重新构建。

仅在用户明确要求本地构建或需要本地复现构建问题时使用下方本地构建步骤。CI 失败时先检查运行日志，避免自动重建本地 Docker 环境。第 4 节的本地测试和审计照常执行。

### Windows 本地构建（备选，应用与 HAP）

需要 DevEco Studio（用 `--deveco-home` 或 `DEVECO_HOME` 指向本机安装目录）与 Node 18+。

```powershell
node scripts/build.mjs                     # 构建 HAP（会先 sync 运行时清单）
node scripts/build.mjs --clean             # 原生库/归档有改动时用，避免增量跳过
node scripts/build.mjs --strict-runtime-manifest   # 只加强清单校验，不选择发布模式
node scripts/build.mjs --release --clean          # 发布模式，严格检查清单并审计产物
```

- `build.mjs` 只调用命令行 hvigor，不打开 IDE；签名来自本地 `build-profile.json5`（git 忽略）。
- 产物：`entry/build/default/outputs/default/entry-default-signed.hap` 与 `entry-default-unsigned.hap`。
- `build-profile.json5` 首次构建由 `build-profile.example.json5` 生成；不要提交它或任何签名材料。

### WSL / Linux 本地构建（备选，原生库）

全量 ARM64 构建优先使用 `bash scripts/build-all-native-linux.sh -j 4`（独立 Ubuntu 24.04 x86_64，安装系统依赖和第三方软件源，详见 [README](README.md#构建与签名)）。使用当前检出，不自动切分支；首次生成 `native/iec/scripts/env.sh`，已有手写配置需先备份移走。不要与单库构建并发写同一棵树。

- 高并行实测：Windows + WSL2 Ubuntu + Docker（Ubuntu 24.04）。宿主机 CPU 为 16 核 32 线程，WSL2 可用 32 个逻辑处理器、15 GiB 内存和 19 GiB Swap。使用 `JOBS=24 NODE_JOBS=10 LO_JOBS=10 bash scripts/build-all-native-linux.sh --use-cn-mirror` 完成全量构建。不要叠加 `-j`，它会覆盖三个并行度设置。
- 用 `--list-steps` 查阶段名。默认 `NATIVE_ROOT=/var/tmp/deepseek-harmony-native`，看 `logs/build-all/master.log`、同目录子日志及 `.build-all-state/*.done`。同版本同环境直接重跑；`iec-tests` 运行宿主回归。命令库、QEMU、同步及打包阶段校验关键输入与产物摘要，标记不追踪所有输入，换分支、工具链或 SDK 时用独立的干净工作副本和构建目录。`--from-step node --force` 从 node 起忽略阶段标记，不清空子项目缓存。`--only-step` 不会自动补前置依赖。
- LibreOffice 默认 `LO_WORK=/build/libreoffice`。已完成 configure 且源码、补丁和配置指纹相符时可续编；旧树无指纹或不匹配且已打补丁时，换新的 `--lo-work`，不要强行写标记。`--skip-libreoffice` 同时跳过 pack，不能作为发布验收。
- `--refresh-ship-list` 会从完整引擎的 sdk/web dump 生成并自检 `scripts/engine-ship-files.txt`，仅在确认依赖变化时显式使用。不要手改清单或关闭审计。全量验收检查 22 个阶段标记、最后一次退出码及 `pack` 的运行时清单、双配置比对与发布审计日志；需要重新验收已有产物时用 `--only-step pack`。

`native/iec` 的算法/服务端可在宿主测试；交叉编译需要 OHOS SDK 与构建根目录：把 `native/iec/scripts/env.sh.example` 复制为 `native/iec/scripts/env.sh`，按本机情况设置 `OHOS_SDK`、`NATIVE_BASE` 等路径。
- **Node / 引擎版本唯一真源**：Node 版本以 `native/iec/scripts/lib/node-version.sh`（`NODE_VERSION`）为准，引擎版本以 `scripts/pack-native.sh`（`ENGINE_VERSION`）为准。若本机存在多套构建树（例如旧版 Node 与新版 Node 共存），重编 `libnode.so`、`pty.node`、`harmony_image.node` 或执行 `pack-native.sh` 前必须先核对 `NATIVE_ROOT`、`IEC_NODE_SRC`、`IEC_NODE_BUILD` 与当前 `NODE_VERSION` / `ENGINE_VERSION` 一致（相关脚本已内置版本强校验，不匹配会直接失败）。
- **`iec/scripts/env.sh` 覆写顺序**：在机器本地的 `iec/scripts/env.sh` 中，若需要 `source env.sh.example`，必须先设置 `OHOS_SDK` 等本地覆盖值再 `source env.sh.example`；反之 `env.sh.example` 里的 `${OHOS_SDK:-/apps/harmony/...}` 会先把默认路径填进去，导致后面的 `: "${OHOS_SDK:=...}"` 失效。
- **构建信息清理**：交叉编译必须保留 `IEC_PREFIX_MAP_FLAGS`（`-ffile-prefix-map=...`）将构建目录、SDK 路径与 `$HOME` 映射到 `/build/...`，避免把本机路径与用户名编进 `.so`；打包后必须通过 `npm run audit:release` 检查二进制字符串与 tar 归档元数据。

- 从 Windows 仓库同步源码到 Linux 构建树时**必须转成 LF**；不要把 Windows 生成的 `build-cmake/` 带过去。
- ARM64 默认内置 QEMU。`linuxuser` 阶段调用 `build_linuxuser.sh` 在全新 Docker 内构建。全量构建容器中没有 Docker 时，用 `LINUXUSER_PREBUILT` 指向外层隔离构建的库。`pack-native.sh` 对 ARM64 强制校验 QEMU 两个入口及源码指纹，并检查 Node、Bash、Toybox、Python 的关键符号，含 `--partial`。详见 [Linux User](docs/LINUX-USER-MVP.md)。
- 单个命令库：`bash native/iec/scripts/optional/build_<tool>.sh`（如 `build_git.sh`、`build_gitlfs.sh`、`build_gh.sh`、`build_python.sh`）；ripgrep 用 `bash scripts/rg/build-ripgrep.sh`，node-pty 用 `bash scripts/pty/build-node-pty.sh`。
  - `build_python.sh` 依赖宿主同版本 `python3.12`（系统默认非 3.12 时通过 `HOST_PYTHON=/path/to/python3.12` 指定）；它会自动按需调用 `build_libxslt.sh`（含 `build_libxml2.sh`）与 `build_pillow_deps.sh`，将 `lxml`、`Pillow` 静态编入 `libpython.so` 并打包 `python-docx`、`openpyxl`、`et_xmlfile`、`XlsxWriter`、`python-pptx`、`pypdf` 等到 `python-stdlib.tar`，无需单独运行子依赖脚本。若构建树位于 `/home/<user>/...`，注意 `IEC_OPENSSL_DIR` 需避开 `/home/*/build/openssl`（如设为 `/tmp/iec-openssl`），否则 `build_openssl.sh` 会判定嵌入了构建机路径。
- 更新单库后，在同一完整构建树先运行 `bash scripts/build-all-native-linux.sh --only-step sync-libs`，再运行 `bash scripts/build-all-native-linux.sh --only-step pack`。前者把 HAR 输出同步到 `$NATIVE_ROOT/iec/platform/ohos/har/libs/arm64-v8a/`，后者调用 `pack-native.sh` 读取该目录，写入 entry 并同步清单。单独运行 `pack` 不补依赖，`--partial` 仅用于分阶段验证。
- 运行时版本按实际随包归档和清单字段计算，禁止手改 `runtime-manifest.json` 的 `version`。`build.mjs` 默认在构建前执行 `sync`，传入 `--strict-runtime-manifest` 或 `--release` 时改为 `check`。单改原生库或壳层插件不影响版本，清单校验也无法发现打包时误用的旧库。

### 设备

```powershell
# hdc 在 DevEco SDK 的 toolchains 下
hdc list targets
hdc install -r entry/build/default/outputs/default/entry-default-signed.hap  # 覆盖安装，保留应用数据
hdc shell aa force-stop com.snoworwind.phoh
hdc shell aa start -a EntryAbility -b com.snoworwind.phoh
hdc shell hilog -x | Select-String -Pattern "IEC_LOGGER|THREAD_BLOCK|APP_FREEZE"
```

- 只有 **debug 签名**（Profile 含设备 UDID）的 HAP 能 `hdc install`；release 签名会报 `9568322`。
- 覆盖安装后若运行时版本变化，首次启动会解包（现在异步进行，见 §3.2），旧运行时在成功后被清理。

---

## 3. 必须遵守的架构约束

### 3.1 平台禁止应用进程 `execve` 任何 ELF

实测 `execve` 对应用数据目录、bundle `libs`、系统动态链接器都返回 `EACCES`；文本启动器返回 `ENOEXEC` 只是因为格式检查先发生。因此：

- **不要**再引入“ELF 启动桩 / 动态链接器加载 / 直接 exec 启动器”的方案；
- ARM64 鸿蒙应用中，普通 AArch64 ELF 在脚本和启动器识别后走 `SpawnQemu`，即使 JIT 探测成功也不得优先选 `kLoader` 或 `kExec`。`linux` 启动器和自动分派共用 `libqemu-aarch64.so`，动态客户库由工作区提供。
- 所有内置命令仍通过 `#IECSOv2` 启动器 + IEC 执行服务启动；
- Go 程序（`git-lfs`、`gh`）需要子进程时走**进程内执行桥**：
  - 公共 C 端：`native/iec/tools/iec_fork_exec.c`（`fork` 后子进程只跑 C，调用链接进来的 `exec/shim.c`，请求执行服务并成为替身）；
  - git-lfs：`native/iec/scripts/optional/gitlfs-ohos/`（`subprocess.Cmd` 对 `$IEC_SYSROOT/bin/*` 生效）；
  - gh：`native/iec/scripts/optional/gh-ohos/`（`internal/run.PrepareCmd` 接入，git 命令都走它）。
  - 构建脚本负责把 Go 源码打补丁与编译 C 文件（`CGO_CFLAGS` 需 `-DINT_PRELOAD`）。

### 3.2 解包不能阻塞 UI 线程

`unpackResource()` 是 `Promise<number>`，rawfile 读取与 tar 解包都在 NAPI 工作线程。不要在 JS 线程上做同步解包，也不要改回同步返回值——首次启动约 11 秒的解包会触发 `THREAD_BLOCK_6S` 看门狗把进程杀掉。UI 只负责 `await` 与展示进度。

### 3.3 启动器与符号链接

- 启动器格式固定（`#IECSOv2` + `.so` + 入口 + arity + 可选启动方式），不要改字段含义。
- 服务端 `ResolveLaunchPath()` 负责把真实符号链接与 fs shim 的 `<name>.IEC_SYMLINK` 标记解析成真实文件；路由在 `onExecute`/`Spawn`/`SpawnShebang` 都要经过它。
- 代码里保留 sidecar 启动器识别，但目前没有命令使用；不要为了“方便”重新引入 ELF 双形态。

### 3.4 Python 运行时布局

- stdlib 在 `<sysroot>/python/lib/python3.12`，`PYTHONHOME=<sysroot>/python`。
- `python-stdlib.tar` 必须包含 `lib/python3.12 -> ../python/lib/python3.12` 兼容链接（设备上落成 `.IEC_SYMLINK`），否则 venv 删掉 `PYTHONHOME` 后找不到 stdlib。
- `venv` 的 CLI 默认必须是复制而不是符号链接（`build_python.sh` 同时改 `EnvBuilder` 默认与 `use_symlinks`）；`_bz2` 缺失视为构建失败。
- 第三方 C 扩展（当前为 `lxml`、`Pillow`）必须静态编入 `libpython.so` 并注册进 `_PyImport_Inittab`，再通过 `site-packages/lxml/*.py` 与 `PIL/*.py` 的 `_imp.create_builtin` / `_imp.exec_builtin` 垫片加载；底层 `libxml2`/`libxslt`/`libjpeg-turbo`/`libwebp`/`FreeType` 均以 `.a` 静态链入 `libpython.so`，不要在 `entry/libs/` 新增独立 `.so` 或向 `python-stdlib.tar` 放入 `.so`。

### 3.5 其它不可回退点

- `node-pty` 的 `pty.node` 必须链接 tty+exec shim 并用 `--wrap` 接管 `forkpty/openpty/posix_openpt/execvp`，不能用 libc 直连。
- GitHub Actions 按构建计划复用或重建 `libdsh_terminal.so`。本地 HAP 构建默认复用 `native/terminal/libghostty-vt/prebuilt/` 下目标 ABI 的静态库和头文件。仅当预编译产物缺失或不可用、终端原生源码、依赖版本或编译参数发生变化时，才运行 `scripts/build-terminal-libghostty-vt-docker.sh` 重建。单纯升版、修改非终端功能或执行 `--clean` 不触发重建。
  - 重建与自测必须在 GitHub Actions 的 Linux 运行器或本地 WSL 上的全新隔离 Docker 容器内进行（Zig 0.17.1），不得在 Windows 或 WSL 宿主上直接编译终端依赖。预编译产物不入库。
- 所有 C++ 产物（`libnode.so`、`pty.node`、`require_builtin.node`）必须用 libc++ 22 头文件 + `_LIBCPP_ABI_NAMESPACE __n1` 编译（SDK 的 `libc++_shared.so` 只导出 `__n1`）。
- C++ 服务端逻辑保持“纯函数可测”：路由/解析的判据放 `exec_route.cpp`、`path_resolver.cpp`，宿主测试在 `native/iec/tools/*selftest*`。
- ArkTS 中加新环境变量时放在 `NativeRuntime.buildEnv()`；设备端不存在的绝对路径不要写进二进制。
- `browser_*` 工具只在 `auto` 或 `danger-full-access` 预设可用：插件层按调用会话的
  实时预设拒绝其它预设（不取凭据、不连中继），不要改回“其它预设靠逐次原生确认也能用”。
- 壳层插件（`plugins/harmony-compat`）必须同时保留一份在 `entry/src/main/resources/rawfile/tools/harmony-compat/`：应用启动时优先从 rawfile 同步进 profile；新引擎归档已不再包含它（旧归档里的副本只当兜底）。只改 `plugins/` 不同步 rawfile 会命中 `tests/harmony-plugin-rawfile.cjs`，设备上设置页会少一行。

---

## 4. 验证清单

改完代码至少跑：

先在仓库根目录用 `npm install --no-audit --no-fund` 安装测试依赖。完整重定向回归需要 OpenSSL，审计压缩归档需要 `zstd`。详见[构建指南](docs/BUILD.md)。

```bash
node scripts/test.cjs                 # 宿主测试：会话协议/SSE/路径沙箱/附件钩子/桥脚本顺序/门禁
node scripts/test-fetch-polyfill.cjs  # fetch 补丁语义
node tests/fetch-redirect.cjs         # 跨源剥离认证头、HTTPS→HTTP 降级
npm run secrets:scan                  # 全仓库敏感信息
npm run audit:release                 # 发布资产隐私与完整性审计（含 TAR 所有者与二进制路径，Linux/WSL 含 zstd 归档）
node .githooks/secret-scan.mjs --history  # 发版前：历史提交与提交信息
node scripts/runtime-manifest.mjs check  # 打包机要求归档齐全
# 仅限无产物 CI，所有必需归档均缺失才会跳过，部分缺失仍失败
# node scripts/runtime-manifest.mjs check --allow-missing
```

改原生执行核（`native/iec`）额外在 WSL 里跑：

```bash
bash native/iec/scripts/test_iec_native_host.sh   # 路由/链接解析/cwd/NCP 分类/sidecar
```

真机验收（有设备时）：

```bash
# 覆盖安装后
hdc shell aa force-stop com.snoworwind.phoh
hdc shell aa start -a EntryAbility -b com.snoworwind.phoh
hdc shell hilog -x | grep -E "IEC_LOGGER|THREAD_BLOCK|APP_FREEZE"
```

- 确认 Web GUI 加载（日志里的 `http://127.0.0.1:<port>`、ARKWEB-CONSOLE 的 `DSH_TERM`）。
- 涉及命令链路的改动，在应用终端里跑对应验收（如 `git lfs install/track`、`python -m venv`、`python -c "import bz2"`、`rg -P`）。
- 真机验证过的修复要写进 `docs/VALIDATION.md`，注明“已验证/未验收”，不要把未跑过的写成已通过。

---

## 5. 版本与发布

### 升版本

1. `AppScope/app.json5`：`versionName` 与 `versionCode` 同时加一。
2. `README.md` / `README.en.md` 的版本表。
3. 增删或重命名 ARM64 固定库时同步更新 `scripts/ci/native.json`、构建脚本及对应启动器。编译输入或静态依赖在 `scripts/ci/plan.py` 中登记。运行 `python3 tests/hap-actions.py`（Python 3.11+、Git、Info-ZIP）。
4. 将版本提交合入 `main`，为该提交推送与 `versionName` 完全一致的四段 `v<versionName>` 标签，自动触发 Build HAP。版本不匹配时停止构建。
5. 在 `main` 手动运行 Draft Release，填写标签构建成功后得到的 `run_id`。核对草稿后再公开发布。

若明确需要关闭调试，本地运行 `node scripts/build.mjs --release --clean`，核对 HAP 内 `module.json` 的版本号和 `app.debug=false`。

### 发布资产（GitHub Release）

- 本地按 `dist/v<versionName>/` 归档发布包和 `SHA256SUMS`，不要把同名 ZIP 堆在 `dist/` 根目录。调试签名 HAP 留在构建输出，不上传。
- 原生库有改动时，先用 GitHub Release 摘要确认上版 ZIP，再在副本上增删、替换变化条目，复用未变条目的压缩数据。逐文件核对新包与本次构建的库名及 SHA-256，核验 HAP 版本后仅保留最新一版本地发布产物；不要整目录清空，保留源码、签名配置和发布记录。
- `PocketHarness-<version>-arm64-unsigned.hap`：取 `entry-default-unsigned.hap`，**未签名**。构建模式与签名 Profile 独立，不能从文件名或是否签名推断是否已关闭调试。
- `pocket-harness-native-arm64-v8a.zip`：扁平结构，包含 `entry/libs/arm64-v8a/*` 与 HAR 构建产物 `native/iec/platform/ohos/har/build/default/intermediates/libs/default/arm64-v8a/*`（`libc++_shared.so`、`libdsh_terminal.so`、`libiec_server.so`、`libncploader.so`），以及 `libarchive.so.13`。
- 默认只发布 **arm64** 预编译包。x86_64 模拟器的前置产物和未完成步骤见 `docs/X86_64-BUILD.md`。
- HAP 每版重建。按本次实际库名与逐文件 SHA-256 决定是否复用原生 ZIP。纯 ArkTS、JS 或插件改动且库未变时，沿用上版 ZIP 和摘要并在发布说明注明。即使 `native/` 没有改动，也要考虑 `scripts/` 下的交叉编译脚本、构建参数、SDK 和工具链。库有变化时按上文更新对应条目。
- Release 说明里附两个资产的 SHA-256，并注明“未签名、需自行签名安装”。

发布前确认：`git status` 干净、tag 指向版本提交、资产摘要与说明一致。

---

## 6. 安全与仓库卫生

- **禁止提交**：`.sign/`、`signing.local.profile.json5`、根 `build-profile.json5`、`local.properties`、`.env*`、`*.p12`/`*.p7b`/`*.cer`/`*.jks`/`*.keystore`、`extra-ca.pem`、任何 token/私钥。
- **禁止在文档/提交里写真实设备标识**（SN/IMEI/MAC/手机号）和本机用户名路径；用“真机”“测试机 A”代替。
- `entry/libs/`、`entry/src/main/resources/rawfile/tools/*.tar*`、HAP/`.app`、构建目录都在 `.gitignore` 中，不要 `git add -f` 提交。
- 建议每台开发机执行 `npm run hooks:install`；提交/推送前也可手动 `npm run secrets:scan`。服务端 GitHub Actions 也会跑敏感扫描。
  - **设备端（HarmonyOS 沙箱）例外，不要跑 `hooks:install`**：应用进程无法 `execve` 普通脚本，钩子里的 `#!/bin/sh` 解析不到解释器，`core.hooksPath=.githooks` 会让 `git hook run pre-commit` 返回 127、**每次 `git commit` 直接失败**。设备上应改为在 `.git/hooks/` 放包装脚本，shebang 写 `$IEC_SYSROOT/bin/sh` 的**真实绝对路径**，正文 `exec node .githooks/secret-scan.mjs --staged`（`pre-push` 用 `--pre-push`），并确认 `git config core.hooksPath` 为空。`.git/hooks/` 不入库，绝对路径可按机器写。详见 `.githooks/README.md`。
- 提交信息沿用现有风格（`fix(runtime): ...` / `chore(release): ...`），说明“根因 → 修复 → 验证”。

---

## 7. 已知限制（不要误当 bug 修）

- 鸿蒙上 Node 以 `--jitless` 运行，V8 不提供 WebAssembly，fetch 仍由 `harmony/fetch-polyfill.cjs` 提供。ARM64 按需用 `IEC_WASM_NODE=1 node …` 启用 [WAMR 兼容层](docs/WASM-NODE.md)，不要全局开启。WASI Preview 1 程序用[独立 `wasm` 命令](docs/USAGE.md#wasm)，不引入已有原生工具（如 LibreOffice）的 Wasm 副本。
- 默认鸿蒙工具集不含 GNU Make 或面向鸿蒙的 C/C++ 编译器。另备的 ARM64 Linux 环境可运行 Linux 版 Make 和 GCC。ARM64 的 [`wasm-cc` / `wasm-c++`](docs/WASM-CC.md) 只生成 Wasm 目标，带原生扩展的 pip/npm 包仍需在构建机预编译。
- Python `_uuid`、`_tkinter` 未编入；`uuid` 有纯 Python 回退，无 Tk。
- `gh` 少数非 git 的直接 `exec.Command` 路径（`gh cs ssh`、内置 pager、扩展安装等）尚未接入执行桥；git 子命令已验证可用。
- 应用市场分发暂不计划；release 签名 HAP 不能 `hdc install`。
- 后台保活默认关闭，开启后使用 LOCATION 连续任务（隐私取舍有意保留，见 `docs/SECURITY.md`）；`auto` 预设默认不注册，需 `harmony-native.json` 显式开启 autoReview。
- [无头 LibreOffice 原生图表（`chart2`）真机对照测试](docs/VALIDATION.md#office-charts)中，手工构造的 `docx` 与 `ods` 带图表样本处理失败。`xlsx` 与 `pptx` 的 `convert`/`render` 虽可完成但图表区域纯白（静默丢失）；`xlsx` 与 `ods` 带图表执行 `office_recalculate` 失败。需要呈现图表时应改用 `Pillow` 生成静态图片插入，仅重算 `xlsx` 公式时可先剥离图表再加回，待后续针对 `chart2` 无头链路专项修复。
- 宿主测试不是全平台可跑：`mailbox`/`mailbox-v2`/`relay`/`credential-provider`/`bridge-guards`/`integration`/`harmony-browser-credentials` 依赖只读 fd 上的 `fsync`、符号/硬链接、`0600` 与 `process.getuid`。它们统一用 `tests/posix-only.cjs` 作入口：Windows 上整组 skip 并写明原因，Linux/CI/设备照旧执行。浏览器上传路径测试还会直接创建符号链接，Windows 缺少权限时可能报 `EPERM`，可在 WSL 复核。新增 POSIX 专用测试请用同一入口。测试数量以本次运行输出为准。

---

## 8. 文档索引

- [README.md](README.md)：功能、构建、签名与分发。
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)：运行架构、exec/tty 模型、平台约束。
- [docs/VALIDATION.md](docs/VALIDATION.md)：逐轮修复与验证记录（含未验收项）。
- [docs/SOURCES.md](docs/SOURCES.md)：二进制来源规则与组件清单。
- [docs/SECURITY.md](docs/SECURITY.md)：安全边界、同 UID/插件信任模型与接受风险。
- [docs/X86_64-BUILD.md](docs/X86_64-BUILD.md)：模拟器运行时自行构建。
- [docs/LIBREOFFICE-OHOS-BUILD.md](docs/LIBREOFFICE-OHOS-BUILD.md)：LibreOffice 鸿蒙 ARM64 运行时的完整构建步骤。
- [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)：许可证与第三方声明。

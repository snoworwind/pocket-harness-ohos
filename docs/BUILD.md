# Pocket Harness 构建、签名与测试

[项目首页](../README.md) · [English](BUILD.en.md)

## 1. 原生运行时（WSL / Linux）

**从源码一键构建 ARM64**：在独立的 Ubuntu 24.04 x86_64 容器或虚拟机中，进入本仓库的 Linux 工作副本（建议 `/build/pocket-harness-ohos`，使用 LF、路径不含空格）。[构建脚本](../scripts/build-all-native-linux.sh) 会使用 root 或 sudo 安装系统依赖、添加 LLVM 和 NodeSource 等软件源、下载 SDK 和工具链，并写入本地 IEC 配置。建议预留 150 GiB 磁盘、16 GiB 内存和额外交换空间。不要直接在存放签名材料的工作副本中运行。

**运行引擎的宿主 Node**　建议在 Linux 构建机预装 Node 26.15.1。一键脚本接受 Node 22+，可能自动安装 22.x，但导出 SDK / Web 配置时运行的 DSH 0.4.0-rc.1 声明要求 `^24.22.3 || >=26.13.1`。交叉编译的目标版本由 `native/iec/scripts/lib/node-version.sh` 指定。下文的 Node 18+ 仅针对 HAP 脚本。

```bash
bash scripts/build-all-native-linux.sh -j 4
```

脚本按 22 个阶段构建 Node、原生插件、命令库、QEMU 及 LibreOffice，再检查清单、SDK / Web 配置和发布资产。此流程不生成或签名 HAP。跨机构建 HAP 时，一起同步 `entry/libs/arm64-v8a/` 和 `entry/src/main/resources/rawfile/tools/` 中的生成文件，含 ARM64 的六份归档、`official-engine.sha256` 和 `runtime-manifest.json`。保留源码插件，终端预编译文件按下文单独准备。

- `linuxuser` 阶段默认调用[独立 Docker 构建脚本](LINUX-USER-MVP.md#build-linuxuser)，需要可访问本地 Docker 和 SDK。全量构建容器无法启动 Docker 时，先在外层用同一 SDK 运行该脚本，复制生成的库到全量构建容器内，设置 `LINUXUSER_PREBUILT=/path/to/libqemu-aarch64.so`。两条路径都校验架构、两个入口及源码指纹。旧库缺少指纹时须重编。用 `LINUXUSER_TEST_ALPINE=1` 可在源码构建时强制执行扩展回归，详情见 [Linux User](LINUX-USER-MVP.md)。
- `iec-tests` 在宿主 Node 就绪后运行终端、进程取消和会话测试，可用 `--only-step iec-tests` 单独复测。命令库、QEMU、同步及打包阶段按关键源码、构建参数和产物摘要续跑。旧时间戳会触发这些阶段重跑。更换 SDK 或工具链时仍需干净构建目录。`--from-step` 跳过此前阶段，升级旧树涉及多个库时应从头执行。
- 同步及打包会检查 Node、Bash、Toybox 和 Python 的关键函数定义，包括信号转发、终端读取及 Python 压缩和数据库模块。缺失时请重编报错指向的库。
- 网络受限时可加 `--use-cn-mirror`（LLVM、Go、Rustup；仍需访问 GitHub 和 npm）。可分别设置 `JOBS=8 NODE_JOBS=4 LO_JOBS=4` 代替 `-j 4`。
- 中断后在同一环境重跑原命令。默认日志在 `/var/tmp/deepseek-harmony-native/logs/build-all/master.log`，LibreOffice 详细进度在 `/build/libreoffice/logs/make.log`。容器需保留自身及 `/build`、`/var/tmp` 数据。
- `--list-steps` 列出阶段，`--only-step pack` 在已有完整产物上重新打包。若引擎清单因 npm 传递依赖变化而不匹配，优先还原依赖；确认接受变化后在原命令追加 `--refresh-ship-list`，检查 `git diff -- scripts/engine-ship-files.txt`。更多选项见 `--help`。

**高并行构建示例**：以下参数在 Windows + WSL2 Ubuntu + Docker（Ubuntu 24.04）环境中完成过全量构建。宿主机 CPU 为 16 核 32 线程，WSL2 可用 32 个逻辑处理器、15 GiB 内存和 19 GiB Swap。

```bash
JOBS=24 NODE_JOBS=10 LO_JOBS=10 \
  bash scripts/build-all-native-linux.sh --use-cn-mirror
```

通用任务使用 24 路并行，Node 和 LibreOffice 分别设为 10。不要同时传 `-j`，否则会覆盖这三个值。内存紧张时优先降低 `NODE_JOBS` 和 `LO_JOBS`。

**分步更新单个组件**　以下示例假设已有完整构建树，工具链已配置，其余命令库、引擎、原生插件、pnpm 和 LibreOffice 产物齐全。全程使用相同的 `NATIVE_ROOT`、`LO_WORK` 和 SDK。部分脚本写入仓库 HAR 目录，必须先用 `sync-libs` 把库同步到 `$NATIVE_ROOT/iec/platform/ohos/har/libs/arm64-v8a/` 再执行 `pack`，否则可能打入旧库或缺库。`--only-step` 不补前置依赖。

```bash
bash scripts/build-all-native-linux.sh --only-step node  # Node 26.15.1 (--jitless)
bash native/build-bash.sh                    # Bash 5.3
bash native/iec/scripts/build_toybox.sh      # toybox
bash native/iec/scripts/build_libarchive.sh  # libarchive
bash native/iec/scripts/optional/build_git.sh # Git（含 HTTPS）
bash native/iec/scripts/optional/build_wasm.sh # wasm（ARM64，WAMR 解释器）
bash native/wasm-node/build.sh                # 无 JIT Node 桥，使用匹配的 Node 源码
bash native/iec/scripts/optional/build_wasm_tools.sh # WABT + Binaryen，需 node 阶段准备 LLVM 22
bash native/iec/scripts/optional/build_wasm_cc.sh    # 仅面向 Wasm 目标的 Clang/LLD 和 sysroot
bash scripts/build-all-native-linux.sh --only-step linuxuser
bash scripts/build-all-native-linux.sh --only-step sync-libs
bash scripts/build-all-native-linux.sh --only-step pack
```

**OpenSSH**　在新的隔离 Docker 容器中用同一版 OHOS SDK 准备 `build_zlib.sh` 和 `build_openssl.sh` 的静态库，再执行 `bash native/iec/scripts/optional/build_openssh.sh`。七个客户端工具共用 `libopenssh.so`，各自保留独立的入口与清理函数。未打包 PKCS#11、FIDO 辅助程序和 SSH 服务端。用 `bash scripts/check-linuxuser.sh <libqemu-aarch64.so 路径> readelf` 核对 QEMU。旧指纹迁移时需在独立容器中重建一次，之后仅调整 OpenSSH 等无关配置可复用已通过校验的 QEMU。再依次执行 `sync-libs` 和 `pack`。同步打包结果时一并移除旧的 `libdropbear.so` 和 `libsftpcmd.so`。

**测试或更新解释器**：在 WSL 全新隔离的 Ubuntu 24.04 Docker 容器内，用 `bash native/iec/scripts/optional/build_wasm.sh --host-test` 编译并运行宿主测试（需 C 编译器、CMake、patch、curl、Python 3 和 wabt）。指定 Linux 版 `OHOS_SDK` 后，不加 `--host-test` 交叉编译。仅在其余 Wasm 产物已匹配时，才可单独复制 `native/iec/platform/ohos/har/libs/arm64-v8a/libwasmcmd.so` 到 `entry/libs/arm64-v8a/`；`node scripts/runtime-manifest.mjs check` 只校验清单与归档，不能检查原生 ABI。

从旧版首次升级不能只替换解释器：须更新 `build_python.sh` 生成的 Python 归档（含 `pocket_wasm.py`）、`libwasmcmd.so`、`libwasmtools.so`、`wasm-cc.tar.zst` 和 `wasm-bridge.tar.zst`。全量构建请确认 `node` 阶段可用，更新 `python-and-editors` 和 `cli-c-tools`，再依次执行 `sync-libs` 和 `pack`，不要复用旧完成标记。仅桥更新时可在构建后运行 `bash scripts/pack-wasm-bridge.sh`。任何归档变更都必须 `node scripts/runtime-manifest.mjs sync`。宿主回归另见 [Node](WASM-NODE.md)、[Python](WASM-PYTHON.md)、[组件](WASM-COMPONENT.md)、[开发工具](WASM-TOOLS.md) 和 [C/C++](WASM-CC.md)。

[x86_64 模拟器说明](X86_64-BUILD.md)依赖已有构建树，文中列出了从空目录构建仍缺少的步骤。

<a id="hap"></a>

## 2. 构建、签名与安装 HAP

### GitHub Actions

1. 在 `AppScope/app.json5` 同时提升 `versionName`、`versionCode`，更新版本表并将版本提交合入 `main`。为该提交推送 `v<versionName>` 标签，例如 `v0.3.0.1`。标签必须与源码的四段版本完全一致，两个版本字段都要高于上一公开正式版。校验失败会停止构建，CI 不回写版本。
2. [Build HAP](https://github.com/snoworwind/pocket-harness-ohos/actions/workflows/build-hap.yml) 在推送版本标签时启动。普通 `main` 推送只运行常规检查。也可以在 Actions 上手动构建标签，或在 `main` 做无发布权限的预览。摘要列出重建组件、实际变化的库和运行时归档。Artifacts 保留 7 天，包含 **未签名 ARM64 Debug HAP**、对应原生 ZIP 和 `build.json`。
3. 在 `main` 手动运行 [Draft Release](https://github.com/snoworwind/pocket-harness-ohos/actions/workflows/draft-release.yml)，填入标签构建的 `run_id`。`changes` 可填 Markdown，留空使用上一公开版后的提交标题。发布步骤验证标签仍指向原提交、提交属于 `main` 历史、基线未变化、两个附件及其摘要匹配。已有草稿或公开版时停止。手动审核并公开草稿。

**增量构建**　从最新公开正式版下载 HAP 和原生 ZIP，核对 GitHub 摘要，并对比该标签与新提交的构建输入。[组件与依赖映射](../scripts/ci/plan.py)决定哪些库、归档和静态依赖在新 Docker 中构建。只改 UI、ArkTS 或壳层插件时，全部复用。只改 OpenSSH 时，准备 zlib、OpenSSL 并替换 `libopenssh.so`。改变公共依赖会重建使用它的组件。修改 Python 会一起更新标准库。引擎可单独重新打包，未变化的 LibreOffice 资源和 Node 插件从旧引擎提取。

未变化的 ZIP 条目保留压缩数据。归档或启动器变化时由打包脚本自动重算运行时版本，下一次构建从上版 HAP 继承实际清单。两步都会验证打包后的归档、运行时版本和 ELF 加载内容。计划外的变化、缺失的输出或编译失败会阻止发布。

**增量构建的判定**

草稿流程按运行 ID 和重跑次数查找唯一的未过期产物，按 GitHub 产物 ID 下载并验证整个 ZIP 的大小和 SHA-256。只有预期的三个文件可解出。创建草稿前会再次确认产物 ID 和摘要。

规划器从上版标签和当前提交的 Git 归档计算 SHA-256 输入指纹，涵盖源码路径、文件内容、执行位、构建参数、工具链锁定值和传递依赖。共享构建脚本变化会保守地触发全部组件重建。Build HAP 的 `build` 任务使用同一 `harmony-sdk` 环境时，规划器将环境简写和当前展开写法视为等价，忽略 `deployment` 布尔开关。更改环境名、增加其他环境字段、修改运行器或构建步骤仍触发全量重建。仅改变 SDK 存放位置且版本和摘要相同，可继续复用。首次从 `v0.2.3.5` 迁移时，该版尚无 CI 配置，仅对这个确切的版本提交使用已验证的 `be13116` 作为构建输入基线，二进制仍取自该版 Release。

`build.json` 的 `plan.inputs` 记录组件指纹，`inputFingerprints` 逐项记录库、归档和清单的输入指纹，`changed` 列出与上版实际不同的库和归档。创建草稿时会重算并比对。指纹只覆盖仓库中声明的输入，更新外部依赖时需要提交新的版本或摘要。

`build.json` 还记录构建 ID、重跑次数、基线 Release ID、标签提交及两个附件的 ID、大小和 SHA-256。创建草稿前再次查询远端，出现重跑、标签移动、基线附件被替换或已有同名草稿时停止。旧格式的记录无法交接，需要使用包含新流程的版本提交重新构建。

**新增、删除或重命名 ARM64 库**

1. 在 [native.json](../scripts/ci/native.json) 中按构建组件维护输出文件名，配套修改实际构建脚本。新增组件默认调用 `native/iec/scripts/optional/build_<组件>.sh`。特殊步骤在 `scripts/ci/build-parts.sh` 注册，新增输入路径和共享依赖在 [plan.py](../scripts/ci/plan.py) 注册。移除独立组件时一并清理废弃的构建脚本。
2. 涉及命令时，同步修改 `scripts/pack-native.sh` 和运行时清单的启动器。不要手改清单版本。删除或改名后，保留的命令、库和 Node 原生插件仍引用旧库时，启动器检查或 ELF 的 `DT_NEEDED` 检查会阻止交付。应用内自行拼接的 `dlopen` 路径仍需人工核对。
3. 查看 `build.json` 的 `plan.delta`（两版固定库清单和计划重建项）和 `changed.delta`（最终 ZIP 逐文件比对）。改名按删除旧文件和构建新文件处理。能由同名命令或同一组件的一对一变化推断的改名，会另外列在 `renamed` 中。构建和草稿校验均要求 HAP 与 ZIP 库名集合一致。

LibreOffice 库随安装目录动态收集，重建后若库名集合与初始版本不同，清单保存在 ZIP 注释中，扁平目录结构不变。无注释的旧包须匹配已核验的初始库名摘要。

构建和草稿流程都核对启动器与源码、命令和 Node 插件的 ELF 导出函数，以及每个库的直接依赖。新增系统依赖时，先确认最低支持的 API 提供该库，再更新 [inventory.py](../scripts/ci/inventory.py) 的 `SYSTEM_LIBS`。库内容完全相同的版本必须复用原 ZIP。

**DSH 引擎升级和复用**

- [engine-versions.sh](../scripts/engine-versions.sh) 统一设置 LibreOffice Kit 和 pnpm 的版本及 pnpm 摘要。DSH 0.4.0-rc.1 的 Office 插件固定依赖旧版 Kit。手动生成安装锁前，在引擎目录执行 `npm pkg set 'overrides.@deepseek-ai/libreoffice-kit=0.3.0'`，使插件和命令行共用同一版本。升级 Kit 时同步更新覆盖值和安装锁。原生插件的两个 Git 源码提交见 [来源说明](SOURCES.md)。旧的 `ADDON_SRC` 有本地改动或提交不符时，请为构建指定新目录。
- Actions 按 [安装锁](../scripts/engine-install-lock.json) 运行 `npm ci --ignore-scripts`。这个文件记录打包前的官方 npm 依赖和 SHA-512。成品引擎中的 `package-lock.json` 记录应用安全补丁后的依赖，不能用作下一版的安装锁。
- 升级时按 `scripts/pack-native.sh` 的 `ENGINE_VERSION` 在干净的 `official-engine` 目录生成安装锁，核对 `@deepseek-ai/libreoffice-kit`、Node 和原生插件版本。更新安装锁后，使用全量构建的 `--refresh-ship-list` 从 SDK、Web 两套配置生成并检查 `scripts/engine-ship-files.txt`。提交两份清单及相关版本修改。CI 会另行生成候选清单并逐行比较，整包漏选或旧条目残留都会中止构建。
- `node-pty`、`node-addon-require-builtin` 或 `@deepseek-ai/node-addon-system` 的源码包摘要变化会触发原生插件重建。改变插件布局时同步审查 `scripts/ci/engine.py` 的 ARM64 插件列表和 `build-parts.sh` 的提取规则。未计划重建的插件与 Office 资源必须逐文件匹配基线。
- 打包和草稿复核都检查成品引擎里的版本、关键入口、ARM64 插件和 `ENGINE-MANIFEST.sha256`。增量重打前也会先检查旧引擎，拒绝不安全路径、重复文件和缺失或损坏的条目。
- 对照安装锁和分发清单检查成品。整包替换的补丁依赖按 [版本锁](../scripts/security-deps.json) 和实际 JS 入口检查，包括 npm 和 pnpm 的嵌套补丁。修改补丁结构时同步更新 [engine.py](../scripts/ci/engine.py) 和 [runtime.py](../scripts/ci/runtime.py)。
- 设备上多个归档并行解包。改变目录布局时，同步核对 `NativeRuntime.ets` 和 `runtime.py` 的目录范围、启动必需文件和 Python 兼容链接。归档脚本不能覆盖同名命令启动器。

未登记的构建输入会在下载 SDK 前报错。运行 `python3 tests/hap-actions.py`（Python 3.11+、Git、Info-ZIP）检查增量计划、实际 ZIP 增删、缺失输出和草稿校验。普通推送和 PR 也会运行这些测试并检查当前提交的输入归属。

默认使用 `ubuntu-24.04`。Node、LibreOffice 或大量依赖一起改变时，标准 runner 可能没有足够的磁盘、内存或时间。可在仓库 Actions 变量 `HAP_BUILD_RUNNER` 指定配置了 Docker、Git、Python 3.11+、Node、jq 和 gh 的更大 Linux x86_64 runner 标签。按第 1 节预留资源，建议使用一次性环境。

**SDK 来源与校验**

[下载脚本](../scripts/ci/download_sdk.py) 从私有仓库的指定 Release 读取华为官方 Linux x64 Command Line Tools `26.0.1.450`。[工具链配置](../scripts/ci/sdk.json) 固定分片清单、原始 ZIP 和验签公钥的 SHA-256 以及[华为签名指纹](https://support.huaweicloud.com/intl/en-us/instg-cent-arm-atlas300app3000/atlasdca_03_0010.html)。Runner 逐片校验并合并，用 `gpgv` 验证原始 `.asc`。Docker 只读挂载验证后的 ZIP，解压前再次核对摘要。构建使用 JDK 21 和 HarmonyOS SDK `26.0.1.130 Release`（API 26），HAP 保持最低 API 18、目标 API 24、`app.debug=true`。

在 GitHub 的 `harmony-sdk` 环境中设置 `HARMONY_SDK_TOKEN`，使用仅对私有 SDK 仓库有 Contents 只读权限的细粒度令牌。环境限定 `main` 分支和 `v*.*.*.*` 标签。只有下载步骤读取令牌，容器和草稿发布流程均无需此凭据。Fork 需要自行准备有权使用的私有仓库、更新配置并设置令牌。切换托管位置且原包相同时复用原生资产，后续改变工具链 ZIP 摘要会触发重建。

### 本地构建与签名

**安装已有发行版**

1. 对照发布说明核对未签名 HAP 的 SHA-256。直接用 DevEco Studio 签名工具处理该文件，无需重新编译。
2. 签名前确认调试 Profile 的包名是 `com.snoworwind.phoh`，包含目标设备 UDID，且与所选调试证书匹配。覆盖安装还要核对上一版的签名身份。误选 `dev.snoworwind.phoh` 的 Profile 时，本地验签可能通过，手机安装仍会报 `9568329`。
3. 用实际签名包路径运行 `hdc install -r "entry-default-signed.hap"`。安装后用 `hdc shell bm dump -n com.snoworwind.phoh` 核对 `versionName` 和 `versionCode`。若安装验签失败，先检查 Profile 和证书再重试，卸载应用可能丢失数据。

**终端准备**　新检出不含 `native/terminal/libghostty-vt/prebuilt/`。可从匹配的构建同步整个目录，包括头文件和静态库。仅在产物缺失、不可用，或终端原生源码、依赖版本、编译参数变化时重建。确认 WSL 内可访问 Docker，Linux 版 OHOS SDK 下的 `$OHOS_SDK/native/llvm/bin/clang++` 可执行。SDK 默认路径为 `/build/ohos/sdk`。在 WSL 的仓库根目录运行以下脚本，由全新 Docker 容器完成编译和自测。

```bash
bash scripts/build-terminal-libghostty-vt-docker.sh
```

**HAP 构建机**　在 Windows、macOS 或 Linux 上安装 Node 18+ 和 DevEco Studio。如在别处编译[终端](TERMINAL.md)，先同步完整 `prebuilt/` 目录。设置 `DEVECO_HOME` 或传入 `--deveco-home`，在仓库根目录按需选择一条命令。

```bash
node scripts/build.mjs                    # 常规构建，自动同步清单
node scripts/build.mjs --clean            # 原生库或归档有改动时使用
node scripts/build.mjs --release --clean  # 对外分发
```

构建模式、是否签名和签名 Profile 相互独立。`--clean` 只清理构建产物，`--strict-runtime-manifest` 只严格校验清单。使用 `--release` 或 `--build-mode release` 显式选择发布模式，同时要求清单匹配并执行资产审计。本地选择该模式时，核对 `entry/build/default/outputs/default/entry-default-unsigned.hap` 内 `module.json` 的版本及 `app.debug=false`。

- `build-profile.json5` 已由 `.gitignore` 忽略，首次构建由 `build-profile.example.json5` 生成；需在本地配置调试签名（含设备 UDID）。
- **release 签名的 HAP 无法通过 `hdc install` 安装**（会报 `9568322`）；GitHub Release 提供未签名 arm64 HAP，需自行用调试证书签名安装。

## 测试与校验

在仓库根目录安装含 TypeScript 的测试依赖。完整 HTTPS 重定向测试需要 OpenSSL 和可用配置，必要时指定 `OPENSSL` 和 `OPENSSL_CONF`。发布审计处理压缩归档时需要 PATH 中的 `zstd`。Windows 环境若无法处理压缩流或创建符号链接，可在 Linux 或 WSL 复测。

```bash
npm install --no-audit --no-fund
node scripts/test.cjs                  # 宿主侧自动化测试
node scripts/test-fetch-polyfill.cjs   # fetch 补丁测试
node tests/fetch-redirect.cjs          # 重定向安全测试
node scripts/runtime-manifest.mjs check # 要求运行时归档齐全
npm run secrets:scan                   # 敏感信息扫描
npm run audit:release
```

仅无构建产物的 CI 使用 `node scripts/runtime-manifest.mjs check --allow-missing`。只有全部必需归档都缺失时才跳过，部分缺失会失败。打包与发布保留严格检查。

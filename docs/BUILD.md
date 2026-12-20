# Pocket Harness 构建、签名与测试

[项目首页](../README.md) · [English](BUILD.en.md)

## 1. 原生运行时（WSL / Linux）

**从源码一键构建 ARM64**：在独立的 Ubuntu 24.04 x86_64 容器或虚拟机中，进入本仓库的 Linux 工作副本（建议 `/build/pocket-harness-ohos`，使用 LF、路径不含空格）。[构建脚本](../scripts/build-all-native-linux.sh) 会使用 root 或 sudo 安装系统依赖、添加 LLVM 和 NodeSource 等软件源、下载 SDK 和工具链，并写入本地 IEC 配置。建议预留 150 GiB 磁盘、16 GiB 内存和额外交换空间。不要直接在存放签名材料的工作副本中运行。

```bash
bash scripts/build-all-native-linux.sh -j 4
```

脚本按 22 个阶段构建 Node、原生插件、命令库、QEMU 及 LibreOffice，再打包到 `entry/libs/arm64-v8a/` 和 `entry/src/main/resources/rawfile/tools/`，检查清单、SDK/Web 引擎配置和发布资产。**不生成或签名 HAP**。在另一台机器构建 HAP 时，同步这两处的构建产物和生成的运行时清单，保留源码插件。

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

**手动分步构建**（已配置工具链时）：

```bash
bash native/toolchain/build-node24.sh        # Node 26.15.0（--jitless）
bash native/build-bash.sh                    # Bash 5.3
bash native/iec/scripts/build_toybox.sh      # toybox
bash native/iec/scripts/build_libarchive.sh  # libarchive
bash native/iec/scripts/optional/build_git.sh # Git（含 HTTPS）
bash native/iec/scripts/optional/build_wasm.sh # wasm（ARM64，WAMR 解释器）
bash native/wasm-node/build.sh                # 无 JIT Node 桥，使用匹配的 Node 源码
bash native/iec/scripts/optional/build_wasm_tools.sh # WABT + Binaryen，需 node 阶段准备 LLVM 22
bash native/iec/scripts/optional/build_wasm_cc.sh    # 仅面向 Wasm 目标的 Clang/LLD 和 sysroot
# 其它可选工具见 native/iec/scripts/optional/；ARM64 LibreOffice 见 docs/LIBREOFFICE-OHOS-BUILD.md
bash scripts/build-all-native-linux.sh --only-step linuxuser  # 产出到同一个 NATIVE_ROOT
bash scripts/pack-native.sh                  # 打包原生库与引擎归档到 entry/
```

**测试或更新解释器**：在 WSL 全新隔离的 Ubuntu 24.04 Docker 容器内，用 `bash native/iec/scripts/optional/build_wasm.sh --host-test` 编译并运行宿主测试（需 C 编译器、CMake、patch、curl、Python 3 和 wabt）。指定 Linux 版 `OHOS_SDK` 后，不加 `--host-test` 交叉编译。仅在其余 Wasm 产物已匹配时，才可单独复制 `native/iec/platform/ohos/har/libs/arm64-v8a/libwasmcmd.so` 到 `entry/libs/arm64-v8a/`；`node scripts/runtime-manifest.mjs check` 只校验清单与归档，不能检查原生 ABI。

从旧版首次升级不能只替换解释器：须更新 `build_python.sh` 生成的 Python 归档（含 `pocket_wasm.py`）、`libwasmcmd.so`、`libwasmtools.so`、`wasm-cc.tar.zst` 和 `wasm-bridge.tar.zst`。全量构建请确认 `node` 阶段可用，更新 `python-and-editors` 和 `cli-c-tools`，再执行 `pack`，不要复用旧完成标记。仅桥更新时可在构建后运行 `bash scripts/pack-wasm-bridge.sh`；任何归档变更都必须 `node scripts/runtime-manifest.mjs sync`。宿主回归另见 [Node](WASM-NODE.md)、[Python](WASM-PYTHON.md)、[组件](WASM-COMPONENT.md)、[开发工具](WASM-TOOLS.md) 和 [C/C++](WASM-CC.md)。

x86_64 模拟器运行时构建见 [docs/X86_64-BUILD.md](X86_64-BUILD.md)。

<a id="hap"></a>

## 2. 构建、签名与安装 HAP

**已有发行版**：跳过编译。用 DevEco Studio 的签名工具为未签名 HAP 签名，使用包名 `com.snoworwind.phoh` 对应的调试证书及包含目标设备 UDID 的调试 Profile。连接设备后运行 `hdc install -r <已签名的HAP路径>`。

**从源码构建**：在 Windows、macOS 或 Linux 上安装 Node 18+ 和 DevEco Studio，从仓库根目录执行：

```bash
# 仅在终端预编译产物不可用或终端原生源码、依赖版本、编译参数变更时重建
wsl -u root bash scripts/build-terminal-libghostty-vt-docker.sh
# 通常直接从这里构建 HAP，复用已有的终端静态库和头文件
node scripts/build.mjs --deveco-home "<DevEco 安装目录>"
node scripts/build.mjs --clean               # 改动原生库或归档后使用
```

- `libdsh_terminal.so` 现在由 `terminal_napi.cpp` + `terminal_core.cpp` 静态链接 `libghostty-vt.a`；`native/terminal/libghostty-vt/prebuilt/` 不存在时 hvigor/CMake 会报错并提示先运行上面的 Docker 脚本（详见 [终端文档](TERMINAL.md)）。
- `build-profile.json5` 已由 `.gitignore` 忽略，首次构建由 `build-profile.example.json5` 生成；需在本地配置调试签名（含设备 UDID）。
- **release 签名的 HAP 无法通过 `hdc install` 安装**（会报 `9568322`）；GitHub Release 提供未签名 arm64 HAP，需自行用调试证书签名安装。

## 测试与校验

```bash
node scripts/test.cjs                  # 宿主侧自动化测试
node scripts/test-fetch-polyfill.cjs   # fetch 补丁测试
node tests/fetch-redirect.cjs          # 重定向安全测试
node scripts/runtime-manifest.mjs check # 有运行时归档时校验清单
npm run secrets:scan                   # 敏感信息扫描
npm run audit:release
```

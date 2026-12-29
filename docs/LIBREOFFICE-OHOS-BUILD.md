# 鸿蒙原生 LibreOffice 构建手册

把 LibreOffice 交叉编译成 `aarch64-linux-ohos` 的 headless 运行时，供
`@deepseek-ai/libreoffice-kit` 在 Pocket Harness 里转换文档、渲染页面和单元格区域，
以及重算工作簿公式。

> **ARM64 安装包默认包含 LibreOffice**。转换、渲染和表格公式重算已通过[真机验收](VALIDATION.md#2026-12-05-libreoffice-文档工具真机验收通过)。
> 默认从 `${LO_WORK:-/build/libreoffice}` 读取 Core 和 worker（使用不包含用户名的固定根目录，避免编译产物与配置文件带入构建机个人信息）。x86_64 模拟器包不包含 LibreOffice。

本文是从零复现的完整步骤；脚本都在 `native/libreoffice/`，本仓库不包含任何二进制产物。

## 版本固定

| 组件 | 版本 / 提交 |
| --- | --- |
| LibreOffice core | `4f8889f928840ed79f608083640e178becc96292`（27.2.0.0.alpha0+） |
| Harmony-LibreOffice | `3c4c0a9a2b79879704d6f7ba1b40c3b05ad6a93c` |
| dsh-libreoffice-kit | `103dba4b8ac104f1fed096b6adc534057419f56a` |
| OpenHarmony SDK | 6.1.1-LTS（`native/`，aarch64 sysroot） |
| clang / libc++ | 22（`_LIBCPP_ABI_NAMESPACE __n1`，与随包 `libc++_shared.so` 一致） |
| 目标 | `aarch64-linux-ohos`，musl，headless |

## 1. 构建机要求

- **Linux x86_64**：脚本依赖 GNU make、bash、GNU tar 与 Linux 交叉工具链，macOS 不适用。
  已在 Ubuntu 22.04 / 24.04 验证。
- 磁盘 **≥ 25 GB**：源码 ~4 GB、`workdir` 10–15 GB、instdir ~0.5 GB、工具链与 SDK ~4 GB。
- 内存：`JOBS × 2 GB` 左右。8 核建议 16 GB，16 核建议 32 GB。

### 系统依赖

```bash
sudo apt-get update
sudo apt-get install -y \
  build-essential autoconf automake libtool libtool-bin bison flex gperf nasm \
  zip unzip pkg-config git curl xz-utils gawk gettext libarchive-zip-perl \
  python3 python3-venv ccache
```

**Python ≥ 3.11** 是构建期硬性要求（不是运行时）。发行版只有 3.10 时：

```bash
sudo add-apt-repository -y ppa:deadsnakes/ppa
sudo apt-get install -y python3.12
export PYTHON=/usr/bin/python3.12
```

**GCC ≥ 13** 是 LibreOffice 对宿主工具链的要求。发行版太旧时脚本会自动回退到 clang，
也可以显式 `CC_FOR_BUILD=clang CXX_FOR_BUILD=clang++`。

### clang 22 + libc++ 22

Ubuntu 22.04 的源里没有 clang 22，用 apt.llvm.org（国内可用镜像）：

```bash
set -euo pipefail
sudo install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://apt.llvm.org/llvm-snapshot.gpg.key | sudo gpg --batch --yes --dearmor --output /etc/apt/keyrings/llvm.gpg
echo "deb [signed-by=/etc/apt/keyrings/llvm.gpg] https://mirrors.tuna.tsinghua.edu.cn/llvm-apt/jammy/ llvm-toolchain-jammy-22 main" \
  | sudo tee /etc/apt/sources.list.d/llvm22.list
sudo apt-get update
sudo apt-get install -y clang-22 lld-22 libc++-22-dev libc++abi-22-dev
```

装好后 `LLVM_PREFIX=/usr/lib/llvm-22`（默认值），`prepare-toolchain.sh` 会用它组装项目
专用工具链。

> 为什么不用 DevEco 自带的 clang：那是 15，头文件太旧，编不了 LibreOffice 27.2；
> 而随设备分发的 `libc++_shared.so` 只导出 `std::__n1` 命名空间，所以头文件必须来自
> libc++ 22 并改名到 `__n1`。

### OpenHarmony SDK

在空工作目录执行以下命令。示例使用本工程专用的 SDK 和 LibreOffice 目录。若目录已存在，请先确认用途和权限，不要递归更改共享 `/build` 的所有者。

```bash
set -euo pipefail
sdk_archive=ohos-sdk-windows_linux-public.tar.gz
curl -fL -o "$sdk_archive" "https://repo.huaweicloud.com/openharmony/os/6.1.1-LTS/$sdk_archive"
printf '%s  %s\n' b55665d9e625966def3cc47cc9f09ab5e694d01c0fd9826b5b1b2a653d7d8d3c "$sdk_archive" | sha256sum -c -
tar -xzf "$sdk_archive" --wildcards 'ohos-sdk/linux/native-linux-x64-*.zip'
export OHOS_SDK=/build/ohos/sdk
export LO_WORK=/build/libreoffice
for dir in "$OHOS_SDK" "$LO_WORK"; do
  if [ ! -d "$dir" ]; then
    sudo install -d -o "$(id -u)" -g "$(id -g)" "$dir"
  fi
  test -w "$dir"
done
unzip -q ohos-sdk/linux/native-linux-x64-*.zip -d "$OHOS_SDK"
test -d "$OHOS_SDK/native/sysroot"
```

也可以用 DevEco Studio 的 `sdk/default/openharmony` 目录。

## 2. 环境变量

全部可选（除 `OHOS_SDK`），完整示例见 `native/libreoffice/env.example.sh`。

| 变量 | 默认值 | 作用 |
| --- | --- | --- |
| `OHOS_SDK` | 无（必填） | OpenHarmony SDK 根目录 |
| `LO_WORK` | `/build/libreoffice` | 源码、工具链、日志、产物的工作目录（建议固定在无个人用户名的路径下） |
| `JOBS` | CPU 数 | `make -j` 并行度 |
| `PYTHON` | `python3` | 构建侧 Python（≥ 3.11） |
| `LLVM_PREFIX` | `/usr/lib/llvm-22` | LLVM 22 安装位置 |
| `OHOS_LLVM_BIN` | `$LO_WORK/toolchain/bin` | clang 22 wrapper 目录 |
| `LO_CORE_REVISION` | `4f8889f…` | LibreOffice 提交 |
| `LO_CORE_TARBALL_SHA256` | `bbdf4025…` | 源码包校验值 |
| `AIRWORD_REPO` / `AIRWORD_REVISION` | gitcode / `3c4c0a9…` | 移植补丁仓库 |
| `KIT_REPO` / `KIT_REVISION` | GitHub / `103dba4…` | worker 与 core 补丁 |
| `DOWNLOAD_PROXY` | 空 | 给源码包 URL 加前缀（如 `https://gh-proxy.com`） |
| `LO_ENABLE_PDFIUM` | `1` | 默认 ARM64 HAP 需要 PDFium。仅独立 Core 实验可设为 `0` |

## 3. 一键构建

```bash
cp native/libreoffice/env.example.sh ~/lo-env.sh
$EDITOR ~/lo-env.sh            # 至少设置 OHOS_SDK
source ~/lo-env.sh

bash native/libreoffice/build.sh
```

`build.sh` 依次执行下面 7 步，日志写入 `$LO_WORK/logs/`。分步排查时可以单独执行。

### 3.1 拉取源码与字体

```bash
bash native/libreoffice/fetch-sources.sh
bash native/libreoffice/fetch-fonts.sh
```

- LibreOffice core 用 codeload tarball 下载并**校验 sha256**；
- Harmony-LibreOffice 从 gitcode 拉取，kit 从 GitHub 拉取（两者需要真实 git 历史，
  因为打补丁脚本用 `git show` 读补丁）；
- 已下载的源码用 `$LO_WORK/src/core/.lo-source-revision` 标记复用；
- `fetch-fonts.sh` 下载并校验开源度量兼容字体（Carlito、Caladea、Liberation Fonts）并从 Core 复制 `opens___.ttf`（OpenSymbol）到 `$LO_WORK/fonts/`。

### 3.2 组装工具链

```bash
bash native/libreoffice/prepare-toolchain.sh
```

在 `$LO_WORK/toolchain/` 内完成，不写系统目录：

1. 复制 libc++ 22 头文件，把 `__config_site` 的 `_LIBCPP_ABI_NAMESPACE` 改为 `__n1`；
2. 从 SDK 取 compiler-rt，建私有 clang resource 目录，补 `crtbeginS.o`/`crtendS.o`
   别名（SDK 里叫 `clang_rt.crtbegin.o`）；
3. 生成 `clang`/`clang++` wrapper（`--target`、`-stdlib=libc++`、musl 宏、SDK 库路径），
   并做 AArch64 探针编译。

### 3.3 打补丁

```bash
python3 scripts/prepare-libreoffice-ohos.py \
  "$LO_WORK/src/core" "$LO_WORK/src/airword" "$LO_WORK/src/kit" \
  --extra-patches native/libreoffice/patches/0001-ohos-build-fixes.patch \
  --extra-patches native/libreoffice/patches/0002-dsh-pdf-rendering.patch \
  --extra-patches native/libreoffice/patches/0003-ohos-bootstrap-failure.patch \
  --extra-patches native/libreoffice/patches/0004-office-load-diagnostics.patch \
  --extra-patches native/libreoffice/patches/0005-ohos-component-library-path.patch \
  --extra-patches native/libreoffice/patches/0006-office-uno-load-diagnostics.patch \
  --extra-patches native/libreoffice/patches/0007-etonyek-ohos-compiler-rt.patch \
  --extra-patches native/libreoffice/patches/0008-office-frame-loader-diagnostics.patch \
  --extra-patches native/libreoffice/patches/0009-guard-filter-initialization.patch \
  --extra-patches native/libreoffice/patches/0010-office-initialize-sfx-filter-matcher.patch \
  --extra-patches native/libreoffice/patches/0011-office-preserve-load-errors.patch \
  --extra-patches native/libreoffice/patches/0012-office-view-and-odf-diagnostics.patch \
  --extra-patches native/libreoffice/patches/0013-office-offscreen-view-connection.patch \
  --extra-patches native/libreoffice/patches/0014-office-export-metadata-and-file-cleanup.patch \
  --extra-patches native/libreoffice/patches/0015-odf-sax-attribute-interface.patch \
  --extra-patches native/libreoffice/patches/0016-office-import-odt-metadata-dom.patch \
  --extra-patches native/libreoffice/patches/0017-office-hidden-view-and-format-paths.patch \
  --extra-patches native/libreoffice/patches/0018-office-csv-export-by-sheet-index.patch \
  --extra-patches native/libreoffice/patches/0019-office-preserve-csv-sheet-options.patch \
  --extra-patches native/libreoffice/patches/0020-office-local-calc-view-and-diagnostics.patch \
  --extra-patches native/libreoffice/patches/0021-office-odf-metadata-export-and-render-diagnostics.patch \
  --extra-patches native/libreoffice/patches/0022-office-impress-package-metadata-import.patch \
  --extra-patches native/libreoffice/patches/0023-office-slide-page-and-print-diagnostics.patch \
  --extra-patches native/libreoffice/patches/0024-office-impress-page-interface.patch \
  --extra-patches native/libreoffice/patches/0025-office-calc-cell-paint-diagnostics.patch \
  --extra-patches native/libreoffice/patches/0026-office-calc-text-output-diagnostics.patch \
  --extra-patches native/libreoffice/patches/0027-office-calc-metadata-and-formula-prefix.patch \
  --extra-patches native/libreoffice/patches/0028-office-odf-export-statistics.patch
```

先应用 AirWord 的静态 UNO 跳板与 musl 修复、kit 的 4 个补丁，再应用本仓库的
`0001-ohos-build-fixes.patch`。脚本校验三个源码树的提交；没有 `.git` 的 tarball 树跳过校验。

### 3.4 configure

```bash
bash scripts/configure-libreoffice-ohos.sh "$LO_WORK/src/core"
```

自动选择宿主编译器、检查 Python，然后以
`--host=aarch64-unknown-linux-musl --enable-mergelibs=no` 加 headless 裁剪项配置。

### 3.5 编译

```bash
make -C "$LO_WORK/src/core" -j"$JOBS"
```

首次会编宿主工具和全部基础库。中途失败可以直接重跑，已完成的目标不会重做。

### 3.6 编 worker

```bash
bash scripts/build-libreoffice-ohos-helper.sh \
  "$LO_WORK/src/core" "$LO_WORK/src/kit" "$LO_WORK/out"
```

产物 `$LO_WORK/out/libdshoffice.so`：AArch64 共享库，导出 `iec_libreoffice_main`，
只依赖 `libc++_shared.so` 与 `libc.so`。

### 3.7 分离库与资源

```bash
python3 scripts/stage-libreoffice-ohos.py \
  "$LO_WORK/src/core/instdir" "$LO_WORK/out/libdshoffice.so" \
  "$LO_WORK/stage/runtime" "$LO_WORK/stage/libraries" \
  --fonts-dir "$LO_WORK/fonts"
```

把 HAP 原生库（含 `.so`、`.so.*`）与引擎归档资源分开，并把 `unorc`/`fundamentalrc`
的库路径改成运行时注入的 `$POCKET_HARNESS_LO_LIBRARY_URL`；`--fonts-dir` 会把精简内置字体放入 `share/fonts/truetype/`。
运行时还会通过 `libreoffice-ohos.mjs` 写入 Fontconfig 别名映射，并挂载 `/system/fonts`、随包字体目录与持久化的 `$DSH_HOME/fonts` 用户字体目录。

## 4. 产物

```
$LO_WORK/stage/runtime/           # program/ + share/，数量随构建配置变化
$LO_WORK/stage/libraries/         # AArch64 共享库，含 libsofficeapp.so、libdshoffice.so 和带版本后缀的库
$LO_WORK/out/libdshoffice.so      # IEC worker
$LO_WORK/logs/                    # 每步日志
```

18 核构建机上一轮完整构建约 **40–70 分钟**；有 ccache 的二次构建通常 **5–15 分钟**。

## 5. 接入 HAP

由 `scripts/pack-native.sh` 调用 `scripts/stage-libreoffice-ohos.py`，从 Core 的 `instdir` 和 worker 生成 `entry/libs/arm64-v8a/` 中的共享库和引擎归档中的 `libreoffice/` 资源。核对时以本次 staging 清单为准，手工转移须包含 `*.so` 和 `*.so.*`（如 `libcairo-lo.so.2`）。`libreoffice-ohos.mjs` 将 Kit 连接到 `<sysroot>/engine/libreoffice` 和 `<sysroot>/bin/dsh-office-worker`。

在已有其余全部产物的 ARM64 构建树中，保持 `LO_WORK` 和 `NATIVE_ROOT` 与构建时一致。若更新过命令库，先执行同步步骤。

```bash
bash scripts/build-all-native-linux.sh --only-step sync-libs
bash scripts/build-all-native-linux.sh --only-step pack
```

若 Core 或 worker 使用自定义目录，可在完成库同步后设置 `OFFICE_NATIVE_INSDIR` 和 `OFFICE_NATIVE_WORKER`，直接运行 `bash scripts/pack-native.sh`。该脚本自动同步运行时清单。随后按[构建指南](BUILD.md#hap)在 HAP 构建机干净构建。

打包机的 `$NATIVE_ROOT/official-engine/node_modules` 需包含
`@deepseek-ai/libreoffice-kit@0.3.0`。按[构建指南](BUILD.md)更新 npm 覆盖规则和安装锁，确保 Office 插件使用同一份已经适配鸿蒙的 Kit，再按引擎文件清单校验完整性。

OHOS 目标编译时只生成 VCL 默认的四种 Colibre 图标变体。分包脚本自动排除
桌面启动脚本、启动画面、调试脚本、桌面快捷方式和 Glade 目录文件。从已有
Core 构建目录分包时，也会自动过滤多余的主题。启用原生 worker 的 ARM64 包
在创建引擎归档时自动省略 Kit 的 WebAssembly 引擎文件。

## 6. 已知限制

| 限制 | 原因 | 影响 |
| --- | --- | --- |
| `--disable-nss` | NSS/NSPR/xmlsec 交叉编译成本高，与文档转换无关 | 数字签名/证书不可用；`xmlsecurity` 用 no-op 桩补缺失符号 |
| OAuth2 交互 | 需要浏览器 + libcurl + boost.asio | `OAuth2Request` 为 no-op 桩 |
| 基础文档操作 | 已验证的样本 | 转换、按页和按表渲染、公式重算的范围见[验证记录](VALIDATION.md#2026-12-05-libreoffice-文档工具真机验收通过) |
| 原生图表 | 无头运行时的图表处理受限 | [真机样本](VALIDATION.md#office-charts)中 XLSX、PPTX 输出成功但图表空白，手工构造的 DOCX、ODS 转换失败，XLSX、ODS 重算失败。逐一核对图表，必要时插入静态图 |

### PDF 页面渲染

ARM64 目标默认启用 PDFium。源码准备阶段应用 `0002-dsh-pdf-rendering.patch`，
将 DeepSeek Kit 的 PDF 栅格化和内存文档加载接口移植到锁定的 Core 版本。
`LO_ENABLE_PDFIUM=0` 仅适用于独立 Core 实验。默认 ARM64 HAP 构建会检查 `libpdfiumlo.so`，缺失时 `scripts/build.mjs` 直接退出。

## 7. 故障排查

如需定位原生内存错误，在独立构建目录设置 `LO_ASAN=1`，从干净的 Core
源码构建。该选项为 OHOS Core 启用 ASan、调试符号及帧指针，并关闭
LibreOffice 的运行时分配器优化。打包该构建后，用
`node scripts/build.mjs --clean --ohos-asan` 生成 ASan 调试 HAP。
在支持 ASan 的设备上保留 FaultLog 和未剥离的 Core 共享库以便符号化。

| 现象 | 处理 |
| --- | --- |
| `GCC … is too old, must be at least GCC 13` | 新版脚本自动回退 clang；也可显式 `CC_FOR_BUILD=clang CXX_FOR_BUILD=clang++` |
| `Python is required at build time` | 装 python3.12 并 `export PYTHON=/usr/bin/python3.12` |
| `unable to find library -l:libunwind.a` | 脚本已把 SDK 的 `native/llvm/lib/aarch64-linux-ohos` 加入搜索路径 |
| `fatal error: 'curl/curl.h' file not found`（uui） | `0001-ohos-build-fixes.patch` 已替换 OAuth2 实现 |
| freetype 缺 `inflateReset` | 补丁已把 external/freetype 的 `--with-zlib` 改成 `--without-zlib` |
| `XSecController::*` undefined | 补丁已把 `xsecverify` 移出 NSS 条件编译并补桩 |
| `__cxa_init_primary_exception` undefined | 旧 `libc++_shared.so` 缺 libc++22 符号；补丁已把 asio 路径移出 uui。根治需匹配的 libc++22 运行时 |
| 源码树没有 git 历史 | 用 `--core-revision` / `--kit-revision` 传入，或用 `fetch-sources.sh` |

## 8. 许可证

LibreOffice 以 **MPL-2.0** 分发，随包还带 ICU、fontconfig、freetype 等组件；
`stage/runtime` 里已包含 LibreOffice 的 `LICENSE`/`NOTICE` 文本。本仓库只包含构建脚本
与补丁，不含 LibreOffice 二进制。

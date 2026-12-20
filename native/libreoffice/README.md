# 鸿蒙原生 LibreOffice（headless ARM64）

把 LibreOffice 交叉编译成 `aarch64-linux-ohos` 的 headless 运行时，供
`@deepseek-ai/libreoffice-kit` 在 Pocket Harness 里转换 DOCX/XLSX/PPTX。
IEC 通过 `libdshoffice.so` 的 `iec_libreoffice_main` 入口启动它。

> ARM64 安装包默认包含 LibreOffice。运行 scripts/pack-native.sh 前先准备 Core 和 worker。转换、渲染和重算已通过真机验收。

**完整步骤、环境变量、故障排查见 [docs/LIBREOFFICE-OHOS-BUILD.md](../../docs/LIBREOFFICE-OHOS-BUILD.md)。**

## 版本

| 组件 | 版本 / 提交 |
| --- | --- |
| LibreOffice core | `4f8889f928840ed79f608083640e178becc96292` |
| Harmony-LibreOffice | `3c4c0a9a2b79879704d6f7ba1b40c3b05ad6a93c` |
| dsh-libreoffice-kit | `103dba4b8ac104f1fed096b6adc534057419f56a` |
| OpenHarmony SDK | 6.1.1-LTS（`native/`，aarch64 sysroot） |
| clang / libc++ | 22，`_LIBCPP_ABI_NAMESPACE __n1` |

## 快速开始

```bash
cp native/libreoffice/env.example.sh ~/lo-env.sh
$EDITOR ~/lo-env.sh          # 至少设置 OHOS_SDK
source ~/lo-env.sh

bash native/libreoffice/build.sh
```

要求：Linux x86_64、GCC ≥ 13（或 clang）、Python ≥ 3.11、磁盘 ≥ 25 GB。
产物：

```
$LO_WORK/stage/runtime/       # program/ + share/
$LO_WORK/stage/libraries/     # AArch64 共享库，含 *.so 与 *.so.*，数量以本次构建为准
$LO_WORK/out/libdshoffice.so  # IEC worker
```

## 目录

| 文件 | 作用 |
| --- | --- |
| `build.sh` | 一键构建（拉源码 → 工具链 → 补丁 → configure → make → worker → stage） |
| `fetch-sources.sh` | 下载并校验三个源码树 |
| `prepare-toolchain.sh` | 组装 clang 22 + libc++22(`__n1`) + OHOS sysroot |
| `patches/0001-ohos-build-fixes.patch` | 本仓库对 LibreOffice 的构建修复 |
| `patches/0002-dsh-pdf-rendering.patch` | DeepSeek worker 的 PDF 栅格化与内存加载接口 |
| `env.example.sh` | 全部环境变量与默认值 |

## 限制

默认 ARM64 HAP 要求 `libpdfiumlo.so`，关闭 PDFium 只适用于独立 Core 实验。NSS 已关闭，OAuth2 交互不可用。

[真机图表测试](../../docs/VALIDATION.md#office-charts)中，XLSX、PPTX 转换和渲染成功但图表空白。手工构造的 DOCX、ODS 样本处理失败，XLSX、ODS 重算也失败。请检查输出，需要保留外观时可使用静态图。

## 许可证

LibreOffice 为 MPL-2.0；本仓库只含脚本与补丁，不含 LibreOffice 二进制。

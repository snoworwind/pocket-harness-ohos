# 鸿蒙原生 LibreOffice（headless ARM64）

把 LibreOffice 交叉编译成 `aarch64-linux-ohos` 的 headless 运行时，供
`@deepseek-ai/libreoffice-kit` 在 Pocket Harness 里转换 DOCX/XLSX/PPTX。
IEC 通过 `libdshoffice.so` 的 `iec_libreoffice_main` 入口启动它。

> **实验性分支**：LibreOffice 集成还在验证阶段，默认不参与 HAP 构建（只有显式设置
> `OFFICE_NATIVE_INSDIR`/`OFFICE_NATIVE_WORKER` 才会打包），也尚未在真机上验收。
> 本分支不承诺发布资产，合并前需要先完成设备端转换/渲染验证。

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
$LO_WORK/stage/libraries/     # 223 个 AArch64 .so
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

页面渲染默认使用 PDFium，源码补丁提供内存文档加载接口。
NSS 已关闭，OAuth2 交互不可用。详见构建手册。

## 许可证

LibreOffice 为 MPL-2.0；本仓库只含脚本与补丁，不含 LibreOffice 二进制。

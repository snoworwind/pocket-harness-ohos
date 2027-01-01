# 软件物料清单与漏洞扫描

在 GitHub 的 [SBOM and vulnerability scan](https://github.com/snoworwind/pocket-harness-ohos/actions/workflows/sbom.yml) 中打开一次运行，查看 Summary 或下载 `sbom-<提交号>`。报告保存 30 天。

- PR、推送到 main、手动运行和每周一 04:27 UTC 自动扫描仓库声明的依赖。定期扫描用最新漏洞库重新检查相同版本。
- 发布 GitHub Release 时，工作流还会下载该标签下唯一的 `*-arm64-unsigned.hap`，扫描实际分发的包。发布前请先上传该文件。
- 扫描器下载校验失败、漏洞库更新失败、清单生成或扫描失败都会使作业失败。High 和 Critical 匹配会在 Actions 中显示警告，默认不阻止合并。没有自动向 GitHub 提交依赖或关闭 Dependabot 告警。

## 本地运行

在仓库根目录使用 Linux x86_64 或 WSL，准备 Python 3.10+、zstd、curl、tar 和 sha256sum。为 Grype 漏洞库预留数 GB 空间。

```bash
# 离线，仅生成源码清单和运行测试
python3 tests/sbom-test.py
python3 scripts/sbom.py

# 只读检查本地 ARM64 HAP，不安装或执行其中的代码
python3 scripts/sbom.py --hap entry/build/default/outputs/default/entry-default-unsigned.hap

# 生成清单并用 Grype 扫描。省略 --hap 时扫描源码声明
bash scripts/scan-sbom.sh --hap entry/build/default/outputs/default/entry-default-unsigned.hap
```

完整扫描会覆盖 `dist/security/` 下的三个同名文件。脚本从 Anchore 官方发布页下载固定版本的 Grype 并校验 SHA-256，再获取漏洞数据库。依赖匹配在本地完成。

| 文件 | 内容 |
| --- | --- |
| `sbom.cdx.json` | [CycloneDX 1.6](https://cyclonedx.org/docs/1.6/json/) 组件、来源、包标识和文件摘要 |
| `summary.md` | 按严重程度统计的组件版本与公告匹配，列出前 50 项 |
| `grype.json` | [Grype](https://oss.anchore.com/docs/guides/vulnerability/scan-targets/) 完整匹配、依据、公告链接、可用修复版本和数据库信息 |

## 复核范围

`pocket:build` 表示宿主构建工具，`pocket:runtime` 表示从脚本默认值或锁文件读取的依赖，`pocket:bundled` 表示在 HAP 的 Python、npm 或引擎归档中读到了该包的元数据。相同包和版本合并来源，版本不同则分别保留。用对应源码检出的 HAP 做对照，环境变量覆盖和本地补丁可能让实际版本与默认值不同。

CPython 组件的 `pocket:cpython-patch` 按[安全补丁锁](../native/iec/scripts/optional/python-ohos/cpython-security.lock)的应用顺序记录上游提交和补丁文件的 SHA-256。复核漏洞时还要检查构建脚本实际应用的路径。清单保留 CPython 原版本，不据此排除告警。

`pocket:install` 记录 [DSH 安装锁](../scripts/engine-install-lock.json) 中的 npm 包，包含嵌套依赖和其他平台的可选包。引擎打包时还会裁剪插件、替换依赖。排查告警时，用同一提交的 HAP 清单核对 `pocket:bundled` 的版本和归档名，不能只凭安装锁认定某个版本已随包分发。

`pocket:locked` 标记 [tiktoken.lock](../native/iec/scripts/optional/python-ohos/tiktoken.lock) 中的 crates.io 依赖。Python 扩展构建将该文件复制为 `Cargo.lock`，用 `cargo rustc --locked` 编译。更新时核对根包版本与 `packages.lock` 一致。清单保留同名库的不同版本，可能包含构建工具和未启用的可选依赖。其他扩展源码包内的 Cargo 锁文件不在源码扫描范围内。

源码清单读取 Python 构建依赖、`packages.lock`、`python_ext_source`、CPython 打包脚本、pnpm、YoWASP Clang 和部分原生组件版本，包括图像插件静态库、PCRE2、bat、shfmt 和 yq。新增原生库时在 [生成器](../scripts/sbom.py) 中维护变量及 CPE 映射。LibreOffice 按提交记录；只有提交号的组件不一定能匹配发行版公告。HAP 中每个 ARM64 原生文件记录 SHA-256，无法仅凭文件摘要推断全部静态链接、Rust、Go 或 LibreOffice 的传递依赖。

终端的 libghostty-vt、GnuTLS 和 Linux User 的静态依赖、Node 插件源码及 Wasm 工具按各自构建脚本记录。例如，Linux User 和 Python 分别固定 libffi 的发行版和提交。核对 PCRE2 时检查全部来源路径，同一版本可能被多处静态链接。Bash 按源码包版本记录，toybox 和图像插件的 stb 按提交记录。Go 宿主引导工具和 OpenHarmony 交叉编译器分别取版本，同版本时保留两条来源。两者与 Zig、TypeScript 和 Grype 均标为 `pocket:build`。

匹配数按严重程度、包名、版本、公告及修复版本组合去重。先核对包的来源、CPE 和受影响版本，再确认补丁、编译选项及实际使用路径。报告可能有误报和遗漏，不能把匹配数直接当成可利用漏洞数。

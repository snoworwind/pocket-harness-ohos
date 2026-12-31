# 验证说明

凡是没在真机上跑过的条目都明确标为「未验收」，不写成已通过。设备型号、系统版本和 API 级别以各条验证记录中的测试日期当时的设备为准；后续系统升级不改写历史验证记录。

## 2026-12-31 · Git LFS 3.8.1

**仅静态核对，ARM64 构建与真机未验收。** [上游版本](https://github.com/git-lfs/git-lfs/releases/tag/v3.8.1)修复 SSH 参数引用、重定向时的 Cookie 处理等问题。[go.mod](https://github.com/git-lfs/git-lfs/blob/v3.8.1/go.mod) 要求 Go 1.25.0，现有 OpenHarmony Go 1.26 满足要求。已比对上游 `commands.Run`、`commands.Cleanup` 和 `subprocess` 下两个被覆盖的文件，保留 IEC 进程桥。

验收时确认 `libgitlfscmd.so` 导出 `iec_gitlfs_main` 且无 `R_AARCH64_TLS_TPREL64` 重定位。在应用终端的新建临时 Git 仓库中运行 `git lfs version`，应显示 3.8.1。运行 `git lfs install --local` 和 `git lfs track '*.bin'`，添加一个非空的 `sample.bin` 到暂存区，用 `git show :sample.bin` 确认暂存内容为带 SHA-256 和正确字节数的 LFS 指针。

<a id="v0302"></a>

## 2026-12-29 · 0.3.0.2（34）ripgrep 版本报告

**[Issue #78](https://github.com/snoworwind/pocket-harness-ohos/issues/78) 已通过 ARM64 真机回归。** [标签构建](https://github.com/snoworwind/pocket-harness-ohos/actions/runs/52499864975)（`1b29c4e`）的未签名 HAP 与发布草稿资产 SHA-256 一致。沿用 0.3.0.1 的调试证书和 Profile 签名，验签通过，404 个原始文件内容一致。覆盖安装后系统报告 0.3.0.2（34）。

在应用原生终端执行 `rg --version` 和 `rg --pcre2-version`，两者均输出 `PCRE2 10.50 is available (JIT is unavailable)`。[回归脚本](../tests/rg-pcre2-version.sh) 用 `rg -P` 的 VERSION 条件核对报告值，退出码为 0。此前 [0.3.0.1 的 10.43 显示偏差](#pcre2-version)未再出现。

<a id="v0301"></a>

## 2026-12-29 · 0.3.0.1（33）运行时依赖升级

**宿主回归和 ARM64 真机冒烟测试通过。** [v0.3.0.1](https://github.com/snoworwind/pocket-harness-ohos/releases/tag/v0.3.0.1) 对应提交 `77addf47`。[Build HAP](https://github.com/snoworwind/pocket-harness-ohos/actions/runs/52450651093) 的 `build.json` 记录运行时为 `0.4.0-rc.1-2ffda61bf13e`。发布后的[二进制审计](https://github.com/snoworwind/pocket-harness-ohos/actions/runs/52497718473)和 [SBOM 与漏洞扫描](https://github.com/snoworwind/pocket-harness-ohos/actions/runs/52497718554)工作流均执行成功。

### 真机验证范围

发布页未签名 HAP 与本地签名输入的 SHA-256 一致。调试签名后逐项比对，404 个原始文件内容一致，仅新增 `.pages.info`。从 0.3.0.0 覆盖安装后，系统报告 0.3.0.1（33）。设备权限限制了对已安装 HAP 的直接哈希校验。

| 项目 | 真机结果 |
| --- | --- |
| 启动与终端 | Web 首页载入，原生终端能执行命令。检查期间应用日志中未见 `THREAD_BLOCK` 或 `APP_FREEZE`。 |
| 命令版本 | Node.js 26.15.1、Git 2.98.0、OpenSSH 10.7p2、Python 3.12.16。 |
| Python 扩展 | 成功导入 regex 2026.12.31、pypdf 7.4.2、Pillow 13.0.0 和 bz2。Pillow 成功创建 RGB 图像。 |
| LibreOffice Kit 0.3.0 | 通过随包 CLI 将无图表 DOCX、XLSX、PPTX 分别转为单页 PDF。用 pypdf 提取文字，核对了 DOCX 的中英文和数字、表格与幻灯片的文字和数字。 |
| 渲染 | DOCX 及其导出的 PDF 均渲染出 816 × 1056 PNG，像素检查确认两张图片都有非白色内容。 |

**本轮真机未验收** 在线聊天、SSH 远程连接、Git 网络操作及复杂图表。[原生图表限制](#office-charts)仍适用。

<a id="pcre2-version"></a>

### 复核 PCRE2 运行版本

`rg --pcre2-version` 显示 10.43。ripgrep 14.1.1 通过 [pcre2 0.2.9](https://docs.rs/crate/pcre2/0.2.9/source/src/ffi.rs) 读取 [pcre2-sys 预生成绑定](https://docs.rs/crate/pcre2-sys/0.2.9/source/src/bindings.rs)中的版本常量。可用 PCRE2 自身的条件表达式检查执行匹配的引擎，详见 [Issue #78](https://github.com/snoworwind/pocket-harness-ohos/issues/78)。

```sh
for tool in rg grep; do
  for v in =10.43 =10.50 ">=10.50" ">=10.51"; do
    printf "%s %s " "$tool" "$v"
    printf "YES\nNO\n" | "$tool" -P "(?(VERSION${v})YES|NO)"
  done
done
```

真机上 `rg -P` 和 `grep -P` 均依次输出 `NO`、`YES`、`YES`、`NO`，确认两者实际使用 **PCRE2 10.50**。

### 宿主与交叉编译验证

- OpenSSH Portable 10.7p1 已核对源码摘要和签名，鸿蒙补丁以 `--fuzz=0` 应用成功。按[上游说明](https://www.openssh.org/txt/release-10.7)，客户端自报 10.7p2。Ubuntu 隔离容器通过密钥代理、权限、复用套接字和后台进程回归，新增命令行通配符、多跳跳板机、`%C` / `%j` 及 `KnownHostsCommand` 失败测试。
- Git 2.98.0 与 PCRE2 10.50 在 Linux 验证了静态 PCRE2、禁用 Rust、Git 和 HTTP 助手重链接、入口重命名、`git grep -P` 和远程助手能力查询。libarchive 3.8.12 通过 gzip、bzip2、xz、zstd 归档往返及 zip、cpio 测试。
- Node 26.15.1 源码上的五个启用补丁均以 `--fuzz=0` 应用成功。WSL 的 `--jitless` SDK / Web 配置为 132 / 347 项。用安装锁还原后仅保留一份 LibreOffice Kit 0.3.0，裁剪清单与仓库一致。npm 11.21.3、pnpm 10.34.9 的 tar、glob、minimatch 补丁通过加载测试，npm 本地打包和离线安装成功。
- Linux x64 使用官方 Office worker 完成 ODT 转单页 PDF，ODT 和 PDF 均渲染出 1224 × 1584 PNG。在测试副本中模拟 IEC 目录，确认 Office 文件路径和 PDF 标准输入模式均可用。
- Python 3.14 宿主通过 regex 2026.12.31 内建模块导入与中文匹配、pypdf 7.4.2 中文元数据读写、Pillow JPEG 编解码，libjpeg-turbo 3.2.2 的 212 项上游测试通过。
- QEMU 的静态依赖 GLib 2.90.3、PCRE2 10.50、libffi 3.4.6 与 proxy-libintl 0.5 在 Ubuntu 24.04 隔离容器中使用 Clang 18、OHOS sysroot 和运行库编译，包含 GLib、GModule 头文件的正则示例通过 ARM64 试链接。
- WSL 通过 IEC 宿主回归、80 项 Actions 回归、fetch 补丁与重定向测试（含 HTTPS 降级端到端用例）。核心测试 476 项通过、14 项跳过。Windows 缺少符号链接权限的浏览器上传用例已在 WSL 通过。含 zstd 的本地资产审计在 WSL 执行，未发现问题。

<a id="dsh-040-rc1"></a>

## 2026-12-28 · 0.3.0.0（32）升级至 DSH 0.4.0-rc.1

**引擎与宿主回归、HAP 构建、真机覆盖安装和两次启动已通过。** 真机发现的长行残影和进程时间查询问题已在 `b6c29b3` 修复并复验。组件版本和用户配置迁移见[升级方案](DSH-0.4.0-rc.1-UPGRADE.md)。

- WSL 使用 Node 26.15.0，重新安装并离线复现 npm 安装锁。SDK / Web 配置分别为 132 / 347 项。生成的裁剪清单包含 643 个顶层包、14,582 个文件。CI 清单检查通过，完整和裁剪引擎在 `--jitless` 下的两份配置分别一致。
- 在临时副本单独运行引擎打包阶段。归档逐文件校验通过，Office 和原生插件复用检查覆盖 2,827 个条目。70 个命令保持不变。本地六份归档同步得到 `0.4.0-rc.1-a8999668363d`。资产审计检查 268 项，未发现问题。源码与 Git 历史敏感信息扫描通过。
- 以 0.3.0-rc.5 生成的临时 Web profile 加载三个鸿蒙插件和回环补丁，仅在宿主测试副本补入 Linux x64 扩展。自动审核与持久终端同时关闭、同时开启时，跟随鉴权跳转均取得 HTTP 200。开启鸿蒙 TypeScript 与 fetch 预加载后复测通过，观察到 SQLite 搜索索引生成。未使用真实用户会话或发起模型请求。
- WSL 以宿主版图像扩展运行 489 项测试，全部通过，无跳过。覆盖真实归档的 FTS5 中文双字与拉丁文三字符检索、回车换行和恢复队列、图像处理、PTC 类型擦除及插件同步。两组 fetch 测试和 78 项 Actions 离线回归通过。

### ARM64 真机（API 26）

- [Build HAP 52248370162](https://github.com/snoworwind/pocket-harness-ohos/actions/runs/52248370162) 对应 `cbda13c`。核对产物摘要并在本地调试签名、验签，使用 `hdc install -r` 从 0.2.3.6（31）覆盖到 0.3.0.0（32），保留应用数据。设备实际运行 CI 归档 `0.4.0-rc.1-5577750f49fb`，旧运行时已清理。
- 首次启动 IEC 在 69 ms 就绪，六份归档在 2,998 ms 解包完毕，ArkWeb 在 12,276 ms 报告 `webReady`。再次启动耗时 8,067 ms。两次均观察到 `DSH_TERM`，未发现 UI 线程阻塞、应用冻结、崩溃、模块缺失或 SQLite 索引报错。首次 NCP 请求被拒后 IEC 回退成功。复启新增日志出现 `ps: bad -o 'lstart='`，随后成功加载两个模型，进程启动时间查询仍待排查。
- ArkWeb 会话页和输入框已渲染，设置样式、原生终端、Agent 终端、共享浏览器和附件上传接口已加载。观察到搜索索引生成及五项内置技能。原生终端实测 Node 26.15.0、Python 3.12.16、Git 2.56.1、ripgrep 14.1.1、npm 11.21.3、pnpm 10.34.9。
- 离线实测通过的项目包括随包 SQLite schema 的内存 FTS5 中文双字检索、zstd 往返、TypeScript 类型擦除、GIF 解码、Python 导入 bz2 / PIL / openpyxl 和生成 DOCX、LibreOffice 转 PDF 并检查文件头、wasm-cc 编译 C 后用 WAMR 运行。
- **未验收**。旧会话内容完整性及中英文检索、多目录和队列恢复、真实模型对话、自动审核开关、Agent 终端接管、浏览器中继与权限、真实附件上传、Office 界面预览和完整 PTC 调用。

### 原生终端长行回显（在 `cbda13c` 复现）

在 46 列原生终端使用彩色提示符输入超宽命令，屏幕末尾出现 `pnpm -vpm -v`，用 `fc` 核对实际结尾为 `npm -v; pnpm -v`。将同长度测试文本作为 Bash 空命令 `:` 的参数也能复现，无需运行 pnpm。默认提示符下本次只看到以 `<` 开头的横向滚动。

在独立 PTY 中观察到 Bash Readline 即使设置了 `horizontal-scroll-mode off` 仍返回横向滚动、回车和退格重绘序列。应用设置了 `TERM=xterm-256color`，设备缺少 `/etc/termcap`。仅在测试子进程启动前提供包含光标上移、清行等能力的 `TERMCAP`，同一彩色提示符下恢复正常折行，移除后再次复现。五种提示符各对照两次，十组 Shell 历史均保留完整测试文本。临时配置未写入用户启动文件或 HAP。

### 同版本修复回归（`5128dfc` 真机复测）

- 只给原生交互终端设置内联 termcap。启动时将当前屏幕行列传给 PTY，后续继续使用 resize。宿主测试覆盖光标上移、清行、自动折行以及非交互环境隔离。
- 真机上的 WorkBuddy 插件使用 `ps -o lstart= -p PID` 识别进程，防止 PID 复用。Toybox 补丁沿用 STIME 的进程启动时刻，增加 24 字符长日期和无标题输出。WSL 用固定提交与全套项目补丁编译宿主 Toybox，运行 `node scripts/test-ps-lstart.cjs /path/to/toybox` 验证时间偏差、日期解析、列标题和原有 STIME、PID 字段。设备可直接运行该脚本，无需传入路径。

- [Build HAP 52255958946](https://github.com/snoworwind/pocket-harness-ohos/actions/runs/52255958946) 在 CI 重编 Toybox。本地调试签名后同版本覆盖安装，原始彩色提示符下 46 列长行正常折行，未再出现尾部残影。Web 在 9,105 ms 就绪，IEC 调用了 ps，新增日志没有字段告警。
- **首次修复的启动时间数值未通过**。手机上新进程的 LSTART 在未来，ETIME 为负。实测 `/proc/self/stat` 第 22 字段除以每秒 tick 数后与 CLOCK_BOOTTIME 相符，和 CLOCK_MONOTONIC 相差约 504,256 秒。

### 同版本最终回归（`b6c29b3` 真机通过）

- 改用包含休眠时间的 CLOCK_BOOTTIME，读取失败时回退到 sysinfo。WSL 在隔离副本模拟上述时钟差，旧逻辑复现未来日期和负时长，修复后与系统 ps 输出一致。490 项宿主测试、78 项 Actions 回归、IEC、fetch 与重定向测试全部通过。
- [Build HAP 52258057788](https://github.com/snoworwind/pocket-harness-ohos/actions/runs/52258057788) 在 CI 应用 `0010-ps-lstart.patch` 并重新链接 Toybox。核对构建记录和产物摘要，HAP 与配套原生 ZIP 的 Toybox 共 22 个分配内存的 ELF 节逐项一致。SDK 本地调试签名与验签通过，404 个原始文件内容不变。
- 同版本覆盖安装后 Web 在 8,569 ms 就绪，IEC 启动期间调用了 ps，新增日志无字段告警。真机两次执行 `scripts/test-ps-lstart.cjs` 均通过。组合查询中，新进程的 LSTART 与当前时间相差 2 秒，ETIME 为 `00:01`。多次用原有彩色提示符输入长行均正常折行，未再出现尾部重复。

## 2026-12-25 · 0.2.3.6 侧栏原生终端多标签与会话隔离

**用户真机实测通过**。同一聊天会话的右侧栏可以同时打开多个「原生终端」标签。切换聊天会话时，侧栏只显示当前会话的终端标签，其他会话的标签不会混入。

本次验收范围为[用户打开的原生终端](TERMINAL.md)。早期模拟器记录中的单标签限制已在本版解除。后台命令连续运行、关闭单个标签对其他进程的影响未在本次真机反馈中单独验收。

## 2026-12-25 · OpenSSH 后台主连接的描述符恢复

- **用户真机复测（修复前）**。前台 `-MN` 连续复用两次且 PID 不变。后台 `-MNf` 在开启和关闭 `ControlPersist` 时均返回 255。两组 `-vvv -E` 日志只记录到子进程退出，另一组终端输出 `fd 10 changed during fork`。该组未记录编号对应的角色，具体触发原因仍待真机确认。
- **修复**。后台主连接在 fork 前为日志、监听和传输描述符保留临时副本。子进程用内核 `fstat` 比较设备号和 inode。若编号已关闭或对象被替换，只从身份核验通过的副本恢复原编号及 `FD_CLOEXEC`，再次核验后才允许启动成功。父进程通过启动管道接收结果，即使子进程丢失日志也能记录角色、编号、父子两侧的检查结果及恢复错误。
- **新建 Ubuntu 24.04 Docker 容器已验证**。用回环 sshd 和临时密钥，在旧版分别模拟监听关闭、传输替换和日志替换，前两种记录描述符变化，日志替换仅记录子进程退出 255。修复版通过 `tests/openssh-sandbox.sh` 和 `tests/openssh-agent.sh`。另用链接 IEC 文件及终端兼容层的 Linux 客户端在 PTY 下重跑沙箱测试。单项及同时损坏三项均可恢复，禁止直连和客户端使用代理密钥后连续两次取得相同的 TCP 连接信息，退出后控制路径消失。低描述符上限（256）通过。日志或监听与其副本同时被替换时，父进程报告故障、返回 255 并清理控制路径。
- **ARM64 单库已构建**。使用容器内 Clang 18 和 DevEco OHOS sysroot、运行库交叉编译。OpenSSH 10.6p2、OpenSSL 3.5.10 和 zlib 1.4 源码摘要与仓库一致。单库审计及七个导出入口检查通过，动态依赖仅 `libc.so`。
- **用户真机复测通过（修复后）**。报告中的 `libopenssh.so` SHA-256 与签名 HAP 内的库一致（`12f4d1cf48827e8711ec48ff0777317988bfa30335d9e6374c78dc59b3849e21`）。前台 `-MN`、后台 `-MNf`、后台加 `ControlPersist=45s`、同配置继承终端且不带 `-vvv -E` 共四组全部通过。三个后台启动父进程均返回 0。禁止直连回退后，8 条复用命令的输出和退出码均符合预期，每组主连接 PID 保持不变。`-O exit` 均成功，控制套接字和主进程均已清理。
- **恢复证据和验证边界**。两组带文件日志的后台测试中，子进程对日志 FD 10 的 `fstat` 返回 `EBADF`，均从备用 FD 1024 恢复成功（`restore_errno=0`）。继承终端组没有主连接调试日志，无法判定该组是否触发恢复。尚未定位关闭描述符的具体代码，也未验证其他程序的描述符继承。本轮主动退出，`ControlPersist=45s` 空闲自动退出仍待真机验收。

### QEMU 指纹与 Debug HAP 全量构建

- **指纹回归**。调整 OpenSSH 版本和宿主的 Python、CFLAGS 配置不触发 QEMU 重编。修改目标架构会改变源码指纹，SDK 版本元数据和预编译库内容变化会使阶段缓存失效。旧版 QEMU 未通过新指纹检查，已在新容器中从源码重建并核对两个导出入口。
- **分环境验证**。x86 转译环境无法安装 SIGSYS 测试过滤器。原生 ARM64 Linux 默认直接运行同架构 ELF，给测试文件加入 IEC 执行权限标记后走 QEMU 路由，执行会话 48 项全部通过。容器 overlay 文件系统中的目录遍历用例漏报新建链接，移到 tmpfs 后 musl、glibc 的链接、环境、嵌套执行、软 PTY 和非特权属主映射检查通过。另有 IEC 进程树取消测试间歇失败，未修改的 main 也可复现。
- **打包和签名已验证**。清理本地旧产物，在独立 Docker 的干净目录中禁用增量构建，Hvigor 执行全部 43 个任务。按 v0.2.3.4 发布资产逐项核对 264 个复用库，另两个库与本次编译并剥离符号的 OpenSSH 和 QEMU 匹配。包内无 `libdropbear.so` 或 `libsftpcmd.so`。六份运行时归档字节未变，70 个启动器中 7 个指向 OpenSSH，清单版本为 `0.3.0-rc.5-27aa8e8f455a`。签名前后 266 个库一致，130 个 rawfile 与工作区逐字节匹配。两个包均通过资产审计，签名验证通过。真机覆盖安装成功，包管理器确认 `0.2.3.5`（30）和 `debug=true`。

## 2026-12-24 · OpenSSH Portable 客户端与密钥代理

**ARM64 交叉编译、原生打包、Linux 宿主回归及真机覆盖升级和启动已通过。** 原生库在新建的隔离 Ubuntu 24.04 Docker 容器中编译。按[官方发布记录](https://www.openssh.org/releasenotes.html)选用 10.6p2，已核对源码 SHA-256 和[发行密钥指纹](https://www.openssh.org/portable.html)，PGP 签名验证通过。

- ARM64 的 `libopenssh.so` 静态链接 OpenSSL 3.5.10 的 libcrypto 和 zlib 1.4，动态依赖只有 `libc.so`。七个命令均有独立导出入口。旧的 SSH 和 SFTP 库已从待打包目录移除。另一个新容器重建了 QEMU 并通过源码指纹检查。
- 在 Linux 上用相同源码、补丁和合并链接方式构建宿主库，通过 IEC 服务和 `#IECSOv2` 启动器测试。用临时加密 Ed25519 私钥验证 `ssh-add -T`、`ssh-agent -k` 和套接字清理。通过容器内回环 SSH 服务验证主机公钥扫描与比对、配置别名、代理登录、SCP 上传、SFTP 下载与逐字节比对、`git ls-remote`。清空密钥后认证按预期失败。
- `sync-libs`、`pack`、IEC 宿主回归、484 项 Node 测试和两组 fetch 测试通过。工作区保留原有六份归档，按实际字节和 70 个启动器同步得到 `0.3.0-rc.5-27aa8e8f455a`。复查 SDK / Web 配置与完整引擎一致，发布资产审计检查 268 项，未发现问题。
- Windows DevEco 复用原生库构建 Debug HAP，签名验证通过，签名包和未签名包的资产审计均通过。真机从 `0.2.3.4`（29）覆盖升级到 `0.2.3.5`（30），包管理器确认 `debug=true`。首次启动日志出现本地 Web 服务地址、`index.onPageEnd`、`index.webReady` 和 `DSH_TERM`，检查期间未见 `THREAD_BLOCK` 或 `APP_FREEZE`。
- 用户提供的修复前真机报告确认配置别名、加密 Ed25519 密钥解锁、代理签名及过期、代理登录和清理可用。远程测试 8 项通过，覆盖命令退出码、PTY、二进制输入输出、两种 SCP 协议和 SFTP。测试请求了压缩，未核实实际协商结果。

### 修复私钥权限和 ControlMaster

- 真机报告中，新私钥在 `umask 077` 下仍为 `0644`。现在先在同目录创建临时文件，通过真实文件描述符设置并核验 `0600` 后才写入密钥，写入和关闭成功后替换目标。权限设置失败时保留旧密钥，IEC 的模拟权限不能通过检查。
- 真机允许绑定 Unix 套接字，但拒绝创建监听套接字的硬链接。现在先在临时路径完成监听，再使用 `renameat2(RENAME_NOREPLACE)` 发布到目标路径。自动复用时只清理已失效的套接字，保留同名普通文件。
- **隔离 Docker 已验证**。用同版本修复前后 Linux 客户端运行 `bash tests/openssh-sandbox.sh <修复版目录> <对照版目录>`，在仅监听回环地址的临时 sshd 上重现两项旧故障。验证创建和修改口令后的权限、权限异常时保留原文件、禁用直连后的多次复用、同名文件与在用套接字冲突和退出清理。另运行 `tests/openssh-agent.sh` 验证临时密钥可直接加载和签名。
- **修复版打包已验证**。版本仍为 `0.2.3.5`（30），Debug 开启。与首个同版本包相比，原生库输入仅 `libopenssh.so` 变化。签名验证和两份 HAP 的资产审计通过，修复版未签名 HAP 的 SHA-256 为 `337a90ec89f8a0ac37368716b038902f586a714938c67ccae3a9b3b905536a91`。
- **用户真机复测**确认新私钥权限为 `0600`，可直接加载。前台 `ssh -MN` 可以连续复用执行两条命令，主进程收到三路标准流描述符，退出后套接字消失。独立的跨进程 `SCM_RIGHTS` 测试也通过。后台复用仍有异常，见下。

### ControlMaster 后台派生与复用

- **上一修复版的真机现象**。交互终端启动 `-MNf -oControlPersist=45s` 时，`-O check` 成功，但复用客户端停在 `session request sent`。换用 Python、临时 agent、`-vvv -E` 和重定向到 `DEVNULL` 的标准输入输出后，两个后台组合都在 `forking to background` 后停止记录，查询返回 `Connection refused`。这两轮均未获得后台子进程的退出状态。
- **隔离 Docker 对照**。IEC 为宿主运行库在 fork 后仍会使用的描述符编号保留 `/dev/null` 占位符。原来 `ssh` 启动时的 `closefrom(3)` 会释放这些编号。在 Linux 容器内模拟 fork 回调占用这些编号，旧版分别重现了传输连接被替换时的会话阻塞，以及日志和监听描述符被替换时的拒绝连接和套接字残留。实际设备上的触发回调尚未确认。
- **本次修改**。启动时只保留 IEC 范围内带 `FD_CLOEXEC`、读写打开的 `/dev/null` 占位符。无远程会话的后台主连接通过一次 `fork` 与 `setsid` 脱离前台。子进程核对日志、监听和 SSH 传输描述符并完成标准流重定向后，父进程才报告成功。启动确认等待采用正值 `ConnectTimeout`，未指定时为 30 秒，不限制远程命令时长。
- **Docker 已通过，真机未验收**。运行 `bash tests/openssh-sandbox.sh <已打补丁的 Linux 客户端目录>`，覆盖回环 sshd、临时 agent、禁用 agent、文件日志、标准错误、同一 TCP 连接多次复用、继承管道清理、子进程退出或收到信号以及监听丢失。另以 IEC 启动器和 Python 子进程分别验证 `-MN`、`-MNf`、`-MNf -oControlPersist=45s`。各组均通过 `-O check`、禁止直连回退的两次命令和 `-O exit`，退出后控制路径消失。
- **扩展回归**。控制路径刚出现时立即查询、短时空闲过期和 `ControlMaster=auto` 均通过。在 IEC 宿主测试库副本中模拟运行库直接调用 libc 重占编号，4 路并发共 12 条复用命令的标准输出、标准错误和退出码均匹配。测试仅使用隔离容器的回环地址与临时密钥。
- **打包验证**。Debug HAP 版本为 `0.2.3.5`（30），签名验证通过。与上一修复版逐项比对，266 个原生库仅 `libopenssh.so` 变化，六份运行时归档字节不变。未签名 HAP 的 SHA-256 为 `b79de54b5d7b2a4ae144582f9b9d20a908fee6cf89ac8df45704f359aba345ab`。
- **真机覆盖安装通过**。使用本地签名包执行 `hdc install -r` 后，包管理器显示版本为 `0.2.3.5`（30），`debug=true`，安装时间不变、更新时间刷新。未启动应用，后台连接复用仍待真机验收。
- **真机复测方法**。为上述三组分别指定独立的 `-S` 路径，主连接使用 `-vvv -E` 保存日志。复用客户端指定 `-oProxyCommand=false -T -n`，核对两条不同命令的输出和退出码。后台日志应出现 `background_mux_master` 的父子 PID、描述符编号和 `ready`，随后进入 `Entering interactive session`。若失败，保留启动退出码和该段脱敏日志。

<a id="agent-terminal-disable-ssh"></a>

## 2026-12-24 · 禁用「持久终端」插件时的 SSH 进程清理

**真机已验证，限 Agent 持有控制权且 SSH 会话空闲的场景。** 用户在 DSH 中禁用「持久终端」实验插件，随后检查本机进程。检查期间没有重新启用插件，也没有手动终止任何进程。

| 检查项 | 禁用前 | 禁用后 |
| --- | --- | --- |
| 「持久终端」插件 | 已启用 | 已禁用 |
| Agent 终端操作工具 | 可用 | 已卸载 |
| 终端进程（PID 54506） | 运行中 | 已退出 |
| SSH 客户端进程 | 运行中 | 未发现残留 |
| 私钥解密脚本进程 | 运行中 | 未发现残留 |
| SSH 的 TCP 连接 | 已建立 | 受系统权限限制，无法直接检查 |

本次测试中，Agent 已无法继续操作原终端。根据客户端进程退出的结果，推断原 SSH 会话已断开。再次连接预计需要重新进行 SSH 认证，本次未尝试重连。

**未验收。** 用户接管终端后禁用插件，或在执行长时间命令时禁用插件，是否也会清理这些进程，仍需分别测试。

## 2026-12-24 · Agent 终端复用原生 TerminalView

**宿主回归、Debug 包和真机基本使用均已验证。** 本地构建沿用 0.2.3.4（29）和 DSH 0.3.0-rc.5。

- WSL 宿主回归 483 项全部通过，fetch 补丁和重定向测试通过。终端测试运行实际插件、ArkTS 通道及视图方法，用替身模拟 DSH 双向流、ArkWeb 和原生接口。覆盖实验开关、隐藏标签延迟连接、大快照分块、连续按键与缩放确认、只读、交还确认、断线重连和旧输入丢弃。
- 两份 HAP 均为 Debug，267 个原生库的 SHA-256 逐项匹配 v0.2.3.3。运行时清单、敏感信息扫描、打包目录与两份 HAP 的资产审计通过。签名包通过鸿蒙 SDK 的 `verify-app`。
- 已通过 `hdc install -r` 覆盖安装签名 Debug 包。用户在真机上测试后确认，复用原生 `TerminalView` 的 Agent 终端可以正常使用。
- 以下细项尚未逐项确认：切换 Bash 和 Agent 终端时的焦点、键盘避让和选区，彩色输出与全屏应用重绘，输入接管、确认交还、断线重连和关闭标签后任务继续运行。

<a id="dsh-rc5-validation"></a>

## 2026-12-24 · 0.2.3.4（29）升级至 DSH 0.3.0-rc.5

**宿主与打包已验证，真机未验收。** 本轮沿用 0.2.3.3 的 Debug 构建方式，保留 Node 26.15.0、LibreOffice Kit 0.2.5 和 71 个命令。运行时版本为 `0.3.0-rc.5-42667bf03afd`。

- 从完整依赖树重新生成裁剪清单，共 640 个包、14,397 个文件。用 Node 26.15.0 在 `--jitless` 下分别导出完整树和最终 HAP 内引擎的 SDK、Web 配置，逐行一致，分别为 126 项和 343 项。Web 的聊天预设新增可选工作目录上下文及网页搜索、抓取工具登记。
- 将鸿蒙浏览器的 `dsh-tools` 依赖同步至 rc.5。用 rc.2 生成的临时 Web 配置加载鸿蒙设置、原生终端、浏览器和回环连接补丁，分别验证持久终端实验插件关闭、开启时的配置。仅在 Linux 宿主测试副本中补入 x64 扩展，Web 服务启动后使用其本地鉴权地址访问首页，返回 HTTP 200。
- 按 GitHub Release 摘要核验 v0.2.3.3 的原生 ZIP 和未签名 HAP。构建时在 HAR 中临时停用 `externalNativeOptions`，使用原生 ZIP 内的 `libiec_server.so`、`libncploader.so`、`libdsh_terminal.so` 和 `libc++_shared.so`，完成后恢复原配置。两个新 HAP 均为 `debug=true`。与上版 HAP 逐文件核对，267 个原生库、引擎内 6 个 `.node` 扩展及其余 5 份运行时归档均一致。
- WSL 宿主测试 480 项全部通过，含图片扩展、Agent 终端输入与控制权交还。fetch、重定向、运行时清单、资产审计和 SDK 验签通过。
- 真机仍需核验覆盖安装、旧会话恢复、ArkWeb 输入法、Agent 终端交互、浏览器权限和附件等功能。

<a id="qemu-r13"></a>

## 2026-12-20 · R13 QEMU 源码指纹与真机回归

**真机验收通过。** 0.2.3.3 的 ARM64 安装包中，带源码指纹的 QEMU 在本轮双入口、终端和进程测试中未发现回退。与 R12 相比，`libqemu-aarch64.so` 从 6,663,832 B 增至 6,664,392 B（增加 560 B），旧文件摘要前缀为 `c40a7aeb703cd9c4`。IEC Server、Bash、Toybox、Python 和 Node 的文件摘要均未变化。

真机库中仅找到一条源码指纹。以下两个值分别用于核对构建输入和最终文件。

| 核对项 | 真机结果 |
| --- | --- |
| 内嵌源码指纹 | `IEC_LINUXUSER_SHA256=32d95eef51bb089be98404530cdfc81bd2e7de6b5221c41941977a93f8c8377c` |
| QEMU 文件 SHA-256 | `1f3cd606e391eff72d94f0171d1fc7d631ff486dbd85a9b9a755370c6d6d9d52` |

### 真机运行结果

补齐客户环境后，四并发混合执行共通过 48/48 次。

| ARM64 Linux 程序 | 显式 `linux` | 直接执行 ELF |
| --- | ---: | ---: |
| Debian 静态 BusyBox | 8/8 | 8/8 |
| Alpine musl BusyBox | 8/8 | 8/8 |
| Debian glibc GNU Hello | 8/8 | 8/8 |

- **参数和进程** 通过中文及含空格参数、不同动态加载器并发、子进程、管道、标准输出与错误输出分离、退出码 37 透传测试。错误加载器目录被拒绝，后续命令可正常运行。
- **glibc 环境** 首次仅提供加载器和 libc 时，GNU Hello 英文正常，中文参数发生字符转换错误。补齐同一 Debian 版本的 UTF-8 locale 数据后通过。
- **终端** Linux ash 阻塞读取时 Ctrl+D 收到 EOF，随后正常读取，均为 3/3。Ctrl+Z → bg → fg → Ctrl+C 各 3/3，中断返回 130。空提示符按 Ctrl+D 正常退出。
- **超时回收** Python 终止嵌套 Linux 任务 4/4，均未观察到延迟写入。R12 的 [Python 信号返回码兼容性](https://github.com/snoworwind/pocket-harness-ohos/issues/72)不在本轮验收范围内。

### 构建机交叉核对

- 从提交 `e337110` 导出的源码运行 [linuxuser-id.sh](../native/iec/scripts/lib/linuxuser-id.sh)，结果与真机指纹完全一致。本地签名 HAP、0.2.3.3 草稿的未签名 HAP 和原生库 ZIP 中的 QEMU 均只含这一条指纹，大小和文件 SHA-256 与真机一致。
- 隔离目录中分别以默认模式和 `--partial` 执行 [pack-native.sh](../scripts/pack-native.sh)。两种模式均在覆盖前明确拒绝 R12 的无指纹库。换回 R13 库后均通过 QEMU 及命令库校验，随后按预期停在未配置的 LibreOffice 检查。此次仅复测打包前置检查，未重新全量打包。此前带指纹库的 Hvigor 干净构建和发布资产审计均已通过。

## 一键原生构建回归

- 用 `LINUXUSER_TEST_ALPINE=1` 执行 `--only-step linuxuser`，在新隔离 Docker 中交叉编译 OHOS 库并运行 Linux 宿主版 QEMU，922 秒完成，退出码 0。48 项会话检查、musl 与 glibc 客户程序、软 PTY、47 次启动时 TERM、5 次运行中 KILL、Go 编译取消和 13 组 Alpine 工具测试通过。Go 冷构建约 256 秒。
- 在 WSL 的新隔离容器中执行 `--only-step iec-tests`。IEC 宿主 136 项和文件系统 15 项各跳过 1 项，均无失败。会话 31 项通过。Linux 宿主 IEC 中 Python 能区分显式退出 137、143 与信号终止 -9、-15。此结果不覆盖鸿蒙平台的子进程退出回调。
- 用独立构建目录验证预编译路径。旧 QEMU 缺少源码指纹，在覆盖前被拒绝。新 ARM64 库通过指纹及两个入口检查，与现有命令库共同通过 38 个库的同步检查。重复执行时复用完成标记。
- 调度测试用替身脚本模拟源码和参数变化、产物被替换、显式要求 Alpine、切换预编译库及构建失败。打包测试覆盖入口缺失、错误架构、补丁变化和未定义的读取函数。未从头执行全部 22 个阶段，未重新生成或安装 HAP。

## 2026-12-20 · R12 真机复测

报告中 Bash、Toybox、Python、QEMU、IEC Server 和 Node 的 SHA-256 前缀均与当时的本地签名 HAP 中对应文件一致。带源码指纹的 QEMU 见 [R13](#qemu-r13)。

| 场景 | 观察结果 |
| --- | --- |
| Ctrl+D | Bash 阻塞读取 6/6、Linux ash 3/3 收到 EOF，下一次读取均成功。Python 分别读到空串、已有文本及原始模式的字节 04。两种 cat 均能返回提示符。 |
| 终止和等待 | Python 主动强杀 0/10、TERM 0/5 发生等待后写入。Node 超时 TERM、KILL 各 5 次均无迟到写入。Linux Shell 20 次取消后未出现迟到标记，其中部分未开始运行。 |
| 返回码 | Python 主动强杀返回 137，TERM 返回 143。依赖负信号编号的调用方仍有兼容风险。仅凭数值无法区分信号退出与显式 exit(137/143)，该轮未记录启动路径和原始等待状态。 |
| 作业控制 | 暂停与恢复后中断、嵌套中断各 6/6，短时压力测试 134/134。未复测 APK 修复、tmux、GUI、Harness 的 job_kill 或完整编译生态。 |

## 2026-12-20 · R11 终止时序、Ctrl+D 与 Docker 回归

R11 真机报告对应 IEC Server `e976aabed9ab4bcb`、QEMU `491fc0a1c8b05b3b`、Node `84e09e3efee37a06`、Python `0a266f0f5f528c8a`。以下真机数据均来自本次修改前的安装包。**修改后的 HAP 尚未真机验收。**

| 用例 | R11 真机 | 本次处理及隔离容器结果 |
| --- | --- | --- |
| Node execFile、spawn 强杀 | KILL 和 TERM 回调后各 0/5 写入，主动强杀后 0/5 继续增长 | 保留 Node 与 IEC 服务。宿主 execFile 再测 TERM、KILL 各 5 次均通过 |
| Python 启动 Linux Shell 后立即取消 | 47 次均无迟到标记，21 次已启动 | ARM64 Alpine BusyBox 复测 47 次，等待返回后生成 gate，无 after 或 late |
| 原生 Python 主动 kill | 5/5 在 wait 后继续写入，实际 PID 延后约 27–52 ms 消失 | Python 接入直接强杀请求。宿主 Python → Python 及宿主 Python → ARM64 Shell 各 5 次，等待后无新增写入 |
| 空行 Ctrl+D | Bash 阻塞 read 0/6 正常返回，Python 和 Toybox 收到字节 04，Linux ash 3/3 正常 | Bash 的 zread 调用带边界检查的 __read_chk，新增该入口的包装。Python 和 Toybox 接入读取适配。链接级测试覆盖空行、已有输入、原始模式和普通 socket |
| 作业控制及嵌套中断 | 6/6 恢复后中断，6/6 嵌套脚本中断，管道探针 105/105 | 宿主验证暂停、后台、前台、Ctrl+C、并行 Make 与独立任务 |

修改后的本地 0.2.3.3 签名及未签名 HAP 内，Bash、Toybox、Python 和 QEMU 的 SHA-256 前缀依次为 `2bec209e7972e904`、`73dcec0065fd089f`、`17a56d32a72acb95`、`c40a7aeb703cd9c4`。IEC Server 和 Node 与 R11 真机包相同。交叉编译后核对 Python 的 109 个附加扩展及 `_lzma`、`_ssl`、`_ctypes`、zlib 等内置模块登记，保留已有标准库归档。独立构建脚本会在缺少 liblzma 时补建，并检查 CPython 已检测到 `_lzma`。

两个独立构建的 QEMU 库相差 1,072 字节，包含代码段和只读数据段差异。补丁、终端和启动适配源码摘要一致，动态符号名称、类型和依赖列表也一致。构建尚未证明可逐字节复现，核验安装包时以最后一次实际打包的库摘要为准。

### 可复用的 Linux 客户程序回归

运行[扩展回归](LINUX-USER-MVP.md#在-wsl-中运行扩展回归)时，Ubuntu 容器内的 IEC 服务与宿主共享库执行 ARM64 程序。测试中发现 `readv` 会漏掉单次 EOF。加入首个向量长度为零的用例，修复后 musl、glibc 都能收到 EOF、继续读取，普通管道的 04 保持不变。IEC 执行会话 48 项通过。

Alpine 3.22 ARM64 通过 8 路并发共 64 组管道与退出码、二进制传输、中文路径与链接、压缩归档、回环 TCP、SQLite WAL、Git 提交、Python 与 Node 子进程、Make 并行编译、C/C++ 链接运行、npm 离线安装并导入。一次 Go 1.24.13 冷构建编译、链接和执行共约 258 秒。另一次在编译期间强杀，已观察到的两个实际工作进程在等待返回时均已停止，1 秒后仍未发现残留。

另用非特权用户复测 apk 离线重装流程，保留 musl、busybox、busybox-binsh、make 四条记录，Shell 正常启动。容器能使用 Linux 宿主提供的 PTY，tmux 3.5a 在私有 socket 上可创建和列出窗口。鸿蒙上曾出现的 Permission denied 尚未复现。真机优先抽查 Python 主动强杀、原生 Bash 空行 read 后再次输入、Python os.read、Toybox cat、GUI 终端和设备后台调度。测试 Ctrl+D 时单独发 04，不跟回车，超时时补发 xyz 和换行检查原始输出。

## 2026-12-20 · R10 终止通知与实际停写

真机报告对应 IEC Server `14f88cc0f6cbe6dc`。上轮的远期写入未再出现，作业控制 6/6 通过。但在 Node 回调或 Python wait **返回后**才创建 gate，仍能观察到实际程序发现 gate 并创建 after。以下为新代码在隔离 Docker 的结果，**新 HAP 尚未真机验收**。

| 回归用例 | R10 真机旧包 | 修改后宿主 |
| --- | --- | --- |
| Node execFile → Python，每 2 ms 检查 gate | KILL 5/5 写入，TERM 0/5 | 各 0/5 写入，回调时实际 PID 已消失，独立对照完成 |
| Python Popen → Linux Shell，terminate 后 wait | sleep(0) 组 7/8 写入，250 ms 组 0/4 | 旧版执行 shim 配合新服务和 QEMU ARM64 BusyBox，分别 0/8、0/4，延迟组确实启动 |
| 空行 Ctrl+D 唤醒阻塞 read | R7–R9 失败，R10 未测 | Bash 和 QEMU 软 PTY 单次 EOF 后仍可读入下一行 |

Node 对直接子进程发送 SIGKILL 时，由 IEC 核对父子关系与进程启动时刻，先对已识别的后代和实际进程发信号，替身等实际进程回收后再传回状态。同步 IEC 加载的程序在替身首次等待前暂停启动，覆盖旧客户端在启动期间退出的窗口。普通宿主 exec 和异步启动不加此屏障。不能由此推断所有脱离父进程的任务都已退出。

真机复测沿用 `native/iec/tools/signal_timeout_test.cjs` 的 gate 判据，并在 Python 等待后分别检查即时标记和 1.25 秒后的远期标记。另测 Go 冷构建超时后是否还有编译器进程。

宿主使用新 shim 的 `subprocess.run(timeout=1)` 模拟构建，超时返回时另开会话的孙进程已停止。此次 HAP 沿用原生 Python 库，Python 自己发 SIGKILL 的新包装需重建该库后另验。用旧 shim 启动 ARM64 BusyBox Shell 和 sleep 模拟超时，返回时两者仍存活，400 ms 后复查已退出，未出现迟到写入。旧客户端超时后仍应确认进程已退出再复用目录。

Alpine 3.22.2 容器直接用 apk-tools 2.14.9 重现离线转在线修复时包数 4 → 3。保留签名索引并补齐 noarch 包路径后，x86_64 和 ARM64 QEMU 都保留 4 条记录，ARM64 Shell 启动成功。ARM64 Linux Node 22.24.0 配合 npm 11.6.4 在独立 HOME 离线安装本地 tgz 用时约 48 秒，退出 0，导入结果 42。以上只覆盖该组合，尚未复测手机上的 npm 超时、tmux 建窗或 chroot。

<a id="iec-r7-r9"></a>

## 2026-12-20 · R7–R9 真机回归与后续修复

报告中的 ARM64 IEC Server 和 QEMU 摘要前缀分别为 `67634a582cc266ba` 和 `2f2140e74acd2d21`，与下节 0.2.3.3 构建相符。下列真机结果来自修改前的包。

### 已通过的负载

- 十层 Linux Shell 和含六个叶子的分支任务取消后无迟到写入，独立任务正常。100 轮共 500 项，包括 200 次正常结束、150 次就绪后取消、100 次显式非零退出和 50 次 Toybox 超时。未直接测量 IEC 服务内部进程表。另在同一 PTY 中连续中断嵌套 Shell，Bash 和 ash 各 25/25 返回 130。
- Node → Bash → GNU Make `-j4` 的 GCC/G++ 小工程两次中断均无产物残留，首次中断后原地重建成功。提示符可能早于 Make 的错误输出。原生与 Linux 版 Node、Python 启动子命令后中断，均无迟到写入。另测原生 Git add 中断后索引锁清除、Linux Vim 保存退出后终端属性恢复。
- Linux CMake 配合 Samurai 或 Ninja、Clang/LLVM 和 Rust 单文件编译运行通过。pip 离线安装纯 Python wheel 后可导入。npm 本地 tgz 的依赖可加载，但命令超时。Go 冷构建超时后残留三个进程，未验证链接。tmux 创建窗口失败。
- Alpine 在线安装、重装、卸载、再次安装和 Make r2 → r3 单包升级通过。离线安装后首次改用在线 `fix` 仍可能丢包记录，即使链接可用也要检查数据库。五项 `audit` 的 `x` 对应扩展属性，内容摘要和模式一致；另加 `--check-permissions` 才检查权限及属主。包脚本和触发器仍受 chroot 限制。操作说明见[安装与审计](LINUX-USER-MVP.md#链接与软件包)。

### 失败用例与本轮宿主验证

下表右列来自隔离 Linux Docker 中的 IEC 服务和预加载 shim。新编译的 ARM64 `libiec_server.so` SHA-256 前缀为 `14f88cc0f6cbe6dc`，**尚未真机验收**。使用 `bash native/iec/scripts/test_iec_native_host.sh` 运行，Node 用例需容器内有 Node。

| 修改前真机现象 | 修改后宿主结果 |
| --- | --- |
| Python Popen 后 sleep(0) 随即 terminate，5/5 迟到写入 | 同步 exec 在启动前检查替身，运行中核对其 PID、启动时刻和僵尸状态。5 次零延迟取消均无迟到写入 |
| Node execFile 超时回调报告 KILL，3/3 实际 Python 进程仍写入 | TERM 和 KILL 各 3 次，均核对实际工作 PID 消失、超过任务期限无写入、并行对照完成。强杀后服务端异步回收，回调本身不能证明已回收 |
| Harness 取消时忽略 TERM 或另建会话的 Python 任务仍写入 | 在发送终止信号前沿父子关系和 IEC 替身关系记录后代。嵌套忽略 TERM、替身被强杀、setsid 及 setsid 后忽略 TERM 均通过。正常父进程退出时独立后台任务仍可完成 |
| Ctrl+Z 后 bg 仍为 Stopped，fg 后 Ctrl+C 无法恢复 | 去掉替身重复收到的暂停信号。宿主 Bash 验证 Stopped → Running → fg → Ctrl+C 返回 130 |

取消只覆盖可识别的进程关系。转发 TERM 时对已识别的后代保留 800 ms 宽限期，显式作业终止沿用调用方设置；到期前再次核对启动时刻。取消前已脱离父子关系的进程、快照之后新建的后代及受限的 procfs 仍需单独验证。

**未解决及未验收**：阻塞 `read` 空行 Ctrl+D 在真机上只回显，空提示符下 Ctrl+D 可以退出。双 PTY 测试应关闭其他进程继承的 master 副本。GUI、锁屏、应用强停、设备端 IEC 内建超时和长时资源曲线尚未验收。

<a id="iec-termination"></a>

## 2026-12-20 · 0.2.3.3 终端中断和后台取消真机回归

HarmonyOS ARM64 真机，对照版本 0.2.3.2。安装后查询到版本 0.2.3.3（versionCode 28）。报告中两份库的大小和 SHA-256 前缀均与本地签名 HAP 一致。下表中的完整摘要取自该 HAP，设备报告未记录源码提交。

| 库 | 字节数 | SHA-256 |
| --- | ---: | --- |
| `libiec_server.so` | 557,824 | `67634a582cc266ba6d3e30d36ffbee72e6497db8d1ce4bec625fb56b42964dea` |
| `libqemu-aarch64.so` | 6,664,072 | `2f2140e74acd2d2192cdbfb284498d6f7adeb815e0f9a728f82d219725597f61` |

测试使用内置 Python、Bash、Toybox 和独立 Alpine 3.22.2 aarch64 目录中的 musl 1.2.5-r13、BusyBox 1.37.0-r21、GNU Make 4.4.1-r3。所有带标记的用例均在原定结束时间之后复查文件。

### #66 软 PTY 中断

- **信号对照 21/21 退出 42**。每次用 `pty.fork()` 建立新终端，等待 INT trap 就绪后写入 `0x03`，直接信号组改发 SIGINT。无前置命令、内建 true、外部 true、嵌套 Shell、直接信号、自动分派及原生 Bash 调用 Linux 命令各 3 次，无需补发输入。自动分派组使用相对路径，显式 Linux 入口仍覆盖原始绝对路径。
- **交互中断 51/51 返回 130**。原生 Bash、显式及自动分派的 Linux Shell 连续测试 sleep、管道、read 和嵌套命令，另测原生与 Linux 混合调用、脚本文件和 Make 单行及分行配方。提示符约 40–390 ms 恢复，每次后续计算均输出 `recovered-42`，未发生意外写入。Make 使用限时配方，未执行大型编译。
- **关闭 PTY 主端 2/2 通过**。约 450 ms 后内层 Shell 已退出，外层 Bash 收到 SIGPIPE，最终无写入。GUI 关闭标签页另行验收。

### #70 Harness 后台取消

通过真实后台任务调用 `job_kill`。三组均报告 `killed, SIGTERM`，各有一次有效样本。首次 24 秒任务在收到取消前已正常结束，未计入。

| 场景 | 进程及文件复查 |
| --- | --- |
| 单层 Shell，22 秒 | 启动约 29.6 秒后未写入 |
| 纯前台嵌套，48 秒 | 两层 Shell 已退出，均未写入。未单独记录 sleep PID |
| 后台子任务加 wait，48 秒 | 两层 Shell 和 sleep 均已退出，均未写入 |
| 独立并行对照，49 秒 | 未取消，退出 0 并按预期写入 |

两组嵌套任务启动约 16.3 秒时，5 个已记录 PID 的 `kill(pid, 0)` 均返回 ESRCH，约 60.2 秒时复查文件。以上时间从任务启动算起，不能用于估算取消耗时。

**未验收**的范围包括 GUI 停止及关闭标签页、引擎超时清理、大规模进程树和长期并发压力。

### 宿主自动化回归

在隔离 Linux 容器运行 `bash native/iec/scripts/test_iec_native_host.sh`。新增用例通过 `libiec_preload.so` 连接实际 IEC 服务，使用 Bash 和软 PTY。

- [#66](https://github.com/snoworwind/pocket-harness-ohos/issues/66) 关闭作业控制时，替身进程可能只是前台组成员。旧版把短命的替身 PID 当作组号，外部命令退出后 SIGINT 被拒绝。修复后沿替身的实际进程组查找前台组。向主端写入 `0x03`，内建命令、外部命令和嵌套 Shell 后的 INT trap 均退出 42。同一终端连续中断直接命令、脚本、管道和两种 Make 配方均返回 130，后续命令与独立终端正常。
- [#70](https://github.com/snoworwind/pocket-harness-ohos/issues/70) 旧版只向执行进程本身转发 SIGTERM，内层 Shell 可继续运行。修复后向经校验的执行进程组转发，组内替身继续向下传递。单层、前台嵌套、后台启动后 `wait` 三种场景均检查了实际 Shell 与末端进程退出，超过原定期限无延迟写入，独立任务正常完成。
- 宿主用例从替身收到 SIGTERM 开始，未覆盖脱离原进程组或主动忽略信号的任务。

<a id="linux-user-device"></a>

## 2026-12-20 · 第五轮真机复测，Alpine 工具链安装和软终端

本节依据第五轮 HarmonyOS ARM64 真机报告。被测版本为 Pocket Harness 0.2.3.2。以下 SHA-256 标识手机上的原生库，便于在运行时目录名相同时区分构建。

| 原生库 | SHA-256 |
| --- | --- |
| `libqemu-aarch64.so`（6,664,072 字节） | `2f2140e74acd2d2192cdbfb284498d6f7adeb815e0f9a728f82d219725597f61` |
| `libiec_server.so` | `c78dee3d5ebb1819a40dde8ea7f39b29fda87a7bddd1bbb704ce9da2286c1dc2` |

### 已通过的真机用例

- 用 Alpine 3.22.2 ARM64 基础目录启动 apk-tools 2.14.9，从 v3.22 main 联网安装到独立的新 SDK 目录。按[安装示例](LINUX-USER-MVP.md#安装含绝对目标链接的包)显式指定 `--map-root-owner`、`--link-root` 和 `--no-scripts`。安装 51 包共 348 MiB，退出 0。未手工补链接。离线四包对照中，省略 `--link-root` 时创建 `bin/sh` 仍被拒，退出 1。
- 客户读取 `bin/sh` 和 GCC 插件链接得到 `/bin/busybox` 和 `//usr/libexec/gcc/aarch64-alpine-linux-musl/14.2.0/liblto_plugin.so`。宿主读到相对目标，两者都解析到 SDK 内的预期文件。`/data/probe` 和 `//data/probe` 作为链接目标均被拒。
- GCC/G++ 14.2.0 和 Make 4.4.1 完成 C/C++17 混合构建，`make -j2`、`make -q`、增量编译和 `gcc -O1 -flto` 通过。未指定 `SHELL` 的配方支持重定向、`&&` 和嵌套 `/bin/sh`。
- Linux Node.js 22.24.0 在 `--clean-env` 和 `--jitless` 下通过 `spawnSync` 运行新编译的程序，输出 `vector sum: 42`，退出 0。用 `node:https` 配合 CA 获取官方校验文件，HTTP 200，摘要前缀匹配。本轮未使用 Fetch。Linux Python 3.12.16 的 SQLite 查询返回 42。
- 静态、musl、glibc 三种样例各通过直接执行与显式启动 10 次，合计 60/60。独立 C 探针可读写终端属性并捕获 Ctrl+C。Python 收到 SIGWINCH，尺寸从 80×24 变为 111×37。Vim 9.1.1566 自动编辑、保存和退出通过，未覆盖长时间人工操作。

### 仍需跟踪

| 场景 | 第五轮真机结果 | 跟踪 |
| --- | --- | --- |
| 软 PTY 中的 Ctrl+C | BusyBox `sh -c` 执行外部命令返回后，向 PTY 写入 `0x03` 只回显 `^C`，补发普通输入后退出 7。无前置命令、仅执行内建 `true` 或直接向 Shell 发送 SIGINT 时均触发 trap 并退出 42。第四轮未覆盖该条件，根因待查。 | [#66](https://github.com/snoworwind/pocket-harness-ohos/issues/66) |
| 包恢复与升级 | 卸载和重装通过。在线安装目录的 `fix --reinstall` 成功。离线失败目录转联网修复报 `package mentioned in index not found`，用已验签本地包重新 `add` 才恢复。`upgrade` 没有可升级包。真实跨版本迁移、安装脚本和触发器尚未在真机验收。 | [#67](https://github.com/snoworwind/pocket-harness-ohos/issues/67) |
| 文件审计 | 抽查客户绝对目录 `/bin` 和 `/usr/lib/bfd-plugins`，两条链接未报差异。`bin/busybox` 和 `libdep.so` 有 `x` 记录，模式和摘要一致，UID/GID 与包内 root 记录不同。相对目录可能被跳过，未完成 51 包全量审计。 | [#68](https://github.com/snoworwind/pocket-harness-ohos/issues/68) |

## 2026-12-20 · 第四轮真机基线与隔离容器验证

### 第四轮真机报告，修复前

报告对应 `libqemu-aarch64.so` 6,660,896 字节，SHA-256 前缀 `9bfa37344a7d3f28`。以下是该版本的真机结果。

- 静态、musl、glibc 样例两种启动方式合计 60/60，多线程环境中派生并执行子程序 16 次通过。`uname -sm` 保持 `HarmonyOS aarch64`。
- 宿主和客户双向操作相对链接、使用 libz 别名加载 apk 均通过。指定 `--map-root-owner` 后离线安装、卸载、重装 musl 和 Make 无权限错误。默认 Shell、嵌套 `/usr/bin/env` 和重定向在有 `bin/sh` 的目录中正常。
- 软 PTY 的终端属性、Ctrl+C 和 SIGWINCH 通过，尺寸从 80×24 更新到 111×37。Vim 9.1.1566 自动编辑、保存和退出成功。人工输入、长时间编辑和退出后终端恢复未验收。
- Linux Node.js 22.24.0 的子进程均返回 17，父进程默认退出 1，加 `--clean-env` 后退出 0。Python 3.12.16 在清理环境后通过 SQLite 和 HTTPS 测试。
- 从 Alpine v3.22 main 联网安装 51 个包时，`bin/sh → /bin/busybox` 和 GCC 的 `liblto_plugin.so → //usr/libexec/…` 创建被拒。安装返回 2。手工补相对链接后，默认 Make 配方和 LTO 才通过。

### 第四轮后在隔离 Docker 中验证的修复

在全新 Ubuntu 24.04 容器内编译宿主测试库和 OHOS ARM64 库。后者为 6,664,072 字节，SHA-256 前缀 `2f2140e74acd2d21`。以下运行结果来自宿主测试库，未在手机上执行新版。

- 断网容器使用回环 HTTP 服务提供 Alpine v3.22 main 的签名索引和 ARM64 包。普通用户用独立的基础目录启动 apk，向空目录安装报告中的同一组工具，保留验签与 `--no-scripts`。旧实现复现两处拒绝和退出码 2。加入 [`--link-root` 安装目录](LINUX-USER-MVP.md#安装含绝对目标链接的包) 后返回 0，348 MiB、51 个包，无权限或重命名错误。两条链接自动生成，支持用户扩展属性的文件系统上 `apk audit --system` 输出为空。
- 在同一目录直接运行 `bin/sh`，使用 Make 默认 Shell 执行含 `&&` 和重定向的配方。GCC `-flto`、C/C++17 混合项目 `make -j2`、`make -q` 和仅修改 C 源文件后的增量构建均通过，程序输出 42。
- 在旧实现安装失败的原目录执行 `apk --no-scripts fix busybox-binsh gcc`，只重装这两个包。两个链接都恢复，数据库仍有 51 个包，Shell 可运行，`apk audit --system /bin/ /usr/lib/bfd-plugins/` 返回 0 且无输出。按目录传参，直接传入两个文件名会返回非零。
- 独立目录升级 musl 1.2.5-r12 → r13、Make 4.4.1-r2 → r3。改坏链接后审计显示 `U bin/sh`，`apk --no-scripts fix busybox-binsh` 恢复链接，复审无差异。卸载后包数据库清空，相应链接消失。
- 单独启用脚本安装 BusyBox 时，安装后脚本和触发器均在 `chroot` 处被拒，退出 127。apk 返回 1，仍登记了四个包，BusyBox 带 `f:s` 标记。文件审计无输出不能证明脚本成功。沿用 `--no-scripts`，未授予额外权限。
- Linux Node.js 22.24.0 使用 `--jitless` 和固定的子进程脚本，四个变量中只有单独设置应用的 `NODE_OPTIONS` 会在输出后报 WebAssembly 未定义。用最小脚本逐个预加载，只有 `fetch-polyfill.cjs` 复现。用 `--clean-env` 运行子进程脚本退出 0，单独调用内置 Fetch 仍失败。`node:http` 回环请求返回 200。
- IEC 宿主 137 项、文件系统 15 项（1 项跳过）、执行会话 31 项、QEMU 会话 48 项均无失败。[musl 和 glibc 探针](../tests/linux-user/guest-io.c)覆盖临时名、重命名、单与双斜杠、宿主路径和越界拒绝、循环、链接长度与截断读取、相对路径回退和原文失效。补丁零偏差重放及 OHOS 库的架构、依赖和导出检查通过。
- 宿主测试 468 项通过，4 项因缺少宿主版图像插件跳过。Fetch 补丁、重定向、内置技能发现、运行时清单、敏感信息扫描及发布资产审计通过。Hvigor 生成的签名和未签名 HAP 均已核对。与报告版本相比，267 个原生文件中只有 QEMU 更新，6 个运行时归档不变。调试签名和 Profile 验证通过。

后续真机复测见[第五轮记录](#linux-user-device)。容器内全量审计的结论只适用于该测试环境。

## 2026-12-19 · ARM64 Linux User 真机复测与后续修复

### 已验证的真机基线

依据用户提供的综合测试报告，改进版 QEMU 库大小为 6,636,576 字节，SHA-256 前缀为 `71734bc2156c0bc0`。报告未记录两次安装的完整 HAP 摘要。以下结果对应修复直接分派后的版本。

- 静态 BusyBox、Alpine musl BusyBox 和 Debian glibc Hello 的显式启动与直接执行均通过。90 次短任务全部符合预期。宿主 Python 和 Node 调用客户程序、静态 BusyBox 经 glibc pigz 再到 musl BusyBox 的 1 MiB 管道均通过。保留 `uname -sm` 返回 `HarmonyOS aarch64`。
- 使用手工解包且补齐库别名的独立 SDK，GCC / G++ 14.2.0、Binutils 2.44、GNU Make 4.4.1 完成动态 C、静态非 PIE C 和 C++17 混合项目构建。混合程序输出 42，`make -j2`、`make -q` 和增量编译通过。复杂配方当时需指定可用的 `SHELL`。
- Linux CPython 3.12.16 的 SQLite、回环通信和 HTTPS 通过。Node.js 22.24.0 在清除两个 Node 变量并调整脚本后以 `--jitless` 启动，能执行 JS 和调用子程序。无法据此判定首次 Undici 报错的唯一原因，未验证 Node Fetch。
- APK 2.14.9 更新索引和验签成功，安装 musl 与 Make 返回 2。报告记录了库链接缺失、链接创建被拒及目录权限更新错误。软终端中 Ctrl+C、Vim 编辑和保存可用，终端识别、属性和尺寸查询失败。

### 本次改动，Docker 已验证，真机未验收

- 新建 Ubuntu 24.04 隔离容器，只读挂载 SDK，校验依赖后断网编译。IEC 宿主 137 项通过，文件系统 15 项中跳过 1 项，基础会话 31 项、QEMU 集成会话 48 项通过。
- [客户探针](../tests/linux-user/guest-io.c)覆盖 musl 和 glibc。通过目录 fd 双向读写相对链接、枚举、改名、删除、模式更新、拒绝越界与循环。加载器、DT_NEEDED、dlopen 使用 IEC 标记别名。相同参数分别注入四个宿主变量，验证 `--clean-env` 只清除指定变量并保留 IEC 通信和 PATH。普通用户下，默认改属主到 0 被拒，`--map-root-owner` 映射到自身，其他未授权属主变更仍被拒。
- 用 [IEC 软 PTY 驱动](../tests/linux-user/soft-pty.c) 确认测试描述符是服务端套接字。两种 libc 均通过 `isatty`、前台进程组、回显标志切换与恢复、24×80 到 31×99 的尺寸变化、SIGWINCH、Ctrl+C 和 fd 被管道复用后不再识别为终端。
- 以非 root 用户运行官方 Alpine 3.22.2 ARM64 minirootfs 中的 apk 2.14.9。按官方 SHA-256 核对基础包，将解包链接以 IEC 标记保存。未映射属主时，跟踪到三次目录 `fchownat(..., 0, 0, 0)` 返回 EPERM，`apk --no-chown` 仍可出现该问题。此时即使退出 0 也不能判定成功。
- 在独立临时目录用 [映射选项](LINUX-USER-MVP.md#链接与软件包)、发行版密钥和离线签名索引，禁用安装脚本。从 v3.21 安装 musl 1.2.5-r12 和 Make 4.4.1-r2，切换至 v3.22 后实际升级到 1.2.5-r13 和 4.4.1-r3。包验签和 `apk audit --system` 通过。库别名、`gmake`、默认 `/bin/sh` 执行含 `&&` 和重定向的配方、`/usr/bin/env` 嵌套调用通过。卸载后包数为零，安装目录未残留 IEC 标记。
- WSL 回归 468 项通过，4 项因缺少宿主版 `harmony_image.node` 跳过。两组 fetch 测试、内置技能发现与启动器检查、清单、敏感信息及历史扫描通过。对固定 QEMU 源码重新应用补丁（零模糊匹配），与编译输入逐文件一致。
- Hvigor clean 和 SDK 验签通过，仍为 0.2.3.2（27），调试签名身份未变。与本轮修改前的 HAP 相比，267 个原生文件中只有 `libqemu-aarch64.so` 改变，大小为 6,660,896 字节，SHA-256 为 `9bfa37344a7d3f28e9cef625bbe45e035bf6881cb1721849b4b89355c22e71c5`。另更新了内置 Linux 技能。沿用原终端库与六份运行时归档，清单仍为 `0.3.0-rc.2-aab5644921e1`。签名和未签名 HAP 的 408 个共有条目大小和 CRC 一致，发布资产及两包审计均通过。
- 真机仍需复测上述安装流程、Make 默认 Shell、软 PTY 下的 Vim 与退出后回显，以及固定脚本下 Linux 版 Node 和 Python 的变量影响。未验证完整发行版或特权安装脚本。

## 2026-12-19 · 0.2.3.2 ARM64 Linux User 真机实测（修复前）

以下结果来自用户提供的真机记录。运行时为 `0.3.0-rc.2-aab5644921e1`，`libqemu-aarch64.so` 为 6,636,576 字节。测试程序和配套库来自自制样例、Alpine 3.22.2 和 Debian 12 的 ARM64 发行包。测试后已清理工作区样例。

| 范围 | 真机结果 |
| --- | --- |
| 显式 `linux` 入口 | 158 字节静态 ELF 无执行位也可打印 `hello` 并退出 37。Debian 静态 BusyBox、Alpine musl 和 Debian glibc 动态 PIE 均通过 |
| 文件、参数和标准流 | 继承工作目录，中文、带空格的参数、文件读写、标准输入输出和退出码正确。三段 Shell 管道及两个 QEMU 进程间 1 MiB 管道通过 |
| BusyBox Shell | 后台子任务 PID 不同，父变量不受影响，wait 收到 41。逆序等待两个任务分别得到 34 和 12。启动独立 scanelf 和 Shell `exec` 均成功，`SIGUSR1` 处理通过 |
| Debian 12 glibc 2.36 | pigz 2.6 以 `-p 2 -n -c` 压缩 1,048,576 字节，宿主 Python 解压后逐字节相同。未测实际并行度 |
| 兼容边界 | 拒绝错误架构和普通文本，缺少加载器时按预期报错。`uname -sm` 返回 `HarmonyOS aarch64`，保留此行为 |
| 直接执行 ELF | 静态 BusyBox 固定地址映射冲突，退出 127。musl BusyBox 提示 `getspnam_r` 缺失，退出 127。glibc Hello 找不到解释器并发生段错误，退出 139。主应用仍可用 |

显式 QEMU 启动共 **60 次，全部成功**。下表是 Bash 发起到 IEC 回收命令的端到端耗时，不能据此推断持续计算性能。

| 样例 | 次数 | P50（ms） | P95（ms） |
| --- | ---: | ---: | ---: |
| 原生 Toybox true | 10 | 121.49 | 未记录 |
| 极简静态 ELF | 30 | 152.70 | 199.25 |
| 静态 BusyBox | 10 | 192.12 | 206.41 |
| musl BusyBox | 10 | 143.55 | 185.13 |
| glibc Hello | 10 | 199.72 | 249.60 |

这些样例验证了可观察行为。完整 POSIX execve 语义、完整 Alpine 用户空间和 GCC、Make、Rust 工具链均未验收。

## 2026-12-19 · ARM64 默认内置 QEMU，修复直接执行分派

- 旧版在同架构、能 fork、JIT 探测值大于零时可能先选 `kLoader`。日志与该路径一致。x86_64 宿主上的 ARM64 样例天然走异构路径，原回归未覆盖。现保留脚本、启动器及 sidecar 检查，ARM64 鸿蒙上的普通 AArch64 ELF 直接走 `SpawnQemu`。未修改客户 `uname`。
- 在全新 Ubuntu 24.04 Docker 中只读挂载 SDK，校验源码后断网构建。IEC 原生宿主 137 项通过，含同架构的 exec 与 JIT 组合。文件系统 shim 15 项中跳过 1 项，无失败。基础会话 31 项、含 QEMU 会话 48 项全部通过。[smoke.sh](../tests/linux-user/smoke.sh) 经实际 IEC shim 测试静态、musl 和 glibc、缺库目录报错及后续命令。
- 新增 `linuxuser` 阶段，实测预编译输入通过校验并使旧同步、打包标记失效。ARM64 缺库、错误架构、缺任一有效入口均在改写输出前终止，x86_64 部分打包清除旧库。独立 ARM64 打包生成 71 个命令，与当前清单的命令列表相同，269 项资产审计通过。复用与应用一致的字体和图像扩展后，五份归档逐字节一致，`wasm-bridge.tar.zst` 解压后相同，压缩字节不同导致临时清单版本不同。未从头重跑全部 21 个阶段。
- Windows Hvigor 干净构建和签名通过。与修复前的 0.2.3.2 HAP 逐项核对，原生库中仅 `libiec_server.so` 有变化，同时更新了内置导航、Linux 技能、许可声明及其 ArkTS 文件清单。新服务 SHA-256 为 `c78dee3d5ebb1819a40dde8ea7f39b29fda87a7bddd1bbb704ce9da2286c1dc2`。本轮复编的 QEMU 字节与原库有差异，仅用作验证。交付包沿用真机测试的 QEMU（SHA-256 `71734bc2156c0bc0583190729a3ad1fc0cea65d3135b90edc0eb4cd803f53117`）、原 NCP、上版终端库和六份运行时归档。SDK 验签、调试 Profile、资源及两种 HAP 的发布审计通过。
- WSL 宿主回归 468 项通过，4 项因没有宿主版图像扩展跳过。两组 fetch 测试、SBOM 测试和清单校验通过。实际随包 DSH 发现 5 个内置技能，可读取 Linux 技能。启动器检查覆盖缺失、同名命令遮蔽和命中内置命令三种情况。
- 后续[真机复测](#linux-user-device)确认三个直接执行样例均通过。更新前后清单版本一致，应用需要加载新服务库后再验证。

## 2026-12-19 · 0.2.3.2 内置 Linux 技能，真机未验收

- 在临时 `harness-home` 中运行实际 ArkTS 安装逻辑，模拟鸿蒙文件和资源接口。验证内置导航和 [pocket-harness-linux](../entry/src/main/resources/rawfile/agents/skills/pocket-harness-linux/SKILL.md) 的首次同步、更新、内容相同不重写，以及保留同名用户技能。WSL 使用随包 DSH 的 `FileSystemSkillProvider` 列出 5 个内置技能，成功读取 Linux 技能，来源为 `user-dsh`，允许模型调用。
- 在临时 Shell 环境验证技能中的检查命令。缺少内置启动器或 PATH 优先命中同名外部程序时检查失败，命中内置路径时成功。标准和聊天预设的工具及技能隔离测试通过。WSL 宿主测试 467 项通过、4 项缺少宿主机版图像扩展而跳过，两组 fetch 测试通过。
- Windows 重新构建和签名。签名与未签名 HAP 均含技能正文和导航，ArkTS 字节码包含技能名。与加入技能前的包相比，267 个原生库和运行时归档的 SHA-256 全部不变。SDK 验签、Profile 校验、清单校验及资产审计通过。未连接真机，未验收设备上模型自主选用技能和运行程序。

## 2026-12-19 · 0.2.3.2 沿用上版终端库，真机未验收

- 核验 v0.2.3.1 的 GitHub Release 资产摘要后，取 ARM64 原生库 ZIP 内的 `libdsh_terminal.so` 作为 HAR 预编译输入，沿用下文 Docker 构建的 QEMU、IEC 服务和 NCP 加载器。重新打包和签名时未编译原生库。签名和未签名 HAP 内的终端库均为 1,122,184 字节，SHA-256 为 `f8a8322f94f530b143e462bcb5f73a11521a9237ccf39285e54091fd2f1b9f51`，与 v0.2.3.1 HAP 完全一致。
- 与替换前的 0.2.3.2 包逐项比较，仅终端库内容变化。与 v0.2.3.1 分别对比 HAP 内原生库和打包前的 ZIP 对应文件，两次结果均为新增 `libqemu-aarch64.so`，更新 `libiec_server.so`、`libncploader.so`，其余 264 个库相同。SDK 验签、Profile 校验和两个包的资产审计通过。hdc 未检测到设备。

## 2026-12-19 · 0.2.3.2 工作区迁移与隔离构建，真机未验收

- 以 `feat/qemu-linux-user` 的 `b97e4cf` 为基线，迁入 IEC、QEMU 11.2.0 TCI、打包脚本和测试。当时 ARM64 调试构建启用 `linux`，共 71 个命令。按 6 份运行时归档校验清单，版本为 `0.3.0-rc.2-aab5644921e1`。该轮的打包开关现已移除。
- 全新 Ubuntu 24.04 Docker 只读挂载 OHOS SDK，校验 QEMU 和依赖源码后断网编译。使用已有的 libghostty-vt 静态库和头文件，在容器中构建 `libqemu-aarch64.so`、`libiec_server.so`、`libncploader.so`、`libdsh_terminal.so`。本次 QEMU 为 6,636,576 字节，与上次构建的二进制有差异。动态依赖仍为 libz.so 和 libc.so，仅导出 `qemu_entry` 和 `iec_linux_main`。
- 容器内静态 hello 退出 37，musl 和 glibc 动态程序通过。启用 QEMU 的 IEC 会话 48 项、基础会话 31 项、IEC 原生宿主 130 项全部通过。fs shim 共 15 项，跳过 1 项，无失败。Windows 宿主测试有 1 项因创建符号链接返回 EPERM，WSL 对同一份源码和引擎归档复测 465 项通过、4 项因缺少宿主机版 harmony_image.node 跳过。两组 fetch 测试通过。
- 首次隔离构建时，QEMU 放入 entry 命令库目录。打包期间将另外三个库与 SDK 的 libc++_shared.so 作为 HAR 预编译库，临时移除 HAR 的 externalNativeOptions，Windows Hvigor clean 构建 ArkTS 和签名，随后恢复 HAR 配置。当时两个 HAP 中四个库的 SHA-256 均与容器产物一致。应用元数据、BuildProfile 和 ArkTS 字节码均为 `0.2.3.2`（versionCode 27），签名包与未签名包的 406 个共有条目大小和 CRC 一致。SDK 验签和 Profile 校验通过，与上轮调试签名身份相同。
- WSL 发布资产审计通过，工程检查 269 项，签名包检查 282/407 项，未签名包检查 282/406 项。hdc 未检测到设备，仍需在普通调试签名的真机上覆盖安装，解压示例后执行 [smoke.sh](../tests/linux-user/smoke.sh) 并检查 NCP、受限调用及任务取消。

## 2026-12-19 · 0.2.3.2 Windows 调试签名构建，真机未验收

- 在独立的 Windows 工作副本中构建 QEMU 分支。复用已有原生依赖、终端静态库和运行时归档，加入隔离 Docker 编译的 `libqemu-aarch64.so`。当时启用 `linux` 后的实际运行时版本为 `0.3.0-rc.2-aab5644921e1`，清单含 71 个命令。严格清单校验通过。
- Windows DevEco Studio 的 Hvigor clean 和 assembleHap 成功，重新编译 ArkTS 和 HAR 的原生目标。SDK 解包核对 `module.json`、`pack.info` 与生成的 BuildProfile 均为 `0.2.3.2`（versionCode 27）。`ets/modules.abc` 包含新版本，未发现旧版本字符串。包内只有一份 QEMU 库，SHA-256 与 Docker 产物相同，含 `qemu_entry` 和 `iec_linux_main`。
- 未签名调试 HAP 为 337,396,712 字节，签名调试 HAP 为 338,126,376 字节。鸿蒙 SDK 的 verify-app 和 verify-profile 均通过。签名证书链和调试 Profile 与本地上版签名包一致，包名为 `com.snoworwind.phoh`。未签名包内 406 项的大小和 CRC 与签名包对应项一致。打包副本 269 项、未签名包 282/406 项、签名包 282/407 项的发布资产审计均无问题。
- 以此次 Windows 构建为准。下方版本元数据更新记录仅描述早期临时包。hdc 没有连接设备，未做覆盖安装和真机运行验收。

## 2026-12-19 · 0.2.3.2 版本更新，真机未验收

- 应用版本从 `0.2.3.1`（versionCode 26）升至 `0.2.3.2`（versionCode 27）。中英文 README 已同步。引擎版本和运行时清单不变。
- 对下文的未签名 IEC 调试 HAP 使用鸿蒙 SDK 的 `versionNormalize`，解包确认 `module.json` 和 `pack.info` 都是新版本。逐项比较 406 个条目，只有这两份元数据中的版本字段改变。ArkTS 字节码和原生库沿用上版，未执行 Hvigor clean 全量构建，编译时生成的 BuildProfile 仍保留旧版本字符串。
- 宿主测试 465 通过、4 跳过，两个 fetch 测试集和运行时清单校验通过。打包副本 269 项、HAP 282/406 条目审计均无问题。未签名安装或真机验收。

## 2026-12-19 · IEC 原生 QEMU 路由和 SIGSYS 兼容，真机未验收

- 核对 [IEC 上游 SpawnQemu](https://github.com/panedioic/iec/blob/7b843cc680e0c735ef1ba4b4e61de42f2369e0d7/exec/exec_qemu.cpp) 的库名、入口和 `-0` 参数。沿用本分支的 ResolveKind 优先级。直接执行 AArch64 ELF 和显式 linux 命令共用 `libqemu-aarch64.so`，只导出 `qemu_entry` 与 `iec_linux_main`。环境变量 `IEC_LINUX_ROOT` 指定客户库目录，显式 `--root` 优先。见[用法与限制](LINUX-USER-MVP.md)。
- 参考[上游处理](https://github.com/panedioic/iec/blob/7b843cc680e0c735ef1ba4b4e61de42f2369e0d7/exec/exec_loader.cpp#L116-L167)，fork 子进程在 QEMU、SO、ELF 加载前安装处理器。NCP 仅在 linux 入口安装。宿主 seccomp TRAP 在返回寄存器中明确写入 -ENOSYS，普通 SIGSYS 保留信号语义。QEMU 接管信号后继续区分两者。默认静默，`IEC_SIGSYS_TRACE=1` 输出宿主调用号。
- [宿主测试库](../tests/linux-user/sigsys-probe.c) 在构造阶段只对当前测试子进程的 getpgid 增加 seccomp TRAP。[客户程序](../tests/linux-user/sigsys.c) 自发 SIGSYS 能到达客户处理器。自定义处理、忽略、屏蔽客户 SIGSYS 三种情况下，受限宿主调用均返回 ENOSYS。跟踪模式只记录 4 次受限调用，静默模式 stderr 为空。此测试在 Linux x86_64 宿主运行，未验证设备内核信号现场。
- 实际 IEC 服务会话 48 项全部通过，另连续复测三轮。覆盖直接静态 ELF、musl 和 glibc PIE、原始 argv[0]、含空格参数、缺失库目录、线程和派生后再次执行。通过 IEC exec shim 从 shell 运行 [smoke.sh](../tests/linux-user/smoke.sh)，两种入口均成功。未启用实验样例的基础会话 31 项通过。非 root 用户运行 IEC 原生宿主 130 项无失败，fs shim 15 项无失败，其中 1 项无法构造无硬链接文件系统而跳过。Node 测试 465 通过、4 跳过，两组 fetch 测试通过。
- 最终脚本从全新 Ubuntu 24.04 Docker 只读挂载 SDK、校验上游源码并断网编译。ARM64 的 `libqemu-aarch64.so` 为 6,637,040 字节，仅依赖 libz.so 和 libc.so。独立编译 HAR 的 `libiec_server.so` 为 557,368 字节，`libncploader.so` 为 55,352 字节。三个库的强导入符号均可在 SDK 和随包 libc++ 中找到。
- 当时的默认配置有 70 个命令，加入 QEMU 后有 71 个命令。缺库、单入口旧库、x86_64 和非法开关值均被拒绝。两种配置的打包审计分别为 268 和 269 项，均无问题。
- 用下文 v0.2.3.1 官方调试基线增量生成未签名 ARM64 HAP，337,273,039 字节。更新了上述三个库和按实际归档同步的清单（`0.3.0-rc.2-aab5644921e1`），核对其余条目内容与基线一致。HAP 审计 282/406 条目无问题。SDK 解包后核对三个库 SHA-256 与编译结果一致。未做 Hvigor clean 全量构建。hdc 未连接设备，尚未签名安装。真机还需验收无 JIT 条件下的自动分派、NCP、受限调用、任务取消和性能。

## 2026-12-19 · Linux User 线程与子进程，真机未验收

- [多线程和多进程用法](LINUX-USER-MVP.md#线程与子进程)。QEMU 11.2.0 TCI 恢复 Linux User 的 clone 和同步 fork 路径。客户 execve 及支持的 execveat 只经 IEC 启动原运行时的 linux 命令。仍阻止 GLib 辅助代码直接启动宿主程序，未修改 IEC 通用路由。
- [workers.c](../tests/linux-user/workers.c) 在 musl 及 glibc 下用四个线程验证屏障、互斥锁、线程局部存储、4,000 次计数、线程存活时 fork、父子地址空间独立以及 waitpid。两套 libc 分别重复 30 次均通过。IEC 路径另测管道、带空格参数、指定 argv[0]、自定义环境、子进程再次执行自身并返回 42，以及用 posix_spawn 启动静态 hello 并回收退出码 37。并行运行八组均成功，标准错误为空。
- 宿主会话测试 39 项，连续五轮无失败。超时用例中子程序试图用 envp 改写 IEC_JOB 和 IEC_SYSROOT，测试检查原任务关联、父进程超时和嵌套进程 PID 消失。独立宿主测试客户端无服务端任务终止权限，日志显示走了现有进程组信号回退。设备端任务取消、信号和后台进程清理仍需真机验证。
- 单独的 glibc 测试确认其他线程存活时直接 execve 返回 EBUSY，先 fork 的子进程可以 execve。普通非 ELF 文件返回 ENOEXEC。AT_FDCWD、flags=0 的 execveat 成功。clone3 仍返回 ENOSYS，使用 libc 的 clone 回退。跨 exec 的 PID 与完整文件描述符语义不作保证。
- IEC 原生宿主 130 项、fs shim 15 项各跳过 1 项，均无失败。Node 回归 465 通过、4 跳过，两组 fetch 测试通过。未增加进程数量、内存或网络限制。
- 最终版本在全新 Ubuntu 24.04 Docker 只读挂载 SDK，完成依赖准备后断网编译，IEC 会话 39 项全部通过。ARM64 库去符号后 6,636,064 字节，依赖 libc.so 和 libz.so，仅导出 iec_linux_main。允许导入 fork、pthread_create，不导入宿主 exec、posix_spawn 或 system。沿用下文 v0.2.3.1 官方基线增量生成未签名调试 HAP，337,283,746 字节。审计打包副本 269 项和 HAP 282/406 项均无问题。SDK 解包后库摘要一致。未做 Hvigor clean 全量构建，未连接真机，尚未验收鸿蒙线程、派生及跨进程通信。

## 2026-12-19 · Linux User 动态链接扩展，真机未验收

- [动态链接用法](LINUX-USER-MVP.md#动态链接)。在全新 Ubuntu 24.04 Docker 容器断网编译，保留 QEMU 11.2.0 TCI 以及静态 hello。客户运行库由 `--root DIR` 提供，不随应用预装。
- 通过 [动态样例](../tests/linux-user/dynamic.c) 实测 musl 1.2.5 和 glibc 2.39 两套 ARM64 加载器，分别运行 PIE 和非 PIE。四种组合都正确解析 DT_NEEDED，执行 dlopen、dlsym 和 dlclose，保留带空格的参数并退出 37。错误架构、缺失或越界加载器、未指定根目录和不支持的 PT_INTERP 被拒绝。缺失 libguest_answer.so 时两套加载器均报告库名并退出 127。
- 宿主 IEC 会话 35 项全部通过，含两种 libc 的动态 PIE 和连续 31 次静态 hello。Node 回归 465 通过、4 跳过。OHOS ARM64 共享库去符号后 6,623,920 字节，仅导出 iec_linux_main，依赖 libc.so 和 libz.so。
- 按下节同一官方基线增量生成未签名调试 HAP，清单仍为 `0.3.0-rc.2-70aed4f43117`。包大小 337,278,198 字节。打包副本 269 项及 HAP 282/406 条目审计均无问题。SDK 解包后库 SHA-256 与容器产物相同。未做 Hvigor clean 全量构建。设备未连接，尚未签名安装和真机验收。将示例归档解压至应用工作目录后可运行 `sh smoke.sh`，依次验证静态、动态 PIE、动态非 PIE 及再次静态启动。

## 2026-12-19 · Linux User + TCI 交叉编译通过，真机未验收

- 按 [最小方案](LINUX-USER-MVP.md) 在 WSL Ubuntu 26.04.1 x86_64 构建官方 QEMU 11.2.0，未打补丁。GCC 和 aarch64-linux-gnu-gcc 均为 15.2.0，Meson 1.10.1、Ninja 1.13.2、GLib 2.88.0、libffi 3.5.2。配置摘要为 TCI，生成头包含 CONFIG_TCG_INTERPRETER，目标仅 aarch64-linux-user。
- [hello.S](../tests/linux-user/hello.S) 生成 ELF64 小端 AArch64 EXEC，无 INTERP 或 DYNAMIC 段。首次及随后连续 30 次均输出六字节 `hello\n` 并退出 37。仅验证宿主解释执行。
- 后续完整流程在全新 Ubuntu 24.04 x86_64 Docker 中重跑，SDK 只读挂载，获取源码后断网。OHOS Clang 15.0.4，Meson 1.12.0，目标 aarch64-linux-ohos。自行交叉编译 PIC 静态 GLib 2.80.5、PCRE2 10.44、libffi 3.4.6、proxy-libintl 0.4，解决最初找不到目标 GLib 的问题。
- [入口测试](../native/iec/scripts/optional/linuxuser/test.sh)通过。宿主共享库拒绝非 ELF、动态 ELF、错误架构、缺失文件和控制选项。自编译的 [denied.S](../tests/linux-user/denied.S) 检查 execve、execveat、clone 和 clone3 均返回 ENOSYS。无执行位的 hello 在不合法的 QEMU_CPU 下仍能运行。实际 IEC 宿主服务使用 #IECSOv2，先拒绝缺失文件，再连续 31 次从指定 cwd 启动 hello，stdout 和退出码正确，stderr 为空。会话测试 33 项全部通过。
- OHOS liblinuxuser.so 去符号后 6,620,936 字节，AArch64 DYN，仅导出 iec_linux_main，依赖 libc.so、libz.so。无 INTERP、TEXTREL、可写可执行段和直接启动进程的动态导入。未测设备运行时映射和系统调用。
- 在独立打包副本中使用本机既有基础依赖及校验过的 v0.2.3.1 调试包资源。当时比较的两种配置分别有 70 和 71 个命令，仅相差 linux 和对应库。两组发布审计分别检查 268、269 项，均为 0 问题。启用后清单校验通过。缺库时即使 --partial 也失败，x86_64 拒绝启用。WSL Node 回归 465 通过、4 跳过，fetch 和重定向测试通过。Docker IEC 原生测试 130 项、fs shim 15 项各跳过 1 项，均无失败。
- 本地实验 HAP 基于 [v0.2.3.1 官方未签名调试包](https://github.com/snoworwind/pocket-harness-ohos/releases/tag/v0.2.3.1)（SHA-256 `164e188869aafb844fc456aaee3f157e3bf2d99351c20581686417587b391e12`）增量重打包。复用原有归档，按实际字节同步清单至 `0.3.0-rc.2-70aed4f43117`，仅替换清单并新增库，其余条目内容逐项一致。包增加 1,728,858 字节。SDK 解包后库摘要一致，HAP 审计检查 282/406 项，0 问题。未做完整 Hvigor clean 构建。未连接设备，未签名、未安装，未测真机 hello、BusyBox、性能或回归。仅限自有样例，分发前需另做许可及对应源码审查。

## 2026-12-19 · ARM64 真机回归及修复确认

**修复版 `ef060d1eaedc` 已通过真机复测。** 用户确认本轮 Git 默认本地传输、`wheel.util` 旧接口和精简环境下的 Node 启动问题已解决。下列 510 项统计来自修复前的报告，本次未重新统计。

用户提供的 ARM64 真机报告对应 `3e76b2b8aac0`。首次解包、启动、旧会话、归档往返、HTTPS 公开仓库读取、npm/pnpm、DSH MCP 探测和本地插件安装卸载通过。固定 Python 510 项基线为 485 通过、13 未通过、10 项其他平台、2 项预期移除（同一个 orjson 包）。新增失败为 `wheel.util`，新版 wheel CLI 正常。其余 12 项是此前的 9 个标准库缺项及 inflect、pkg_resources、typeguard。Git 默认本地传输失败，指定子命令并禁用硬链接后通过。精简环境直接启动 Node 需显式 jitless。

[PR #63](https://github.com/snoworwind/pocket-harness-ohos/pull/63) 补齐了 `git-upload-pack` 和 `git-receive-pack` 启动器。硬链接失败时，Git 可以自行回退到复制。Node 系列启动器在精简环境未指定模式时默认启用 `--jitless`。`wheel.util` 复用 wheel 0.48.0 中 `wheel.wheelfile` 的编解码实现。

- 全新隔离 Docker 中交叉编译 IEC 服务，IEC 宿主两组检查各跳过 1 项、无失败。容器内用系统 Git 和随包 wheel 完成离线往返。JS 宿主 465 通过、4 跳过。HAP 已验签。
- 后续回归可在应用终端执行 `sh tests/runtime-local-transfer.sh` 和 `python tests/python-native-extensions.py`。另外用原报告的精简环境启动 Node，验证 MCP 工具发现、调用和关闭。宿主测试不覆盖设备的硬链接限制或 V8 启动。
- 未验证私库 HTTPS 写入、远程 SFTP、手机选图上传及交互终端 UI。上版公开 HTTPS 读取和模拟 SFTP 不能替代这些用例。

## 2026-12-19 · ARM64 依赖安全更新（真机回归见上）

运行时 `0.3.0-rc.2-3e76b2b8aac0`。在新建的隔离 Ubuntu 24.04 Docker 容器中交叉编译，更新 17 个原生库和引擎内的图片插件。复用未改动的 Node、LibreOffice 和 HAR 等产物。因没有可用的修复发行版，移除 `orjson`，此前依赖它的脚本需改用 `json` 或 `msgspec.json`，接口和返回类型有差别。下方旧版 64 个预装包的真机结论不适用于本次构建。

同一 Grype 数据库（2026-12-18 06:20 UTC）对比两份 HAP 的 SBOM，共 346 → 28 条匹配。Critical 19 → 0、High 165 → 4、Medium 130 → 18、Low 30 → 4、Negligible 2 → 2。保留原始扫描结果，未设置忽略规则。

| 剩余匹配 | 核对结果 |
| --- | --- |
| OpenSSH 8 条 | 只打包上游 10.6p2 的 sftp 客户端，ssh/scp 由 Dropbear 提供。3 条高危分别涉及旧 RHEL 包、发行版 GSSAPI 补丁及服务端认证（CVE-2008-3844、CVE-2026-3497、CVE-2023-51767）。 |
| libxslt 2 条 | [CVE-2025-7425](https://www.cve.org/CVERecord?id=CVE-2025-7425) 的 GNOME 记录给出 libxml2 受影响版本低于 2.15.2，本次静态链接 2.15.4。CVE-2025-10911 已应用 MR 77。 |
| libxml2 4 条 | 关闭 XML Reader，隐藏静态库符号并裁剪未引用的函数。另有 CVE-2026-137082 需要在同一上下文切换 SAX1 选项，未见 lxml 暴露该切换。仍需跟踪上游修复。 |
| CPython 14 条 | 版本仍为 3.12.16，已回移上游对邮件命令、TLS、HTTP、Cookie、归档 CLI、socket 和 Base64 等的改动。Base64 自定义字母表沿用上游兼容警告，严格校验需由调用方按格式检查。另含 Windows 专属路径处理和有争议的 pkgutil 文档项。 |

WSL 限制为两个 CPU 后宿主测试 464 通过、4 跳过、0 失败。并行执行时曾发生挂载盘读取 ENOMEM。fetch、重定向、IEC 宿主测试、SBOM 测试、敏感信息检查、运行时清单、HAP 签名、来源与发布审计通过。重放 JS 更新后离线验证了 npm pack、install、diff 和 pnpm add，并加载 MCP 模块。容器内显式使用归档自带 wheel 离线安装 pip 26.3.1，随包 site-packages 的 pip check 通过。设备端 Python、网络命令及插件安装的实测范围见上方 ARM64 真机回归记录。

## 2026-12-19 · setuptools 安全更新（未真机验收）

运行时 `0.3.0-rc.2-a4e2a91c8196` 与构建环境共用 [setuptools 版本锁定](../native/iec/scripts/optional/python-ohos/build-requirements.txt)。在全新 Python 3.12 Linux 容器内安装构建依赖，导入构建工具并核对版本为 84.2.1。使用 HAP 归档中的 site-packages 验证了 setuptools 导入、`pip check` 和离线 wheel 安装。另在容器中新建 venv 并离线安装同版 wheel，依赖检查通过。模拟混入旧版元数据或 `setuptools/package_index.py` 时打包检查均拒绝通过。

此次复用已有原生库，未重新交叉编译。下方 510 项真机记录对应更新前的运行时。

<a id="python-0231"></a>

## 2026-12-19 · 0.2.3.1 Python 归档修复（ARM64 真机复测通过）

真机已确认加载运行时 `0.3.0-rc.2-a9b5afe046ec`。64 个预装第三方包的代表性功能测试全部通过，122 个额外内置原生模块全部导入成功，`pip check` 未发现依赖冲突。

| 检测记录 | 修复前 | 修复后 |
| --- | ---: | ---: |
| 总数 | 510 | 510 |
| 通过 | 487 | 491 |
| 未通过 | 13 | 9 |
| Windows 或 macOS 专属，排除 | 10 | 10 |
| 适用项目通过率 | 487/500（97.4%） | 491/500（98.2%） |

统计单位为检查记录，同一个包可以有多项检查。以下四个入口恢复可用，另行验证的 `from numpy import *` 也已通过，通配符导入不单独计入 510 项。

| 修复入口 | 真机复测内容 |
| --- | --- |
| `numpy.testing` | 数值断言通过 |
| `matplotlib.pylab` | 绘图并生成 PNG |
| `pylab` | 绘图并生成 PNG |
| `lib2to3` | 将 Python 2 语法转换为 Python 3 语法 |

剩余 9 项均为标准库模块。以下结果不涉及第三方包的完整上游测试套件，也未覆盖外网连接、TLS 握手或在线安装。

| 不可用的模块 | 实际影响与已验证的替代方式 |
| --- | --- |
| `_dbm`、`_gdbm` | `dbm.dumb` 可读写新建数据库。已有原生后端数据库的兼容性未验证。 |
| `_uuid` | `uuid.uuid4()` 仍可正常生成 UUID。 |
| `_tkinter`、`tkinter`、`turtle`、`idlelib` | 无法使用 Tk 窗口、海龟绘图或 IDLE。可用 Matplotlib 的 Agg 后端生成静态图片。 |
| `nis`、`spwd` | 无法通过这两个接口访问 Unix NIS 服务和影子密码数据库。 |

### 修复与构建验证

修复前的真机报告记录了 64 个预装包的代表性操作通过、122 个额外内置模块导入成功，`pip check` 未发现依赖冲突。`numpy.testing`、`matplotlib.pylab` 和 `pylab` 因缺少 `numpy._core.tests._natype` 无法导入，`lib2to3` 也被裁掉。

归档已保留 NumPy 的运行时辅助文件及 Python 3.12 的 `lib2to3` 和语法文件。在隔离的 Python 3.12 Linux 容器中使用预编译 wheel 和修复归档中的文件，通过了[导入、数组断言和代码转换检查](../tests/python-native-extensions.py)。新旧 HAP 解压后仅 Python 归档和运行时清单不同。两份新 HAP 均通过发布审计，调试签名验证通过。

## 2026-12-19 · 0.2.3.1 会话回车行为（未真机验收）

会话输入框默认回车换行。「设置 → 通用设置 → 交互与快捷键 → 回车发送」使用会话配置字段 `ui-conversation.sendOnEnter`。在打包副本上应用[补丁](../scripts/engine-patch/composer-enter.mjs)两次，确认结果一致。核对引擎清单的 18,274 个文件，只有会话插件的 `lib/index.js` 和 `lib/client.js` 改变。

[宿主回归](../tests/composer-enter.cjs)调用随包客户端的按键处理、换行、点击发送和设置回调，检查默认值、即时切换、Shift+Enter、输入法合成、菜单选择、长按、繁忙时排队或插话及快捷键提示。WSL 项目测试 463 项通过、5 项跳过。复用 ARM64 原生库重新打包，签名及未签名 HAP 均通过发布资产审计。真机还需确认软键盘、中文选词、切换会话和重启后的偏好恢复。

## 2026-12-19 · Python 网络、认证和 Pandas（ARM64，未真机验收）

本轮在全新隔离、编译时禁网的 Ubuntu 24.04 Docker 容器内加入 13 个含原生扩展的包。Pandas 占 45 个模块，网络、认证、文件监听等占 16 个。连同上一轮的 49 个模块，110 个模块的注册和归档一致性检查通过。`libpython.so` 的外部强符号可由 SDK 的 `libc.so` 和 `libc++_shared.so` 提供。清单校验及 268 项发布资产审计通过。

[离线测试](../tests/python-native-extensions.py) 在 QEMU ARM64 上通过，覆盖 aiohttp 本地 HTTP 请求、httptools 请求解析、WebSocket 掩码、bcrypt 校验、PyNaCl 签名、watchfiles 轮询、Pandas 分组统计、滚动窗口、日期解析和 Excel 读写。旧模块回归通过。与上一轮相同，静态测试程序只在首次导入 ctypes 时模拟 `dlopen(None)`。真机 IEC 加载、系统文件事件和外网访问未验收。

WSL 项目测试通过 454 项，跳过 12 项。Windows 通过 396 项，跳过 69 项，浏览器插件的符号链接用例受 `EPERM` 限制失败，在 WSL 通过。IEC 宿主测试无失败，跳过 2 项。

`libpython.so` 增至 57.74 MB，压缩后的 `python-stdlib.tar` 增至 15.54 MB。按上一份本地未签名 HAP 的压缩方式估算，本轮新增约 6.95 MB，两轮合计约 23.12 MB。本轮未重新构建 HAP。

## 2026-12-19 · Python 原生扩展（ARM64，未真机验收）

全新隔离的 Ubuntu 24.04 Docker 容器内完成 OHOS ARM64 交叉编译。打包脚本核对了 `libpython.so` 中 49 个新增模块的静态注册和对应的 Python 文件。外部强符号均可由 SDK 的 `libc.so` 和 `libc++_shared.so` 提供。归档保留 venv 兼容链接和 `lib-dynload`，未打入独立扩展共享库。运行时清单校验和发布资产审计通过（268 项，0 问题）。

用同一批目标文件链接静态测试程序，在 QEMU ARM64 上运行 [离线测试](../tests/python-native-extensions.py)，覆盖 21 个库，包括 NumPy 线性求解、FFT、Matplotlib Agg 输出 PNG、Fernet 加解密和 tiktoken 自定义词表。已有的 lxml、Pillow、openpyxl 等模块回归通过。静态程序缺少动态加载器，测试在首次导入 ctypes 时模拟了 `dlopen(None)`，随后恢复原函数。随包代码未加此处理。仍需在真机上验证 IEC 加载、终端执行、venv 和预设词表下载。

`libpython.so` 从 21.46 MB 增至 48.53 MB，压缩后的 `python-stdlib.tar` 从 7.42 MB 增至 13.34 MB。按上次本地未签名 HAP 的条目压缩方式，连同声明和内置说明，预计安装包增加约 16.2 MB。本轮未重新构建 HAP。

<a id="v0-2-3-0"></a>

## 2026-12-18 · 0.2.3.0（25）Wasm 综合测试（真机 Agent 报告）

**报告中的实测项目均符合预期。** 用户提供的真机 Agent 报告确认，ARM64 设备可以直接将 C17、C++20 和 WAT 源码编译成 Wasm 并运行，也能从 Python 和 Node.js 调用模块。组件仅验证了基本调用，**未实测 TCP 连接**。

环境为 WAMR 2.4.6 解释器、wasm32、WASI Preview 1，单模块线性内存上限 256 MiB。测试没有额外安装 SDK 或依赖，未改系统配置，临时文件已清理。报告未列出设备型号、系统版本和 API 级别。

### 真机已验证

| 范围 | 操作与结果 |
| --- | --- |
| 数值与控制流 | `i32` 加法 `19 + 23 = 42`，`i64` 精确返回 `9007199254740993`，`f32` 开平方 `√2.25 = 1.5`，`f64` 乘法 `1.125 × 2 = 2.25`。可一次返回三个值；全局变量初始化和读取、start 段自动执行、函数表访问均正常，间接调用返回 `42`。 |
| 线性内存 | 读写正确，从 64 KiB 扩容至 128 KiB；`memory.copy` 和 `memory.fill` 的结果正确。 |
| [SIMD、线程和链接](WASM-PROPOSALS.md) | 128 位 SIMD 运算返回 `42`。工作线程写共享内存、主线程读取，原子加载、存储、等待和唤醒均正常；线程用例连续运行 10 次通过。还成功调用了另一模块导出的函数。 |
| WASI Preview 1 | 现场编译的 C17 程序验证了命令行参数（含中文 UTF-8）、显式环境变量与宿主环境隔离、标准输入/输出/错误、系统时间、随机数、目录映射及文件读取、创建、写入。输出含 `WASI OK`、`files-ok` 和 `stderr OK`。 |
| [离线编译](WASM-CC.md) | `wasm-cc` 编译 C17；`wasm-c++` 编译并链接多个 C++20 源文件，使用 `std::vector` 和 `std::accumulate`，运行输出 `cpp 42`。 |
| [二进制工具](WASM-TOOLS.md) | 用 `wat2wasm`、`wasm2wat` 双向转换，`wasm-validate` 验证，`wasm-objdump` 反汇编，`wasm-strip` 去除调试信息，`wasm-opt` 优化，`wasm --inspect` 检查模块结构。 |
| [Python](WASM-PYTHON.md) | 从文件和二进制数据加载模块，连续调用 1000 次，验证内存读写、Python 回调及越界异常。输出 `python bounds ok`、`python OK`。 |
| [Node.js](WASM-NODE.md) | 用 `IEC_WASM_NODE=1 node app.js` 按命令启用兼容层。同步实例化、异步编译与实例化、JS 回调、内存扩容和 BigInt 均通过。输出 `2.4.6`、`node sync ok`、`node async bigint OK`。 |
| [组件](WASM-COMPONENT.md) | `wasm-component` 成功识别、加载和调用测试组件。未逐项验证 WASI 0.2 接口。 |

### 主动触发的错误（符合预期）

- **加载与诊断**：拒绝非法模块和缺少外部导入的程序；越界访问触发 trap，调用栈能定位错误。
- **资源限制**：超出内存上限时 `memory.grow` 返回 `-1`；设置 50 ms 超时后无限循环被终止。指令预算耗尽、输出超限也会终止执行。
- **文件授权**：只读映射拒绝写入，未授权目录拒绝访问。

### 已修复的警告与未验收项

- 原真机包调用编译器时出现 `Could not find platform dependent libraries <exec_prefix>`，但编译、链接和运行成功。修正标准库打包布局后，真机复测确认警告消失，见[原因和复测命令](WASM-CC.md#exec-prefix)。
- 未进行[真实 TCP 连接](WASM-NET.md)、完整官方规范测试、长时间压力或极限内存测试。连续 10 次线程测试不代表 10 个并发线程；最多 8 个工作线程是配置上限。第三方库的宿主测试不能代替真机兼容性验证。
- 解释器支持固定宽度 SIMD，不支持 Relaxed SIMD。Node 桥不提供 SIMD 或线程。组件仍限实验性同步子集；设备上的 C/C++ 工具链不支持 C++ 异常或原生动态链接。

### 隔离 Python 的 `exec_prefix` 警告（真机复测通过）

用户提供的真机 Agent 报告确认，覆盖安装后运行时已从 `0.3.0-rc.2-6d3526b466a9` 切换至 `0.3.0-rc.2-aede25e5e44f`。应用仍为 `0.2.3.0`（25），Clang 仍为 `21.1.4-3`。以下七项均通过，**全程标准错误为空**，测试临时文件已清理。

| 真机复测 | 结果 |
| --- | --- |
| `wasm-cc --version`、`wasm-c++ --version`、`wasm-cc --help` | 版本和帮助信息正常，不再出现警告 |
| C17 编译及运行 | 编译成功，程序输出 `C OK` |
| C++20 编译及运行 | 编译成功，程序输出 `C++ OK` |

**宿主对照与构建检查**：

- 在独立 Linux 容器中，使用 CPython 3.12 和应用随包标准库，在不含宿主 `/usr` 标准库的临时根目录执行 `python3 -I`。原归档复现相同警告，`sys.prefix` 为 `/runtime` 而 `sys.exec_prefix` 回退到 `/usr`。对照归档只增加空的 `python/lib/python3.12/lib-dynload/`，两个前缀均为 `/runtime`，标准错误为空，`sys.flags.isolated` 仍为 `1`。
- 已核对修复包签名 HAP 中的标准库与清单摘要。C/C++ 编译器宿主测试 3 组通过，含故意触发的编译错误。新增归档审计能拒绝原先缺少定位目录的归档。

### 覆盖安装与启动记录（原真机包）

- 使用严格运行时清单干净构建，核对调试签名 HAP 的应用版本、两项 Wasm 原生库、两份 Wasm 归档以及主技能与 8 份参考页。
- 真机通过 `hdc install -r` 从 `0.2.2.4` 覆盖安装，包管理器回读顶层版本为 `0.2.3.0`（25），首次安装时间未变。当时锁屏阻止 `aa start`（10106102）。后续 Agent 报告确认应用内 Wasm 可用，未单独核验冷启动耗时或旧会话数据。

### 开发阶段的构建与宿主回归（区别于上方真机测试）

此阶段复用原有 Node、Python、LibreOffice 原生库和引擎，未重做整套原生工具链。以下结果来自构建机，当时尚未连接鸿蒙设备。

- **解释器**：在独立 Ubuntu 24.04 容器中运行 `bash native/iec/scripts/optional/build_wasm.sh --host-test`。12 项 CLI、10 项 SIMD / 线程 / 显式链接、9 项目录授权、7 项受控网络、9 项 Python 均通过。其中前四组也用 QEMU 运行 Linux ARM64 版通过。覆盖不执行启动段的检查、超时和指令预算、工作线程初始化时的 WASI、跨模块 trap 与读写授权限制。网络测试使用回环服务与可控解析结果，不代表设备公网连通。
- **调用桥和组件**：Linux Node 26.15.0 使用 `--jitless --disallow-code-generation-from-strings`。验证按需启用、实例隔离、导入回调、扩容后旧视图失效、Worker 和 `xxhash-wasm`、`hash-wasm`、`sql.js` 基本读写；不代表任意 npm 包可用。同步组件运行器通过 12 项测试，仅覆盖[列出的子集](WASM-COMPONENT.md)。
- **工具链**：WABT / Binaryen 的六个入口通过 4 组宿主测试；使用归档中的 Clang / LLD 和合并版解释器通过 3 组测试，包括多文件 C、C++20 和错误处理。设备端首次解包耗时、内存峰值、编译速度与 IEC 子进程路径均待实测。
- **集成**：交叉编译 OHOS ARM64，运行 `node scripts/build.mjs --clean --strict-runtime-manifest` 和 `bash scripts/audit-sources.sh` 通过。核对 HAP 内两份新归档、Python 模块和兼容链接、原生库代码段及 Node 桥所需的 32 个 N-API 符号。WSL 项目回归 457 通过、4 跳过、0 失败，两个 fetch 套件、IEC 宿主测试及敏感扫描通过；发布资产审计 268 件、0 问题。Windows 直接跑项目回归时浏览器上传测试创建符号链接遇到 `EPERM`，未放宽测试。

**真机复测**：在应用终端的空目录中执行以下命令，核对普通 Node 仍无 `WebAssembly`，三个入口均输出 `42`，最后检查组件入口是否可启动。另按 [C/C++](WASM-CC.md)、[线程](WASM-PROPOSALS.md) 和 [Python 回调](WASM-PYTHON.md) 示例复测。

```sh
echo '(module (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add))' > math.wat
wat2wasm math.wat -o math.wasm && wasm-validate math.wasm
wasm --inspect math.wasm
wasm --timeout=5s --invoke add math.wasm 19 23
python3 -c 'import pocket_wasm as w; m=w.load("math.wasm"); print(m.exports.add(19,23)); m.close()'
node -p 'typeof WebAssembly'
IEC_WASM_NODE=1 node -p 'new WebAssembly.Instance(new WebAssembly.Module(require("fs").readFileSync("math.wasm"))).exports.add(19,23)'
wasm-component --help
```

<a id="v0-2-2-4"></a>

## 2026-12-18 · 0.2.2.4（24）Wasm 与聊天模式浏览器隔离（用户真机验证通过）

- **覆盖安装**：使用 `hdc install -r` 将调试签名 HAP 从 `0.2.2.3`（23）升级到 `0.2.2.4`（24）。设备端回读版本正确，首次安装时间未变。
- **用户真机反馈**：`wasm` 运行正常；聊天模式不再向 Agent 提供浏览器工具，隔离修复已生效。
- **验证范围**：以下宿主测试覆盖的 WASI 参数与授权、技能加载、21 个浏览器工具逐项拒绝及不同权限预设组合，未在真机上逐项验收。

### Wasm 技能与聊天模式隔离（宿主回归）

- 在 WSL 全新隔离 Docker 中用随包 DSH 0.3.0-rc.2、同版本 Linux 原生依赖和随包浏览器插件同时创建标准与聊天会话。使用 SDK 预设测试，已比对标准和聊天的插件配置与 Web 预设一致。标准会话可列出 21 个浏览器工具，并通过 `skill` 实际加载 `pocket-harness-wasm`。
- 聊天会话没有本地技能、Shell 或浏览器工具，向工具执行服务直接请求 21 个 `browser_*`、`bash`、`skill` 和 `wasm` 均返回 `UNKNOWN_TOOL`。另有插件测试覆盖 `auto` 和 `danger-full-access` 下的跨会话调用拒绝。

### 独立 Wasm 命令（构建与宿主回归）

- 在 WSL 新建的 Ubuntu 24.04 Docker 容器内，WAMR 2.4.6 的 Linux x86_64 和 QEMU ARM64 Linux 测试通过。覆盖数值导出、标准流、参数、环境、退出码、授权目录、越界路径和异常；另用 Clang 与 Go 编译的 WASI Preview 1 程序验证。宿主 IEC 服务经 `#IECSOv2` 加载命令库，C 程序可以读管道、写入授权目录并返回 23，不授权时写入失败。
- OHOS ARM64 交叉编译及 HAP 构建通过。`libwasmcmd.so` 仅导出 `iec_wasm_main`，动态依赖仅 `libc.so`。与 `0.2.2.3` 的原生 ZIP 相比，仅新增该库，其余 264 个库的 SHA-256 一致。

<a id="wasm-smoke-test"></a>

### 设备复测示例

在终端空目录执行以下命令。示例使用 `test_cli.py` 中的 41 字节加法模块，无需安装编译器。管道、目录授权和中断可另用自己的 WASI 程序复测。

```bash
wasm --version
python -c 'open("math.wasm", "xb").write(bytes.fromhex("0061736d0100000001070160027f7f017f030201000707010361646400000a09010700200020016a0b"))'
wasm --invoke add math.wasm 10 20  # 预期输出 30
```

## 2026-12-18 · 0.2.2.3（23）侧栏终端与 Git 修复（用户真机验证通过）

- **侧栏终端（用户真机验证通过）**：全新 Ubuntu 24.04 Docker 内重建 libghostty-vt 依赖并通过宿主自测，依赖同步回项目后执行 HAP 干净构建。签名包覆盖安装成功，用户确认最新终端复制修复通过。未逐项记录不同输入法和全屏 TUI 的兼容性。
- **回归覆盖**：原生测试检查屏幕和历史行折行标记；`tests/terminal-selection.cjs` 覆盖双端选择、跨行路径、恰好满行的硬换行、中文宽字符和空白处理。
- **发布包**：未签名 HAP 版本为 `0.2.2.3`（23）；与 `v0.2.2.2` 原生 ZIP 逐库核对，264 个库中仅 `libghcmd.so`、`libiec_server.so`、`libdsh_terminal.so` 变化。

- **已验证**：覆盖安装后，设备端确认版本为 `0.2.2.3`（23）。用户真机验证 [Issue #54](https://github.com/snoworwind/pocket-harness-ohos/issues/54) 对应的 Git 修复成功，本地修复提交为 `f2fe4da`。
- **Git 验证范围**：用户反馈为整体验证结果，未分别记录凭据助手、`#!/bin/sh` 钩子和 `gh auth setup-git` 的执行结果。

## 2026-12-17 · 版本升至 0.2.2.2（22）并在 Windows 构建 HAP（构建通过，用户真机验证终端正常）

- **版本**：`AppScope/app.json5` 的 `versionName` 从 `0.2.2.1` 升至 `0.2.2.2`，`versionCode` 从 21 升至 22；`README.md`、`README.en.md` 版本表同步更新。
- **构建**：按用户确认可在 Windows 端构建 HAP，执行 `node scripts/build.mjs --clean --deveco-home "D:\D Program Files\DevEco Studio"`；运行时清单保持 `0.3.0-rc.2-5bd0ceddb0b3`，hvigor `assembleHap` 成功（`BUILD SUCCESSFUL in 35 s 600 ms`）。终端依赖 `libghostty-vt.a` 仍来自 WSL 全新 Docker 容器构建（`native/terminal/libghostty-vt/prebuilt/`，不入库），HAR CMake 在干净构建中重新编译并链接 `libdsh_terminal.so`。
- **产物**：`entry/build/default/outputs/default/entry-default-unsigned.hap`（`301,916,942` B，SHA-256 `5077c93edaf835181321163eb309650d4de7cef2e9fcc9557aa85d57584f1a01`）；`entry-default-signed.hap`（`302,640,940` B，SHA-256 `f703f71539a985118787e7d5716f7436516d436f77f62d22dff56bb5e3fb1e3e`）。
- **HAP 内核对**：`module.json` 为 `versionName: 0.2.2.2`、`versionCode: 22`；`libs/arm64-v8a/libdsh_terminal.so` 为 `1,121,736` B（SHA-256 `90f002261845edf3f866275de7388d22f6401a94435fa75d78199383b427b7a3`），导出 `ghostty_terminal_new` 与 `RegisterDshTerminalModule`，`NEEDED` 为 `libace_napi.z.so`、`libc++_shared.so`、`libc.so`，HAP 内无 libvterm 文件/符号；`resources/rawfile/notices/LICENSES/libghostty-vt.txt` 已随包。
- **真机覆盖安装（已验证）**：`hdc install -r entry-default-signed.hap` 返回 `install bundle successfully.`；`bm dump -n com.snoworwind.phoh` 显示 `versionName: 0.2.2.2`、`versionCode: 22`。
- **真机终端验证（用户报告，已验证）**：覆盖安装 `0.2.2.2` 后，用户实测右侧栏终端正常（libghostty-vt 内核）。本记录以用户报告为准；未逐项记录输入法、全屏 TUI、回滚 reflow 等细分场景。

## 2026-12-17 · 侧栏终端从 libvterm 迁移到 libghostty-vt（Docker 交叉构建已验证，真机未验收）

- **分支与改动**：新建分支 `feat/terminal-libghostty-vt`；删除 `native/terminal/libvterm/`（21 个文件）与 `LICENSES/libvterm.txt`；新增 `native/terminal/terminal_core.{h,cpp}`、`native/terminal/tests/terminal_core_selftest.cpp`、`native/terminal/libghostty-vt/README.md`、`native/terminal/scripts/build-libghostty-vt-container.sh`、`scripts/build-terminal-libghostty-vt-docker.sh`。`terminal_napi.cpp` 保留原 10 个 NAPI 导出与 16 字节 cell 布局，内部改为调用 libghostty-vt；HAR CMake 改为编译 `terminal_napi.cpp` + `terminal_core.cpp` 并静态链接 `libghostty-vt.a`。
- **固定依赖**：libghostty-vt `1.1.0`（源码包 SHA-256 `e6bc7f1299b57c74c61fbf8d8a05cc102974d0a848731dae568bb7a362eee570`，离线 Zig 依赖包 SHA-256 `a4165a3ad16193a0740eb77d1b1379d43cfd90f42d42a89bf74ce21794eb5ac8`），Zig `0.17.1`（x86_64 Linux 包 SHA-256 `3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a`）。
- **全新 Docker 构建（已通过）**：在 WSL 启动全新的 `ubuntu:24.04` 容器 `dsh-libghostty-vt-20261217231220-567471`（`--rm`，结束后自动删除；仓库以只读、OHOS Linux SDK 以只读挂载），容器内下载并校验上述 Zig/源码/依赖包，并行执行 `zig build -Demit-lib-vt`：`aarch64-linux-musl`、`x86_64-linux-musl`、宿主 `x86_64-linux-gnu`，参数为 `-Dcpu=baseline -Doptimize=ReleaseSmall -Dsimd=true -Dvt-features=-all,+render-state,+grid-introspection`。产出 `libghostty-vt.a`：arm64 `1,754,692` B，x86_64 `1,916,696` B；头文件与静态库写入 `native/terminal/libghostty-vt/prebuilt/`（`.gitignore` 忽略，不入库）。**所有编译工作均在容器内执行，未使用 WSL/Windows 宿主工具链。**
- **容器内宿主自测（已通过）**：`terminal_core_selftest.cpp` 用 g++ `-fsanitize=address,undefined` 编译并链接宿主机 Zig 库，7 组测试全部通过（`terminal_core_selftest: all tests passed`），覆盖纯文本/cursor、SGR 属性与真彩色、宽字符、回滚与 resize、DSR/DA 回复、备用屏、非法输入与缓冲区。`readOutput` 只排空终端查询回复。
- **容器内 OHOS 交叉链接验证（已通过）**：用 Linux OHOS SDK 的 `clang++ --target=aarch64-linux-ohos` 与 `x86_64-linux-ohos` 分别编译 `terminal_core.cpp`/`terminal_napi.cpp`，链接 `libghostty-vt.a`、`-lace_napi.z -lc++_shared`，以 `-Wl,-z,defs -Wl,--no-undefined` 通过；产物 `verify/arm64-v8a/libdsh_terminal.so`（`1,248,272` B，ELF64 AArch64）与 `verify/x86_64/libdsh_terminal.so`（`1,364,920` B，ELF64 x86-64），`NEEDED` 均为 `libace_napi.z.so`、`libc++_shared.so`、`libc.so`。原 `libdsh_terminal.so` 为 `463,728` B（debug 构建目录），体积增加来自 libghostty-vt 内核。
- **仓库检查**：`node scripts/test.cjs` 在 Windows 宿主上为 `379 通过 / 68 跳过 / 1 失败`；唯一失败是既有的 `plugins/dsh-harmony-browser/test.mjs:199` 在 Windows 临时目录创建符号链接 `EPERM`，与本次终端改动无关（本轮未修改该插件）。`node scripts/test-fetch-polyfill.cjs` 全部通过；`node tests/fetch-redirect.cjs` 全部通过；`node scripts/runtime-manifest.mjs check` → `OK 0.3.0-rc.2-5bd0ceddb0b3`；`npm run secrets:scan` 未发现敏感文件；`node --test tests/notices-sync.cjs` 4 项通过（第三方声明/许可证/rawfile 副本/NativeRuntime 回退清单一致）。
- **HAP 与真机未验收**：遵照“编译必须在 WSL 全新 Docker 环境”的要求，本轮没有在 Windows/DevEco 上运行 hvigor 打包 HAP（HAR CMake 的 Windows 编译路径未实际跑过），也没有连接真机安装。设备端待验收项：ArkTS Canvas 绘制与 cursor、输入法/回车提交、`Ctrl-Z`/作业控制、resize 后 reflow 与回滚宽度、全屏 TUI（vim 等）、备用屏退出恢复以及多次开关终端的资源释放。当前 cell 仍只存单个 `u32` 基础码点，组合字符/emoji/彩色下划线/鼠标/剪贴板的完整支持不在本次验收范围。

## 2026-12-17 · ArkWeb 离线误报导致冷启动连接异常（真机已验证）

真机每次冷启动 `0.2.2.1` 都在启动页停留较久，进入主界面后左下角显示「连接异常，刷新重试」，手动刷新即可恢复会话。启动页的 60 秒与 120 秒超时兜底只是让主界面延迟出现，并非根因。

- **真机定位**：只读抓取一次失败的冷启动，约 6 秒时 WebSocket 握手已返回 101，设置、模型、账号等本地接口返回 200，但前端仍显示连接异常且未发起会话初始化。刷新前核查到 `WebSocket.readyState === 1`、`navigator.onLine === false`，会话标记为 `false`；点击内置「刷新重试」后 `navigator.onLine` 仍为 `false`，但恢复流程完成会话同步、异常提示消失，说明并不是本地服务或实际网络不可用。
- **新旧包对比与根因**：下载并校验 `v0.2.2.0` HAP，与本次 `v0.2.2.1` 修复包对比。两个包内的 `dsh-client-connection`（`client.node.js`、`client.browser.js`、`index.js`）、`dsh-web-app/cordis.patch.yml` 和前端资源 `index-DhwETCdw.js` 均逐字节相同，连接代码的默认 `followBrowserNetwork: true` 并非新版改动。真正相关的差异在应用权限：旧包的 `module.json` 声明 `ohos.permission.GET_NETWORK_INFO`，新版编译产物不再声明，只有这一项权限不同；`git diff v0.2.2.0 HEAD -- entry/src/main/module.json5` 定位到 `e2db88a` 删除了该权限。ArkWeb 缺少网络状态权限后报告 `navigator.onLine === false`，而旧包具备该权限时不会触发这一离线分支。连接控制器的自动尝试因离线暂停，与抓到的「首次不初始化、手动重试成功」现象一致；旧版正常是因为具备权限，而不是旧版连接逻辑不同。
- **修复**：`entry/src/main/ets/platform/NativeRuntime.ets` 启动内置 Web 服务时生成 `pocket-loopback.patch.yml` 并通过全局 `--patch` 参数传入，仅为本机 Web 连接设置 `recovery.followBrowserNetwork: false`，保留官方认证、主机校验与原有配置；不修改引擎源码、不伪造联网状态、不自动刷新页面。`tests/runtime-allocations.cjs` 补充启动参数顺序与补丁内容的回归断言。
- **验证**：Linux 宿主全量测试、Fetch 与重定向测试、启动流程回归、严格运行时清单校验、敏感信息扫描、clean 构建和发布资产审计（0 issues）通过；实际引擎配置差异确认只新增该恢复策略，启动测试可输出本地 Web 地址。签名 HAP（302,214,961 B）通过 `hdc install -r` 覆盖安装到真机，包管理器确认版本 `0.2.2.1`（versionCode 21）。**用户实测新版首次冷启动无需点击刷新即可进入主界面、会话正常恢复，随后连续多次冷启动也全部正常；用户进一步报告安装修复版后测试了大部分功能，包含 Office 工具，基本正常。** 功能回归为用户真机报告，未逐项记录；切换网络及所有边界场景未逐一复测，不据此宣称所有真机场景通过。LibreOffice 的 `document_*` 工具沿用官方按需激活机制：加载 `office` skill 后注册并对 Agent 可见。

## 2026-12-16 · Agent 浏览器全部 21 个工具真机完整回归（用户报告，已验证）

用户提供的真机报告：在 `danger-full-access` 预设、`browserAllowIntranet` 与 `browserAllowAllPrivate` 均关闭、未修改任何 DSH 设置的条件下，使用 Selenium 官方测试页、example.com 和一张测试后已删除的临时测试页完成全部 21 个 `browser_*` 工具测试，**未发现阻断性故障**；结束时浏览器停在 `https://example.com/`。

- 导航与等待：HTTP/HTTPS `browser_open`、`browser_navigate` 后退/前进/刷新、`browser_wait` 的 `dom_idle`/文本/URL 及 1 秒超时全部通过。
- 观察与提取：全量 `browser_observe`、`viewportOnly`、`scopeRef`、节点过多时 `truncated: true`、开放 Shadow DOM、同源 iframe 合并、跨域 iframe 的 `crossOrigin: true` 标记、`browser_text` 的 offset/limit 分页通过；可滚动区域标记为 `scrollable`。
- 截图、坐标与鼠标：截图 1317×2127 像素对应 980×1582 CSS 视口；换算后的 `browser_click_at(46,467)` 命中按钮中心；`browser_click`、`browser_dblclick`、`browser_hover` 均触发页面变化。
- 表单与键盘：`browser_fill` 支持 input/textarea/contenteditable，`browser_type` 可追加中文和 emoji，`browser_select` 选择成功且不存在的选项报错，`browser_set_value` 对 date/range/color 生效、对普通文本框被拒绝，`browser_check` 支持原生复选/单选/ARIA switch 和 Shadow DOM 内复选框；Backspace、Enter、Tab/Shift+Tab、Control+a 后全选并清除均成功。
- 滚动、拖拽、上传、下载：整页及可滚动 div/textarea 滚到 400；拖拽后页面显示 dropped；单文件与 2 文件上传成功、无效路径报错；下载记录显示 `file_1.txt` 状态 finished、14/14 字节。
- 错误处理：离屏点击、等待超时、禁用/只读控件填写、对非复选控件调用 check、不存在的 select 选项、不存在的上传文件、不支持 set_value 的元素、非 HTTP(S)（file/ftp/data/javascript/about:blank）、带凭据 URL、回环和内网地址均按预期被拒绝。

保留的已知限制：离屏 `browser_click` 有时自动滚动后成功、有时返回 `outside the viewport`，`browser_check` 也可能因离屏失败（滚动并重新 observe 后成功）；`contenteditable` 内容不会被 `browser_text` 提取，但 `browser_fill` 自检成功且截图确认写入；`about:blank` 不能经 `browser_open` 打开，因此该入口未复测；跨域 iframe 仅有 `crossOrigin` 标记；`truncated: true` 表示结果被截断，精简页面后可完整观察；当前没有 JS 对话框处理接口，本轮未触发（避免页面卡住）。测试中出现一次自动审查传输错误，重试后恢复；未切换预设验证其它预设的权限拒绝。清理：临时公开测试页已删除并确认返回 404，`$TMPDIR` 临时文件已清理；下载测试产生的 14 字节 `file_1.txt` 仍保留在浏览器下载缓存。

## 2026-12-16 · 版本号提升到 0.2.2.0（20）（宿主构建通过，真机待验收）

`AppScope/app.json5` 的 `versionName` 从 `0.2.1.2` 提升到 `0.2.2.0`，`versionCode` 从 19 提升到 20；`README.md` 与 `README.en.md` 的当前版本同步更新。Windows 宿主测试 304 通过、65 跳过；WSL 369 通过；干净构建及签名通过，HAP 内 `module.json` 已核对为 `0.2.2.0` / `20`。新版本号 HAP 尚未安装到手机。

## 2026-12-16 · 手册迁移为 DSH 官方按需 skills（宿主验证，真机未验收）

将 `browser.md`、`documents.md`、`python.md` 从自维护手册迁移为 `rawfile/agents/skills/pocket-harness-{browser,documents,python-docs}/SKILL.md`，带合法的 YAML frontmatter `name`/`description`。启动时 `NativeRuntime.installBuiltinSkills()` 把它们写入 DSH 官方 user-level 根目录 `$DSH_HOME/skills/`，由 `dsh-skill-filesystem` 自动发现并只向模型展示 `name`/`description`，相关任务再通过 `skill` 工具加载正文。`AGENTS.md` 只保留短说明和这三个技能名的导航，不再维护手册文件路径。各技能子目录带 `.pocket-harness-builtin` 归属标记；与用户同名目录、符号链接等冲突时跳过写入，不覆盖用户 skill。官方 bundled/preset skill 本身不在该目录，也不使用此标记；DSH 允许高优先级项目 skill 遮蔽同名技能。本机用随包 YAML 解析器验证了三个 frontmatter，Windows 宿主测试 304 通过、65 跳过；WSL 369 通过；ArkTS 干净构建通过。真机能否在 skill 目录中立即看到并加载这三个技能未验收。

## 2026-12-16 · 手册改用 Pocket Harness 专属目录并保护已有用户文件（宿主验证，真机未验收）

前一版把内置手册写到通用的 `$DSH_HOME/manuals/`，可能与用户已有文件冲突。现改为 `$DSH_HOME/.pocket-harness/manuals/`，并在 `.pocket-harness/.builtin-manuals` 写入归属标记。若根目录或手册目录是符号链接/非目录、归属标记缺失或内容不符，或专属根目录已存在但非空且无归属标记，则跳过手册写入并保留用户目录；旧的 `$DSH_HOME/manuals/` 不再写入也不删除。AGENTS 导航、仓库文档与 `tests/browser-data-isolation.cjs` 已同步新路径和冲突检查。

## 2026-12-16 · 内嵌说明拆分导航页与按需使用手册（宿主验证，真机未验收）

将随启动写入的 `$DSH_HOME/AGENTS.md` 收敛为每次对话都需要知道的短说明和手册目录；浏览器、LibreOffice 文档、Python 文档与图像库拆为 `$DSH_HOME/manuals/browser.md`、`documents.md`、`python.md`。`NativeRuntime.installBuiltinAgents()` 启动时逐个校验并覆盖 AGENTS.md 与三份手册（内容相同则不写），构建产物已确认包含四个 rawfile 文件。`AGENTS.md` 从约 3 KB 缩短到约 1.7 KB，具体用法留在按需手册；`tests/browser-data-isolation.cjs` 断言导航页保持简短、三份手册被链接并被安装循环覆盖，同时验证手册内容。Windows 宿主测试 304 通过、65 跳过；WSL 369 全部通过；ArkTS 干净构建通过。真机手册实际落入沙箱行为未验收。

## 2026-12-16 · 拒绝原因细分与内置 AGENTS.md 已知限制（宿主验证，真机未验收）

原生桥现在为空白/不可观察页面返回 `PageUnavailable`，为仍在等待自动确认的导航返回 `NavigationPending`，其它授权/会话/页面过期仍使用通用 `Denied`。插件把前两者映射为不同且可操作的调用提示，不改授权边界，也不发送网页文本。内嵌 `entry/src/main/resources/rawfile/agents/AGENTS.md` 同步补充引用只在最近快照有效、`browser_wait` 15 秒上限、iframe 坐标、下载与空白页行为、后台截图偶发旧帧、极少数导航竞态和状态条生命周期说明；首次启动后随 rawfile 同步到 `$DSH_HOME/AGENTS.md`。Windows 宿主测试 304 通过、65 跳过；WSL 369 全部通过；桥接模拟与干净构建通过。手机本轮未连接，真机提示显示与新说明实际注入未验收。

## 2026-12-16 · 附件导航释放自动确认与空白页下载记录（宿主验证，真机未验收）

针对新版手机报告：WebDownloadDelegate 的 onBeforeDownload 开始下载时通知 BrowserBridge 释放该次附件导航的自动确认等待；只读 `browser_downloads` 在 `about:blank` 上仍允许查询，其他页面操作限制不变。不会把旧页面标为已确认，后续每次操作仍重新经过会话、页面和策略检查。`scripts/test-browser-bridge.cjs` 覆盖下载开始后 `downloads` 成功、空白页下载历史可读以及超时释放；Windows 宿主测试 303 通过、65 跳过，WSL 368 通过，干净构建通过。手机本轮未连接，真机下载路径未验收。

## 2026-12-16 · 旧测试报告的自动确认恢复、iframe 坐标与后台截图（宿主验证，真机未验收）

依据上一轮手机 Agent 的完整工具报告修复三处：`browser_wait` 等待导航自动确认超时后会释放 pending 绑定、返回明确超时并允许下一次请求重新通过正常策略检查；同源多级 iframe 内元素的 `viewportOnly.box` 累加顶层视口偏移，离屏 iframe 的内容不再混入；浏览器不可见或应用后台时截图优先请求 ArkWeb `webPageSnapshot`（2.5 秒超时），失败或宽高比不符时回退 ComponentSnapshot。`observe.js` 与随包 `observe.js`、生成的 `BrowserObserveScript.ets` 已同步。Windows 宿主测试 303 通过、65 跳过，WSL 368 全部通过，`scripts/test-browser-bridge.cjs` 通过，ArkTS 干净构建通过。本轮设备未连接，以上真机行为未验收；下载附件后的恢复、真实 iframe box 点击及后台截图新鲜度需在真机复测。

## 2026-12-16 · 后台浏览器等待超时与中继过期重连（真机已验证）

覆盖安装修复版并强制重启应用，右侧栏保持收起。真机 Agent 对 Selenium `web-form.html` 依次执行 `browser_open`、`browser_wait(dom_idle, 15000)`、`browser_observe`、`browser_screenshot`，全部成功，侧栏没有自动展开。空闲超过五分钟后，原生面板显示“Agent 未连接”；此时再调用 `browser_observe` 和 `browser_screenshot` 成功重连，仍是原页面。另在 `https://httpbin.org/delay/3?k=1` 上于打开后立即调用 `browser_wait(dom_idle, 200)`，返回普通 `Wait timed out before condition (dom_idle) was met` 而不是 `denied`，随后的 15000 ms 等待和观察成功。Windows 宿主测试 301 通过、65 跳过；WSL 366 通过、0 跳过。其余页面交互、弹窗及分栏边界未在本轮全量复测。

## 2026-12-16 · 共享浏览器黑屏与标签关闭（真机已验证）

在 `d0bd932` 上复现：浏览器已上报有效可见矩形，但屏幕只显示标签栏。原生树中的 `__Common__` 包装层覆盖了标签关闭区域。将层级属性移到浏览器定位容器及授权面板的根节点后，覆盖安装并启动，确认恢复的共享浏览器显示地址栏和就绪页；点击标签栏 × 后共享浏览器标签消失。未验收后台网页持续重绘、浮动分栏和原生地址栏关闭按钮。

## 2026-12-15 · 0.2.1.2 最终真机完整回归（main `caae675`，已验证）

- **环境**：设备端 Agent 在最新 `main`（`caae675`）重新执行完整回归；测试时真机为 HarmonyOS 7.0.0.130（API 26.0.1）。仓库运行时清单与安装运行时均为 `0.3.0-rc.2-a5dd4c667cda`，Node.js `v26.15.0`。此前报告的 `137c3da` 是设备工作区本地仓库未更新，不代表最终源码。
- **自动化**：真机 `node scripts/test.cjs` 为 **335 通过 / 11 跳过 / 0 失败**（约 102 秒）；`node scripts/test-fetch-polyfill.cjs` 原始命令直接通过（含 separate polyfill copy 用例），`node tests/fetch-redirect.cjs` 全部通过；`npm run secrets:scan` 与 Git 历史扫描通过。真机缺发布构建产物时 `audit:release` 报 `No staged artifacts found`，严格运行时清单检查因缺少不入库的运行时归档而失败，`--allow-missing` 按预期跳过；发布资产审计以构建机结果为准。
- **PTY / 终端**：`scripts/pty/probe.cjs --matrix` 8 种交互/非交互、尺寸、语言组合全部通过；`scripts/pty/batch.cjs` 输出 `READY,A:hello,42,49`、退出码 0；`scripts/test-iec-soak.cjs 5 8` 以 5 秒 8 并发启动 62 个进程全部成功，0 失败，最大耗时 1,234 ms。同轮完成多轮读取、两行连续写入、`read -t 1`、Ctrl-C 后恢复、交互退出码 5 等回归。
- **原生扩展、附件与运行时**：`harmony_image.node` 加载、PNG/JPEG 探测和解码、EXIF 方向修正（80×40 方向 6 → 40×80）、缩放、像素/尺寸上限拒绝、损坏图 `INVALID_IMAGE` 拒绝、原生 `normalizeImage` 去除元数据、附件补丁均通过；`require_builtin.node` 加载 4 模块，`runtime-preload.cjs` 与 `fetch-polyfill.cjs` 已加载，在无 WebAssembly 环境下 HTTP Fetch 成功。
- **Python、命令行与 Office**：Python 内置 `bz2`/`zipfile`/`sqlite3`/`lxml`/`Pillow`/`python-docx`/`openpyxl`/`python-pptx`/`pypdf` 及中文空格路径通过；`git`、`git-lfs 3.7.1`、`rg -P`、`gh release view v0.2.1.1` 通过；DOCX→PDF（1 页 21,109 B）、PDF 中文提取/渲染、PPTX 渲染、XLSX 重算保留公式 `=A1*B1` 且缓存 42、中文单元格均通过。Courier/Calibri/Arial 字体替换提示仍在，未影响功能。
- **浏览器**：打开 `example.com` 并读取标题正文、点击跳转 IANA 页面、在 httpbin 表单填写中文并提交到 `/post` 均通过；回环地址被拒绝并返回 `Private or loopback URLs are not allowed`；浏览器、终端、harmony-compat 三个插件源码与 rawfile 副本一致。
- **范围与清理**：全功能专项未发现新缺陷。授权同意/拒绝及三档网络开关的设备端行为、IEC 600 秒持续压测仍未由本轮确认。设备工作区已清理 `.test-artifacts/` 和 `.test-build/`，未删除 `$DSH_HOME` / `harness-home` 下文件。

## 2026-12-15 · 内置 Agent 浏览器说明同步

- 更新内置 `rawfile/agents/AGENTS.md`：说明 `browser_open` 默认拒绝内网与回环地址、通用设置里的 `browserAllowIntranet` / `browserAllowAllPrivate` 开关及预设限制；移除已不存在的 `relay request failed`，改为按当前错误分类停止自动重试并确认会话、前台与浏览器面板状态。
- 在 `tests/browser-data-isolation.cjs` 增加说明内容的静态断言；`node tests/browser-data-isolation.cjs` 通过，WSL `node scripts/test.cjs` 为 346 通过 / 0 跳过 / 0 失败。HAP clean 构建成功，内置说明与工作区字节一致，未签名 HAP 审计 276/356 条目、0 issues。未重编原生库，原生 ZIP 不变；该提交随后包含在 `caae675` 真机完整回归中。
- 更新后的未签名 HAP SHA-256 `790d922cbfe62b302e0e323affc69532e0be94dfb8abeeb7d3ade0588f90cbc8`（300,366,193 B）；原生库 ZIP 仍为 `bd21ef25bf33fbbf3663db17233916a93e2b8a7fa971262706080953c27c37a2`。旧草稿 Release 已删除，待合并后以新包重建草稿。

## 2026-12-15 · 发布前原生 Shim 全量重编（最终候选包）

- **核对发现的旧产物**：草稿首版的 `pty.node` 与 27 个静态链接 TTY Shim 的原生库早于最终 `native/iec/tty/shim.c` 修改；`libbash.so` 已是最终版。仅校验归档和运行时清单的自洽性不能证明其中每个二进制都来自最终源码。
- **重编**：基于提交 `1c08289` 的源码，重新编译 `pty.node` 及 27 个库（`libnode.so`、`libpython.so`、`libgit*.so`、压缩/归档工具和终端工具等），重打 `official-engine.tar.gz`（仅 `pty.node` 与 `ENGINE-MANIFEST.sha256` 变化）、`runtime-manifest.json`、未签名 HAP 及原生库 ZIP。最终 `pty.node` SHA-256 为 `446207efe448bee18cae8edca720a96b0f6ed715b704a9ad9185faeec6cce0c5`，引擎归档为 `3f3809fffc99acadd4833fe3736f6776da6999e4fd456f24b2d46c840fd17640`，运行时版本为 `0.3.0-rc.2-a5dd4c667cda`。
- **最终核对**：HAP 内 264 个 `.so` 的可分配节与本地构建输出逐文件一致（263 个仅被 strip）；引擎清单 18,259 条全部匹配，84 个 rawfile 与工作区一致。最终未签名 HAP `df267140dfef6114f5287382a55a3716d39b76e2b757a59671508297eff1a791`；原生库 ZIP `bd21ef25bf33fbbf3663db17233916a93e2b8a7fa971262706080953c27c37a2`。草稿发布资产已替换为以上版本。
- **验收边界**：本次重编结果随后已覆盖安装，并在 `caae675` 最终真机完整回归中验证（见本页顶部）；宿主测试与发布资产审计覆盖源码和打包一致性。

## 2026-12-15 · 交互式 Bash 同批输入（第三次构建）

- **上一包真机已验证（用户复测）**：延迟输入、调整尺寸、中文和空格、多次 `read`、超时与退出码均正常。新发现同一写入中的回答和下一条命令跨 `read` / Readline 时，后者有回显但未执行。
- **宿主对照**：同一 `scripts/pty/batch.cjs`，Linux 原生 PTY 正常；IEC 上一版只输出 READY、A:hello，等待 42 超时；仅增加 Bash 5.3 `read.def` 补丁后依次得到 READY、A:hello、42、49，正常退出。IEC 流式 socket 允许一次读取多个完整行，TTY 内建 `read` 现走逐字节路径，避免命令留在私有缓冲。三组延迟输入矩阵各 8/8。
- **构建**：重新编译 ARM64 `libbash.so`，两包可执行段核对一致。未签名 HAP SHA-256 `bb15557c2f79f7c745af9e6ec9db3d7ce9465fcb873117a877137153346b69ec`。
- **真机已验证（用户反馈）**：覆盖安装到手机（`0.2.1.2`，versionCode 19）后，设备端 Agent 未使用仓库提供的 `scripts/pty/batch.cjs` 或 `scripts/pty/probe.cjs --matrix`，而是通过其他方法复测，确认同批写入 `read` 的回答与下一条命令时丢失命令的问题已修复。
- **测试边界**：上述真机结论来自用户反馈的替代复测，未取得设备端测试命令、原始输出和退出码；仓库专用探针未在本次真机运行，其通过结果仍仅限宿主对照。

## 2026-12-15 · Bash PTY 延迟输入专项（第二次构建，后经用户真机复测确认）

- Bash 5.3 的 `check_dev_tty` 以 `O_NONBLOCK` 探测 `/dev/tty`，IEC 对已有从端 `dup` 后再设置该位会同时修改 stdin。现在 `/dev/tty` 和已持有的 `/dev/pts/N` 副本继承原阻塞模式，只按请求设置描述符级 CLOEXEC；新端点仍处理非阻塞请求。
- WSL 同一 Bash 5.3、Node 26.15.0、IEC 服务，仅切换 Bash 链入的 tty shim。`node scripts/pty/probe.cjs --matrix` 在 READY 后等待 300 ms，检查实际回读和退出状态。修前 `-c` 四项全部 EAGAIN，`-i` 四项通过；修后两种模式 × 调整/不调整尺寸 × 英文/中文 8/8，再加 `--high-fd` 8/8。不能据此推断最早出现问题的版本。
- 交叉重编 ARM64 `libbash.so` 后 clean 构建，两包的 ELF 可执行段均与新库一致。未签名 HAP SHA-256 `ea8fd5effced4cd4a1882ba4d52c8b01e86e8b5a33c641e5643c65ba10cad4f4`。未改引擎归档，运行时标识不变。该包覆盖安装后经用户真机复测，确认非交互式延迟输入修复生效。

## 2026-12-15 · 0.2.1.2 回归修复（构建及宿主已验证，真机未验收）

- **PTY**：WSL Node 26.15.0 配合 IEC 服务，旧 shim 的高 fd 场景报 errno 22；修复后普通及 fd ≥ 256 均完成就绪、调整尺寸、中文回读、正常退出。停服时 JS 捕获 errno 5，探针 worker 退出 1，无信号。ARM64 扩展已重编入引擎，失败不再通过 C++ throw 跨越插件边界。报告未记录 fd 和 errno，不能认定高 fd 是原故障唯一原因。
- **浏览器**：启动前收紧旧目录权限并清除无活动中继时的残留凭据，区分启动、连接、认证、请求与响应错误，不自动重放。宿主验证不证明真机原故障由上述残留导致。
- **Fetch**：普通及 `--jitless -r ./entry/src/main/resources/rawfile/harmony/fetch-polyfill.cjs` 下，`scripts/test-fetch-polyfill.cjs` 和 `tests/fetch-redirect.cjs` 全通过，无需重置钩子。
- **自动化**：WSL `node scripts/test.cjs` 346 通过、0 跳过。报告的 11 跳过可在缺引擎归档（附件 6、Markdown 1）及宿主图片扩展（4）时复现；补齐后相关三组 18/18 通过，非原设备 TAP 逐项确认。IEC 原生宿主 92 项无失败，fs shim 15 项无失败、跳过 1 项（无法构造不支持硬链接的文件系统）。
- **构建**：严格清单和 clean 构建通过，包内版本 `0.2.1.2`（19），运行时 `0.3.0-rc.2-42075fda2209`。WSL 审计暂存 263 项、未签名 HAP 276/356 项，均 0 问题；空审计现会失败。本次未签名 HAP SHA-256 `912263e3a459cbd576a49a76e7a71205e94d7e7bdb57dc9b73eadafe8f7a2935`，包内引擎 SHA-256 `b7a0fc11a58e21f078be0f6d36c635b4bd9d12b419b020c5a8f387c4068e3499`。

**放行前仍需真机**（本轮 hdc 无设备）：

1. 基线与候选在同一工作目录分别执行 `node scripts/pty/probe.cjs`、`node scripts/pty/probe.cjs --high-fd`，记录 worker 状态、信号和错误码；侧栏新建、中文输入、缩放、退出、重开。再运行 `node scripts/test-iec-soak.cjs 600 8`，要求目标是 IEC 而非 host-only、零失败。
2. 前台打开同一会话的 Agent 浏览器面板，在受控页面导航、观察、点击和填表；拒绝时确认无副作用，同意后核对结果，逐档核对实际网络访问及会话数据隔离。
3. 覆盖安装后检查首次解包、冷启动、会话保留、前后台切换、保活和插件设置。依赖特定字体的 Office 文档仍需按目标字体比对分页。

## 2026-12-15 · IEC 进程表回收与高频命令真机验收（`0.2.1.1`，#41）

- **真机已验证**：覆盖安装 `0.2.1.1`（versionCode 18）后，用户在同一会话中通过 `bash` 工具执行 `echo`、`pwd`、`node`、`python3`，均正常。
- **短进程压测**：连续执行 32 批，每批并行启动 40 个短进程，共 1,280 个，**失败 0 次**。压测结束后 `bash` 仍可正常执行命令。
- **IEC 日志**：本次启动实例累计 spawn 1,343 次，`process table is full` 出现 0 次。本次测试未复现进程表满后持续报 `spawn bash ENOENT` 的问题。

## 2026-12-14 · 构建源头脱敏改造、原生库全量重编与发布资产审计（`0.2.1.0`，运行时 `0.3.0-rc.2-66add75155cc`）

- **源头脱敏与自动化审计落地**：
  - 编译阶段路径映射：为 IEC/HAR CMake（`native/iec/CMakeLists.txt`、`native/iec/platform/ohos/har/src/main/cpp/CMakeLists.txt`）、LibreOffice 工具链与配置/worker 脚本、Node 原生插件（`build-addons.sh`/`build-node-pty.sh`）、Rust（`build-ripgrep.sh`/`build_bat.sh`）及 Go cgo（`build_gh.sh`/`build_gitlfs.sh`）统一接入 `-ffile-prefix-map` / `--remap-path-prefix`。
  - TAR 所有者规范化：`build_node.sh`/`build_python.sh`/`build_vim.sh` 统一使用 `--sort=name --mtime='2026-01-01 00:00:00' --owner=0 --group=0 --numeric-owner`，并新增 `scripts/normalize-tar.py` 接入 `scripts/pack-native.sh` 的 `repack_zstd()` 兜底清零 `uid/gid/uname/gname`。
  - LibreOffice 中立构建根目录：默认 `LO_WORK` 切至 `/build/libreoffice`（`OHOS_SDK` 默认 `/build/ohos/sdk`），`scripts/stage-libreoffice-ohos.py` 增加 `versionrc`/`main.xcd` 构建机元数据清理；`configure-libreoffice-ohos.sh` 仅在构建路径确位于 `$HOME` 下时才把 `$HOME` 写入 `CC/CXX`，避免内置 OpenSSL `buildinf.h` 记录宿主用户名。
  - 发布资产自动审计：新增 `scripts/audit-release-assets.mjs`（`npm run audit:release`）并接入 `scripts/pack-native.sh` 与 `scripts/build.mjs`（`--release` / `--audit-release-assets`），检测禁止文件名、私钥/令牌、UTF-8/ASCII 与 UTF-16LE 个人路径/用户名、TAR 所有者及 `ENGINE-MANIFEST.sha256` 完整性。
- **原生库重编与产物审计（已验证）**：在中立构建目录受控并发（LibreOffice `JOBS=6`，其余工具 `JOBS=8`）重编 LibreOffice ARM64（225 库 + 2,798 资源 + 20 字体）、Node 原生插件（`system.node`/`require_builtin.node`/`pty.node`/`harmony_image.node`）、`librg.so`、`libvimcmd.so` 及 HAR CMake 三库（`libiec_server.so`/`libdsh_terminal.so`/`libncploader.so`），`pack-native.sh` 产出运行时 `0.3.0-rc.2-66add75155cc`（61 命令）。`audit-release-assets.mjs --staged --hap entry-default-unsigned.hap` 覆盖 263 项暂存产物与 276/356 个 HAP 条目（含 18,259 项 `ENGINE-MANIFEST.sha256`），结果 **0 issues / PASS**。
- **宿主已验证**：Windows `node scripts/test.cjs` 280 通过 / 64 跳过（POSIX）/ 0 失败（含新增 `tests/release-asset-audit.cjs`）；`test-fetch-polyfill.cjs`、`fetch-redirect.cjs`、`npm run secrets:scan`、`runtime-manifest.mjs check` 与 `node scripts/build.mjs --clean --strict-runtime-manifest` 全部通过。
- **真机已验证**：`hdc install -r entry-default-signed.hap` 覆盖安装成功（`0.2.1.0`，运行时 `0.3.0-rc.2-66add75155cc`），用户已在真机上启动复测，确认基本功能、LibreOffice 与 Agent 浏览器等深度功能均基本正常。

<a id="dsh-rc2-validation"></a>

## 2026-12-14 · 0.2.1.0（17）升级至 DSH 0.3.0-rc.2

- **发布版真机复测**：使用本地调试签名将脱敏后的 0.2.1.0 发布构建（运行时 `0.3.0-rc.2-0c8e1851d178`）覆盖安装到同版本测试构建上。用户确认应用启动成功，基本功能正常。
- **真机已验证**：从 0.2.0.1（16）覆盖安装，首启 Web GUI 恢复原会话内容，强停后再次冷启动可见输入区。日志确认运行时 `0.3.0-rc.2-70e6ef8f7d4b`，采样期间未见 `APP_FREEZE` 或 `THREAD_BLOCK`。用户在真机上确认基本聊天正常。
- **打包**：从 rc.1 锁文件创建独立依赖快照，保留 Node 26.15.0、LibreOffice Kit 0.2.5 和 61 条命令。ARM64 原生库与上版逐字节一致。裁剪清单共 640 包、14367 文件，移除旧 CUA 组合包并纳入官方 Web 配置；鸿蒙浏览器插件同步更新工具依赖。
- **宿主已验证**：`--jitless` 下 SDK / Web 配置分别为 126 / 341 项，与完整依赖树一致。Windows 275 通过、64 跳过；WSL 332 通过、7 跳过，均无失败。fetch、重定向、运行时清单检查及严格干净构建通过，已签名和未签名 HAP 均核实为 0.2.1.0（17）。
- **本轮未验收**：完整 profile 迁移、浏览器权限、终端交互、附件、PTC、Office 与启动性能。

## 0.2.0.1 真机复测（85d4fe5）

运行时 `0.3.0-rc.1-001891f3753a` 与清单一致。新增的 73 份 Markdown 均可读且非空，其中 44 份为插件详情。

- #34 已验证安装版 `readPackageDocument` 从「自动授权审查」的中英文 locale 声明加载对应详情，无 invalid 错误；页面渲染未验收。
- #35 手机上运行 `node tests/harmony-quote-toolbar.cjs`，模拟定位被覆盖、避让输入框、隐藏选区三项通过。用户已在真机 ArkWeb 中手动确认：选中文字后，「引用文本」按钮不再跳回选区上方。
- #36 已验证本会话实际加载 `official-plugins` 和 `dsh-doc`，未出现 ENOENT。其他技能仅核对资源，未逐一触发。

<a id="dsh-rc1-validation"></a>

## 2026-12-13 DSH 0.3.0-rc.1 + Node 26.15.0 升级构建与验证（`0.2.0.0`，真机覆盖安装与启动已验证，深度工具链未验收）

### 原生库与打包产物（已验证）

| ARM64 构建产物 | 规格 / 结果 |
| --- | --- |
| 应用版本 | `0.2.0.0`（`versionCode` 15） |
| 运行时清单版本 | `0.3.0-rc.1-3e9de39ae6ae`（61 个命令） |
| `libnode.so`（Node.js `26.15.0`） | 交叉编译完成（HAP 内剥离后 118 MiB）；导出 `iec_node_main` / `iec_npm_main` / `iec_npx_main` / `iec_pnpm_main`；`std::__1=0` / `std::__n1=159`；`RELRO=yes NOW=yes NX=yes CANARY=yes`；剥离后无构建机用户路径残留 |
| `libpython.so`（CPython `3.12.14`） | 重新交叉编译（20.4 MiB，含静态 `_sqlite3`/`_bz2`/`lxml`/`Pillow`）；`NEEDED: libc.so`；HAP 内验证全部 14 项静态扩展符号齐全，且通过 `PyImport_Inittab` 重定位表校验 `_PyImport_Inittab`（100 项）已实际登记 `_bz2`/`_sqlite3`/`lxml.etree`/`PIL._imaging`；个人构建路径残留为 0 |
| `official-engine.tar.gz`（zstd -15） | `55,535,178` B（21,736 条目，18,189 个文件完整性清单），含 6 个本工程编译 `.node` 插件、LibreOffice 225 库与 20 个字体、`pnpm 10.34.9`（已剔除 Windows/macOS 无关 `.node`/`.exe`/`.dll`/`.dylib`），已应用 PTC 鸿蒙环境补丁（`ptc-ohos.mjs`） |
| 其余 3 份运行时归档（zstd -15） | `python-stdlib.tar` `7,482,024` B、`vim-runtime.tar.gz` `7,664,557` B、`npm.tar.gz`（npm `11.21.3`）`2,098,553` B |
| 未签名 ARM64 HAP | `299,168,998` B（285.31 MiB，开启 `compressNativeLibs: true`，相比未压缩 `612.13 MiB` 缩小 `326.82 MiB`），SHA-256 `9148f6020269960746f48984e55568c61c20f0b1fcb1fc0fb72f6b184defa2b7` |

- 新增 `native/iec/scripts/optional/node-ohos/patches/0006-cares-ohos-no-getservbyport-r.patch`：在 `__OHOS__` 下关闭 `c-ares` 的 `HAVE_GETSERVBYPORT_R`（OHOS musl `netdb.h` 仅提供 `getservbyport`），以 0-fuzz 合入 Node 26.15.0 源码树并完成全量交叉编译与 IEC shim 重链。
- 移除已无嵌套 Zod 副本且存在同版本不同内容误合并风险的 `scripts/engine-patch/dedup-zod.mjs`，改为只读脚本 `scripts/engine-patch/check-nested-deps.mjs`（RC.1 报告 0 份嵌套 Zod，仅 1 份 `fflate@0.8.2`）。
- 修复 `scripts/pack-native.sh` 中 `pnpm` 清理规则：一并删除 `*.exe`/`*.dll`/`*.dylib`（清理掉 `fastlist-0.3.0-x64.exe` 与 `fastlist-0.3.0-x86.exe`）；同时新增 `libpython.so` 与 `python-stdlib.tar` 静态内置扩展一致性门禁（含 `PyImport_Inittab` 重定位表校验，确保 `_bz2`/`_sqlite3`/`lxml.etree`/`PIL._imaging` 真实登记在 `_PyImport_Inittab` 中）。
- 修复 `native/iec/scripts/optional/build_python.sh` 缺失 `_sqlite3`（两处根因：一是自动按需调用 `build_sqlite3.sh` 并传入 `LIBSQLITE3_CFLAGS`/`LIBSQLITE3_LIBS`；二是修复 `PY_RECONFIGURE=1` 未清理旧 `config.c.orig` 导致 `_sqlite3` 虽编进二进制却漏掉 `_PyImport_Inittab` 登记，改为每次从当前干净 `Modules/config.c` 备份并强制断言 `_bz2`/`_sqlite3` 均在 `_PyImport_Inittab` 中，构建后删除临时 `config.c.orig`）；在 `/var/tmp` 下重编 `libpython.so` 及全部 11 个带旧构建机路径残留的命令库（`zstd`/`sqlite3`/`less`/`jq`/`sftp`/`rsync`/`dropbear`/`vim`/`git`/`git-remote-http`/`curl`），35 个命令库个人构建路径残留清零。
- 修复 `workflow`（PTC）工具在 `--jitless` 下报 `WebAssembly is not supported`：在 `entry/src/main/resources/rawfile/harmony/runtime-preload.cjs` 新增纯 JS 词法级、等长替换的 `Module.stripTypeScriptTypes` 垫片（调用 `Module.syncBuiltinESMExports()` 使 ESM `import { stripTypeScriptTypes } from 'node:module'` 同步生效）；新增 `scripts/engine-patch/ptc-ohos.mjs` 为 `dsh-ptc-runtime-node` 的 `STARTUP_ENVIRONMENT_NAMES` 保留 `TMPDIR`/`IEC_SYSROOT`/`IEC_EXEC_SOCK`/`IEC_TTY_SOCK`/`IEC_FS_SOCK`/`IEC_NODE_JITLESS`，确保 PTC 子进程在鸿蒙 IEC 下可正常启动；新增 4 项回归用例（`tests/strip-ts-polyfill.cjs`）。
- 更新 `entry/src/main/ets/pages/Index.ets` 首次解包提示文案：由「约 1–2 分钟」改为「通常只需数秒」（与 0.1.2.3 真机实测 3.27 秒一致）。
- 在 `entry/src/main/module.json5` 开启 `compressNativeLibs: true`：仅对 `libs/arm64-v8a/*.so` 启用 HAP DEFLATE 压缩（4 份运行时 `.tar*` 归档仍保持 `STORE` 无压缩以保留零拷贝 `mmap` 解包），未签名 HAP 体积从 `612.13 MiB` 降至 `285.31 MiB`（−53.4%）。
- 同步更新 `AppScope/app.json5`、`README.md`、`README.en.md`、`docs/SOURCES.md`、`docs/LIBREOFFICE-OHOS-BUILD.md`、`THIRD_PARTY_NOTICES.md` 及其 rawfile 副本。

### 宿主回归与产物审计（已验证）

- **WSL / Linux 全量回归（Node `26.15.0`）**：
  - `scripts/test.cjs`：**332 通过 / 0 失败 / 0 跳过**（含全部 64 项 POSIX 用例及 4 项 `strip-ts-polyfill.cjs` 用例）。
  - `scripts/test-fetch-polyfill.cjs` 与 `tests/fetch-redirect.cjs`（含自签证书 HTTPS→HTTP 降级端到端用例）：全部通过。
  - `native/iec/scripts/test_iec_native_host.sh`：通过。
  - `scripts/check-engine-archive.sh`：通过（6 个预期 `.node`、附件纯 JS 兜底 `PATCHED`）。
  - `scripts/check-engine-dump.sh sdk` / `web`：SDK 126 项、Web 333 项，均与完整依赖树逐字节一致。
  - `scripts/audit-binaries.sh` 与 `scripts/audit-sources.sh`：全部通过（`npm.tar.gz` 与本次构建一致、`official-engine.sha256` 校验通过、无多余二进制）。
- **Windows 宿主构建与回归**：
  - `scripts/test.cjs`：**268 通过 / 64 跳过（POSIX）/ 0 失败**；`scripts/test-fetch-polyfill.cjs` 与 `tests/fetch-redirect.cjs` 全部通过。
  - `node scripts/build.mjs --clean --strict-runtime-manifest`：构建成功，产出签名与未签名 ARM64 HAP。
  - `node scripts/runtime-manifest.mjs check`、`npm run secrets:scan`、`node .githooks/secret-scan.mjs --history`：全部通过。

### 真机验收（覆盖安装、启动、`workflow`、`_sqlite3` 与 LibreOffice 已验证；其余深度工具链未验收）

- **已验证**：
  - `hdc install -r` 覆盖安装 `0.2.0.0`（`versionCode` 15，`compressNativeLibs: true`）签名 HAP 成功（耗时 20 秒，保留原有应用数据与工作区）。
  - 真机启动成功，DSH `0.3.0-rc.1` + Node `26.15.0` Web GUI 正常加载：主界面（工作区、模式选择与输入框）、通用设置页（含 `harmony-compat` 提供的「鸿蒙适配 / 后台保活」与「显示系统状态栏与底部手势条」两项开关）以及右侧栏 Markdown 文件预览均正常渲染（已更新为 `README.md` 截图）。
  - `workflow` 工具真机验证通过（`--jitless` 下不再报 `WebAssembly is not supported`）。
  - Python `_sqlite3` 真机验证通过（`import sqlite3` 正常加载，`_PyImport_Inittab` 登记生效）。
  - LibreOffice 文档工具（`document_*`）在 `compressNativeLibs: true` 压缩包下真机验证通过（225 个 `lib*lo.so` 正常加载）。
- **未验收**：首次重解包与二次冷启动精确耗时、Node `26.15.0` `process.execPath` 经 IEC 启动子进程、Agent 浏览器/图片附件端到端工具调用，以及旧版回退演练。

<a id="zod-030-rc1"></a>
## 2026-12-13 DSH 0.3.0-rc.1 的 Zod 去重兼容性（WSL 已验证，真机未验收）

**结论**　升级分支 `68ac97f` 的候选引擎与现有去重脚本没有冲突。RC.1 的完整依赖树和裁剪树中，所有检查到的 Zod 使用方均解析到根目录的 `zod@4.6.6`。本次检查覆盖候选归档，尚未构建最终 HAP。

| 对照项 | DSH 0.2.2-rc.5 | DSH 0.3.0-rc.1 |
| --- | --- | --- |
| 根目录 `node_modules/zod` | 4.6.7 | 4.6.6 |
| 清单中 `@deepseek-ai/*/node_modules/zod` 副本数 | 67 份 4.6.6 | 0 |
| 去重后的嵌套链接数 | 67 个，指向 `shared/zod-4.6.6` | 0 |

旧版优化由 `3e53c3a` 引入，发生在生成文件清单之后。因此本次清单删去的 17,353 行嵌套 Zod 路径，在旧归档中已经由一份共享目录和相对链接承载。不能据此推算安装包减少了 67 份 Zod 的体积。

**复核过程**　当时在 WSL 中用 `tar` 将候选归档解包到临时目录，再用 Node 26.15.0 执行旧脚本 `scripts/engine-patch/dedup-zod.mjs`（后续已移除），结果为 0 组、0 个链接。执行前后，按路径排序汇总的文件内容、目录及符号链接目标摘要一致。使用独立的 `DSH_HOME` 和 `--jitless` 分别运行 `--profile sdk --dump-config` 和 `--profile web --dump-config`，输出与完整依赖树逐字节一致（SDK 126 项，Web 333 项）。

**旧脚本的边界问题**　脚本按版本和内容哈希分组，但共享目录名只包含版本。用四个同版本模拟包复测，前两个内容为 A，后两个为 B。脚本识别出两组，却将四个链接都指向了内容 A。当前 RC.1 没有嵌套副本，不会触发此问题。后续处理建议见[升级方案](DSH-0.3.0-rc.1-UPGRADE.md#已核实的差异)。

## 2026-12-13 运行时解包加速与 zstd 压缩（0.1.2.3 真机解包已验证）

### 构建与包体（已验证）

| ARM64 构建产物 | 优化前（0.1.2.2） | 优化后（0.1.2.3） |
| --- | ---: | ---: |
| 未签名 HAP | 640,997,942 B（611.30 MiB） | 620,332,392 B（591.60 MiB） |
| 4 个运行时归档合计 | 91.95 MB（gzip） | 68.19 MB（zstd -15） |

- `build_libarchive.sh` 新增 `-ffile-prefix-map` 清理构建路径，在 WSL 重编 `libarchive.so.13` 及相关命令库（静态编入 `libzstd`、`libz`、`libbz2`），审计 5 个 `.so` 构建机路径泄露为 0。
- `archive_extract.cpp` 改用 `libarchive` 仅做流式解压与 tar 头解析，直接 POSIX 写盘（含 `DirCache` 与 OHOS `.IEC_SYMLINK` 标记），绕过 `archive_write_disk` 经 `fs/shim.c` 产生的数百万次多余 `lstat`/`chmod`/`utimensat`。
- `napi_init.cpp` 对 `STORE` rawfile 使用 `OH_ResourceManager_GetRawFileDescriptor` + 页对齐 `mmap` 零拷贝读取（带 `ReadRawFile` 回退），`EnsureDirs` 增加 `stat` 快速路径，`WriteFile` 改用 `fchmod`。
- `NativeRuntime.ets` 4 个归档改 `Promise.all` 并行解包，并将启动器/证书/预加载/`toybox` 准备与解包并发重叠；`writeInstalled` 并行计算哈希；旧目录清理改原子改名 + 后台切片删除（`retireRuntimeTree`）。
- 4 个运行时归档保留原文件名无损转压为 `zstd -15`（逐字节 `cmp` 校验通过），运行时清单更新为 `0.2.2-rc.5-8e1e5ca42124`，应用版本升至 `0.1.2.3`（14）。

### 宿主回归（已验证）

- Windows 主测试集通过 263 项（含新增 `retireRuntimeTree` 用例、`attachment-pure-js` 兼容 zstd 归档），跳过 64 项 POSIX 用例，失败 0 项。
- `scripts/test-fetch-polyfill.cjs`、`tests/fetch-redirect.cjs`、`scripts/runtime-manifest.mjs check`、`npm run secrets:scan`、`node scripts/build.mjs --clean --strict-runtime-manifest` 全部通过。

### 真机验收（已验证）

- 覆盖安装 `0.1.2.3`（14）签名包成功（保留应用数据），首次启动自动触发 `0.2.2-rc.5-8e1e5ca42124` 完整重解包。
- **真机实测解包耗时：3.27 秒**（首文件写入 `01:02:21.865` → 末文件写入 `01:02:25.133`，总计 `3.268 s`）。
  - 规模：29,555 个文件 / 322.5 MB；吞吐：**98.7 MB/s、9,044 文件/秒**。
  - 对比上一版（zstd 与解包优化前：25,978 个文件 / 49.0 秒，10.6 MB/s、530 文件/秒）：耗时缩短 **45.7 秒（快约 15 倍）**，吞吐提升约 **9.3 倍**。

## 2026-12-12 运行时压缩与终端优化（覆盖安装与真机冷启动已验证，CPU/内存基准未复测）

### 构建与包体（已验证）

| ARM64 构建产物 | 优化前 | 优化后 |
| --- | ---: | ---: |
| 未签名 HAP | 634.71 MiB | 611.62 MiB |
| 随包的 `python-stdlib.tar` | 31.69 MiB | 8.59 MiB |

- `pack-native.sh` 使用 `gzip -n -6` 压缩 Python 标准库，保留资源名以覆盖 HAR 同名归档。解压后与源 tar 逐字节一致。宿主用 `IecExtractTar` 解出 2,282 个文件，并核对了 `lib/python3.12 -> ../python/lib/python3.12` 兼容链接。
- 归档字节变化后，清单自动更新为 `0.2.2-rc.5-e5c26167cefe`。随后优化终端、IEC 和 ArkTS 时清单版本保持不变。`node scripts/build.mjs --clean --strict-runtime-manifest` 通过，签名 HAP 内的 `libdsh_terminal.so` 与本次 HAR 构建剥离符号后的产物一致。

### 宿主回归（已验证）

- Windows 主测试集通过 262 项，跳过 64 项 POSIX 用例，失败 0 项。fetch 补丁、重定向、运行时清单和敏感信息检查通过。
- WSL 下 IEC 宿主测试通过，跳过一项依赖宿主环境的链接失败场景。执行会话测试通过 31 项。终端回滚缓冲区在 ASan/UBSan 下完成 6,500 次写入和 12,000 次读取，覆盖列宽变化、清空和复用。
- 宿主模拟中，终端挂载时的目录请求从两次降至一次。系统栏颜色不变时，连续 30 次采样未重复写入。隐藏终端时跳过画布重绘，保留 PTY 会话。首屏就绪一秒后再同步第三方声明并清理旧运行时。

### 真机验收范围

两次 `hdc install -r` 均成功，包管理器的更新时间已变化，应用版本仍为 `0.1.2.2`（13）。在 Mate 80 Pro Max 真机实测普通冷启动（不含首次解包或运行时变化重解压）约 6 秒（此前历史记录为 11–15 秒）；内存与 CPU 占用等性能基准暂未复测。

## 2026-12-09 完整 Python 文档/图像处理库（未真机验收）与已知问题

- **改动**：
  - 新增 [build_pillow_deps.sh](../native/iec/scripts/optional/build_pillow_deps.sh) 静态编译 `libjpeg-turbo 3.2.1`、`libwebp 1.6.0` 与 `FreeType 2.13.3`，并在 [build_python.sh](../native/iec/scripts/optional/build_python.sh) 中将 `Pillow 13.0.0` C 扩展（`_imaging`、`_imagingft`、`_imagingmath`、`_imagingmorph`、`_webp`）静态编入 `libpython.so`、修复 `libffi` 无 `makeinfo` 时的构建（`MAKEINFO=true`），同时将 `openpyxl 3.1.5`、`et_xmlfile 2.0.0`、`XlsxWriter 3.3.5`、`python-pptx 1.0.2`、`pypdf 7.3.1` 打入 `python-stdlib.tar`。
  - 同步更新 [SOURCES.md](SOURCES.md)、[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)、内置 [AGENTS.md](../entry/src/main/resources/rawfile/agents/AGENTS.md) 与根目录 [AGENTS.md](../AGENTS.md)。
- **宿主验证**：`node scripts/runtime-manifest.mjs check`（`0.2.2-rc.5-b0fab53749ae`）、`node scripts/test.cjs`（317 项中 253 通过 / 64 跳过 / 0 失败）、`npm run secrets:scan` 通过；`node scripts/build.mjs --clean --strict-runtime-manifest` 构建成功并已 `hdc install -r` 覆盖安装至真机。
- **未验收**：`openpyxl`、`XlsxWriter`、`python-pptx`、`pypdf` 与 `Pillow` 尚未在真机终端完成功能回归。
- **已知问题（原生图表全格式不可用）**：见下节真机对照测试；带图表的 `docx`/`ods` 直接失败，`xlsx`/`pptx` 图表空白，`xlsx`/`ods` `office_recalculate` 失败。

<a id="office-charts"></a>

## 2026-12-09 LibreOffice 图表对照真机测试（xlsx / pptx / docx / ods）

真机端对四种格式分别构建了“带图表”与“不带图表（对照）”样本，所有不带图表的对照组全部通过，带图表样本均存在问题并表现为两类失败模式：

| 格式 | 操作 | 带图表 | 不带图表（对照） |
| --- | --- | --- | --- |
| `xlsx` | `recalculate` | 失败 | 通过 |
| `xlsx` | `convert` → PDF / `render` | 整体成功但图表区域纯白（1,248,156 像素中非白像素为 0） | 通过 |
| `pptx` | `convert` → PDF / `render` | 整体成功但图表区域纯白 | 通过 |
| `docx` | `convert` → PDF / `render` | 直接失败 | 通过 |
| `ods` | `recalculate` / `convert` → PDF / `render` | 直接失败 | 通过 |

- **失败特征**：
  - `xlsx` / `pptx`：图表作为包内独立部件（`xl/charts`、`ppt/charts`）引用时，导入/导出可通过，但无头绘制阶段不渲染图表内容（静默空白）。
  - `docx` / `ods`：以嵌入式对象引用（`word/charts`、`draw:object` / `Object 1/`）时，在导入/处理阶段即直接报错。
- **说明与混淆因素**：`docx` 与 `ods` 样本为脚本手工构造；其中 `docx` 图表 XML 已按完整规范重写（含 `numCache`、双轴、`axId` 配对）仍失败，而同结构无图表版本正常，尚未用桌面 Office 导出的真实带图表 `docx` 作最终交叉确认。
- **当前绕过方案**：需要保留图表视觉展示时，用 `Pillow` 生成静态图片插入（Word / PPT / Excel 均可正常转 PDF 与渲染）；`xlsx` 仅需公式重算时可先剥离图表、`office_recalculate` 后再加回。

## 2026-12-09 内置 python-docx 与静态 lxml 真机验收通过

- **改动**：
  - 新增 [build_libxml2.sh](../native/iec/scripts/optional/build_libxml2.sh) 与 [build_libxslt.sh](../native/iec/scripts/optional/build_libxslt.sh)，交叉编译静态 `libxml2` `2.13.6` 与 `libxslt`/`libexslt` `1.1.42`（开启 `-ffile-prefix-map` 清理构建路径，`libxml2` 设 `--sysconfdir=/etc`）。
  - 更新 [build_python.sh](../native/iec/scripts/optional/build_python.sh)：将 `lxml` `6.2.1` 的 C 扩展（`etree`、`_elementpath`、`builder`、`objectify`、`sax`）静态编入 `libpython.so` 并注册进 `_PyImport_Inittab`，将纯 Python 树、内置模块垫片、`typing_extensions` `4.16.0` 与 `python-docx` `1.2.0` 打入 `python-stdlib.tar`；同步更新 [SOURCES.md](SOURCES.md) 与内置 [AGENTS.md](../entry/src/main/resources/rawfile/agents/AGENTS.md)，应用版本升至 `0.1.2.1`（`versionCode` 12）。
- **真机验收**（应用版本 `0.1.2.1`，运行时版本 `0.2.2-rc.5-de37b5f50c7b`）：
  - **版本**：`python-docx` `1.2.0` / Python `3.12.14`。
  - **文档生成与格式**：`Document()`、`add_heading` / `add_paragraph`、标题样式（`Title`、`Heading 1`）、行内格式（加粗、斜体、14pt、RGB 红色）、`List Number` 自动编号（`1./2./3.`）、3×3 `Table Grid` 表格（表头加粗、单元格文本）、中文与 `w:eastAsia` 显式字体设置均正常生效。
  - **回读校验**：12 段落、1 表格的文本与样式全部读回一致。
  - **LibreOffice 渲染**：`office_render` 成功输出 1 页图像，标题下划线、红色 14pt、编号列表与表格边框排版正确；`Microsoft YaHei` / `Courier` 未安装时使用回退字体渲染，不影响 `python-docx` 本身（如需精确字体外观需在 `$DSH_HOME/fonts` 放入对应字体）。
  - **路径注意事项**：`~`（`$HOME`）与默认工作区（如 `$HOME/default`）不是同一目录，`office_render` 等文档工具仅读取工作区内文件，生成的 `.docx` 需落在工作区当前目录下。
- **宿主验证**：`node scripts/runtime-manifest.mjs check`（`0.2.2-rc.5-de37b5f50c7b`）、`node scripts/test.cjs`（317 项中 253 通过 / 64 跳过 / 0 失败）、`npm run secrets:scan` 通过；`node scripts/build.mjs --clean` 构建签名 HAP 成功。

## 2026-12-07 LibreOffice 度量兼容字体、Fontconfig 别名与 `$DSH_HOME/fonts` 真机验收通过

- **改动**：
  - [fetch-fonts.sh](../native/libreoffice/fetch-fonts.sh) 按 SHA-256 校验拉取开源度量兼容字体（Carlito、Caladea、Liberation Fonts 2.1.5），并由 [stage-libreoffice-ohos.py](../scripts/stage-libreoffice-ohos.py) 与 [pack-native.sh](../scripts/pack-native.sh) 连同 Core 自带的 `opens___.ttf` 打入引擎归档；同步更新 [SOURCES.md](SOURCES.md)、[LIBREOFFICE-OHOS-BUILD.md](LIBREOFFICE-OHOS-BUILD.md) 及两份 `THIRD_PARTY_NOTICES.md`。
  - [libreoffice-ohos.mjs](../scripts/engine-patch/libreoffice-ohos.mjs) 在每次操作生成的 `fonts.conf` 中挂载 `/system/fonts`、随包字体目录与 `$DSH_HOME/fonts`，并补充常见 Office 西文/中文/符号字体 `<alias>` 映射；[NativeRuntime.ets](../entry/src/main/ets/platform/NativeRuntime.ets) 启动时自动创建 `harness-home/fonts`。
  - 新增宿主测试 [libreoffice-font-patch.cjs](../tests/libreoffice-font-patch.cjs) 并接入 [test.cjs](../scripts/test.cjs)。
- **真机验收**（分支 `feat/libreoffice-fonts` 提交 `522b794`，运行时版本 `0.2.2-rc.5-21d096ba4797`）：
  - **随包字体落盘**：`$IEC_SYSROOT/engine/libreoffice/share/fonts/truetype/` 下包含 Carlito 4 个字重、Caladea 4 个、Liberation Sans/Serif/Mono 各 4 个及 `opens___.ttf`，共 21 个 TTF。
  - **PDF 内嵌字体核实（`/BaseFont`）**：`Calibri` 替换为 `Carlito`（常规/粗体/斜体/粗斜体四字重全中）、`Arial` 替换为 `LiberationSans`（粗体 `LiberationSans-Bold`）、`Times New Roman` 替换为 `LiberationSerif`、`Cambria` 替换为 `Caladea-Regular`、`Courier New` 替换为 `LiberationMono`、`Symbol` 替换为 `OpenSymbol`。
  - **Fontconfig 别名表**：运行时实时生成的 `fonts.conf` 包含 `/system/fonts`、随包字体目录与 `$DSH_HOME/fonts` 三个 `<dir>` 及完整 `<alias>` 表；7 种别名测试样本全部解析到 Liberation Sans/Serif/Mono，未回退到 DejaVu 或其它字体。
  - **`$DSH_HOME/fonts` 用户目录**：将 Carlito 改名为 `DshTest` 放入 `$DSH_HOME/fonts` 后，转换出的 PDF 中出现 `BAAAAA+DshTest`，Fontconfig 扫描生效。
  - **中文回退链**：宋体、微软雅黑、黑体、等线、楷体、仿宋均正常渲染为 `HarmonyOSSansSC` / `NotoSerifCJKsc`，无方框、无缺字。
  - **预期遗留行为**：`office` 工具仍会输出 `Fonts not installed and substituted: Calibri, Arial, …`（客户端按原字体名判断的提示，实际字形已完成度量兼容替换）；`Symbol` 替换同时命中上游 `fc_local.conf` 的 match 规则与新增 `<alias>`。
- **宿主验证**：`node scripts/test.cjs` 317 项中 307 通过 / 10 跳过 / 0 失败（Windows 上 253 通过 / 64 跳过 / 0 失败），其中 [libreoffice-font-patch.cjs](../tests/libreoffice-font-patch.cjs) 通过；`npm run secrets:scan` 与 `node scripts/runtime-manifest.mjs check` 通过。

## 2026-12-07 ArkWeb 7.0 侧栏 PDF.js 6 兼容垫片（issue #20，真机验收通过）

- **问题**：ArkWeb 7.0（Chrome/144 内核）缺少 ES2026 的 `Map/WeakMap.prototype.getOrInsert{,Computed}`（Chrome 145）与 `Math.sumPrecise`（Chrome 147），导致随包引擎内置的 PDF.js 6 现代构建在渲染 `.pdf` 及 LibreOffice 转出的 `.docx`/`.pptx` 时在 `WorkerTransport#cacheSimpleMethod` 等处抛出 `TypeError`，侧栏全部空白。
- **修复**：在 [Index.ets](../entry/src/main/ets/pages/Index.ets) 的 `javaScriptOnDocumentStart` 首位注入特征探测垫片 `WEB_COMPAT_DOCUMENT_SCRIPT`，补齐上述五个内置方法并包装同源 `Worker`（含 `blob:` module/classic Worker 及建后立即 `revokeObjectURL` 场景），使主线程与 Worker realm 在入口脚本执行前均具备对应实现；Chrome 147+ 原生全部支持时整体为 no-op。同步更新 [ARCHITECTURE.md](ARCHITECTURE.md) 与 [resource-url-shim.cjs](../tests/resource-url-shim.cjs)，新增多 realm 回归测试 [web-compat-shim.cjs](../tests/web-compat-shim.cjs) 并接入 [test.cjs](../scripts/test.cjs)。
- **宿主验证**：`node scripts/test.cjs` 316 项用例中 306 通过 / 0 失败 / 10 跳过（因 clean checkout 无 `official-engine.tar.gz` 跳过，其中 `tests/web-compat-shim.cjs` 9 项、`tests/resource-url-shim.cjs` 6 项全通）；`node scripts/test-fetch-polyfill.cjs`（19 项）、`node tests/fetch-redirect.cjs`（12 项）、`node --test tests/secret-scan.cjs`（9 项）、`npm run secrets:scan`、`node .githooks/secret-scan.mjs --history`、`node scripts/runtime-manifest.mjs check` 均通过。
- **真机验收**：执行 `node scripts/build.mjs --clean` 构建干净签名版 HAP（运行时清单版本 `0.2.2-rc.5-b0330ccd1f2b`）并通过 `hdc install -r` 覆盖安装至真机，实测确认侧栏已可正常渲染。

## 2026-12-06 GNU grep、Bash FIFO 进程替换与 IEC extra_fds 真机验收通过

- 针对 Issue #17（toybox `grep` 在 BRE 顶层 `\|`/`\+`/`\?` 静默不匹配、以及 `diff <(echo a) <(echo a)` 报 `/dev/fd` `Permission denied`）完成了全链路修复与真机多轮验收（运行时版本 `0.2.2-rc.5-ab246471b4a5`）：
  - **GNU grep 3.12 + PCRE2（`libgrepcmd.so`）**：替换 `grep`/`egrep`/`fgrep` 启动器；真机 11/11 用例通过（BRE 顶层 `\|` / `\+` / `\?`、`\(...\)`、ERE、`-P` 零宽断言、`--color=never`、`egrep`/`fgrep` 无弃用告警且 stderr 0 字节、无匹配 rc=1）；修复 `spawnSo` 下 OHOS `__progname` 同步，使 `grep --version` 正确输出 `grep (GNU grep) 3.12`；`toybox` 其余命令不受影响。
  - **Bash FIFO 进程替换与 `diff`**：`native/build-bash.sh` 禁用 `HAVE_DEV_FD` 并启用命名管道，`cmd_diff.c` 对非普通文件跳过 `open_regular_file` 避免 `-s` 触发 EPIPE；真机 `diff <(echo a) <(echo a)`、`diff <(echo a) <(echo b)`、`diff -s`、`cat <(...)`、`comm`、`> >(...)` 7/7 通过。
  - **IEC `extra_fds`（`fd > 2`）与宿主机 fd 清理**：`exec/shim.c` 与 `exec/exec_server.cpp` 支持转发非 `FD_CLOEXEC` 额外 fd，并将非 `execve` 子进程中 `[3, 1024)` 原本打开的宿主机 fd 替换为 `FD_CLOEXEC` `/dev/null` 占位符（`[1024, 4096)` 直接关闭），同时避免 `libffrt` / HiTrace 在 `fork` 后把 `/dev/ffts` 或 66 字节 `ffrt_hcs` 控制块写入 shell 管道；真机 1~6 级管道全部输出精确 4 字节且无 `ffrt_hcs` 污染，`exec 58<f; cat <&58` 6/6 稳定通过。
  - **FIFO 冗余告警清理**：[bash-5.3-fifo-enoent.patch](../native/patches/bash-5.3-fifo-enoent.patch)（当 `echo <(echo a)` 等用法在读取前回收 FIFO 时静默 `exit(0)`）真机复测通过：`echo <(echo a)` 连续 8/8 次 stderr 为 0 字节（`rc=0`，路径落在 `$TMPDIR/sh-np.*`）；全量 34/34 核心用例 + 10/10 回归项全绿，无失败项、无遗留告警。

## 2026-12-05 LibreOffice 文档工具真机验收通过

以下结果来自设备端 Agent 使用正式工具入口执行的回归测试。测试包的运行时版本为 `0.2.2-rc.5-b90fe2588837`。

| 工具 | 真机验收 |
| --- | --- |
| `office_render` | XLSX 原生图块正确显示文本和数字。指定第二个工作表及 `A1:B1` 后，输出对应表的数据。DOCX 可单独渲染第 2 页，ODP 的三行项目符号文本完整。 |
| `office_convert` | PPTX → PDF、DOCX → ODT、XLSX → ODS 均成功。此前也已验证 XLSX 导出的 PDF 可以正确渲染文本和数字。 |
| `office_recalculate` | XLSX 中 `C1=A1*B1` 重算得到 35。 |

Calc PNG 渲染保留原生图块、选表及区域选择。以下各节保留修复过程中的历史状态。

## 2026-12-05 ODS 元数据导入、公式前缀与 ODF 导出修复（真机验收通过）

- 真机报告确认 LibreOffice 生成的 ODS（含 `meta.xml`）在导入阶段失败：普通转换报 `loadComponentFromURL returned an empty reference`，重算时段错误。对照样本去掉 `meta.xml` 后可正常转换，故障点与之前 Writer/Impress 的元数据导入相同：Calc 的 `ScXMLImportWrapper` 仍通过 `com.sun.star.comp.Calc.XMLOasisMetaImporter` 走 SAX 元数据路径。
- 新构建在 `ImportFromComponent` 中对 Calc 的 OASIS 元数据导入改用 `SvXMLMetaDocumentContext::importPackageMetadata`（DOM 解析后初始化文档属性），与 Writer、Impress、Draw 一致；导入异常返回错误码，不再崩溃。真机复测 `lo_made.ods`、`d_addmeta.ods` 均可正常导入。
- 公式：缺少命名空间声明的 `of:=` / `oooc:=` 前缀此前会被整段当作公式文本，导出时再拼一次前缀，形成 `of:=of:=`。新构建在导入回退分支去掉未解析的字面前缀，并在导出前清理一次；真机复测重算后导出 XLSX 得到 `35`、公式为 `A1*B1`。
- 后续回归发现镜像问题：源文件带 `meta:document-statistic` 时，导出回 ODF（ODT/ODS/ODP）失败，`SvXMLExport::filter` 捕获到空消息 `RuntimeException`。阶段诊断显示异常发生在 `exportDoc stage=meta` 之后、`meta-export enter` 之前；逐步构造样本确认 `document-statistic` 是唯一触发元素。
- 修复：`SfxDocumentMetaData::getMetaAttr` 在节点不是有效元素时返回空串而不是抛异常（覆盖 Writer/Impress 的读取路径）；`updateElement` 删除旧 statistic 节点失败时记录日志并继续重建（覆盖 Calc 的写入路径）。新增 `officeODF exportDoc stage=`、`officeODF calc-meta stage=`、`officeODF metadata update phase=` 阶段日志。
- 真机复测：`g_meta_stat.ods`、`lo_made.ods`、`i_stat.odt`、`slide_with_text.odp` 导出回 ODF 均成功；重算后输出 ODS 成功，值与公式正确；导出内容保留 `document-statistic` 与 `generator`。

### 早期诊断与修复记录

- 真机将 Calc 空白问题收窄到 PNG 图块。XLSX 导出的 PDF 经 PDFium 渲染后可见文本和数字。新构建保留 Calc 工作表及单元格区域选择，在确认工作表后直接调用图块绘制，并记录客户端规划、图块参数和绘制完成状态。PNG 仍待真机复测。
- 最新真机报告确认 Calc 首个单元格在绘制缓存中有数据。旧诊断的 `has-text` 实际记录了 `SetText` 的样式缓存失效标志，无法判断文本是否为空。新版直接记录格式化长度、测量尺寸和文字提交时的坐标及裁剪状态。空白问题待真机复测定位。
- 设备端复测确认 ODP 可显示项目符号文本，ODP 转 PDF 和 PPTX 成功，PPTX 可转 PDF 并正确渲染文本。
- Calc 第一行有内容的文件仍输出空白。先前的 `used-row=0` 是有效的零基首行索引。新构建将末行字段明确标为索引，并通过 `officeCalcPaint` 检查首个请求单元格在模型、绘制缓存及文本格式化阶段的状态。Calc 空白问题待定位。

## 2026-12-04 鸿蒙原生 LibreOffice 核心工具真机验收

- 真机确认上游 ODP 样本只有一张幻灯片。导入收到 `draw:page`，但用索引取得的 UNO 页对象为空，正文被跳过。本轮改为从模型页直接查询 `XDrawPage`，并在页对象仍为空时返回导入错误。PPTX 首张幻灯片及母版也改为检查页对象。正文渲染和 PPTX 导入仍待真机复测。
- 真机报告确认 Impress 元数据导入通过，标准 ODP 的输出仍为空白。本地提供的 `slide_with_text.odp` 的 `content.xml` 确有一张带文本的 `draw:page`。新构建增加 `officeImpressODF` 正文、页事件及模型页映射日志，也记录 `officeOOXML` 图形服务初始化和 `officeCalcPDF` 打印返回页数，均待真机复测。
- 设备端复测确认 DOCX 转 ODT 和 XLSX 转 ODS 均成功，ODT 正文正确。上游 ODP 样本仍在元数据导入时崩溃，去除 `meta.xml` 后可转换但输出空白。本轮让 Writer、Impress 和 Draw 共用 DOM 元数据导入，并记录 Impress 正文导入后模型中的页数。新版待真机复测。
- 真机将 ODT/ODS 导出崩溃收窄到 `meta.xml` 导出。新构建在 OHOS worker 使用 LibreOffice 已有的文档属性序列化分支，待真机核对 ODT/ODS 输出和元数据；该分支仅写出公开文档属性。新增 `officeOOXML` 图形查询、`officeCalcPDF` 打印页及数据范围、`officeImpressODF` 分流解析诊断。Impress 可用 LibreOffice Core 的 `sd/qa/unit/data/slide_with_text.odp` 作对照，该样本包含一张带文本的幻灯片。
- 新构建让 Calc 的工作表切换、几何查询和视口设置使用该文档自己的视图，待真机复测。用 `OFFICE_LOAD_DIAGNOSTICS=1` 运行同一批复现输入，保留 worker 的 stderr。`officeODF` 区分 Writer 流打开、过滤器返回和 UNO 异常；`officePPTX` 区分演示文稿解析、形状、连接器和动画；`officeRender` 区分 Calc 图块和 Impress 的 PDF 导出及 PDFium 绘制。
- 设备端 Agent 确认按名导出 `Second` 曾静默得到 `First` 的内容。复查源码发现 LOK 通用选项转换丢弃空字段并重新加空格，破坏了 CSV 选表的第 12 字段。新构建对 worker 发出的指定表选项保留原始字符串，并由 Calc 校验工作表索引。真机仍需同时核对 `First` 和 `Second` 的输出内容。
- 回退隐藏视图激活后，设备端 Agent 确认 DOCX、XLSX、ODT、ODS、ODP 转 PDF 恢复。多表 CSV 的 `First` 已通过，`Second` 仍在选择视图时失败。新构建对指定表直接按索引导出 CSV，并将 Impress 静态渲染改为 PDF 导出加 PDFium，待真机复测。ODF 导出、PPTX 导入和 Calc 渲染仍待修复。
- 真机确认强制将隐藏视图设为当前视图会抛出 `IllegalArgumentException`，阻断 DOCX、XLSX、ODT、ODS 和 ODP 加载。新构建移除了该步骤，保留隐藏视图加载及其它独立的格式改动。恢复转换仍待真机复测。
- 设备端 Agent 的格式回归报告确认，带元数据的 ODT 和 ODS 可作为输入；DOCX、XLSX、ODT、ODS 转 PDF 成功，ODT 转 DOCX、ODS 转 XLSX、ODP 转 PPTX 成功。报告仍观察到 ODF 输出失败、PPTX 导入失败、Calc 渲染失败和 ODP 渲染缺内容。若 ODS 样本的 XML 中确实写的是 `of:=A1*B1`，应先用 `of:=[.A1]*[.B1]` 的标准单元格引用复测重算。参见 [OASIS OpenFormula 1.3](https://docs.oasis-open.org/office/OpenDocument/v1.3/OpenDocument-v1.3-part4-formula.pdf#page=33)。
- 保留的格式改动包括从文档模型枚举 Calc 工作表名、跳过无时间线 PPTX 幻灯片的动画树创建、将 Office 字节输入暂存为带格式后缀的私有文件，以及记录 ODF 导出过滤器异常。这些改动仍待逐项真机复测。

- 根据设备端 Agent 的测试报告，`office_convert` 已通过 DOCX、XLSX 和最简 ODT 转 PDF、DOCX 转 TXT。DOCX 导出的 PDF 渲染后文字完整。
- `office_recalculate` 已将测试工作簿中的过期公式结果从 0 更新为 35，`office_render` 已通过 PDF 转 PNG。正式工具路径会为 worker 配置系统字体。
- 后续真机对照确认，有 `styles.xml`、无 `meta.xml` 的 `nometa.odt` 转换成功。有 `meta.xml` 的 `nostyles.odt` 和 `full2.odt` 都在元数据导入时报 `SIGSEGV`。同一轮报告确认 DOCX 转 PDF、表格重算和渲染仍可用。
- 新构建改用 DOM 解析 OHOS 转换进程中的 ODT `meta.xml`，再初始化文档属性。新版的转换和元数据保留仍待用上述三个样本真机复测。

## 2026-12-03 鸿蒙原生 LibreOffice 构建成功（未真机验收）

- 在 Ubuntu 22.04 构建机（18 vCPU / 60 GB）上按 `native/libreoffice/build.sh` 的流程完成 LibreOffice 27.2.0.0.alpha0+（core `4f8889f928840ed79f608083640e178becc96292`）到 `aarch64-linux-ohos` 的交叉编译：`make -C core -j18` 退出码 0，`instdir/program` 184 个 `.so`，`libsofficeapp.so` 为真实 AArch64 共享库。
- `stage-libreoffice-ohos.py` 产出 223 个 libraries 与 2844 个 resource files，无冲突；`libdshoffice.so` 导出 `iec_libreoffice_main`，只依赖 `libc++_shared.so` 与 `libc.so`。
- 工具链为 Ubuntu `clang-22` + libc++ 22 头文件（`_LIBCPP_ABI_NAMESPACE __n1`）+ OpenHarmony SDK 6.1.1-LTS sysroot；宿主编译器使用 clang 22，因为 Ubuntu 22.04 的 GCC 11 不满足 LibreOffice 的 GCC ≥ 13 要求。
- 为让 headless 构建通过，`native/libreoffice/patches/0001-ohos-build-fixes.patch` 修了四处：uui 的 OAuth2 去掉 curl/asio 依赖、freetype 关闭 zlib、test 模块的测试库不参与构建、xmlsecurity 在无 NSS 时用 no-op 桩补符号。
- 已知限制：`--disable-nss` 与 `--disable-pdfimport`，因此数字签名、`dsh_native_pdf_*`（页面渲染）与 `dsh_native_document_load_bytes`（内存加载）不可用；文档转换与重算可用。
- **未做真机验证**：HAP 尚未打包安装，DOCX/XLSX/PPTX 转换、字体、取消流程均未在设备上运行。复现步骤见 [LIBREOFFICE-OHOS-BUILD.md](LIBREOFFICE-OHOS-BUILD.md)。

## 2026-12-02 鸿蒙原生 LibreOffice（未打包、未真机验收）

- 随包的 `@deepseek-ai/libreoffice-kit` 版本为 `0.2.3`。Office provider 通过该包完成转换、渲染和重算，编辑入口也在该包内独立解析引擎。鸿蒙运行时的 `--jitless` 不提供 WebAssembly。新版 Linux 原生包依赖 glibc，HarmonyOS NDK 使用 musl。参考 [DeepSeek Kit 引擎列表](https://github.com/deepseek-ai/dsh-libreoffice-kit#engines-and-distribution) 和 [鸿蒙 musl 文档](https://developer.huawei.com/consumer/en/doc/harmonyos-references/musl)。
- 首选移植基线为 [AirWord 的 Harmony-LibreOffice](https://gitcode.com/Andy88/Harmony-LibreOffice)，已查阅移植提交 `3c4c0a9a2b79879704d6f7ba1b40c3b05ad6a93c`。它基于 LibreOffice `4f8889f928840ed79f608083640e178becc96292`，提供 OHOS ARM64 工具链、musl 补丁、启动配置和资源部署配方。`0044-bridges-aarch64-static-vtable-snippets.patch` 用预编译跳板替代 UNO 运行时代码生成，补丁内记录了作者的手机图形界面验证。此处仅核对源码。
- 在 Linux 或 WSL 中检出上述两个提交，以及 [DeepSeek LibreOffice Kit](https://github.com/deepseek-ai/dsh-libreoffice-kit/tree/103dba4b8ac104f1fed096b6adc534057419f56a) 的 `103dba4b8ac104f1fed096b6adc534057419f56a`。运行 `python3 scripts/prepare-libreoffice-ohos.py <LibreOffice-core> <Harmony-LibreOffice> <dsh-libreoffice-kit>` 应用静态 UNO、musl、禁止外部更新和同步重算补丁。组合补丁已在锁定版本的源文件上验证，静态跳板经 OHOS Clang 22 汇编，`.text` 为 `AX`，长度 `0x60000`。
- 设置 `OHOS_SDK` 和 `OHOS_LLVM_BIN` 后，运行 `bash scripts/configure-libreoffice-ohos.sh <LibreOffice-core>`。完整源码已在 WSL 中生成宿主和 OHOS ARM64 目标的构建配置，目标启用 headless。宿主工具包括 GNU Make、GCC、Perl `Archive::Zip`、`gperf`、NASM、zip、Meson 和 Ninja，本轮通过临时解包补齐工具，无需系统级安装。
- 运行 `bash scripts/build-libreoffice-ohos-helper.sh <LibreOffice-core> <dsh-libreoffice-kit> <output-directory>` 可交叉编译 `libdshoffice.so`。本轮已链接出 AArch64 共享库，存在 `iec_libreoffice_main` 动态导出，动态依赖为 `libc++_shared.so` 和 `libc.so`。该库是调用 LibreOffice Core 的 worker，完整 Core 与运行资源仍需构建、打包和真机验证。
- 新源码树使用 `make -C <LibreOffice-core> build`，由完整目标生成宿主工具并构建基础库。单独运行 `make bridges` 会因这些产物缺失而失败。完整构建发现 `libnumbertext` 需要 SDK libc++ 未导出的 `std::__n1::__hash_memory`。配置脚本复用本项目的 libc++ 兼容实现，并已用实际 OHOS 链接探测验证该符号以 `LOCAL HIDDEN` 解析。
- 同一 SDK 运行库也缺少 `std::pmr`，源码准备脚本在 OHOS 分支启用 LibreOffice 自带的普通分配器回退。链接器允许 Linux 版本脚本中仅在 glibc 或 libstdc++ 存在的导出项缺失。
- libtool 会重复传入 libc++ 兼容对象。配置脚本将哈希兼容符号标为弱定义并保持隐藏，增量构建已越过重复符号错误并产出 AArch64 的 `libgcc3_uno.so` 和 `libuno_sal.so.3`。
- ARM64 原生打包使用 `OFFICE_NATIVE_INSDIR=<LibreOffice-core>/instdir OFFICE_NATIVE_WORKER=<output-directory>/libdshoffice.so bash scripts/pack-native.sh`。使用与仓库当前引擎一致的 DSH 依赖树。打包脚本检查完整的 headless 资源，将共享库放入 HAP 原生库目录，将 `program` 与 `share` 数据放入引擎归档，并通过运行时清单生成 `dsh-office-worker` IEC 启动器。重建时使用干净的原生库打包目录，脚本会拒绝覆盖内容不同的同名依赖。
- 已用随包的 Kit `0.2.3` 验证 `discoverRuntime()` 选择 IEC 启动器、明确关闭交互式原生预览，并在缺少启动器时报错。字体探针验证了 `/system/fonts` 的查找及每次操作的 Fontconfig 配置。分包检查使用真实 AArch64 ELF 作为测试夹具。已重新交叉编译 worker 并验证 `iec_libreoffice_main` 导出。完整 HAP 与 DOCX、XLSX、PPTX 的端到端验证待运行。
- 接入应从 AirWord 的 musl 与静态 UNO 补丁开始，结合 [DeepSeek 的 headless 构建和 helper 协议](https://github.com/deepseek-ai/dsh-libreoffice-kit/blob/master/docs/packaging.md)。鸿蒙目标应生成 HAP 内可加载的共享库，通过 IEC `#IECSOv2` 启动，沿用 DSH provider 的协议与路径约束。AirWord 当前配方依赖 Qt 5.15 OHOS 和 macOS 构建机，需另行验证关闭 Qt 后的 headless 目标，以及 libc++ 22 / `__n1` 与随包依赖的兼容性。
- 首次真机验证从 DSH 的实际入口覆盖 DOCX/XLSX/PPTX 转 PDF、页面渲染、公式重算及中英文字体，并验证取消后 helper 退出。交互式编辑需要单独验证，因为 DeepSeek 的 Linux headless helper 不支持 `openDocument()`。本轮 `hdc` 未列出设备，尚无可验证的 OHOS headless 构建产物。

## 2026-12-01 内置说明与浏览器文档同步预设收紧

`5c2ab80` 已把 `browser_*` 收紧为只在 `auto` / `danger-full-access` 可用，但内置
`entry/src/main/resources/rawfile/agents/AGENTS.md` 与 `docs/BROWSER.md` 仍写着
“其它预设等用户点『确认当前页面』”。本轮同步文档：

- 内置说明：预设规则改为“其它预设直接拒绝（不取凭据、不连中继）”；把
  `browser_open` 的 http(s)/无凭据要求、`browser_fill`/`browser_type` 的 512 字符上限、
  `browser_text` 的 8000 字符窗口拆开描述；流程补回主要操作名。
- `docs/BROWSER.md`：预设表改为三档（`auto`、`danger-full-access`、其它不可用），删除
  “`browser_open` 后仍需用户点确认”的描述，写清危险参数在 `auto` 下拒绝、
  `danger-full-access` 下自动放行。
- 当时的浏览器验证清单：`read-only` 用例改为验证“直接拒绝且不弹面板”，冒烟步骤改为
  自动确认并重绑。

验证：`node tests/browser-data-isolation.cjs`、`node tests/harmony-browser-integration-static.cjs`
通过；`node scripts/test.cjs` 295 通过 / 3 项 macOS 凭证用例失败（与本轮文档改动无关）；
`node scripts/build.mjs --clean` BUILD SUCCESSFUL。真机未涉及。

## 2026-12-01 真机：升级 HAP 后 profile 里的浏览器插件没有更新

装上 0.1.1.1 后复测，`browser_open` GitHub 仓库页仍然立刻 `observe` 失败、报的还是
旧文案，新的预设门槛也没有生效。核查发现跑着的插件是上一版：

- `$DSH_HOME/profiles/web/node_modules/@local/dsh-harmony-browser-v6` 的 mtime 停在
  上一版安装时间，`index.js` 里没有新代码（`auto or danger-full-access` 那段）；
- `NativeRuntime.installBrowserPlugin()` 只在 `fs.mkdirSync(dest)` **新建**目录时写
  文件；同名目录已存在时只做内容校验，不匹配就 `return`，所以随包的新插件永远进不去；
- 同一台机器上桥的修复是生效的：`open` 后等 20 秒再 `observe` 能正常拿到 GitHub 页
  快照，说明 0.1.1.1 的 ArkTS 已是新版，只有插件还停在旧版。

修复：
- `installBrowserPlugin()` 在目录已存在时改走 `refreshInstalledBrowserPlugin()`：仅当
  目录确实是本程序的完整副本（标记文件正确、条目集合一致、无符号链接）才按 rawfile
  覆盖（`CREATE|WRITE_ONLY|TRUNC`），内容一致则不写；不是本程序副本时仍然 fail closed。
- 版本号保持 `0.1.1.1 (10)`：0.1.1.1 还是草稿发布，直接用同一个版本号重出 HAP。

验证（宿主）：
- `tests/native-runtime-browser-install.cjs` 更新为断言“已存在目录也要按 rawfile 覆盖”。

未验收（需重新构建 HAP 后覆盖安装）：升级后 profile 里的插件 `index.js` 应包含新代码
且 mtime 更新；非 auto 预设在真机上应报「需要 auto 或 danger-full-access」。

## 2026-11-30 真机：自动确认 20 秒超时后浏览器桥被永久锁死

真机上第一次 `browser_open` 打开 GitHub 仓库页时，`open` 返回成功，但随后的
`observe` / `text` 全部报 `Browser relay request failed`；4 分钟后重试仍是同一个
错误。现场核查：

- 手工用 `ready.json` 的端口与 credential 握手，收到 `{"type":"ready","version":1}`，
  中继进程与凭据都正常；
- `browser-audit.jsonl` 里 open 是 `ok`，后面三条是 `outcome:"error","code":"failed"`
  （不是 `UNKNOWN`，说明不是断线，而是原生侧给了确定的 `ok:false`）；
- 宿主 `curl` 该地址 200、无重定向，网络正常。

根因：`open` 会置 `navigationSubmitted`，`authorize()` 在置位期间拒绝一切非 `open`
请求，解除只能靠页面 `onPageEnd` 后重绑。自动预设的重绑定时器只在 20 秒内重试，
超时就 `cancelAutoConfirm()`，但**不清**挂起状态——冷启动或慢网络下首次加载常超过
20 秒，桥从此只能等新的 `open` 或用户点「确认当前页面」。插件又把原生的固定
`Denied` 统一翻译成那句通用报错，看不出真实原因。

修复：
- `BrowserBridge` 自动确认超时后只降低重试频率（250ms → 1s），不再停止；页面在通知
  之后结束仍会自动重绑。
- 请求到达时（非 `open`、自动预设）先补一次 `confirmPendingAutomatic()`，不必等慢速
  重试；手动预设行为不变，仍由用户点按钮确认。
- 插件对原生 `Denied` 给出具体报错（等待页面加载完成、确认页面、或浏览器/会话不可
  见），不再与传输失败混为一谈；rawfile 副本同步。

同一轮还收紧了浏览器工具的预设门槛：`browser_*` 只在 `auto`（自动审核）或
`danger-full-access` 下可用。插件在参数校验之后、取凭据之前读取调用会话的实时预设，
其它预设（read-only、workspace-write、custom、读不到权限服务）直接拒绝，审计记
`forbid`；原来“其它预设靠逐次原生确认”的路径不再对工具开放。原生桥里的手动确认逻辑
保留作纵深防御，测试改为用 client-relay 直接说协议来守它。

验证（宿主）：
- `node scripts/test.cjs`：296 项 / 290 通过 / 6 项 POSIX-only 跳过 / 0 失败。
- `scripts/test-browser-bridge.cjs` 新增：超时通知后慢页面仍能自动重绑、请求补确认可
  解卡、手动预设仍必须点按钮。
- `plugins/dsh-harmony-browser/server.test.mjs` 新增：非 auto / danger-full-access 预设
  不取凭据、不连中继；端到端用例改为断言自动放行与预设拒绝。
- `tests/harmony-browser-bridge-guards.cjs` 改为绕过插件、用中继协议验证手动确认的
  TOCTOU 复核仍有效。
- `npm run secrets:scan`：未发现敏感文件；`runtime-manifest check` 在设备上无归档，
  跳过。

未验收（需重新构建 HAP 后在真机复跑）：慢页面在 20 秒后结束时是否自动确认、确认后
`observe` 是否立即可用、非 auto 预设下 `browser_*` 是否按预期报出预设错误。

## 2026-11-30 自动唤起最后的阻塞点：残留 ready.json

预挂载生效后轨迹已经到 `gen=true`，但桥仍然 `bridge=true → false`，且
`browser-managed/ready.json` 一直是上一次会话留下的旧文件（16:09）。检查
`relay.cjs` 的 publish：它用 `O_CREAT|O_EXCL` 占住 `ready.json`，旧文件存在
时新中继发布失败并退出，桥随即关闭；应用重启不会自动删掉这个文件，所以
每次构建后都会复现。

我先手工删除旧 `ready.json` 与旧 relay 目录，当前 b8cad4d 板上**后台、
未打开侧栏**直接 `browser_open` 成功，observe 正常，确认了预挂载/后台复用
链路本身可用；随后在 2024194 上人为写入一个过期的 `ready.json`，再调用
`browser_open`，残留被自动清理、新 relay 发布凭据、页面正常打开。

代码修复：`NativeRuntime.startBrowserRelay()` 在没有活动 `browserRelay`
时，先清掉 `browser-managed/ready.json` 以及 `relay-*`、`.ready-*` 残留，
再创建新中继目录。正常退出的清理仍由 relay 自己负责；这层只处理进程被
杀/应用重启留下的残留。诊断轨迹代码已删除。

验证：`node scripts/test.cjs` 296 项 / 290 通过 / 6 跳过 / 0 失败；
`tests/native-runtime-relay-factory.cjs` 增加“清理发生在 mkdir 前”的断言。
已验证（2024194）：后台未开侧栏可自动唤起；伪造残留 `ready.json` 后能自动清理并重连。

## 2026-11-30 后台自动唤起：预挂载隐藏 Web 与关闭保留实例

诊断轨迹确认后台失败的最后一环是 `gen=false`：launch、会话、helper 都正常，
`showBrowser` 也置 true 了，但 ArkUI 不会为应用进入后台后**新挂载**的
`BrowserView` 做 attach，`BrowserControl.currentGeneration()` 一直为空。

按“实例要在前台账下就存在”的思路补齐：
- `showBrowser` 初值改为 true：应用启动（前台）即挂载隐藏 Web，之后后台仍
  复用这个已 attach 的实例；显隐仍由 `browserBounds` 控制。
- launch 挂载后直接 `browserControl.setVisible(true)`；启动中继前若
  `browserAvailable()` 为真但 generation 仍为空，再标记一次，规避后台
  @Prop 通知延迟。
- 关闭浏览器（tab × / 页面关闭）不再卸载 WebView：只停止中继、清 incognito
  数据、回到 about:blank 并隐藏。否则用户在后台关闭后再调用工具，又会遇到
  无法 attach 的问题。新增 `BrowserControl.reset()` 回调承载清理。
- 隐藏 Web 只在应用进程存活期间存在，不落盘、不增加持久存储占用。

验证：`node scripts/test.cjs` 296 项 / 290 通过 / 6 跳过 / 0 失败；
浏览器专项 118 项通过；新增断言覆盖 showBrowser 初值、close 不卸载、
reset 回调。已验证（2024194）：后台、未打开侧栏直接调用工具可自动启动中继；点 × 关闭浏览器后再在后台调用 `browser_open`，中继自动重连、页面正常加载；诊断轨迹代码已删除。

## 2026-11-30 诊断轨迹定位：后台无法 attach 隐藏 Web

装上带诊断轨迹的版本后复现，`files/browser-launch-trace.log` 记录：

```
handle session=... bound=... fg=false deadlineOk=true
start? show=false available=false gen=false
js value=true available=true file=true
mounted show=true
start? show=true available=true gen=false
```

说明 launch 请求、会话匹配、helper 返回值都正常，`showBrowser` 也挂载了，但应用在后台时 ArkUI 不会为新挂载的 `BrowserView` 做 attach，`BrowserControl.currentGeneration()` 始终为 null，中继因此从未启动。之前只在 Helper 返回值/前台判断上加固，没有覆盖这一点。

修复：
- `showBrowser` 初值改为 true：应用启动时就把浏览器 Web 挂成隐藏实例，进入后台后它仍是已 attach 的实例。
- launch 挂载后直接 `browserControl.setVisible(true)`，并在启动中继前若 `browserAvailable()` 为真而 `generation` 仍为空则再标记一次，避免 @Prop 通知在后台延迟。
- 可见性与数据清理仍由 `browserBounds`、关闭浏览器和 incognito attach 清理控制。

验证：`node scripts/test.cjs` 296 项 / 290 通过 / 6 跳过 / 0 失败。未验收：需再构建一版，在后台直接调用工具确认中继启动；通过后删除诊断轨迹代码。

## 2026-11-30 新包真机回归（01a7138）与自动唤起加固

在装上 `01a7138` 的新包上逐项回归，结果：

- `browser_text`：不再双重编码，返回 `{"text","total","offset","truncated"}`；截断时附 `NOTE: text window ended...`。已验证。
- 页面失败状态：readonly/disabled 的 fill、covered 的 click、过期 ref、歧义 select 都返回明确 `not applied`，随后 observe 仍成功，中继未被拆掉。已验证。
- observe 截断：100 按钮页返回 80 项、`truncated:true` 并附提示。已验证。
- `navigate back/forward`：hist1→hist2 后 back 回到 hist1、forward 回到 hist2，不再一次跳多页。已验证。
- 中文长输入：400 个汉字可直接 fill，读回匹配。已验证。
- `maxlength=5`：fill 10 字符返回 `truncated`，页面实际长度为 5。已验证。
- `Tab`：fill 第一格后按 Tab，页面 `document.activeElement` 为第二格。已验证。
- text 预算边界：offset=200000 返回空串而非多读一段。已验证。
- `scroll`：面板可见（`document.visibilityState=visible`）时 down 400→800、up 800→400 均生效，`scroll` 修复已验证。面板隐藏时 `window.scrollTo` 与 `document.documentElement.scrollTop` 都不生效（ArkWeb 挂起隐藏 Web 的滚动），这是平台行为，不是工具回归。

自动唤起仍然失败。进一步排查：
- launch JS 只证明“请求来自当前可见会话”；它设置 pending tab 后，用户打开侧栏确实能看到 tab 自动出现，说明 helper 已执行。
- 失败点可能在布尔返回值被 ArkWeb 作为带引号 JSON 字符串返回（`"true"`），或调用时应用在后台导致 `browserHostForeground=false`。两点都加固：解码引号后比较；隐藏实例允许后台挂载。helper 仍必须返回 true，保留“只对当前可见会话唤起”的校验。

验证：`node scripts/test.cjs` 296 项 / 290 通过 / 6 跳过 / 0 失败。未验收：这两处自动唤起加固需要再构建一版；scroll 需要浏览器面板可见时复测。

## 2026-11-30 Agent 浏览器隐藏实例自动唤起

真机复测时发现：应用升级后右侧栏没有打开过浏览器 tab，`browserSessionId` 为空，launch 请求虽然被处理，但 `startBrowserAgent()` 因会话为空一直失败，最终 20 秒超时，工具报 `Browser relay request failed`。文档原本承诺“壳层创建隐藏的浏览器实例”，实现却依赖用户先打开侧栏让 tab 上报 `browserBounds`。

调整：launch 请求通过 `__dshOpenAgentBrowser(session)` 确认会话是当前可见会话后，若还没有任何面板上报过会话，壳层直接设置 `browserSessionId = session` 并挂载 `BrowserView`（`visible:false`，容器 `Visibility.Hidden`），随后由下一次轮询启动中继；用户之后打开右侧栏时页面会选中同一个实例。helper 返回 true 是唤起前提；前台/后台均可挂载（后续会话同步会把它绑定到当前可见会话）。

验证：`node scripts/test.cjs` 296 项 / 290 通过 / 6 跳过 / 0 失败；`tests/harmony-browser-integration-static.cjs` 增加隐藏实例断言。未验收：需要重新构建 HAP 后确认“不打开侧栏的首次工具调用能直接工作”。

## 2026-11-30 Agent 浏览器真机复测与七处修复

在一台真机的已安装版本上把 11 个 `browser_*` 工具完整跑了一遍（本地 HTTP 测试页 + 公开站点），随后按代码复核根因。宿主测试全绿，问题都出在宿主测试未覆盖的 ArkWeb/真机分支。

复现到的问题与修复：

1. **`browser_text` 双重 JSON 编码、截断提示丢失**：ArkWeb 把脚本结果作为带引号的 JSON 字符串返回，`observe` 已解码，`text` 没有；插件再用 `includes('"truncated":true')` 判断，转义后永远不命中。`BrowserBridge.text` 现在解码并只重建 `{text,total,offset,truncated}`，翻页提示恢复正常。
2. **页面失败状态被吞成 UNKNOWN 并拆掉中继**：`readonly`/`disabled` 输入、`covered` 点击、过期 `ref`、歧义 `select` 原来在 Bridge 里直接 `throw`，中继把回调异常当断连关闭，客户端只能报 `UNKNOWN`。Bridge 现在返回固定的 `not applied` 状态句，relay 保持可用；插件对 click/hover 改为透传这些状态而不是固定成功句；没有可后退/前进历史时返回 `Navigation not submitted`，同样不拆中继。
3. **后台无法重连已打开的中继**：中继被失败动作关闭后，launch 轮询因 `browserHostForeground` 直接跳过，只能等用户回前台。现在后台也轮询；只有“需要新开面板/会话不匹配”的路径要求前台，已经打开的实例可在后台自动重连。
4. **快照截断标记丢失**：页面程序设置了 `truncated:true`，但 `BrowserBridge.observe` 重建结果时没有带出，100 个按钮的页面只返回 80 项却报 `truncated:false`。现在保留页面标记，并在 Bridge 自行裁剪时继续补标记。
5. **`browser_navigate back/forward` 一次跳多页**：ArkWeb 的“历史操作干预”会跳过没有用户手势产生的历史项（Agent 的 `loadUrl` 与 `el.click()` 都属于此类），而页面内 `history.back()` 不受影响。工具与地址栏箭头改为执行固定脚本 `history.back()/forward()`（仍先做 `accessBackward` 判断并 armRebind），不再使用 `controller.backward()`。
6. **中文长文本输入上限不一致**：插件按 512 字符放行（base64 最多 2048），但 client-relay 与 `BrowserController` 仍卡在 1536，约 385 个汉字以上会报含糊的 `Browser relay request failed`。四层（插件、client-relay、relay、ArkTS）统一为 2048。
7. **次要边界**：`browser_scroll` 改用固定 `window.scrollTo(0, scrollY±400)`（真机 `controller.scrollBy` 出现报告成功但页面不动）；`fill/type` 按 `maxlength` 截断并返回 `truncated`（之前原生 setter 会绕过 maxlength）；`Tab` 由固定脚本按文档顺序移动焦点；`browser_text` 在 `offset == 200000` 时不再越过预算多返回一段；页面失败状态统一返回明确结果，不再触发 `UNKNOWN`。

同步更新：`plugins/dsh-harmony-browser/observe.js` 及其生成的 `entry/src/main/ets/pages/BrowserObserveScript.ets`、rawfile 副本、`docs/BROWSER.md` 和当时的浏览器验证清单。插件登记升到 `@local/dsh-harmony-browser-v6`（v5 目录在设备上已存在时不会覆盖文件，必须换版本号），`BrowserProfilePatch.ets` 的已知列表保留 v5 以便原地替换。

验证：`node scripts/test.cjs` **295 项 / 289 通过 / 6 项 POSIX-only 跳过 / 0 失败**；浏览器专项 `node --test tests/harmony-browser-*.cjs tests/browser-*.cjs` **117 项全通过**；插件测试 87 项全通过；`node scripts/test-browser-bridge.cjs`、`node scripts/test-browser-control.cjs` 通过；`node scripts/test-fetch-polyfill.cjs` 仍有一项与本轮无关的“undici.fetch 身份不一致”失败（未改 fetch 相关代码）；`npm run secrets:scan` 通过；`runtime-manifest check` 因设备上没有构建归档而跳过。

未验收（需要重新构建 HAP 后真机复跑）：上述 7 项修复在 ArkWeb 上的实际行为，尤其是后台重连、`history.back()` 重绑、`scrollTo` 的滚动效果、maxlength 截断、Tab 焦点顺序，以及 `browser_text` 的翻页提示。

## 2026-11-30 内置说明只写可用能力

内置 `rawfile/agents/AGENTS.md` 每次启动加载进每个会话，之前「环境」一节以否定清单描述沙箱（`无 root`、`无包管理器`、`无编译器`、`make`/`cc` 不可用、`fd`/`delta` 已移除、`无 JIT/WebAssembly`）。这类「没有什么」既占篇幅，也容易让 Agent 先关注缺失项。

调整：改为只写可用路径——命令由 `$IEC_SYSROOT/bin` 提供、依赖在构建机准备好再带过来、`fetch` 由随包补丁提供；`make`/`cc`、`fd`、`delta` 这类“没有某命令”的清单不再出现。定位为写作偏好：真正重要、容易踩坑的限制仍可保留，只是不再把否定项当作默认写法。`tests/browser-data-isolation.cjs` 同步删掉旧的 `fd…delta…已移除` 断言，不加反向检查（风格问题不由测试强制）。

验证：`node tests/browser-data-isolation.cjs` 通过；`node scripts/test.cjs` 230 通过 / 60 跳过 / 0 失败。真机未涉及。

## 2026-11-30 切换会话不再清空浏览器数据

问题：上一版在 `sessionChanged` 里直接 `clearSessionData(false)`，用户只是切到另一个对话看一眼，浏览器 cookie/localStorage 和页面就被清掉，不符合直觉。

调整：
- `Browser.ets` 的 `sessionChanged()` 只更新会话标记，不再清 incognito、不再 `resetPage()`；页面与登录态保留。
- 清理只由状态栏「清数据」和关闭浏览器（`aboutToDisappear`）触发；Agent 中继仍会在会话变化时停止（`Index`），新会话要操作需重新连接。
- 同步更新内置 `AGENTS.md`（浏览器数据属于浏览器实例，切换 DSH 会话不清）、`docs/BROWSER.md` 的「隔离与限制」和当时的浏览器验证清单。
- `tests/browser-data-isolation.cjs`：改为断言 `sessionChanged()` 内不得出现 `clearSessionData` / `clearAgentBrowserData` / `resetPage`。

验证：`node tests/browser-data-isolation.cjs` 通过；`node scripts/test.cjs` 见下。真机待复验：A 会话登录后切到 B，B 仍看到同一页面与登录态；点「清数据」后清空；关闭浏览器后重新打开是空白页。

## 2026-11-30 内置 AGENTS.md 同步与写盘优化

内置 `rawfile/agents/AGENTS.md` 是每个会话都会加载的全局说明，之前每次启动都无条件重写。本轮：

- 同步内容：说明 `make`/`cc` 与 `fd`/`delta` 不可用；补充 Agent 浏览器数据属于当前会话、切换/关闭/「清数据」会清空，避免 Agent 把登录态当成跨会话持久状态。
- 写盘优化：先读 rawfile 与目标文件比较，内容相同就不写；一旦用户/Agent 改动过，内容不匹配仍会覆盖，保留“内置说明不可持久篡改”的语义。
- 更新 `AGENTS.md` 与 `docs/ARCHITECTURE.md` 的描述为“校验并覆盖”。

验证：`node scripts/build.mjs` BUILD SUCCESSFUL；`tests/browser-data-isolation.cjs` 断言内置说明包含会话清理提示，且 `installBuiltinAgents()` 使用内容比较后再决定是否重写。真机未验收。

## 2026-11-30 Agent 浏览器：incognito 隔离与按会话清理

问题：Agent 浏览器与 DSH Web GUI 共用同一个 ArkWeb profile，cookie/localStorage 没有隔离，也没有清理入口；直接全清会连 GUI 的登录 cookie 一起删掉。

SDK 结论（本机 DevEco 26.0.1 / API 26 的 `@ohos.web.webview.d.ts` 与 `component/web.d.ts`）：
- `WebOptions.incognitoMode` 自 API 11 可用，Agent 浏览器可以单独放进 incognito 容器。
- `WebCookieManager.clearAllCookiesSync(incognito)`、`WebStorage.deleteAllData(incognito)` 都支持只清 incognito；传 `false` 会动默认 profile。
- **没有**命名 profile / storage partition / `loadWithNamedRef` 接口。API 只有应用级布尔开关与全局 incognito 清理接口，没有按会话/分区区分的参数，因此无法同时保存多个会话各自的 cookie jar。

实现：
- `entry/src/main/ets/pages/Browser.ets`：Agent 浏览器 Web 以 `incognitoMode: true` 创建；DSH GUI 的 Web 保持默认 profile。
- 新增 `BrowserData.ets`：只调用 `clearAllCookiesSync(true)` 与 `deleteAllData(true)`，逻辑上不可能清到 GUI。
- 会话切换、关闭浏览器、状态栏「清数据」都会清 incognito、清后退历史/SSL/客户端证书缓存，并把页面退回 `about:blank`；会话切换时 Index 仍会先停止 Agent。
- 同一时间只允许一个会话使用 Agent 浏览器；切换会话会清掉上一个会话的数据，因此不会串数据，但也不能在多个会话间同时保留登录态。

验证（宿主）：
- `node scripts/build.mjs --clean`：BUILD SUCCESSFUL（ArkTS 编译通过并产出 HAP）。
- HAP 内 `runtime-manifest.json` 为 57 个命令、版本 `0.2.2-rc.5-9e4f802eda6a`，且不再包含 `libmakecmd.so` / `libfd.so` / `libdelta.so`。
- `node scripts/test.cjs`：290 项 / 287 通过 / 3 失败；3 个失败仍是 `tests/harmony-browser-credentials.cjs` 里与本次改动无关的既有失败（干净 HEAD 上同样失败）。
- 新增 `tests/browser-data-isolation.cjs`：静态断言 incognito 创建、只清 incognito、会话切换/关闭/手动清理与 GUI 不使用 incognito。

未验收：真机上的 GUI 登录态保持、跨会话无残留、清理后目标站点确实退出登录。

> 2026-11-30 后续调整：切换会话不再清数据，也不再重置页面；清理只由关闭浏览器与「清数据」触发。本节中“会话切换会清掉上一个会话的数据”的描述已过时。

遗留数据：升级前旧版本把 Agent 浏览器数据写在默认 profile 里，SDK 没有按 URL 删 cookie 的接口，也没有办法区分“Agent 写进去的”和 GUI 自己的；选择性清理不可行。若确需彻底清掉旧数据，只能全清默认 profile（会让 GUI 掉登录后重新换 token），本次不自动执行。

## 2026-11-30 移除不可用的 make / fd / delta

`make` 在设备上仍需 fork/exec 链路，历史修复后仍不稳定；`fd`、`delta` 的参数与终端行为也没有达到可用标准。因此把这三个命令整体从运行时移除，不再随包分发；`bat`、`shfmt`、`yq`、`bzip2`、`gh`、`git-lfs` 等其余 arm64 命令保留。

| 变更 | 内容 |
| --- | --- |
| 构建脚本 | 删除 `native/iec/scripts/optional/build_make.sh`、`build_fd.sh`、`build_delta.sh` |
| 打包清单 | `scripts/pack-native.sh` 不再收集 `libmakecmd.so`、`libfd.so`、`libdelta.so`；`runtime-manifest.json` 删除 `make`、`fd`、`delta` 三个启动器，命令数 60 → 57，版本重算为 `0.2.2-rc.5-9e4f802eda6a` |
| 许可证 | 删除 `LICENSES/delta.txt`、`LICENSES/fd-*.txt` 及 rawfile 副本；两份 `THIRD_PARTY_NOTICES.md` 删除对应条目 |
| 文档 | README / README.en / docs/SOURCES / docs/X86_64-BUILD 与 AGENTS 的已知限制同步更新 |
| 测试 | `tests/native-build-wraps.cjs` 改为扫描**所有**构建脚本的 `WRAPS`，不再只针对 make |

验证（宿主）：
- `node scripts/runtime-manifest.mjs check`：通过（57 个命令，版本 `0.2.2-rc.5-9e4f802eda6a`）。
- `node scripts/test.cjs`：289 项 / 286 通过 / 3 失败；3 个失败都在 `tests/harmony-browser-credentials.cjs`（`Credential publication failed`、临时目录 `ready.tmp` 的 `ENOENT`），在干净 HEAD `9b631f4` 上复跑结果相同，与本次移除无关。
- `npm run secrets:scan`：未发现敏感文件。
- `entry/libs/arm64-v8a/` 里的 `libmakecmd.so`、`libfd.so`、`libdelta.so` 已删除；下次构建 HAP 前建议 `node scripts/build.mjs --clean`。

未验收：真机升级后运行时重新解包、`make`/`fd`/`delta` 确实不再出现在 `bin/`，以及其余命令未受影响。需要重新构建 HAP 后在真机上确认。

## 2026-11-30 真机浏览器链路：导航锁死、自动放行与后台保活

本轮在一台真机（API 26）上把 11 个 `browser_*` 工具完整跑了一遍。结论：工具注册、`open`/`observe`/`text`/`scroll`/`fill`/`type`/`select`/`press`/`click` 均可用；`hover` 偶发 `UNKNOWN`，与中继进程重建（`ready.json` 端口 34331→45499→44217→46857）同时出现，尚未定位原因。

| 真机问题 | 根因 | 修复 |
| --- | --- | --- |
| 任何 `browser_*` 都报 `Browser relay request failed` | 设备上 `files/browser-managed` 是旧版本创建的 **0777**；`credential-provider.js`、`launch.js`、`relay.cjs` 都要求该目录无 group/other 权限，直接拒绝发布/读取凭据 | `NativeRuntime.startBrowserRelay()` 每次启动中继前 `fs.chmodSync(base, 0o700)`，修复历史上遗留的宽权限目录 |
| `browser_navigate back` 后页面变空白新标签，再点「确认当前页面」永远失败，桥永久锁死 | `navigate()` 只调用 `control.navigate()`，既没有 `armRebind` 也没有置 `navigationSubmitted`；`confirmCurrentPage()` 因此永远返回 false，后续请求全被 `authorize()` 拒绝 | `navigate()` 与 `open()` 同样 `beginNavigation()` + `armRebind()`，页面结束后可正常重绑；新的 `open` 允许取代卡住的导航，避免必须关浏览器才能恢复 |
| `auto` / `danger-full-access` 下每次导航仍要手动点确认 | 清除 `navigationSubmitted` 只有按钮一条路径 | 新增 `armAutoConfirmIfNeeded()`：自动预设下每 250ms 尝试重绑，成功即通知宿主，20 秒超时后通知失败并保留手动兜底；手动预设行为不变 |
| 切后台浏览器 Agent 直接被停，回来要重连 | `onPageHide` 调 `stopBrowserAgent()`，且 `browserAvailable()` 要求 `browserHostForeground` | `onPageHide` 只标记后台、不停桥不杀中继；`browserAvailable()` 去掉前台条件；需要人工确认的路径在 `host.authorize()` 里按前台失败关闭（后台不弹看不见的确认框），自动预设后台与前台一致 |

验证（宿主）：
- `node scripts/test.cjs` **289 项 / 283 通过 / 6 项 POSIX-only 跳过 / 0 失败**。
- `scripts/test-browser-bridge.cjs` 新增三组用例：历史导航可重绑、自动预设导航后自动确认并继续操作、卡住的导航可被新 `open` 取代。
- `tests/harmony-browser-integration-static.cjs` 改为断言「后台不停桥 + 自动确认 + 后台人工确认失败关闭」。
- `npm run secrets:scan`：未发现敏感文件。

未验收（需要重新构建 HAP 后在真机复跑）：自动确认是否在真实 ArkWeb 上按页面结束触发、后台保活期间中继是否被系统回收、`navigate back` 是否不再落到空白页、中继频繁重启的根因。

## 2026-11-29 浏览器插件升不上去；make/fd/bat/delta 不可用

> 历史记录：其中 `make`、`fd`、`delta` 已在 2026-11-30 整体移除，见上节。

三个独立根因，**修复只在宿主/构建侧验证，未真机复验**。

| 问题 | 根因 | 修复 |
| --- | --- | --- |
| 装上新 HAP 仍是旧浏览器插件，11 个 `browser_*` 工具全灭 | `installBrowserPlugin()` 用**逐字节全等**匹配旧登记块；设备 profile 里块内 `enabled: true` 与 end 标记之间多了一个空行，匹配不到旧行 → 删不掉 → 守卫看到 `harmony-native-browser` 直接 return，新版本既不建目录也不改登记 | 新增 `BrowserProfilePatch.ets`：按标记块 + 行语义识别（容忍空行、缩进、CRLF），原位替换，其它内容一字节不动；多个块/块内多未知字段/块外有相关登记时返回 null 保持原样 |
| `make` 完全不可用（`dlopen … __wrap_fork: symbol not found`，退出码 125） | `build_make.sh` 的 `WRAPS` 含 `fork vfork pipe waitpid wait`，但 `exec/shim.c` 只实现 exec 族与 system/popen；共享库允许未定义符号，打包不报错 | WRAPS 去掉这五个（exec 族保留，子命令仍走 IEC 执行服务）；`lib/common.sh` 新增 `iec_check_no_undefined_wraps`，`build_make.sh` 链接后断言没有未定义的 `__wrap_*` |
| `fd`/`bat` 参数被丢（`--version` 变列目录、`-n` 无效），`delta` 参数无效 | 设备上跑的是 **11-26 的旧 .so**：入口参数补丁在 `1cd5301`（01:07）才改好，而归档里的库是 01:01 之前/更早构建的 | 用当前源码重建三个库（`iec_fd_main` / `iec_bat_main` / `iec_delta_main` 均从 `argv[0..]` 取参交给 clap） |

验证（宿主）：
- `node scripts/test.cjs` **289 项 / 229 通过 / 60 项 POSIX-only 跳过 / 0 失败**；新增 `tests/browser-profile-patch.cjs`（10 项，含真机「块内空行」形态）与 `tests/native-build-wraps.cjs`（3 项）。
- 重建后逐个核对：`llvm-nm -D --undefined-only` 的 `__wrap_*` 计数为 **0**，`iec_make_main` / `iec_fd_main` / `iec_bat_main` / `iec_delta_main` 均已导出；四个库已同步进 `entry/libs/arm64-v8a/`（`libmakecmd.so` 320160、`libfd.so` 2891208、`libbatcmd.so` 5528464、`libdelta.so` 6157320 字节）。
- `node scripts/build.mjs --clean` 重新出包。

未验收（需要在真机上复跑）：`make --version` 与一个两文件依赖的 Makefile、`fd --version`/`-e go`/`-H`、`bat -n`/`--help`/管道输入、`delta --side-by-side`；以及启动一次后 11 个 `browser_*` 工具是否恢复、profile 里登记行是否变成 v5。

## 2026-11-29 本轮遗留（未完成）

下面这些不是“已修复”，是明确没做完/没验证的部分，别当成已完成：

| 遗留项 | 现状 | 影响 |
| --- | --- | --- |
| 真机验收 | 浏览器工具注册、v5 替换 v4、矢量箭头渲染、返回手势、`https://` 补全、pi-ai 补齐后 codex/kimi 是否恢复，全部**未在真机上跑过** | 见下面各节的「未验收」 |
| codex / kimi 的 pi-ai peer 范围 | codex `3.2.27`、kimi `1.5.1` 声明的 peer 范围都不含 pi-ai `1.7.0`；文件补齐只是让模块能加载 | 需要把 codex 升到 `3.2.36`、kimi 换到支持 1.7.0 的版本，属设备上的插件操作，不在本次改动内 |
| 旧插件目录 | 升到 `@local/dsh-harmony-browser-v5` 后，设备上旧的 `-v4` 目录不会被删除（登记行已换，目录只是残留） | 占几 KB，不影响功能，需要时手动清 |

已经修掉的 Windows 宿主测试问题（可以当作前提）：

- `URL.pathname` 取脚本路径导致 spawn 找不到文件，整套测试挂死；`new URL` 在 Windows 上是 `/D:/...`；
- 动态 `import()` 传绝对 Windows 路径报 `ERR_UNSUPPORTED_ESM_URL_SCHEME`；
- POSIX-only 套件（`mailbox`、`mailbox-v2`、`relay`、`credential-provider`、`bridge-guards`、`integration`、`harmony-browser-credentials`）依赖只读 fd 上的 `fsync`、符号/硬链接、`0600` 与 `process.getuid`。现在统一走 `tests/posix-only.cjs`：**Windows 上整组标 skip 并写明原因，Linux/CI/设备上照旧执行**；
- `scripts/test.cjs` 增加了 `--test-timeout=120000`，任何用例卡住会失败而不是把 CI 挂死。

Windows 上 `node scripts/test.cjs` 现在的结果：**276 项、216 通过、60 跳过、0 失败、退出码 0**（跳过的全是上面这些 POSIX-only 用例）。

## 2026-11-29 运行时归档漏打 pi-ai 文件（codex/kimi 插件激活失败）

真机上 `llm-pi-ai`、`codex-subscription`、`kimi-subscription` 三个条目都激活失败，报 `@earendil-works/pi-ai/dist/api/pi-image.lazy.js` 找不到。根因不是插件：rc.5 的引擎依赖树把 pi-ai 从 1.5.2 升到 1.7.0，而 `scripts/engine-ship-files.txt` 仍是旧快照，`pack-native.sh` 按它打 tar，于是新文件被静默漏打。归档照旧能生成、应用照旧能启动，只在加载到那个包时才炸。**归档重建已在 WSL 校验，未在真机上验收。**

| 变更 | 位置 |
| --- | --- |
| 清单补上 `pi-ai` 1.7.0 的四个运行期文件：`dist/api/pi-image.js`、`pi-image.lazy.js`、`json-request.js`、`openai-completions-reasoning.js` | `scripts/engine-ship-files.txt` |
| 新增清单一致性校验：清单里已登记的包必须在依赖树里完整，否则打包前直接失败；整包缺席（其它平台的可选依赖）不算缺文件 | `scripts/engine-prune/check-ship-list.mjs` |
| `pack-native.sh` 在打 tar 之前运行该校验，忽略遗漏会变成硬失败 | `scripts/pack-native.sh` |
| 校验器自测：完整清单通过、漏文件失败、整包缺席放行、清单有而树里没有算过期 | `tests/engine-ship-list-check.cjs` |
| 重新打包 `official-engine.tar.gz`（36370 条目，+4），`runtime-manifest.version` 变为 `0.2.2-rc.5-7bff13e9c7a8`，已装设备会整棵重建运行时 | `entry/src/main/resources/rawfile/tools/` |
| `client-relay.test.mjs`、`published-relay.test.mjs` 用 `fileURLToPath` 取脚本路径：`URL.pathname` 在 Windows 上是 `/D:/…`，spawn 找不到脚本后测试永远等 ready 帧（整套测试挂死） | `plugins/dsh-harmony-browser/*.test.mjs` |
| 凭据发布测试在 Windows 上跳过：relay 依赖 `O_NOFOLLOW`/`O_EXCL`/`getuid`，Windows 上必然 `publication unavailable` | `plugins/dsh-harmony-browser/published-relay.test.mjs` |

验证（WSL，用 `/var/tmp/pocket-rc5-integration` 的 1.7.0 依赖树）：`check-ship-list.mjs` 对旧清单报出且只报出这 4 个文件；新清单 0 missing / 0 stale；`node --input-type=module -e "import('@earendil-works/pi-ai/providers/all')"` 通过；引擎 `--dump-config` 的 sdk（115 个插件）与 web（299 个插件）两个 profile 均退出码 0、stderr 为空；`check-engine-archive.sh` 显示附件补丁 PATCHED、原生插件在包内；`node scripts/runtime-manifest.mjs check` 通过。

重建的 HAP（`node scripts/build.mjs --clean`，406,761,525 字节）已逐项核对：rawfile 里 `runtime-manifest.version` 是 `0.2.2-rc.5-7bff13e9c7a8`、`harmony-browser/package.json` 是 `@local/dsh-harmony-browser-v5`、`official-engine.sha256` 与归档字节一致。

未验收：真机升级后 codex/kimi 插件是否恢复、`runtime-0.2.2-rc.5-7bff13e9c7a8` 首次解包耗时、旧运行时目录是否被清理。另外 codex `3.2.27` 与 kimi `1.5.1` 声明的 pi-ai peer 范围都不含 `1.7.0`，文件补齐后仍需把它们升到支持 pi-ai 1.7.0 的版本（codex `3.2.36`），这一步属于设备上的插件操作，未在本次改动内。

## 2026-11-29 浏览器工具注册失败、工具栏图标与地址栏（宿主侧）

浏览器工具在真机上一个都没注册上：`browser_text` 的可选参数写了 `required: false`，`dsh-tools` 的隐式参数 schema 只接受省略 `required` 或 `required: true`，`defineTool` 抛错后整批 `definitions.map(...)` 中断。**修复只在宿主测试验证，未真机验收。**

| 变更 | 位置 |
| --- | --- |
| `browser_text` 的 `offset`/`limit` 去掉 `required: false`（省略即可选，默认值 0/4000 在执行侧补齐） | `plugins/dsh-harmony-browser/index.js` |
| 插件升到 `@local/dsh-harmony-browser-v5`，并把 v4 登记行加入可替换列表：已装设备启动时才会换掉旧的坏副本 | `plugins/dsh-harmony-browser/package.json`、`entry/src/main/ets/platform/NativeRuntime.ets` |
| 注册后的每个参数断言 `required` 只能是省略或 `true`，防止同类事故复发 | `plugins/dsh-harmony-browser/test.mjs` |
| 地址栏返回/前进改用 `Polyline` 矢量折线：`‹`/`›` 字形配合 `Button` 默认内边距会被裁成一条细缝 | `entry/src/main/ets/pages/Browser.ets` |
| 地址栏自动补协议：`example.com`、`example.com:8080`、`https:example.com` → `https://`；显式非 HTTP(S) 协议仍拒绝 | 同上（`normalizeBrowserAddress`） |
| 系统返回手势在浏览器可见时只收起右侧栏，不再销毁浏览器/停止中继；800 ms 后仍可见才退回关闭 | `entry/src/main/ets/pages/Index.ets` |

验证：`node plugins/dsh-harmony-browser/test.mjs`、`tests/harmony-browser-control.cjs`（地址补全矩阵）、`tests/harmony-browser-integration-static.cjs`（返回手势顺序）、`tests/native-runtime-browser-install.cjs`（v5 与 v4 替换行）、`node scripts/test-browser-control.cjs` 全部通过。

未验收：真机重新安装后 `browser_*` 工具是否出现、旧 v4 目录是否被正确替换、矢量折线在真机上的渲染与触摸、`Polyline` 在深色主题下的对比度、返回手势在真机上是否确实只收起侧栏、`https://` 自动补全后 `localhost`/内网地址的实际加载。

## 2026-11-27 浏览器输入、按键与下拉（宿主侧）

`browser_fill`、`browser_type`、`browser_press`、`browser_select` 已实现，**均未在真机上验收**。

| 变更 | 位置 |
| --- | --- |
| 输入走原生 value 描述符 setter 并派发 `input`/`change`，`fill` 先清空、`type` 追加；文本以 base64 传输，授权面板只显示元素标签与字节长度 | `plugins/dsh-harmony-browser/observe.js` |
| 输入前拒绝只读、禁用、非文本控件与自定义富文本；返回固定状态词 `entered`/`stale`/`disabled`/`read_only`/`not_text`/`rewritten`/`truncated` | 同上 |
| `browser_press` 只接受 13 个白名单键；Enter 在属于表单的控件上额外调用 `requestSubmit()` | 同上 |
| `browser_select` 按 value 或精确可见 label 匹配，歧义返回 `ambiguous`，不支持自定义 ARIA 下拉 | 同上 |
| 点击/输入前做视口（`offscreen`）与遮挡（`covered`）检查，失败而不是假成功 | 同上 |
| 四层帧校验与逐次授权：ArkTS、中继、客户端、Bridge 都要求 `exactKeys` 与 `ref` 格式 | `BrowserRelay.ets`、`relay.cjs`、`client-relay.js`、`BrowserBridge.ets` |

验证：`node scripts/test.cjs` 通过（`tests/harmony-browser-actions.cjs` 10 项：输入脚本的拒绝矩阵、状态词白名单、四层源码分支、rawfile 字节一致）。

未验收：真机 ArkWeb 上受控组件能否收到 `input`（React/Vue 的 value tracker 行为）、`maxlength` 截断、IME 组合输入、`requestSubmit` 的实际提交效果。

## 2026-11-27 三态审批策略层

新增 `policy.js`，把每个操作归为 `allow`/`prompt`/`forbid` 三态，**未在真机上验收**。

| 变更 | 位置 |
| --- | --- |
| 只读操作（`observe`/`text`/`scroll`）为 `allow`；改表单状态、点击、悬停、导航为 `prompt`；非 HTTP(S)、带凭据 URL、非法参数为 `forbid` | `plugins/dsh-harmony-browser/policy.js` |
| `forbid` 在**获取凭据之前**抛出，任何权限预设都无法把它变成静默放行 | `plugins/dsh-harmony-browser/index.js` |
| 预设映射：`auto`/`danger-full-access` 跳过浏览器自己的确认面板，其余预设一律要求原生确认；预设只从 `permissionPresets.current(agent.session)` 读取 | 同上 |

验证：`plugins/dsh-harmony-browser/test.mjs` 覆盖三态判定、预设映射与拒绝原因。

未验收：与 DSH 真实 `permissionPresets` 的联动、`custom` 预设行为、`tools/pre-execute` 审查叠加时的最终结果。

## 2026-11-27 browser_hover 与快照截断可见化

**未在真机上验收**。

| 变更 | 位置 |
| --- | --- |
| `browser_hover` 在元素中心派发 `mouseover`/`mouseenter`/`mousemove`，复用引用校验、可见性与遮挡检查，状态词 `hovered`/`stale`/`hidden`/`offscreen`/`covered` | `plugins/dsh-harmony-browser/observe.js`、`Browser.ets` |
| 快照触达元素（80）/节点（4000）/JSON（24 KB）任一上限时返回 `truncated: true` 并附提示，不再静默截断 | `plugins/dsh-harmony-browser/observe.js` |
| `BrowserObserveScript.ets` 改为从 `observe.js` 生成，消除手工副本漂移 | `entry/src/main/ets/pages/BrowserObserveScript.ets` |

未验收：合成 hover 是否触发常见前端框架的悬停菜单（不移动真实光标）；真机快照的真实截断分布。

## 2026-11-27 正文提取与审计留痕

`browser_text` 与 `browser-audit.jsonl` 已实现，**未在真机上验收**。

| 变更 | 位置 |
| --- | --- |
| `browser_text` 按文档顺序提取可见正文，`offset`/`limit` 翻页（默认 0/4000，上限 8000），返回 `total` 与 `truncated`；与快照共用可见性判断，不含表单值与可编辑子树 | `plugins/dsh-harmony-browser/observe.js`、`index.js` |
| 审计：每次请求一行 JSONL 写入 `$DSH_HOME/browser-audit.jsonl`（目录 0700、文件 0600），记录操作、决策、原因、结果；URL 只留 scheme 与 hostname；绝不记录页面内容、输入文本与凭据；`DSH_BROWSER_AUDIT=0` 可关 | `plugins/dsh-harmony-browser/audit.js` |
| `browser_click` 在元素位于视口外时先 `scrollIntoView` 再重测位置与遮挡 | `plugins/dsh-harmony-browser/observe.js` |

验证：`node scripts/test.cjs` **217 项全部通过**（新增 `browser_text` 端到端、审计字段白名单与关闭开关、URL 脱敏）。

未验收：真机长文翻页的字符边界、审计文件在设备上的实际权限。

## 2026-11-27 浏览器元素引用与 browser_click（宿主侧）

`browser_click` 与快照元素引用链路已实现，**未在真机上验收**（ArkWeb `runJavaScript` 行为、
原生授权面板与真机点击效果均未验证）。

| 变更 | 位置 |
| --- | --- |
| 快照为带盒子的可交互元素分配有界引用 `e0`–`e79`，引用数组存在页面 `globalThis.__phBrowserRefs`，仅对产生它的那次快照有效 | `plugins/dsh-harmony-browser/observe.js` |
| 点击程序固定，只代入校验过的整数下标；拒绝越界、非规范格式（`E1`、`e01a`、`e1;x`、`e80`） | `buildClickScript` / `buildClickScriptTemplate` |
| 脚本执行前检查 `isConnected`、`disabled`、`getClientRects()` 与 computed style，返回固定状态词 `clicked`/`stale`/`disabled`/`hidden`/`error` | `BROWSER_CLICK_SCRIPT_TEMPLATE`（生成到 `BrowserObserveScript.ets`） |
| 授权面板 `BrowserBridgeApproval` 增加 `ref`；`take('click', '', '', ref)` 逐次比对，页面/会话/代数仍须一致 | `BrowserBridge.ets` |
| 中继帧校验在 ArkTS 与 Node 两侧都要求 `exactKeys([type,id,sessionId,operation,ref])` 且 `ref` 匹配 `^e\d{1,3}$`、下标 < 80 | `BrowserRelay.ets`、`relay.cjs`、`client-relay.js` |
| 工具注册、参数校验与返回文本（`Click dispatched; ...`，不承诺页面反应） | `index.js` |

验证：`node scripts/test.cjs` **197 项全部通过**（新增 `tests/harmony-browser-click.cjs` 9 项：
引用分配只给带盒子的可交互元素、register 抛错/返回垃圾不影响快照、点击程序拒绝全部非规范引用、
点击派发与五种失败状态、observe 脚本注入引用存储、`BrowserControl.click` 的代数与引用守卫、
`decodeClickStatus` 白名单、四层源码都带 click 分支、rawfile 与 plugins 字节一致）。
`node plugins/dsh-harmony-browser/test.mjs` 与各插件测试、`scripts/test-browser-bridge.cjs`、
`scripts/test-browser-control.cjs` 均通过。

未验收：HAP 构建、真机 ArkWeb 点击效果、`__phBrowserRefs` 在页面导航/SPA 变化后的失效时序、
跨域 iframe 与 shadow DOM 内的元素（本就不遍历）。

## 2026-11-22 运行时摘要收窄（0.1.0.7 构建产物）

排查「设置页开关消失」时发现 `runtime-manifest.json` 的版本号已经不能从仓库复算：摘要输入全是
gitignore 的构建产物，本机算 `2283e9c24fa0`、仓库里是 `74c426762080`，CI 在 clean checkout 上
直接跳过校验。根因是摘要域还停留在旧打包模型：

| 问题 | 证据 | 修复 |
| --- | --- | --- |
| 摘要的是 strip 前的 `.so`，不是设备实际加载的字节 | 同一个本地包：`libpython.so` 构建树 38,448,224 B，HAP 内 15,297,992 B（hvigor 打包会 strip）；`libbccmd.so` 166,656 → 138,176 | 摘要域移除 `entry/libs/**/*.so`：`.so` 直接从 HAP 的 `libs` 加载，启动器每次 `ensure()` 重写，原生库变化不需要换运行时目录 |
| 引擎归档里还塞着壳层插件，插件改动会触发全量重解包 | `pack-native.sh` 会 `cp -a plugins/harmony-compat` 进归档；改一行插件 README 就会换归档字节 → 换版本 → 所有设备重解 450 MB | 插件随 HAP rawfile 分发；`pack-native.sh` 不再复制插件，并清掉暂存树里遗留的副本 |
| 干净 checkout / CI 无法校验清单 | `runtime-manifest.yml` 在缺少归档时 `exit 0`；版本只能由有归档的机器算出 | 接受这个限制：版本只由归档字节决定，哈希只在构建/打包时临时算、不落盘；发布门禁靠 `--strict-runtime-manifest`（打包机上有归档，能算） |

本轮结果：本机归档字节算出 `0.2.2-rc.1-e21be3f438ad`（原 `0.2.2-rc.1-74c426762080`）。因为改的是
归档摘要的输入方式，设备下次启动会重新解包一次；此后只有 engine/npm/python-stdlib/vim 变化才会换版本。

维护方式收敛成一句话：**不要手算任何哈希**。`build.mjs` 每次构建前、`pack-native.sh` 每次打包后
都会自动 `sync`；清单里只有版本号，没有需要跟归档同步的第二份摘要。发布构建加
`--strict-runtime-manifest`，清单与归档不一致会直接失败而不是悄悄写回。

**没有 WSL 也能完成本轮**：`sync` 只做哈希计算，macOS 上即可；重打归档（去掉插件副本、补
`ENGINE-MANIFEST.sha256`）留到有 Linux/Windows 构建树时执行，届时 `sync` 会让版本再变一次。

验证：`node scripts/test.cjs` 70 项全部通过（`tests/runtime-manifest.cjs` 6 项：同输入版本稳定、
任一归档或命令表变化必换版本、摘要大小写/键序无关、缺归档报错、摘要域只含四个归档）；
`node scripts/runtime-manifest.mjs check` OK 且重复 sync 幂等；干净 checkout（无归档）模拟 `check`
按预期跳过；`scripts/pack-native.sh`、`scripts/build.mjs` 语法检查通过；hvigor 构建通过。
**未真机验收**（本轮只改构建期清单逻辑，设备端行为是重新解包一次）。

## 2026-11-22 issue #6 三修（仍为 0.1.0.7，不升版本）：设置项消失与顶部交界线

用户反馈 0.1.0.7（提交 `ef9da06`）之后：设置 → 通用 → 鸿蒙适配里「显示系统状态栏与底部手势条」
这一行整个消失，所以无法在沉浸式与非沉浸式之间切换，看着只有沉浸式；沉浸式下上层栏与主界面的
交界线正好压在前摄中心。用户要求：非沉浸式显示状态栏、上方有系统栏；沉浸式默认不显示系统栏、
由顶部下滑临时露出；两种模式的底部保持一致，不要留白条；沉浸式的交界线落在前摄下方一点。

| 现象 | 根因 | 修复 | 本轮验证 |
| --- | --- | --- | --- |
| 设置里调沉浸式/非沉浸式的开关消失 | 应用启动时从 `runtime-<ver>/engine/node_modules/@deepseek-ai/dsh-harmony-compat` 同步插件进 profile，而引擎归档是 gitignore 的构建产物。归档没跑 `scripts/pack-native.sh` 重打时，装进应用的是**旧版插件**（只有 `keepAlive`，没有 `showSystemBars`）；客户端 `whileServed(["harmony-native"])` 就不会注册这一行，壳层读不到开关也永远按 `false`（沉浸式）处理 | 插件改为随 HAP `rawfile/tools/harmony-compat/` 分发，启动时优先从 rawfile 整包同步进 profile（先读齐再替换，rawfile 缺文件时退回引擎归档副本）；新增 `tests/harmony-plugin-rawfile.cjs`（3 项）锁住 rawfile 与 `plugins/harmony-compat` 一致且仍导出 `showSystemBars` | `node scripts/test.cjs` 65 项全部通过；ArkTS 编译通过；确认 `entry-default-unsigned.hap` 内含 `resources/rawfile/tools/harmony-compat/lib/{index,client}.js`；**未真机验收** |
| 开关只能进沉浸式，回不到显示系统栏 | `ef9da06` 让两种模式都 `setWindowLayoutFullScreen(true)`，只用 `setWindowSystemBarEnable` 显隐系统栏。该接口要求主窗口处于全屏主窗口状态，机型/版本上从隐藏切回显示会被系统策略吞掉 | 新增 `platform/WindowMode.ets`：显隐同时走 `setSpecificSystemBarEnabled`（API 11+，逐个系统栏真正控制显隐）与 `setWindowSystemBarEnable`；两种模式都保持全屏布局，避免非沉浸式底部出现系统白条；非沉浸式显示状态栏，内容下移到状态栏下方 | ArkTS 编译通过（hvigor `CompileArkTS`）；**未真机验收** |
| 沉浸式下上层栏与主界面的交界线压在前摄中心 | `insetTop` 只取 `AvoidArea.topRect.height`；挖孔 Rect 不贴屏幕顶边时漏掉了 `rect.top`，交界线整体上移 | 新增 `avoidAreaBottom()` 取 `top + height`，并加 `IMMERSIVE_TOP_GAP = 6vp` 余量；沉浸式用挖孔底边 + 余量，非沉浸式用状态栏底边；机型没有独立挖孔避让区时退回状态栏高度 + 余量 | ArkTS 编译通过；**未真机验收** |
| 非沉浸式底部留系统白条 | 此前非沉浸式把布局切回安全区（`setWindowLayoutFullScreen(false)`），窗口不再铺满，栏区由系统绘制，机型把栏区刷成系统默认白底 | 两种模式都保持全屏布局，窗口背景铺到屏幕底边；底部 inset 两种模式一致，只让开手势条/导航栏高度，不额外留边 | ArkTS 编译通过；**未真机验收** |
| 沉浸式平时不显示系统栏、下滑才露出 | 由系统栏可见性接口决定；沉浸式保持隐藏 | 沉浸式 `setSystemBarVisible(win, false)`；顶部下滑临时露出状态栏属于系统行为，壳层不再额外覆盖 | ArkTS 编译通过；**未真机验收** |

说明：`README.md` / `README.en.md` 的「沉浸式与系统栏」条目已同步；`px2vp` 的弃用告警与
`setWindowSystemBarEnable` 的 2in1 告警是既有告警，本轮未新增。

## 2026-11-22 issue #6 重开（0.1.0.7）：上下沉浸、重启回新对话与设置复位

用户重新打开 #6，反馈 0.1.0.6 还有三类问题：打开「显示系统状态栏与底部手势条」后上下不再沉浸；
关闭时摄像头附近仍有遮挡；重启应用直接进入新对话，部分设置开关重启后恢复。

| 现象 | 根因 | 修复 | 本轮验证 |
| --- | --- | --- | --- |
| 打开系统栏开关后上下没有沉浸效果，栏区与页面割裂 | `EntryAbility.immersive()` / `Index.applySystemBars()` 在开关打开时调用 `setWindowLayoutFullScreen(false)`，窗口退回系统安全区，栏区不再由应用背景覆盖；设备又把系统栏刷成默认白底 | 两种模式都保持 `setWindowLayoutFullScreen(true)`，只切换 `setWindowSystemBarEnable`；`setWindowSystemBarProperties` 的 `statusBarColor`/`navigationBarColor` 改为透明，栏区露出按页面主题同步的窗口背景 | ArkTS 编译通过（hvigor `CompileArkTS`，BUILD SUCCESSFUL）；**未真机验收** |
| 关闭系统栏时摄像头附近仍有遮挡 | 避让区只在 `applyBars()` 里采样一次；布局切换、旋转后 `getWindowAvoidArea()` 可能先返回 0，旧的 `insetTop` 就停在不足的值；系统栏可见分支还把 inset 直接清零 | `updateInsets()` 在两种模式下都用 `TYPE_SYSTEM`/`TYPE_CUTOUT`/`TYPE_NAVIGATION_INDICATOR` 的最大值留边；`syncInsets()` 跟着 2 秒栏色轮询重采样，布局晚一帧也能补上 | ArkTS 编译通过；**未真机验收** |
| 重启应用回到新对话，部分设置复位 | Web 服务用 `--port 0` 启动，每次重启端口不同。ArkWeb 的 localStorage 按 origin（含端口）隔离，客户端持久化的 `dsh.sessions.current`（上次会话）、`dsh.workspace.view.v5`（侧栏分组/排序）和 `dsh.conversation`（草稿/视图）因此落在不同 origin，等于每次都是新环境 | `NativeRuntime` 把实际端口写入 `harness-home/web-port`，下次启动优先复用；占用时从固定基址 `17431` 顺延，最后才退回 0。端口候选与 URL 解析抽成纯函数 `core/WebOrigin.ts`，只有 `EADDRINUSE` 一类监听失败才换端口重试 | `node scripts/test.cjs` 62 项（61 pass / 1 skip，新增 5 项端口候选/URL/占用判定）；ArkTS 编译通过；**未真机验收** |

说明：

- 升级到本版后的**第一次**启动仍会换到一个新 origin（旧版本每次都是随机端口，旧 localStorage
  本来就没法跨启动保留），这次启动后的会话与设置会开始稳定；第二次启动起恢复上次会话。
- 端口文件与插件写的 `harmony-native.json` 分开，避免壳层和 harmony-compat 互相覆盖。
- 系统栏打开时栏区仍是「透明覆盖 + 内容让边」，Web 组件本身不铺到栏下；要真正让网页内容
  滚到栏下还需要在页面内注入安全区 CSS，本轮没有做，避免在无法真机验证时改坏页面布局。

## 2026-11-21 GitHub issue 修复（#2–#6、终端回车）

本轮处理仓库里 5 个 open issue，并另外修了终端回车后软键盘自动收起、以及插件启用状态在应用更新后被关闭的问题。
环境：Windows 构建机 + DevEco Studio（hvigor），WSL 里有原生库与官方引擎暂存树。
先在 arm64 上构建；随后按用户要求补齐 x86_64 运行时，并在 HarmonyOS 6.1.1（API 24）模拟器上做了验收（见下方 x86 小节）。

| Issue | 修复 | 本轮验证 |
| --- | --- | --- |
| #2 fetch polyfill 收到 HTTP 205 抛未捕获异常 | `makeResponse()` 改用 `isNullBodyStatus()`：HEAD/204/**205**/304 都摘掉 body 并 `resume()` 底层连接；Response 构造放进 `settleWithResponse()`，状态码/响应头非法时 reject Promise 而不是在异步 HTTP 回调里 throw | `node scripts/test-fetch-polyfill.cjs` 19 项 PASS（新增 205 空 body、非 2xx–5xx 状态码 reject、无 body 判定）；`node tests/fetch-redirect.cjs` 12 项 PASS；设备端未单独构造 205 |
| #3 插件隔离/恢复失败会丢配置与恢复记录 | `quarantine()` 先保存**完整原 bundle 列表**再改配置；隔离记录改为可追加的 `records`（兼容旧单条格式）；配置与记录都改成临时文件 + rename；写失败时回滚配置和已移动的包；一个包都没移动成功时不改配置。`restoreLastQuarantine()` 只在**所有包都移回且配置写成功**后删记录，否则保留记录并返回错误文案；`Index` 把错误显示在启动页 | `node scripts/test.cjs` 57 项（56 pass / 1 skip，含 plugin-guard 5 项）；ArkTS 经 hvigor `CompileArkTS` 通过；失败路径未在设备上构造 |
| #4 多终端标签共用原生终端状态 | 壳层只有一路原生终端，插件改为 `multiple: false`（内核单实例地址），所有桥消息用固定 `OWNER`；`Index` 记录 owner 并忽略不匹配的 bounds/visible/focus/close，关一个标签不再清掉共用状态；`watchActiveSession` 的 cwd 也统一 owner | ArkTS 编译通过；**x86 模拟器实测**：连续两次「原生终端」仍只有 1 个 tab / 1 个 stage，bash 可执行 `echo hello` |
| #5 后台保活异步启停竞态 | `BackgroundKeepAlive` 改成串行队列 + generation：start/stop 按顺序执行，等待点后代号变化就回滚；本次新建的定位订阅在失败/被取代时撤销；连续任务刚启动就被取代时立即 `stopBackgroundRunning`；stop 失败保留 `active` 供下次重试 | ArkTS 编译通过；代码审查覆盖权限拒绝、等待中 stop、启动后立即 stop 三条路径；竞态未在设备上复现 |
| #6 全屏且无状态栏开关、挖孔挡内容、启动页简陋 | `harmony-compat` 新增 `showSystemBars`（volatile）设置行；`NativeRuntime.readShowSystemBars()` + `Index.applySystemBars()` 每 3 秒跟随，`EntryAbility` 启动时先按镜像值决定布局；沉浸式时按 `TYPE_SYSTEM`/`TYPE_CUTOUT`/`TYPE_NAVIGATION_INDICATOR` 给 Web 上下留出避让区（终端浮层同步偏移），系统栏可见时恢复安全区布局；启动页加应用图标、副标题和更清楚的解包提示 | ArkTS 编译通过；`official-engine.tar.gz` 重新打包（含新插件），运行时清单 `0.2.2-rc.1-74c426762080`；**x86 模拟器实测**：设置页两行文案与开关都在，切换后系统栏即时出现/消失，沉浸式下挖孔区域留白 |
| 终端回车后软键盘收起 | `TextInput` 改用 `enterKeyType(EnterKeyType.Send)`，`onSubmit` 里发送换行、清空输入并重新请求焦点（下一帧再补一次），可以连续敲命令 | ArkTS 编译通过；**x86 模拟器实测**：软键盘动作键显示「发送」，`echo hello` 执行后输入框清空、键盘保持展开 |
| 插件启用状态在更新后被关闭 | `NativeRuntime` 把 auto-review 改为三态：显式 `true` 注册、显式 `false` 移除、没有显式值时**不改动已有行**；旧版本默认写入的行按「用户此前在用」沿用，并把 `autoReview: true` 固化进 `harmony-native.json`；其它壳层托管的插件行同样只补缺、不删用户状态 | ArkTS 编译通过；代码审查覆盖 true / false / 缺失三条分支；旧 profile 升级场景未在设备上构造 |

### x86_64 模拟器验收（2026-11-21）

模拟器：HarmonyOS 6.1.1（API 24），`hdc -t 127.0.0.1:5555`。x86 运行时使用
`/var/tmp/deepseek-harmony-x86` 里的 9 个命令库（node/bash/toybox/tar/cpio/unzip/zip/rg）
重新打包引擎（x86 addons + 新插件），HAR 以 `abiFilters: ["x86_64"]` 构建，HAP 仅含 x86 库。

- 首次启动解包：引擎 49 MB 约 23 s，npm/python/vim 约 7 s；`IEC_LOGGER` 无
  `THREAD_BLOCK`/`APP_FREEZE`。
- 发现并修复：当前预编译 x86 `libnode.so` 进程内**第一次浮点取模返回 NaN**，撞上
  `@js-temporal/polyfill` 初始化，导致 11 个核心插件 import 失败、界面停在
  「Failed to load plugins」。`runtime-preload.cjs` 在 x64 上先用变量做一次浮点取模
  预热（字面量会被解析期折叠），修复后 `web-stderr.log` 无插件失败，Web GUI 正常。
- 已验证：
  - Web GUI 正常显示工作区选择、会话输入框与「Get started」；
  - 设置 → General 末尾出现 `HarmonyOS adaptation / Background keep-alive` 与
    `Show system status and navigation bars` 两行；
  - 打开系统栏开关后状态栏（时间/电量）与底部手势条立即出现，
    `harmony-native.json` 变为 `{"keepAlive":false,"showSystemBars":true}`；关掉后恢复
    沉浸式，顶部保留挖孔高度的背景留白（[截图](images/x86-system-bars.jpg)）；
  - 原生终端：打开后有 `bash-5.3$` 提示符，`echo hello` 正常执行；软键盘动作键为
    「发送」，执行后输入框清空、键盘不收起（[截图](images/x86-terminal-enter.jpg)）；
    再次点「原生终端」仍只有一个 tab；
  - 终端插件标志 `window.__dshHarmonyTerminalReady/Apply === true`，nonce 已注入；
  - 首页/工作区选择界面见 [截图](images/x86-home.jpg)。
- 未验证：x86 运行时只有 12 个命令，python/git/gh/curl 等未构建，未测试这些功能；
  auto-review 旧 profile 升级保持、保活竞态、插件隔离失败路径仍未在设备上构造。

### 0.1.0.6 首次启动看门狗与安全模式误隔离（2026-11-21）

0.1.0.6 首次安装到真机后的第一次启动在解包末尾触发 `THREAD_BLOCK_6S` / `APP_FREEZE`；
第二次启动进入安全模式，把所有第三方插件（包括用户启用的 auto-review）移进隔离目录。

- **根因**：`NativeRuntime.pruneOldRuntimes()` 在 `ensure()` 里**同步递归删除**旧
  `runtime-*` 目录（约 593 MB、2.6 万个文件），跑在 UI 线程上；解包完成后一次删完，
  超过 6 秒看门狗阈值。进程被杀时还没走到 `markBootSucceeded()`，`.boot-in-progress`
  残留，下次启动被误判为「插件导致启动失败」，于是整批隔离。
- **修复**：
  1. 旧运行时改为**分片删除**：每个宏任务最多 8 ms，剩余交给 16 ms 定时器继续；
     目录用不可见后缀标记二次访问，非空/失败不再重试，避免空转。
  2. `PluginGuard` 新增一次性自动恢复：只对「上次启动未完成」这类崩溃/看门狗隔离
     生效，每个安装最多尝试一次（`.auto-restore-attempted`）；插件 import 失败导致的
     隔离不自动恢复，避免反复把引擎弄挂。
  3. Web GUI 起来后若仍有隔离，显示「安全模式：已停用 N 个插件 / 恢复插件」提示条。
  4. 新增宿主测试 `tests/plugin-guard.cjs`（5 项：原配置保存、完整恢复、缺目录不改配置、
     半恢复保留记录、自动恢复仅一次/插件失败不自动恢复），并纳入 `scripts/test.cjs`。
- **验证**：
  - 修复后的 0.1.0.6 已装到真机（versionCode 7）并启动：`hilog -x` 中
    `THREAD_BLOCK` 与 `APP_FREEZE` 计数均为 0；Web GUI 与插件页正常，
    `web-stderr.log` 无 `did not activate`。
  - `node tests/plugin-guard.cjs` 5/5 通过；`node scripts/test.cjs` 纳入后通过。
  - **未在设备上复现**「全新解包后删除旧运行时」这条路径：修复包安装时 runtime 已存在，
    没有旧目录可删；分片删除的实际耗时留待下一次运行时升级复核。
  - **自动恢复未在设备上触发**：手机上的隔离由旧版本造成，用户已手动恢复；当前自动
    恢复逻辑只有宿主测试覆盖。下次再出现崩溃类隔离时会走一次性自动恢复。

### 本轮未验收（明确不写成已通过）

- **arm64 真机**已安装 0.1.0.6（versionCode 7）并启动成功，但界面/终端功能项仍以 x86
  模拟器验收为准；分片删除旧运行时与自动恢复插件这两条路径没有在真机上触发；
- 挖孔/手势条避让的像素值与真机 `getWindowAvoidArea()` 返回值是否一致未验证（模拟器只看到留白）；
- 系统栏可见时状态栏/导航栏底色在报告机型上是否仍被系统强制成白色（历史问题）未复测；
- `showSystemBars` 切换时 ArkUI 安全区布局重排是否闪动未逐帧验证；
- 终端 `EnterKeyType.Send` 在不同输入法下的行为未逐一验证（模拟器键盘为「发送」且保持展开）；
- 插件隔离/恢复的失败路径（目录只读、磁盘满）未在设备上构造复现；
- auto-review 从「旧版本自动安装」升级到本版的迁移未构造旧 profile 复现。


## 应用内浏览器原型（未验收）

- 设备运行环境中安装仓库声明的 TypeScript 开发依赖后，`env -u NODE_OPTIONS node scripts/test.cjs`：163 项通过、6 项因缺少随包 `official-engine.tar.gz` 跳过；包含浏览器侧栏、观察脚本和信箱的宿主模拟测试。
- `BrowserMailbox.ets` 在模拟 `@kit.ArkTS` 模块声明下通过 TypeScript 严格类型检查；这不是 ArkTS SDK 编译。`env -u NODE_OPTIONS node scripts/test-fetch-polyfill.cjs` 与 `node tests/fetch-redirect.cjs` 分别通过；敏感信息扫描通过。
- 浏览器确认与权限预设联动已由宿主模拟覆盖：`auto`/`danger-full-access` 跳过原生面板，`read-only`/`workspace-write`/`custom`/读取失败仍要求确认，模式中途变化降级为人工确认；使用真实中继进程与转译后的原生中继/桥完成端到端模拟。真实 `permissionPresets` 服务经引擎源码确认，但未在真机会话中实测。
- **未验收**：HAP 构建、DSH profile 的插件加载、ArkWeb 的导航/隔离/关闭和页面观察、Agent 端到端操作及原生人工授权。控制工具默认不注册，显式开启代码路径亦未真机验收；不能据宿主模拟测试声称 Agent 已可在实际应用中操作浏览器。独立 Web controller 不证明 Cookie 隔离；浏览器当前跨会话共享。

## 2026-11-18 安全审查整改

针对 `SECURITY-REVIEW-2026-11-18.md` 的整改。本轮**没有连接设备、没有交叉编译原生库、没有重打包 HAP/引擎归档**；宿主侧验证项与真机未验收项严格分开。

| 报告项 | 修复 | 本轮验证 |
| --- | --- | --- |
| H-01 生产包开启 WebView 调试 | `EntryAbility` 改用 `BuildProfile.DEBUG`：debug 开、release 显式关；删除 `pages/KbTest`、`kbtest.html` 与 `main_pages.json` 注册 | 本机 hvigor 生成的 `BuildProfile.ets` 有 `DEBUG` 字段，SDK `@ohos.web.webview.d.ts` 有 `setWebDebuggingAccess(boolean)`。**2026-11-22 复核并按分发模型确认**：GitHub Release 只发未签名 HAP、由开发者自签，构建走 hvigor 默认 debug 模式（`BUILD_MODE_NAME='debug'`、`DEBUG=true`），**有意保留 ArkWeb 调试能力**，不作为待修项；将来若上架/正式分发，需另做 release 模式构建并验证 `DEBUG=false` |
| H-02 定位权限用于保活 | **按用户决定保持现状，未改**；接受风险写入 [SECURITY.md](SECURITY.md) 与 README | — |
| M-01 WebView 跨源桥/注入/console | `javaScriptProxy.permission` 限定 `http://127.0.0.1:<port>`；`scriptRules` 只给本地 origin；终端/下载桥加每次启动随机 nonce（终端插件与 rawfile 副本同步）；console 校验 `getSourceId()` 来源；下载分片限 256 KiB、单任务 256 MiB、8 个任务、5 分钟超时；`fileAccess`/`databaseAccess` 关闭；主框架导航按 `url.URL.origin` 收口 | `node scripts/test.cjs` 桥脚本顺序测试通过；nonce/配额逻辑在 Node 侧做过临时验证（未入库）；ArkWeb 的 permission/scriptRules/getSourceId 真机行为未验证 |
| M-02 fetch 跨源重定向泄漏认证头 + HTTPS→HTTP 降级 | 跨 origin 剥离 `authorization`/`proxy-authorization`/`cookie`/`cookie2`/`host`；303 与 301/302 POST→GET 清理请求体头；拒绝 HTTPS→HTTP 与非 http(s) 目标 | `node scripts/test-fetch-polyfill.cjs` 16 项通过；新增 `node tests/fetch-redirect.cjs` 12 项通过（含自签证书端到端降级用例） |
| M-03 上游/二进制缺校验 | `lib/common.sh` 新增 `iec_fetch_verified`（curl + SHA-256，失败即退）与按 commit 的 clone 校验；所有上游依赖已固定 SHA-256 或 commit（依据见 `docs/SOURCES.md`）；`pack-native.sh` 缺新 npm/引擎产物时失败，归档生成 `ENGINE-MANIFEST.sha256`/`official-engine.sha256`；`runtime-manifest.mjs` 校验 sidecar | 所有改动的 shell 脚本 `bash -n` 通过；`runtime-manifest check` 通过；15 个上游 tarball 已按官方地址实测计算 SHA-256（zstd 另有官方 `.sha256` 对得上）；npm/引擎归档已重建 |
| M-04 原生二进制加固不足 | `native/iec/CMakeLists.txt` 按编译器能力启用 `-fstack-protector-strong`、`-D_FORTIFY_SOURCE=2`、PIE、RELRO/now；`build_git.sh`/`build_curl.sh` 默认打开 FORTIFY，仅 `IEC_NO_FORTIFY=1` 显式降级；审计脚本检查 ELF 加固标志 | 宿主 CMake Release 构建确认 `Type: DYN`、`BIND_NOW`、`__stack_chk_fail`、FORTIFY 宏；OHOS HAR 已用 DevEco NDK 重建，HAP 内 `libiec_server.so` 确认 `__n1` ABI、`BIND_NOW`、`__stack_chk_fail` |
| M-05 运行时完整性只靠目录名 | `.installed` 改为 JSON schema 2：版本 + 6 个关键文件 SHA-256 + 随包清单摘要；启动时重算抽查，不符/旧格式整棵重解，不删 `harness-home`；安装标记改到最后一步写 | `node scripts/runtime-manifest.mjs check` 通过；Node 侧语法转译通过；真机启动耗时与哈希 API 行为未验证 |
| M-06 日志含 token/argv/env 且无轮转 | 壳层 `appendLog`/`writeLog` 落盘前脱敏，`dsh.log`/`web-stderr.log` 4 MiB 轮转保留 2 份；原生 `Logger::Redact` 统一脱敏所有 sink，文件 sink 4 MiB 轮转；启动时清理旧的 `iec-*.log`（保留最近 10 个）；exec_server 完整 argv/env 降到 Debug（`IEC_LOG_DEBUG=1`） | 脱敏纯函数 10 组样例通过（临时脚本，未入库）；原生轮转/脱敏手写 7 MiB 验证；`node scripts/test.cjs` 通过 |
| M-07 原生边界 DoS/完整性 | py_runner：输出 64 MiB 上限、并发 16、env/arg 256、单字符串 64 KiB、内联 stdin 16 MiB、文件 stdin 流式且 64 MiB 上限、读空闲 30s/写 60s 超时；归档硬链接/符号链接越界 fail-closed + `SECURE_SYMLINKS`/`SECURE_NOABSOLUTEPATHS`；`exec_so` 改单次 `open(O_NONBLOCK\|O_NOFOLLOW\|O_CLOEXEC)` + `fstat`；fork 前构造环境、去掉子进程 `setenv`；延迟 kill 校验 `starttime`；TTY 归属校验；procmap 5 分钟 TTL + 1024 上限；`SO_PEERCRED` 不可用改拒绝 | WSL 宿主回归 `bash native/iec/scripts/test_iec_native_host.sh`：80 checks 通过、fs shim 15 checks（1 项既有 SKIP）；`native/iec/tests/py_runner/run.sh` 19 项通过；CMake 构建 iec_server 通过 |
| L-01 终端 cwd 换行注入 | `Terminal.writeCd()` 拒绝含 `\n`/`\r`/`\0` 的 cwd，保留单引号转义 | Node 侧对照验证通过；真机未验收 |
| L-02 URL 过滤偏宽/能力面 | 改用 `url.URL` 解析比较 origin；主框架只允许本地 http(s)；`data:`/`blob:`/`javascript:`/`file:` 拦截；关闭 `fileAccess`/`databaseAccess` | 未真机验证；`about:blank` 拦截是否影响首屏需真机确认 |
| L-03 默认注册实验性 auto-review | 默认不注册；仅 `harmony-native.json` 里 `autoReview: true` 时注入，关闭时清掉旧插入行；`harmony-compat` 镜像文件改为合并写，保留其它字段 | 未真机验证 |
| L-04 插件无沙箱 | 在 README 与 `docs/SECURITY.md` 明确“安装插件 = 完全信任”，不再把 `PluginGuard` 描述为隔离 | 文档 |
| L-05 CI/发布门禁不完整 | 新增 `host-tests.yml`、`runtime-manifest.yml`、`binary-audit.yml`；action 固定 commit SHA；`build.mjs` 增加 `--release`，release 默认强制严格清单校验；`secret-scan.yml` 增加历史扫描 | 4 个 workflow YAML 解析通过；GitHub Actions 未实际运行 |
| L-06 secret-scan 覆盖不足 | 增加华为 AK/SK、`sk-proj-`、PEM 私钥、GitLab/阿里云/腾讯云/Stripe/npm/HuggingFace/SendGrid/Google OAuth 规则；pre-push 扫推送范围内所有提交；新增 `--history` 与提交信息扫描；对历史中已移除的公开 CA 与无口令构建模板按精确 blob SHA-256 豁免 | `node --test tests/secret-scan.cjs` 7/7 通过；`--all` 与 `--history`（默认 200 提交）本机通过 |
| L-07 调试页进入 release | 已删除 `KbTest.ets`、`kbtest.html`、页面注册 | 全仓无残留引用；HAP 未重建 |
| L-08 导出 Ability 与外部入口 | 未改：`EntryAbility` 仍 `exported: true`（桌面启动器需要），当前无外部 want 参数处理；边界写入 SECURITY.md | — |
| L-09 原生进程生命周期 | 与 M-07 合并处理：`SO_PEERCRED` 不可用拒绝、延迟 kill 身份校验、procmap 清理、TTY 归属 | 宿主回归覆盖 TTY 归属与 pid 身份判据 |

### 本轮未验收（明确不写成已通过）

- release 构建实际产物里 `BuildProfile.DEBUG=false`、DevTools 无法附着；
- ArkWeb 的 `javaScriptProxy.permission`、`scriptRules` 精确 origin（含端口）、`ConsoleMessage.getSourceId()`、`fileAccess(false)` 在 API 18 真机上的行为；
- nonce 桥端到端（终端 tab、下载保存、外链跳转）与同源预览仍可读 nonce 的残余风险；
- 运行时 `.installed` 哈希校验的真机耗时、`hash.hash` 行为与旧版升级首启重解；
- 壳层/原生日志脱敏与轮转在设备上的实际效果；
- 真机只验证了覆盖安装、运行时重解包与 Web GUI 首屏；nonce 桥（终端 tab/下载/外链）、日志轮转、TTY 归属、py_runner 上限、`autoReview` 开关等仍未逐项验收；
- 本轮只重建了 IEC 服务端库（`libiec_server.so`、`libncploader.so`、`libdsh_terminal.so`）与 npm 归档；`libnode`、`libpython`、`git`、`gh` 等命令库沿用上一轮产物，其 `CANARY=no` 仍待单独重编；
- 4 个 GitHub Actions workflow 未实际运行；发布页尚未真正发布，只有本地 `dist/SHA256SUMS` 自校验；

### 交叉编译与重打包（2026-11-18）

| 项目 | 操作 / 结果 |
| --- | --- |
| OHOS 交叉编译 | WSL SDK 的 libc++ 命名空间是 `__h`，与设备随包 `libc++_shared.so` 的 `__n1` 不一致，直接链接报 `std::__h::basic_string` 未定义；改用 DevEco NDK（`__n1`）经 hvigor 重建 HAR，WSL 只负责 npm/引擎归档 |
| `libiec_server.so` | `node scripts/build.mjs --clean`：HAR 重编，未 strip 4,721,016 B；HAP 内 strip 后 1,012,864 B，SHA-256 `7b7bdc48f273482c3e20ab5fffb36d1445b2378ba8a497905de0f944ac83a8ab`；确认 `__n1` ABI、`BIND_NOW`、`__stack_chk_fail`，且包含本轮新增的 “unsafe symlink”“caller identity is unavailable”“output limit” 等路径 |
| `npm.tar.gz` | `build_node.sh npm` 从 Node v24.22.1 `deps/npm` 重打，2,788,831 B，SHA-256 `c051c4e26fa673550db6b2fe8267923847cc9a47bd9b7727eb2a2bf2f66e7df1` |
| `official-engine.tar.gz` | 重打包（含 harmony-compat nonce、`ENGINE-MANIFEST.sha256` 26,685 个文件、package-lock），49,355,576 B，SHA-256 `f070799c2a506c69f63d09453936ede46408be48760fbcca4c637e503d80a970`；sidecar 自校验通过 |
| 运行时清单 | `0.2.2-rc.1-26cc87b18562`；Windows 与 WSL 两个 Node 环境算出的版本一致（修复了 `localeCompare` 排序与路径分隔符导致的跨平台摘要不一致）；`node scripts/runtime-manifest.mjs check` OK；HAP 内 `runtime-manifest.json` 与之一致 |
| 二进制审计 | `audit-binaries.sh`、`audit-sources.sh` 通过：随包 ELF 全部 RELRO/NOW/NX=yes；`libiec_server`/`libncploader`/`libdsh_terminal`/`libpython`/`librg` 的 CANARY=yes |
| 发布资产（本地） | `dist/PocketHarness-0.1.0.5-arm64-unsigned.hap`（312,689,580 B）SHA-256 `3d3e12b720b759c8c8b6fa4de6f50e9609fb6a2b7c32e59b2a77284ca04516d9`；`dist/pocket-harness-native-arm64-v8a.zip`（34 个库）SHA-256 `c9241108ad712ea4e40ea2c72935bef145bac540219998686da004e84dba8db1`；`sha256sum -c dist/SHA256SUMS` 通过 |
| 说明 | 本次是默认 debug 构建（`BuildProfile.DEBUG=true`）；release 构建与真机安装仍未验收。命令库（node/python/git/gh 等）未重编，CANARY=no 保留。 |

### 真机覆盖安装（2026-11-18）

- `hdc install -r entry-default-signed.hap` → `install bundle successfully`；设备上 `versionCode=6`、`versionName=0.1.0.5`，应用数据保留。
- 新运行时 `runtime-0.2.2-rc.1-26cc87b18562` 在设备上完成解包：`official-engine.tar.gz` 49,355,576 B、`npm.tar.gz` 2,788,831 B；`.installed` 为 schema 2 JSON，含 `manifestSha256` 与 6 个关键文件哈希。
- 删除 `.installed` 强制整棵重解包两次，进程均存活（观察 200s/240s），无 `THREAD_BLOCK`/`APP_FREEZE`；Web GUI 首屏正常显示，ArkWeb `ExecuteJavaScript` 轮询运行中。
- **已知问题（未定位）**：覆盖安装后的第一次启动曾出现一次闪退；当时未保留日志。随后 3 次启动（含 2 次强制重解包）均未复现，暂记为偶发，后续真机回归时继续观察。

## 2026 年 11 月早期验证汇总

以下四节保留当时的构建、验收和待办状态。后续版本请参阅[12 月 13 日 rc.1 升级验证](#dsh-rc1-validation)、[12 月 14 日 rc.2 真机复测](#dsh-rc2-validation)和本文开头的分版本记录。

### 当时已确认

| 项目 | 操作 | 结果 |
| --- | --- | --- |
| ArkTS 构建 | `node scripts/build.mjs` | `BUILD SUCCESSFUL` |
| arm64 运行时 | 交叉编译 Node 24.22.1 / Bash 5.3 / toybox / libarchive / ripgrep | 全部产物随 HAP 打包 |
| Git 原生库 | `build_git.sh` 交叉编译 Git 2.56.0，静态链 zlib/PCRE2/OpenSSL/libcurl | `libgit.so`/`libgit-remote-http.so` 随 HAP 打包，导出 `iec_git_main`/`iec_git_remote_http_main`；宿主 musl 环境验证 HTTPS clone 成功 |
| 发布签名构建 | release 证书 + `PocketHarnessRelease` signingConfig | 签名 HAP 与 `.app` 均构建成功 |
| debug 签名构建 | U 盘 `PocketHarnessDebug` + `material/` | `entry-default-signed.hap` 构建成功，`hap-sign-tool verify-app` 通过，证书链与 U 盘 debug `.cer` 一致 |
| 上架包 | project 模式 `assembleApp` | `build/outputs/default/*.app`，`pack.info` 中 bundle 与版本一致 |
| release HAP 安装 | `hdc install` | 被拒：`9568322 signature verification failed due to not trusted app source`（发布签名不能侧载，符合预期） |
| 调试签名安装 | debug Profile + `hdc install -r` | `install bundle successfully`，`aa start` 后首屏渲染正常（本次改包名前） |
| 官方 Web GUI | 真机 | `dsh --profile web` 启动后 Web 组件加载出官方界面 |
| 冷启动首屏门控 | 真机 force-stop 后重新启动 | 启动页保持到会话/右栏出现后才撤掉；修正兜底计时后未再露出「选择一个工作区开始」的半成品页 |
| 冷启动性能 | 真机 force-stop 冷启动 + Node CPU profile | 可用时间约 11–15s（优化前约 50–55s）；`process.report.getReport()` 阻塞约 32s，短路后 `/api/session/create` 32.4s→约 0.3s |
| 原生终端 | 真机 | bash 正常启动；`pwd` 落在当前会话工作目录；`Ctrl-Z`/`fg` 作业控制可用 |
| 终端崩溃修复 | 真机 | `runtime-manifest.json` 给 bash/sh 补 `"arity": 3` 后不再 139 |
| 返回手势 | 真机 | 菜单 → 设置 → 右侧栏/终端 → 左侧抽屉逐层关闭；无浮层时交回系统 |
| 引用浮层 | 真机 | 「引用文本」按钮出现在选区下方 |
| 双指缩放 | 真机 | 已禁用 |
| fetch 补丁 | 真机终端 | JSON、gzip、FormData multipart、SSE、AbortError、外部 HTTPS 均通过 |
| 引擎插件表 | `bash scripts/check-engine-web.sh` | web profile 291 个插件，stderr 为空 |
| 引擎附件补丁 | `bash scripts/check-engine-archive.sh` | `attachment pure-JS fallback` 已写入归档；归档内 `dsh-attachment-local` 按文件头识别 PNG/JPEG/WebP/GIF 并原字节透传 |
| 真机附件上传 | 覆盖安装后经 ArkWeb 页面与 UI 文件输入实测 | pdf 与 png 上传均返回 `ok:true`；图片附件卡进入 ready 状态（不是 `upload.status === "error"`），移除按钮可用 |
| 运行时清单自动化 | `node scripts/runtime-manifest.mjs sync/check` | 按实际字节计算；重复 sync 结果不变；篡改 version 后 check 退出 1；构建出的 HAP 内清单为新版本 |
| 本次启动/清单改动编译 | `hvigor assembleHap` | `CompileArkTS`、`PackageHap` 通过；本机 `SignHap` 仅因未挂载签名 U 盘失败 |
| 宿主机测试 | `node scripts/test.cjs` | 39 项通过（含附件上传钩子、图片补丁与沙箱边界持久化的行为验证） |
| fetch 回归 | `node scripts/test-fetch-polyfill.cjs` | 15 项通过 |

### 当时未验收

- 首次安装/重解包提示：真机上确认安装后能看到「正在解包官方引擎与 npm」和首次启动说明，普通冷启动/未换运行时的覆盖升级不出现该提示；
- 新包名 `com.snoworwind.phoh` 的 debug Profile 侧载安装（需要重新生成自动签名）；
- Git 在 IEC 沙箱内的真机链路：`git clone/fetch/push` 的 HTTPS、CA bundle、`git-remote-https` 启动器与文件 shim（宿主 musl 验证不等同于鸿蒙设备）；
- 应用市场实际审核与上架；
- 后台保活：授权模糊定位后切后台/锁屏，引擎是否持续运行、通知栏行为与持续时间；
- 模型调用工具（`bash`/`rg`/文件工具）、工作区目录选择、文件上传、审批面板的完整链路；
- 附件消息回看与重启持久化：真机已验证上传与附件卡 ready，但尚未发送消息让模型读取，也未验证重启后历史附件仍可回看；
- 登录或配置 API Key 后的真实对话，以及不同网络环境的证书链覆盖。后续 0.2.1.0 真机复测已确认基本聊天正常，尚不能据此确认所有网络场景。
- JIT-less V8 的长任务性能与内存占用。

### 当时新增命令的构建验证

本机（macOS + DevEco SDK 的 OHOS clang 15 cross target）已重新构建以下 IEC 命令对象，全部为 `aarch64-linux-ohos` 共享库，入口符号用 `llvm-nm -D` 核对：

| 组 | 命令 / 库 | 构建脚本 |
| --- | --- | --- |
| P0 | `python`/`python3`/`pip`（`libpython.so`）、`curl`、`ssh`/`scp`/`ssh-keygen`/`dbclient`、`sftp`、`jq` | `build_python.sh`、`build_curlcmd.sh`、`build_dropbear.sh`、`build_sftp.sh`、`build_jq.sh` |
| P1 | `diff`、`bc`、`nc`、`hexdump`、`less`/`more`、`vi`/`vim`、`gh`、`git-lfs` | `build_extra_commands.sh`、`build_bc.sh`、`build_less.sh`、`build_vim.sh`、`build_gh.sh`、`build_gitlfs.sh` |
| P2 | `openssl`、`tree`、`sqlite3`、`rsync`、`xz`/`unxz`/`xzcat`/`lzma`/`unlzma`/`lzcat`、`zstd`/`unzstd`/`zstdcat` | `build_opensslcmd.sh`、`build_tree.sh`、`build_sqlite3.sh`、`build_rsync.sh`、`build_xz.sh`、`build_zstd.sh` |

- 运行时清单 51 个启动器、34 个 `.so`；`node scripts/runtime-manifest.mjs check` 通过；
- `entry-default-unsigned.hap` 已在本地重新打包（约 299 MB），HAP 内清单与 34 个库一一对应；
- Python 3.12.14 静态模块包含 `_ssl`、`_sqlite3`、`_lzma`、`_ctypes`、`_curses`、`readline`；`python-stdlib.tar` 内含 pip/setuptools/wheel；
- Vim 9.1.1000 small + `vim-runtime.tar.gz`；`gh`/`git-lfs` 用 Go c-shared，只依赖 `libc.so`；
- **尚未在真机运行**：Go c-shared 的运行时初始化、Python 交互式 REPL、`ssh` 首次连接、`vim` 终端渲染等仍需设备验证；本轮按要求未连接手机、未推送远程。
- 调试证书签名已完成：`entry-default-signed.hap`（约 301 MB），`hap-sign-tool verify-app` 返回 `Verify success`，profile 与 `Pocket Harness DebugDebug.p7b` 逐字节一致；SHA-256 `2558ed9494db2793b5c4be2b69d1d9f52240a69b851c8300594b4af60b411226`。

### 当时的已知缺口与假设

1. **两套 C++ ABI 怎么对齐**：`libiec_server.so` 由 hvigor 用 SDK 头文件构建、引用 `__n1`；交叉编译的产物必须用同名空间。V8 又需要 libc++ 22 的 `<ranges>`，做法是「libc++ 22 头文件 + `__config_site` 改成 `__n1`」，用 `scripts/probe-ranges-n1.sh` 验证过 ranges 能编译且 `-z defs` 链接随包 `libc++_shared.so` 全解析。
2. **引擎归档**只删 `.d.ts`、`.map`、`.ts` 源码、`.md`、`.pdb` 与 `prebuilds/`，不按 `doc`/`locale`/`test` 目录名删除——这些文件在真机上确实会被用到。生成与校验见 `scripts/engine-prune/finalize-ship-list.sh`。
3. **追加进引擎树的三个原生插件**按运行期加载器的本地构建路径摆放（`node-addon-require-builtin/build/napi/…`、`@deepseek-ai/node-addon-system-linux-arm64/bin/{musl,gnu}/`、`node-pty/build/Release/`），两套 libc 目录各放一份。
4. **引擎需要可写的 `DSH_HOME`**（`filesDir/harness-home`）；只读目录会在插件挂载前失败。
5. 组件来源规则与逐项清单见 [组件来源](SOURCES.md)。
6. **同步解包造成界面停顿（后续已修复）**。当时 `unpackResource()` 同步执行，进度圈会停住。现行实现将读取与解包移到 NAPI 工作线程，界面异步等待，见[启动时序](ARCHITECTURE.md#启动时序)。
7. **运行时清单自动化只覆盖命令行构建**：直接使用 DevEco IDE 的 Build 不经过 `scripts/build.mjs`，不会执行 sync/check；发布构建应统一使用 `build.mjs`，或给 hvigor 增加预构建任务。
8. **`runtime-preload.cjs` 会改变无参 `process.report.getReport()` 的返回**：应用运行时里无参调用只返回 `{ header: {} }`，用于跳过约 30s 的 CPU/network 枚举；需要完整诊断报告时设 `DSH_LITE_REPORT=0`。带 options 的调用不受影响。

## 2026-11-17 设备测试报告修复

设备测试（`pocketharnessohos测试结论.docx`，运行时 0.2.2-rc.1）列出的问题及本轮处理：

| 报告项 | 根因 | 修复 | 本轮验证 |
| --- | --- | --- | --- |
| `rg` 任何参数都报 `requires at least one pattern`（P0） | `iec_rg_main` 忽略 `_argc/_argv`，CLI 解析读 `std::env::args()`；dlopen 后那是宿主 argv | `scripts/rg/build-ripgrep.sh` 让解析器读 IEC 传入的参数 | 重建 `librg.so`（OHOS aarch64，4.9 MB）；同一补丁的宿主 `.so` 用 ctypes 调用：pattern/no-match/`--version`/`--files`/`-c` 全部通过 |
| `gh`、`git-lfs` dlopen 失败，退出码 125（P1） | stock Go 的 c-shared 用 initial-exec TLS（`R_AARCH64_TLS_TPREL64`），鸿蒙 musl 拒绝 | 改用 OpenHarmony Go 工具链（`GOOS=openharmony`，TLSDESC）；新增 `fetch_go_ohos.sh`，构建脚本强制 `GOTOOLCHAIN=local`、固定 tag 并检查产物无 TPREL | 重建 `libghcmd.so`（43 MB）与 `libgitlfscmd.so`（13.6 MB）：`R_AARCH64_TLSDESC`、无 TPREL、`NEEDED` 仅 `libc.so`、入口符号存在。未在真机跑 `gh`/`git lfs` 业务 |
| `openssl req`/`ca` 失败（P2） | `OPENSSLDIR` 编进了构建机路径 | `--openssldir=/etc/ssl`；随包 `harmony/openssl.cnf` 落到 `<sysroot>/certs/openssl.cnf`，`OPENSSL_CONF` 指向它；建好 `ca` 目录/index/serial | 重建 `libopensslcmd.so`；`libcrypto.a` 内已无 `/Users`、`/mnt/d` 路径，含 `/etc/ssl` |
| `python3 -m venv` 失败、`_bz2` 缺失（P2） | 构建时删掉 `ensurepip`；没有 `libbz2` | 保留 `ensurepip` 并补 `_bundled` pip wheel；新增 `build_bzip2.sh` 供 `_bz2`；清理 `._*` | 只改了脚本，**本轮未重建 `libpython.so`**（构建机缺 host python3.12），需在构建机重跑 `build_python.sh` |
| `tar -cjf`/`-cJf` 失败（P3） | libarchive 没编 bzip2/xz/zstd 后端 | `build_libarchive.sh` 静态链四个编解码器 | 重建 `libarchive.so.13`、`libbsdtar.so`、`libbsdcpio.so`、`libbsdunzip.so`、`libzipcmd.so`；符号表确认 `archive_liblzma_version`/`libzstd`/bz2 filter 均在 |
| `zip -v`、`unzip -v` 不支持（P3） | 前端没有 `-v` | `zip_entry.c` 处理 `-v/--version/--help`；新增 `unzip_entry.c` 包住 bsdunzip：`-v` 无归档时打印版本，有归档时映射到 `-l` | 宿主用 stub libarchive 跑过 `-v`、`--version`、`-v a.zip`、`-qv a.zip`、`-d out -v a.zip`、`-l` |
| `diff --version` 报错（P3） | 直接转发给 `git diff`，git 不认识 | `cmd_diff.c` 自己回答 `--version/-v` 与 `--help/-h` | 宿主编译验证：两开关退出 0，正常比较/`-q`/`-s` 行为不变 |
| `node-pty` 在 IEC shell 内 `forkpty` 失败（P3） | 沙箱不允许 `fork`；tty shim 只能接管 pty fd/RPC | 未改代码，记为已知限制（见 `ARCHITECTURE.md`） | — |

本轮构建在 WSL Ubuntu 上完成（OHOS clang 15 + sysroot），未连接真机、未推送远程。`gh`/`git-lfs` 的 `GOOS=openharmony` 产物只做了 ELF/符号层验证，业务链路仍需真机复测；`libpython.so` 需要在有 host python3.12 的构建机重编后才能随包升级。

## 2026-11-17 第二次修复（账号页白屏 / 文件下载）

| 问题 | 根因 | 修复 | 验证 |
| --- | --- | --- | --- |
| 下载 agent 交付的文件没有反应 | 官方 GUI 的「下载」把文件读成 `blob:` 后点 `<a download>`；ArkWeb 没有下载委托，blob 下载被静默丢弃 | 文档起点注入桥脚本接管 `<a download>`（含 `anchor.click()`）与 `onDownloadStart`，字节经 `javaScriptProxy` 分片（256 KiB）交给壳层，`DocumentViewPicker` 落盘 | 桥脚本在 Node + 假 DOM 下验证：blob 锚点被拦截、原点击被抑制、600 KiB 文件切成 4 片并原样重组；下载名取自 `download` 属性 |
| DeepSeek 账号点「查询用量」白屏、退不出去 | 该链接是 `<a target="_blank">`；`multiWindowAccess(false)` 下没有新窗口处理器会挂住渲染进程，轮询停止后返回手势仍被残留的对话框状态吃掉 | 捕获阶段拦下所有 `target=_blank`：站外转系统浏览器、站内就地导航；`onLoadIntercept` 只放行本地 origin；`onBackPress` 在 2.5 s 没有页面采样时忽略残留浮层，并把跑出站外的页面拉回本地 | 桥脚本验证：`platform.deepseek.com` 触发 `openExternal`、站内 `_blank` 就地导航、普通链接不受影响；未在真机复测账号页 |
| 不该伪造 `window.dshDesktop` | 引擎用 `"dshDesktop" in globalThis` 判断桌面版，会改变 onboarding / 转写视图 / 拖拽 / 分析等行为 | 改为只做 DOM 层拦截，不注入 `dshDesktop` | 桥脚本断言 `dshDesktop` 不存在 |

本轮只改 ArkTS 与文档，未重建原生库、未连接真机、未推送远程。

## 2026-11-17 用 release 资产补全本地构建

本机此前只有一部分原生库（缺 libpython/libgit/libcurl 等 15 个）。从 v0.1.0.2 的
`pocket-harness-native-arm64-v8a.zip` 与 HAP 资产补齐后，本地可以构建完整包：

- 原生库：只补缺失的 15 个（libpython、libgit、libgit-remote-http、libcurlcmd、
  libjqcmd、libbccmd、libdropbear、libsftpcmd、liblesscmd、libvimcmd、libtreecmd、
  libsqlite3cmd、librsynccmd、libxzcmd、libzstdcmd）；本轮修过的 `librg.so`、
  libarchive 前端、`libopensslcmd.so`、`libghcmd.so`、`libgitlfscmd.so` 保留本机构建，
  没有被旧资产覆盖。
- 运行时归档：从 release HAP 取回 `npm.tar.gz`、`python-stdlib.tar`、
  `vim-runtime.tar.gz`，放进 `entry/src/main/resources/rawfile/tools/`。
- Python：`python-stdlib.tar` 里补回 CPython 3.12.14 的 `ensurepip` 与
  `pip-25.0.1` wheel，`python3 -m venv` 不再报 `No module named ensurepip`；
  `_bz2` 仍编在 `libpython.so` 里，要等重建 Python 才能补上。
- 构建：`node scripts/build.mjs` 重算清单为 `0.2.2-rc.1-79f47bdf59e8`，
  `assembleHap` BUILD SUCCESSFUL，产出签名的 `entry-default-signed.hap`（303 MB）。

本轮未连接真机、未推送远程。

## 2026-11-17 运行时二进制遗留问题（BINARY-FIX-REMAINING）

对照真机复测报告 `BINARY-FIX-REMAINING.md`（运行时 `0.2.2-rc.1-79f47bdf59e8`）逐项处理。
本轮在 WSL 上重建了 `libpython.so`、`librg.so`、`libghcmd.so`、`libgitlfscmd.so`、`pty.node`
并重新算出清单 `0.2.2-rc.1-4efcf73f4e8a`；宿主测试覆盖路由、启动器与 stdlib 定位，真机完成了覆盖安装、
首次解包、Web GUI 启动与 `git lfs` 验收。

| 报告项 | 根因 | 修复 | 本轮验证 |
| --- | --- | --- | --- |
| `git lfs` 不能调 `git`（P1） | 沙箱拒绝执行任何 ELF：`execve` 对 `bin/git`、bundle libs 里的桩、`/lib/ld-musl-aarch64.so.1` 全部返回 `EACCES`；文本启动器返回 `ENOEXEC` 是因为格式检查先于该拒绝。Go 的 `os/exec` 因此无法启动命令 | 编译 `git-lfs` 时打补丁（`scripts/optional/gitlfs-ohos/` + `tools/iec_fork_exec.c`）：cgo 里 `fork()`，子进程只跑 C 代码并调用链接进来的 `exec/shim.c` 走 IEC 执行服务、成为替身；Go 侧照常 `waitpid`/读管道。`subprocess.Cmd` 对 `$IEC_SYSROOT/bin/*` 的启动改走这条桥 | 真机：`git lfs env` 输出 `git version 2.56.0`；`git init` + `git lfs install --local` + `git lfs track '*.bin'` 后 `.gitattributes` 为 `*.bin filter=lfs diff=lfs merge=lfs -text` |
| `python3 -m venv` 失败（P1，根因 A） | venv 的子进程会删 `PYTHONHOME`，而 stdlib 只在 `<sysroot>/python/lib`，`<sysroot>/lib/pythonX.Y` 不存在 | `python-stdlib.tar` 增加 `lib/python3.12 -> ../python/lib/python3.12`（设备上落成 `.IEC_SYMLINK`，由 fs shim 解析）；`venv` 的 CLI 默认（POSIX 上 `--symlinks`）与 `EnvBuilder` 默认一起改成复制启动器；`build_python.sh` 把兼容链接打进归档并强制校验 `_bz2` | 宿主用同一版 CPython 搭 `<prefix>/bin/python3` + `lib/python3.12` 兼容链接，并按同样的补丁改 venv：`env -u PYTHONHOME` 下 venv 创建成功、`bin/python*` 全是普通文件（无符号链接），venv 内解释器 `sys.prefix` 正确且能找到 stdlib；真机复测通过（报告确认） |
| 符号链接启动器不能执行（P1，根因 B） | 服务端只按字面路径判 kind，`.IEC_SYMLINK` 标记文件对内核不可见 | `exec/path_resolver.cpp` 新增 `ResolveLaunchPath()`：逐段跟随真实符号链接与 `.IEC_SYMLINK`，在 `onExecute`/`Spawn`/`SpawnShebang` 三处生效 | 宿主自测 5 项：标记链接、真实链接、普通文件、`/proc` 路径、经链接判为 kSo；真机 `ln -s`/`env`/`spawnSync` 复测通过（报告确认） |
| `_bz2` 缺失（P2） | `build_python.sh` 没有把 `libbz2` 交给 configure，CPython 静默丢弃 `_bz2` | configure 传 `LIBS=-lbz2`（依赖由 `build_bzip2.sh` 提供），并在配置后把 `_bz2` 缺失变成硬错误 | 重建 `libpython.so`：`PyInit__bz2` 导出、`BZ2_bzCompress` 已链入；`NEEDED` 只有 `libc.so`；产物 strip 后 14.1 MB；真机 `import bz2` 复测通过 |
| `node-pty` `forkpty/openpty` 失败（P3） | node-pty 直接调 libc；`posix_openpt` 未接管，`/dev/ptmx` 在沙箱不可开 | `tty/shim.c` 新增 `posix_openpt`；`scripts/pty/build-node-pty.sh` 把 tty+exec shim 编进 `pty.node`，用 `--wrap` 改掉 `forkpty/openpty/posix_openpt/execvp` 等调用 | `pty.node`（96 KB）导出 `__wrap_forkpty/__wrap_openpty/__wrap_posix_openpt/__wrap_execvp`，无 `U forkpty/openpty`；`NEEDED` 仅 `libc++_shared.so`/`libc.so`；已替换进引擎归档；真机 `pty.spawn` 输出 `PTYOK`（报告确认） |
| `git init` 模板警告（P3） | 假根没有 `/usr/share/git-core/templates` | 启动时建 `<sysroot>/git-templates/{hooks,info,branches}`，环境变量 `GIT_TEMPLATE_DIR` 指过去 | 真机 `git init` 不再警告（报告确认） |
| `gh --version` 显示 `DEV`（P3） | c-shared 构建里 `build.Version` 默认 `DEV`，无法从 build info 恢复 | `build_gh.sh` 用 `-ldflags -X .../internal/build.Version=$GH_VERSION`（默认 tag）与 `Date` | 重建 `libghcmd.so`（43 MB），真机输出 `gh version 2.100.0`（报告确认） |
| `rg` 无 PCRE2（P3） | 构建没开 `pcre2` feature | `build-ripgrep.sh` 支持 `PCRE2=1`，用 `scripts/optional/build_pcre2.sh` 产的静态 `libpcre2-8.a`（JIT off）通过 pkg-config 链入，并 strip | 重建 `librg.so`（5.2 MB）：`iec_rg_main` 导出、含 77 个 `pcre2_*` 符号、无未解析项；真机 `rg -P` 复测通过 |

宿主测试入口：

```bash
bash native/iec/scripts/test_iec_native_host.sh   # 45 + 15 项，含 sidecar/符号链接路由
```

产物变化：`entry/libs/arm64-v8a/libpython.so`（14.1 MB，含 `_bz2`）、`librg.so`（5.2 MB，含 PCRE2）、
`libghcmd.so`（43 MB，版本号已注入）、`libgitlfscmd.so`（13.6 MB，含 IEC 执行桥）；
`python-stdlib.tar` 增加 `lib/python3.12` 兼容链接，`official-engine.tar.gz` 内 `pty.node` 已替换。

### 平台 exec 限制与 git-lfs 执行桥（2026-11-17 深夜）

- 平台实测：应用进程里 `execve` 任何 ELF 都被拒绝（`EACCES`）——`bin/git`（应用数据目录）、
  `entry/libs` 里的 `libgitlaunch.so`（bundle el1）、系统动态链接器
  `/lib/ld-musl-aarch64.so.1` 全部如此；文本启动器返回 `ENOEXEC` 只是因为格式检查先发生。
  所以“ELF 启动桩 / 动态链接器加载”两条路都不可行（中途版本已在真机证伪并回退）。
- 最终修复：`git-lfs` 用**进程内 fork + IEC 执行桥**
  （`native/iec/scripts/optional/gitlfs-ohos/`、`native/iec/tools/iec_fork_exec.c`），
  `subprocess.Cmd` 对 `$IEC_SYSROOT/bin/*` 的启动全部走这条桥（`git`、`ssh` 等）。
- 真机验证（覆盖安装）：启动探针 `git lfs env` 输出 `git version 2.56.0`；
  `git init` → `git lfs install --local` → `git lfs track '*.bin'` 成功，
  `.gitattributes` 内容为 `*.bin filter=lfs diff=lfs merge=lfs -text`。
- `gh`：`internal/run.PrepareCmd` 已接到 `internal/ghohos`（同一套 fork + exec shim），
  `git.Client.Command` 的 `Run`/`Output` 都走它。真机验证：`gh auth setup-git --force
  --hostname github.com` 退出 0（内部执行了 `git config`），不再出现
  `fork/exec .../bin/git: permission denied`。

### 真机覆盖安装与首次解包（2026-11-17 晚）

- 覆盖安装：`hdc install -r entry-default-signed.hap` → `install bundle successfully`；真机
  安装后应用版本 `0.1.0.2`（versionCode 3），应用数据保留。
- 发现并修复：新运行时版本的首次启动会在 UI 线程同步读 rawfile（约 84 MB，HAP 内压缩）
  并解包（约 8 秒），触发 `THREAD_BLOCK_6S` 看门狗把进程杀掉（真机复现）。现在
  `unpackResource()` 返回 Promise：rawfile 读取与 tar 解包都在 NAPI 工作线程，
  `ensure()` 里 4 处调用改为 `await`。
- 修复后真机复测：engine 解包 20:49:33.817 → 20:49:41.734，stdlib/vim 至 20:49:45.322，
  共约 11.5 秒，流式 hilog 中无 `THREAD_BLOCK`/`APP_FREEZE`；20:49:48 `bin/node` 启动，
  `http://127.0.0.1:40085` 加载出官方 Web GUI，进程 50 秒后仍存活。

### web_fetch 的 undici 覆盖（2026-11-17 深夜）

- 症状：`web_fetch` 对任意 URL 稳定报 `TypeError: fetch failed`；`web_search`、页面 `/api`、终端里的 `node -e "fetch(...)"` 都正常。
- 根因：`@deepseek-ai/dsh-web-fetch-http` 的 `requestOnce()` 用 `await import("undici")` 而不是 `globalThis.fetch`；undici 在响应解析阶段依赖 WASM（llhttp），而 Node 以 `--jitless` 运行，`WebAssembly` 为 `undefined`。
- 修复：`harmony/fetch-polyfill.cjs` 在 `Module._load` 返回 CJS 导出之前把 `undici.fetch` 换成补丁实现（ESM 命名空间是加载时快照，import 后再改 exports 不生效）；只改 `fetch`，`Agent`/`Pool`/`ProxyAgent` 保持原样，避免破坏 `dsh-http-proxy`。
- 回归：`scripts/test-fetch-polyfill.cjs` 新增“假 undici 模块 + 真实请求”用例（16 项 ALL PASS）；`scripts/test.cjs` 51 项通过；`runtime-manifest.mjs check` 不变（`rawfile/harmony` 不计入清单）。
- 验证：设备内 agent 用同一补丁确认 `web_fetch https://example.com/` 通过；本仓库 HAP 待重装复核。
# 2026-11-28 x86_64 模拟器启动验证

- 已验证：HarmonyOS 6.1.1 模拟器安装并启动当前源码的隔离 x86 测试包；运行时归档解包完成，Web GUI 显示登录或添加 API Key 页面，日志出现 `DSH_TERM`。
- 未验收：该测试包复用了 WSL 中的旧 x86 产物，缺少 Python、Git 等多个命令库，不能证明完整命令链路可用；浏览器 Agent 功能和真机 arm64 包未测试。
- 观察到 ArkWeb 控制台一次 `getComputedStyle` 参数类型错误；尚未定位。

# 2026-11-28 浏览器界面、深色模式与自动唤起

- 界面：浏览器面板增加地址栏进度、页面标题、安全/普通来源图标、Agent 连接状态、连接/断开与确认按钮，以及新标签页空状态；工具栏和页面背景跟随应用明暗主题。深色模式下对未自带深色样式的网页启用 ArkWeb 强制深色，`https://example.com/` 实测页面与面板均为深色。
- 深色根因：原实现只读系统 `prefers-color-scheme`，手动切换主题时不会跟随；现改为读页面 `color-scheme`，并给 Web 组件设置背景色与 `forceDarkAccess`。模拟器实测通过，浅色主题未在本轮切换验证。
- 导航：在模拟器中输入 `https://example.com/`，页面加载、标题更新、地址回填和面板配色正常；未验证登录态网页、下载、弹窗与真机。
- Agent 唤起：新增同 UID `launch-request.json` 协议。壳层只校验版本、随机 id、会话标签、文件类型/大小和 20 秒期限；创建隐藏实例并启动中继，不展开右侧栏。用户打开侧栏后由页面插件选中已有 tab。`launch.test.mjs`、工具“凭据不可用 → 尝试唤起”回退、静态路径检查均通过；**因模拟器没有可用的 API Key/会话，Agent 自动唤起的设备端端到端流程未验收**。
- 修复：插件安装漏打包 `observe.js`/`policy.js`/`audit.js` 的问题保持修复；`harmony-compat` rawfile 与插件源恢复逐字节一致。
- 测试：WSL 下 `node scripts/test.cjs` 270 项全部通过；`test-fetch-polyfill`、`fetch-redirect`、浏览器桥/控制/隔离/打包静态检查、`runtime-manifest check`、全仓库与历史敏感扫描均通过。

### DSH rc.5 与 arm64 工具整合

- 已验证官方 DSH `0.2.2-rc.5` 的打包版本。使用宿主 Node 24.22.1 的 `--jitless` 模式解析包内配置，SDK / Web profile 分别得到 115 / 310 项，错误流为空。
- 已验证 arm64 运行时清单包含 60 个命令。新增 GNU Make、bzip2 系列、shfmt、yq、fd、bat 和 delta 共 9 个命令，使用备份内对应的 7 个 arm64 库。
- 宿主回归 270 项、启动请求回归、fetch、重定向和运行时清单校验均通过。IEC 原生宿主检查 80 项全部通过，文件系统 shim 检查通过 14 项，跳过宿主无法构造的无硬链接场景。
- 严格清单模式下 HAP 构建与签名通过。打开签名 HAP 核对了内置清单、7 个 arm64 库和第三方声明。
- 设备端未验收。待验证升级后首次解包、浏览器 Agent 端到端流程，以及新增命令和 GNU Make 子命令在应用终端的实际执行。
- 产物：arm64 签名 HAP 构建成功；x86 隔离测试包构建并在模拟器安装。x86 仍缺 `libpython`、`libgit`、`libcurlcmd`、`libjqcmd`、`libghcmd` 等 18 个命令库，构建脚本包含 aarch64 汇编/硬编码，本轮未完成 x86 移植；该限制不影响 arm64 发布包，也不影响本轮浏览器验证。

### 2026-12-06 原生图片附件插件（harmony_image.node）

为补齐 `--jitless` 下纯 JS 附件兜底缺失的完整解码校验、EXIF 自动旋转、8-bit sRGB 归一化、元数据剥离与预算压缩能力，新增纯 C N-API v9 原生插件 `@pocket-harness/harmony-image`（`native/image-addon/`，静态链接 `zlib 1.3.1`、`libjpeg-turbo 3.2.1`、`libpng 1.6.59`、`libwebp 1.6.0`、`stb`）。

- **构建与 ELF 审计**：
  - WSL 宿主机版：`bash native/image-addon/build.sh --host` 编出 `harmony_image.node`（`1,912,704` B，0 警告）。
  - OHOS ARM64 版：`bash native/image-addon/build.sh` 交叉编译出 `harmony_image.node`（`1,469,280` B）；`llvm-readelf` 核对 `Machine: AArch64`、`NEEDED` 仅含 `libc.so`（无 `libc++_shared.so` / 无 `std::__1`）、`GNU_RELRO`、`BIND_NOW`、`GNU_STACK RW`（NX）与 `__stack_chk_fail` 全满足。
- **宿主机回归测试**：
  - WSL 宿主 Node 下运行 `tests/harmony-image-addon.cjs` + `tests/attachment-pure-js.cjs`：**15/15 通过**（覆盖 PNG/16-bit PNG/灰度/tEXt/RGBA WebP/EXIF Orientation=6 自动旋转/GIF 动图、截断流拒绝、超限降采样、`[85, 75, 60]` 质量梯队压缩及无插件时纯 JS 退回）。
  - Windows 上 `node scripts/test.cjs`：**243 通过 / 64 跳过 / 0 失败**（POSIX 用例与缺宿主 `.node` 用例按设计跳过）；`test-fetch-polyfill`、`fetch-redirect`、`runtime-manifest check`、`secrets:scan` 均通过。
- **完整运行时与 HAP 打包**：
  - 运行 `bash scripts/pack-native.sh` 重打 `official-engine.tar.gz`（`88,406,066` B，包含 `harmony_image.node` 与更新后的 `attachment-pure-js.epilogue.js`），`runtime-manifest.json` 同步为 `0.2.2-rc.5-b0330ccd1f2b`（61 个命令）；`node scripts/build.mjs --clean` 成功产出 `entry-default-signed.hap`（`680,264,145` B）。
- **真机已验证**：
  - `hdc install -r entry-default-signed.hap` 覆盖安装并重启应用；
  - 上传手机竖拍原图（`3072×4096` JPEG）后，在设备端核查 `$DSH_HOME/attachments/v1/objects/` 规范化副本：尺寸按 4 MP 像素预算精确降采样为 **`1773×2364`（4,191,372 px）**，体积 **`349,896` B**，格式 `JPEG Baseline (SOF0)` 8-bit YCbCr 4:2:0（仅 JFIF 1.01），`APP1/EXIF`、`XMP`、`ICC` 及 `Orientation` 标签全部清除且方向已固化为竖向。
- **真机未验收**：
  - 透明 PNG 转 WebP、动图 GIF 首帧归一化、截断/损坏图片拦截已在 WSL 宿主机单测通过，真机界面端尚未逐项复测。

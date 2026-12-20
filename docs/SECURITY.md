# 安全与信任模型

本文说明 Pocket Harness 的信任边界与已知风险。2026-11-18 的安全审查报告未随仓库发布，整改进度与复测范围见[验证记录](VALIDATION.md)。

## 1. 边界

```text
系统浏览器 / 其它应用
        │  （不能访问 127.0.0.1 之外的监听）
        ▼
WebView（只加载 http://127.0.0.1:<port>）
        │  nonce + origin 限制的桥
        ▼
ArkTS 壳层（Index / NativeRuntime）
        │  IEC 执行服务（unix socket，调用者身份校验）
        ▼
DSH 引擎 + 原生运行时（同 UID）
```

- **Web 服务**只监听 `127.0.0.1`，未带 token 的请求返回 401，带恶意 `Origin` 的请求
  返回 403。token 由服务端生成、经 stdout 交给壳层，不出现在命令行参数里。
- **WebView 只加载本地 origin**。主框架导航只放行当前 `http://127.0.0.1:<port>`
  origin；`data:`/`blob:`/`javascript:`/`file:` 等 scheme 直接拦截，站外 http(s)
  交给系统浏览器。`fileAccess`/`databaseAccess` 已关闭。
- **页面 → 壳层的桥需要 nonce**。终端与下载桥的每条消息都带本次启动的随机
  UUID（文档起点注入 `window.__dshNonce`），`DSH_TERM:` 与 `dshNative.put` 的 id
  都校验这个 nonce；`javaScriptProxy.permission` 与 `scriptRules` 只覆盖本地
  origin。下载分片有单分片、单任务总字节、并发任务与超时上限。
- **聊天模式不提供 Agent 浏览器或本地 Wasm 执行能力**。浏览器插件在工具列表、按名查询和执行入口检查会话模式，聊天或无法确定模式时拒绝。其它模式再检查
  会话的实时权限预设，仅允许 `auto` / `danger-full-access`；其它预设（read-only、workspace-write、custom、读不到权限服务）
  直接拒绝，既不取凭据也不连中继；开放后每次操作仍由原生桥校验页面/会话绑定。
- **执行服务校验调用者**。`SO_PEERCRED` 不可用时拒绝请求；TTY 绑定创建者身份，
  非归属者不能改终端属性；延迟 `SIGKILL` 前比对 `/proc/<pid>/stat` 的 `starttime`，
  避免 pid 复用误杀。
- **归档解包 fail-closed**。除 `..` 检查外，硬链接/符号链接目标越出目标目录时直接
  拒绝该条目；启用 libarchive 的 `SECURE_SYMLINKS`/`SECURE_NOABSOLUTEPATHS`。
- **日志与留存**。壳层和原生 IEC 日志在写盘前对 token、认证头、密码等常见密钥格式做脱敏。`dsh.log` 和 `web-stderr.log` 按 4 MiB 轮转。Web 服务就绪前异常退出时，`web-error.log` 覆写上次的启动失败诊断。浏览器另有[审计日志](BROWSER.md#审计留痕)，默认包含 `sessionId`，分享前请检查。
- **运行时完整性抽查**。启动时检查引擎入口、npm CLI、Python `os.py` 和 Vim `defaults.vim` 是否存在，再对照 `.installed` 核验版本、清单摘要和 6 个基础文件的 SHA-256。启用 Wasm 时还核验 8 个文件。校验失败会重解整个 `runtime-<version>`，保留 `harness-home`。具体范围见[架构说明](ARCHITECTURE.md)。

## 2. 信任假设

- **同 UID 即信任**：DSH 引擎、随包插件、用户插件、Agent 启动的命令与壳层运行在
  同一个应用沙箱、同一个 UID 下。能执行命令的 Agent 或第三方插件可以读写应用私有
  目录，也可以改写 `.installed` 与运行时文件。完整性抽查能发现“只改文件、不改标记”
  的意外损坏或部分篡改，但**不能抵御同 UID 的主动攻击**。
- **安装插件 = 完全信任**。`PluginGuard` 只做启动失败隔离、清单与 `.node` ABI 检查，
  不是权限沙箱。只安装来源可信的插件。
- **Wasm 文件与网络授权**：[独立 `wasm` 命令](USAGE.md#wasm)默认提供标准流，不继承目录、宿主环境或网络权限。
  只用 `--env` 传非敏感值。优先 `--dir-ro` / `--mapdir-ro`；`--dir`、`--dir-rw` 和 `--mapdir` 允许修改和删除文件。
  只读不等于保密：[编译 C/C++](WASM-CC.md) 时预处理器也能读取源文件和 `-I` 目录中的文件。不要开放含密钥的目录。
  [`--allow-net`](WASM-NET.md) 只限制出站 TCP 目标主机与端口，不限制 URL，也不提供 TLS 校验。模块能发送其可读的数据，勿授权本机管理端口或代理。
- **Wasm 不是系统沙箱**：只运行可信代码。`--timeout` 限制命令耗时，`--fuel` 只计解释器调度，不计阻塞等待。
  线性内存上限不约束整个进程；`--max-output` 只计 WASI `fd_write` / `fd_pwrite` 请求，不是磁盘或网络配额。
  [Python](WASM-PYTHON.md) 和 [Node](WASM-NODE.md) 回调拥有宿主进程权限，`IEC_WASM_NODE=1` 是兼容开关而非授权机制。
  这些进程内接口和[组件运行器](WASM-COMPONENT.md)不继承独立命令的执行限制，请在外层设置超时。
- **HAP 未签名分发**：GitHub Release 提供的是未签名 HAP，安装前应自行核对发布页的
  SHA-256 并完成签名。已签名的 release HAP 不能 `hdc install`。
- **模型与工具能力**：官方引擎的 permission preset / 审批策略是主要的能力闸门；
  默认保持 `workspace-write + ask`。实验性的 `auto` 预设（`danger-full-access` +
  LLM 自动批准）不再默认注册，需要显式设置。
- **WebView 调试**取决于 `BuildProfile.DEBUG`。签名状态和签名 Profile 都不能证明调试已关闭。对外分发前使用 `node scripts/build.mjs --release --clean` 并核实目标 HAP 的 `module.json` 中 `app.debug` 为 `false`。`--strict-runtime-manifest` 单独使用只校验清单。

## 3. 已知接受风险

| 风险 | 状态 / 理由 |
| --- | --- |
| 后台保活使用定位连续任务（`APPROXIMATELY_LOCATION`、`LOCATION_IN_BACKGROUND`、`backgroundModes: ["location"]`） | **明确保留**：这是鸿蒙上维持引擎后台执行的可用手段；保活是用户主动开启的开关，拒绝定位只影响后台存活。若后续上架或引入位置数据，必须重新评估权限与告知文案。 |
| 同 UID 可篡改运行时与 `.installed` | 见上“同 UID 即信任”；逐文件基线由设备首次安装时生成，随包清单暂无逐文件签名。 |
| 第三方插件无沙箱 | 见上“安装插件 = 完全信任”。 |
| WebView 同源预览可读取 `window.__dshNonce` | nonce 防止跨源伪造，不隔离同源内容；若引擎以同源方式渲染不可信 HTML，仍可调用下载桥。后续应把预览放到独立 origin。 |
| `auto` 预设可被显式开启 | 默认关闭；在 `harness-home/harmony-native.json` 写 `{"autoReview": true}` 并重启才注册，开启后由 LLM reviewer 自动裁决，存在提示注入绕过人工确认的风险。**开启状态跨更新保留**：只有显式写成 `false` 或删除插入行才会关闭；旧版本默认安装过的行会按「用户此前在用」沿用并固化选择。 |
| 上游源码与二进制来源 | [来源清单](SOURCES.md)列出了预先固定的摘要和提交。部分依赖仍取决于构建目录中的锁文件、默认分支或下载后生成的摘要。复现时应核对实际提交、锁文件和可信的预期摘要。 |
| 历史提交含开发环境公开 CA 与早期构建模板 | 历史中发现一次提交过 `extra-ca.pem`（Kaspersky 公开根证书，1273 字节，无私钥）和两份无签名口令的 `build-profile.json5` 模板，均已移出版本库。`secret-scan --history` 按精确 blob SHA-256 豁免这两类历史内容；同名文件以不同内容再次出现仍会被拦截。 |

## 4. 报告问题

请通过仓库 Issue 私下联系维护者，不要在公开 Issue 中粘贴完整 token、设备标识或
日志原文；本项目的日志脱敏是启发式的，仍可能漏掉自定义格式的密钥。

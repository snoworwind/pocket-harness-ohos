# `@local/dsh-harmony-browser-v7` — HarmonyOS Agent 浏览器插件

此目录提供 DeepSeek Harness（`0.3.0-rc.5`）的 HarmonyOS Agent 浏览器插件、本地中继（`relay.cjs`）与宿主测试套件。插件已接入应用壳层的独立 ArkWeb `incognitoMode: true` 实例，详细架构与真机回归结果见 [docs/BROWSER.md](../../docs/BROWSER.md) 与 [docs/VALIDATION.md](../../docs/VALIDATION.md)。

## 启用与权限控制

- **默认启用**：工具默认注册到 DSH web profile；如需禁用，可在 `$DSH_HOME/harmony-native.json` 中设置 `"browserAgent": false`。
- **会话模式**：`tools.include` 按 `agentPresets.composedPreset(agent.ctx)` 提供工具。聊天模式或无法确定模式时，21 个工具均不可见、不可查询、不可调用。模式与下面的权限预设是两个独立条件。
- **内网/私有地址开关**：由 `@deepseek-ai/dsh-harmony-compat` 镜像到 `harmony-native.json` 的 `browserAllowIntranet` / `browserAllowAllPrivate`（均默认 `false`）控制。
- **权限预设闸门**：仅在当前会话权限预设为 `auto` 或 `danger-full-access` 时可用；其它预设（含 `workspace-write`、`read-only`、`custom`、服务缺失或异常）在读取凭据与连接中继之前直接拒绝。预设只从 `permissionPresets.current(agent.session)` 读取，不接受工具参数、网页或 GUI 自报。
- **按需拉起与凭据交付**：Agent 首次调用工具而中继尚未启动时，`launch.js` 在私有目录写入短期 `launch-request-<id>.json`（含会话标签、随机 ID 与 20 秒期限），由壳层复用隐藏 ArkWeb 实例并启动独立 Node 中继进程，再通过私有目录向插件交付随机 loopback 凭据。

## 已提供能力（21 个工具）

插件共注册 21 个 `browser_*` 工具：

- **导航与读取**：`browser_open`、`browser_observe`（支持 `viewportOnly`、`scopeRef`、开放式 Shadow DOM、同源 `<iframe>`、可滚动容器与控件消歧提示）、`browser_text`、`browser_navigate`（`back`/`forward`/`refresh`）、`browser_wait`（`dom_idle`/`text`/`url`，上限 15 秒）；
- **滚动与点击**：`browser_scroll`、`browser_scroll_element`、`browser_click`、`browser_click_at`（视口坐标）、`browser_dblclick`、`browser_hover`、`browser_check`、`browser_drag`；
- **表单与输入**：`browser_fill`、`browser_type`、`browser_set_value`、`browser_upload`（1–5 个本地文件，总大小 ≤4 MiB）、`browser_press`（白名单按键/组合键）、`browser_select`；
- **媒体与下载**：`browser_screenshot`（前台 `ComponentSnapshot`，隐藏/后台优先 `webPageSnapshot` 并自动回退）、`browser_downloads`（查询 `WebDownloadDelegate` 接管的下载记录）。

2026-12-16 已在真机完成全部 21 个工具的全量回归（见 [docs/VALIDATION.md](../../docs/VALIDATION.md)）。

## 安全边界与已知限制

- **全局共享实例**：浏览器使用独立 ArkWeb incognito 容器（与 DSH GUI 登录态隔离），但当前不按 DSH 会话隔离；切换会话会停止中继，页面与 incognito 数据保留，需通过后台状态条「停止」或工具条「清数据」清理。
- **不可信网页内容**：`browser_observe` / `browser_text` 严格不读取表单当前值或 Cookie，输出以随机边界标记为不可信数据；文本输入经 base64 传输且审批/通知仅携带字节长度，不泄露输入内容。
- **协议与中继边界**：顶层导航仅接受 HTTP(S) 且禁止 URL 凭据；中继使用受随机凭据保护的 loopback TCP 与原生 stdin/stdout，不隔离同 UID 进程，`sessionId` 仅作可见会话核对标签。
- **历史实验模块**：`mailbox.js` 与 `mailbox-v2.js` 为独立的文件信箱协议实验，不作为生产传输启用。

## 测试

在仓库根目录运行插件宿主测试。已进入插件目录时直接运行 `npm test`。测试不包含 ArkWeb 真机渲染。Windows 会跳过标记为 POSIX 专用的用例，但上传路径测试还需要创建符号链接的权限，缺少权限时可能报 `EPERM`，可在 WSL 复核。

```bash
npm --prefix plugins/dsh-harmony-browser test
```

或在仓库根目录运行全量宿主测试：

```bash
node scripts/test.cjs
```

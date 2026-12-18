---
name: pocket-harness-browser
description: Use when using the Pocket Harness Agent browser (browser_* tools) on this device, including browser vs web_fetch choice, permissions, workflow, references and screenshot coordinates, waits, iframes, downloads, recovery, and known limitations.
---

# Agent 浏览器

只在需要真实渲染、登录态或 JS 交互时使用；`web_fetch` 能拿到的文本不要开浏览器。

## 权限与基本流程

- 聊天模式不提供 `browser_*`。其它模式下还要求当前会话的权限预设为 `auto`（自动审查）或 `danger-full-access`（完全权限）；其它权限直接拒绝（不取凭据、不连中继）。`auto` / `danger-full-access` 下由权限与策略层自动放行，不需要让用户逐次点「允许」；危险参数在 `auto` 下仍会被拒绝。
- 常用流程：`browser_open` → 等页面完成（或 `browser_wait`）→ `browser_observe`（取 `e0…` 引用）→ 按引用操作（`browser_click`/`browser_dblclick`/`browser_hover`/`browser_check`/`browser_drag`/`browser_scroll_element`/`browser_fill`/`browser_type`/`browser_select`/`browser_set_value`/`browser_press`/`browser_upload`）→ 再 `browser_observe`。`browser_open`/`browser_navigate` 返回只表示已提交导航；加载完成前其它操作会被拒绝。
- 每次 `browser_observe` 都会重新分配 `e0…` 引用，只对最近一次快照有效；`viewportOnly` 过滤后的编号也会变化，操作前要重新观察。
- `browser_open` 只接受无凭据的 http(s) URL，并默认拒绝内网与回环地址。用户明确需要时，可在「通用设置」开启 `browserAllowIntranet`（允许内网地址，不含回环）或 `browserAllowAllPrivate`（允许全部内网地址及回环）；仍需当前会话处于 `auto` 或 `danger-full-access` 预设。DSH 自身和中继端口始终禁止访问。`about:blank` 只用于空白初始页，不能观察，也不能通过 `browser_open` 打开（会被当成非 HTTP(S) 地址拒绝）。

## 等待、滚动与导航

- 整页滚动用 `browser_scroll`，滚动容器用 `browser_scroll_element`；`browser_navigate` 支持后退/前进/刷新。
- `browser_wait` 支持 `dom_idle`、文本出现、URL 命中，单次 `timeoutMs` 上限 15000（默认 5000）。持续动画、轮询或长连接的页面可能使 `dom_idle` 一直超时，改用文本/URL 条件或重试。
- 自动确认等待超时时会释放卡住的 pending 并返回明确超时；此时可再次 `browser_wait`，或 `browser_open` 重新加载页面。等待超时不代表页面已加载完成。

## 截图、坐标与 iframe

- `browser_screenshot` 返回 JPEG 路径、`imageWidth`/`imageHeight`（图片像素）和 `viewportWidth`/`viewportHeight`（网页 CSS 视口）；`browser_click_at` 使用 CSS 像素整数坐标，按 `viewportWidth/imageWidth`、`viewportHeight/imageHeight` 把截图坐标换算成视口坐标。
- 同源 iframe 内元素支持引用与坐标操作；`viewportOnly` 的 `box` 是顶层页面视口坐标，已累加 iframe 偏移；跨域 iframe 只能看到 `crossOrigin: true` 标记，不能操作内部元素。
- 应用在后台、浏览器面板不可见或页面刚完成导航尚未重绘时，`browser_screenshot` 偶发仍显示上一帧。若 `browser_observe` 已看到新页面但截图没变，可稍等重截或用 `browser_open` 重新加载后再截；不要仅凭旧截图判断页面没有加载（后台隐藏时还可能出现视频帧为空或缺省）。
- `browser_observe` 对长文本和长 URL 可能截断；完整正文用 `browser_text` 的 `offset`/`limit` 分页获取（`limit` ≤8000）。

## 交互约束

- 离屏交互行为不完全一致：`browser_click` 有时会自动滚动后成功，有时返回 `outside the viewport`；`browser_check` 也可能因离屏失败，滚动并重新 `browser_observe` 后重试成功。不要依赖隐式滚动；操作前先 `browser_scroll` 把目标带入视口并重新观察，批量操作尽量串行。`browser_click_at` 只接受当前视口坐标。
- `browser_fill`/`browser_type` 支持 `contenteditable` 并返回自检成功，但 `browser_observe`/`browser_text` 不会提取可编辑子树文本（按设计）；需用 `browser_screenshot` 或页面自身状态确认写入内容。
- `browser_fill`/`browser_type`/`browser_select`/`browser_set_value` 对离屏元素可能仍可生效，行为并不一致，不要假设它们一定被滚动拒绝。
- 输入类工具文本值 ≤512 字符；`browser_upload` 接收 1–5 个本机绝对路径文件（总大小 ≤4 MiB）。

## 下载与空白页

- `browser_downloads` 只读查看本次浏览器下载记录。`Content-Disposition: attachment` 的导航可能不会产生新页面，下载开始后应先查下载记录，不必等它变成可观察页面。
- 空白页（`about:blank`）允许查询下载记录，但 `browser_observe`/`browser_wait` 等页面操作会被拒绝；要继续浏览请先 `browser_open` 一个真实页面。下载记录随浏览器停止或清数据清除。

## 生命周期与恢复

- 浏览器数据属于浏览器实例：数据在 incognito 容器，切换 DSH 会话不会清，也不影响 DSH GUI；共享浏览器是跨会话共用实例，不是隐私边界。
- 收起侧栏、切换标签或关闭「共享浏览器」标签不会销毁页面或停止中继；只有主界面后台状态条「停止」或浏览器工具栏「清数据」会停止/清空数据。Agent 启动浏览器不会主动展开侧栏或切换标签；用户可通过后台状态条「查看」主动打开同一实例。
- 应用允许后台运行；空闲五分钟会让中继连接凭据过期，但下次工具调用可自动重连，页面与数据不丢。
- 拒绝原因若包含 `no observable page`，先用 `browser_open` 打开真实页面；若包含 `navigation is still waiting to be confirmed`，用 `browser_wait` 再等或 `browser_open` 重新加载；其它授权、会话或可见性拒绝按具体提示恢复。
- 当前工具集没有 JS 对话框处理接口；`alert`/`confirm`/`prompt` 会被 ArkWeb 层自动取消/拒绝，本轮全量回归未触发对话框交互，不要依赖与原生对话框交互。
- 极少数导航竞态可能在 `observe` 出现 URL 与 title/DOM 不一致，或后台截图拿到旧帧；可用 `browser_open` 重新加载当前页面，再用 `browser_observe` 确认，勿假设旧引用仍有效。

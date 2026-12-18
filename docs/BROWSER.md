# 应用内浏览器（实验性）

此原型使用独立 ArkWeb 组件，不复用 DSH 主界面的 controller，也不向网页注册 DSH 下载、上传或终端桥。浏览器网页及其内容均不可信。侧栏 console/nonce 消息仅供面板状态和当前会话标签同步，不能作为控制权限的认证机制。

## 界面与唤起

浏览器面板由 ArkWeb 原生承载，外观跟随应用明暗主题：地址栏、进度条、页面标题、Agent 连接状态和“刷新/关闭”都在同一块面板内；未打开页面时显示空状态，而不是一块白底。网页未提供深色样式时，深色主题启用 ArkWeb 的强制深色算法，避免网页白底与深色侧栏割裂。地址栏的返回/前进是矢量折线而不是 `‹`/`›` 字形，避免字形与按钮默认内边距把图标裁成一条细缝。

地址栏接受省略协议的写法：`example.com`、`example.com:8080`、`https:example.com` 都按 `https://` 补全；显式写出的非 HTTP(S) 协议（`file:`、`javascript:`、`data:`、`about:` 等）仍然直接拒绝，不做协议猜测。补全后的地址仍要过一遍只允许 HTTP(S) 的校验。

Agent 首次调用浏览器工具时，如果中继尚未启动，插件会在私有目录写入 `launch-request-<id>.json`，内容只有会话标签、随机 ID 和 20 秒期限。壳层校验请求后直接复用预挂载的隐藏浏览器实例并启动中继，右侧栏保持原状。旧中继仍在退出时，壳层会在请求期限内继续重试。页面插件不会自动展开右侧栏，也不会在用户展开侧栏或使用其他组件（终端、文件预览、代码编辑器或第三方插件）时自动切换或抢占标签；用户需要查看时主动打开“共享浏览器”tab，即可看到 Agent 正在操作的同一个 ArkWeb 实例。原生浏览器可见性完全由当前有效 BrowserStage 的 DSH `useTabInfo()` 状态、样式裁剪、命中遮挡检测以及单调递增的 stage 代数/序号决定，不与终端做特化互斥，分栏或浮动面板下可与其他组件共存；菜单、设置弹窗或导航抽屉打开时自动退回主界面下方。切换会话会停止中继；收起侧栏、切换其他标签、stage 卸载或关闭共享浏览器标签时，页面、中继和浏览器数据都会保留。应用进入后台时中继保持，已经打开的浏览器实例也可以在后台重连；启动请求只处理已同步的当前会话，异会话请求会被跳过，不会占用当前会话的轮询或抢占侧栏。系统返回手势在停靠态浏览器可见时按“收起侧栏”处理（浮动面板走常规页面返回，不触发侧栏收起或兜底关闭）：原生浏览器实例、页面和 Agent 会话都继续存活，重新展开侧栏即可接着用；标签上的 × 和地址栏原生“关闭”按钮都只关闭这个标签，不停止中继，也不清空页面数据。已使用过的共享浏览器在后台且未被查看时，主界面顶部会出现一条占用独立布局空间、不覆盖正文或输入框的状态条，提供「查看」（用户主动打开共享浏览器标签）和「停止」（停止中继、清空 incognito 数据、页面回到 about:blank 并关闭对应标签）。标签关闭、重新打开同一页面、Agent 启动都不会自动展开侧栏；浏览器生命周期只由这条状态条管理。停止后隐藏 WebView 仍保留（页面回到 about:blank），这样应用在后台也能再次自动连接；实例随应用进程释放，不额外占持久存储。页面若在 800 ms 内没有响应收起请求，返回会退回只关闭浏览器标签，不停止浏览器，避免把用户困在浮层里。

## 实验性 Agent 控制

**聊天模式不提供 Agent 浏览器**，即使权限预设为完全权限。插件根据 `agentPresets.composedPreset(agent.ctx)` 按会话过滤工具列表和按名查询，执行前再次检查；模式无法确定时也不提供。此限制不影响用户手动浏览或聊天预设自带的网页搜索、抓取。用户已在 `0.2.2.4` 真机上确认聊天模式隔离修复生效，详见[验证记录](VALIDATION.md#v0-2-2-4)。

代码提供 21 个浏览器工具（`open`/`observe`/`text`/`scroll`/`scroll_element`/`click`/`click_at`/`dblclick`/`hover`/`check`/`drag`/`fill`/`type`/`set_value`/`upload`/`press`/`select`/`navigate`/`wait`/`screenshot`/`downloads`）。工具默认注册，可在 `harmony-native.json` 中设置 `browserAgent: false` 禁用。Agent 首次使用时直接复用预挂载的后台浏览器实例并启动中继，不展开侧栏也不切换当前标签；用户主动打开“共享浏览器”tab 时看到同一个正在运行的实例。`browser_*` 只在 `auto`（自动审查）或 `danger-full-access`（完全权限）预设下可用；其它预设会在取凭据、连中继之前直接拒绝，不再回退到原生逐次确认。`about:blank` 不可用于观察页面，仅允许请求打开网页或读取浏览器下载记录。切换会话时控制会停止；收起侧栏、关闭标签、进入后台都不会销毁页面或清空数据，只有状态条「停止」会停止中继并清除浏览器数据。后台下已打开的实例可自动重连，中继异常关闭后不再必须切回前台。**已在真机验证收起侧栏时自动打开网页、等待、观察、截图，以及中继空闲五分钟过期后的自动重连（见 [VALIDATION.md](VALIDATION.md)）；其余边界仍待继续验收。**

`browser_observe` 返回标题、地址、视口滚动进度（`viewport`）以及有限的页面文本与控件标签；支持原生交互标签、ARIA 交互角色（`button`/`link`/`tab`/`menuitem`/`option`/`checkbox`/`radio`/`switch`/`combobox`/`slider`/`spinbutton`/`treeitem`/`textbox`/`searchbox`）、`<summary>`、`tabindex >= 0`、`cursor: pointer` 叶子节点、可滚动容器（`scrollable: true`）、开放式 Shadow DOM 以及同源 `<iframe>` 遍历（跨域 `<iframe>` 仅以 `crossOrigin: true` 标记，不读取内部）；无显式标签与标题的控件附带 `title`/`data-testid`/`name` 消歧提示（`hint`）。仍严格不读取输入框、可编辑区域子树的用户输入值或 Cookie。可见性判断只是尽力而为，不保证排除所有敏感信息或隐藏内容。长快照会在完整条目边界截断并把页面程序的 `truncated: true` 原样带回；工具输出还设有独立长度上限。网页内容以随机边界标记为不可信数据，不能作为指令。`browser_open` 只提交导航，不表示页面已加载完；页面开始与结束事件后由壳层自动确认并重绑，确认完成前桥会拒绝后续操作。页面结束不表示网络稳定；ArkWeb 事件没有可靠导航 ID，同 URL 的过时事件和后续 SPA 变化仍不能完全排除。每次后续操作仍要逐次通过预设检查与策略分类。`browser_wait` 在自动确认尚未完成时最多等待其 `timeoutMs`；到期仍未确认则返回可识别的 wait 超时（说明导航仍未确认），不会误报授权拒绝。超时会释放卡住的自动确认绑定，但不会把页面标记成已确认；下一次 observe、wait 或 open 仍需重新通过页面、会话和策略检查。同源 iframe 的可交互元素会出现在观察结果中，`viewportOnly: true` 的 `box` 是顶层页面视口坐标，已累加 iframe 的边界偏移，可直接换算为 `browser_click_at` 坐标；离屏 iframe 的内容不会混入视口快照。浏览器隐藏或应用不在前台时，截图优先尝试 ArkWeb `webPageSnapshot` 取渲染进程当前绘制结果；失败或尺寸不符合时退回 ComponentSnapshot。`browser_scroll` 每次只能经预设与策略判定后滚动 400 vp（固定 `window.scrollTo` 脚本），不接受任意脚本或坐标；返回仅表示调用已提交，不保证实际移动或网络安静。滚动可能触发页面脚本、懒加载和网络请求，随后观察仍需逐次判定。`browser_observe`/`browser_wait` 等被拒绝时，原生桥会区分 `NavigationPending`（导航仍未确认）与 `PageUnavailable`（空白或无可观察文档）并给出不同提示；其它拒绝继续使用通用 `Denied`。`browser_open` 只接受 http(s)，因此不能直接打开 `about:blank`；空白页只能来自初始状态、下载或清理等内部路径。

`browser_click` 只能点击**上一次 `browser_observe` 快照给出的元素引用**（形如 `e3`）。快照会为带盒子的可交互元素（`a`/`button`/`input`/`textarea`/`select`）分配有界引用（`e0`–`e79`），链接与按钮还带可见文本 `caption`，便于 Agent 选择目标；引用只对产生它的那次快照有效：页面变化后必须重新观察，否则操作会因引用失效而被拒绝。执行的是固定程序，只把校验过的整数下标代入，绝不拼接网页或 Agent 文本；脚本会拒绝不在文档中、已禁用、无布局盒或 `display:none`/`visibility:hidden` 的元素，并检查元素中心点是否位于视口内、是否被其他元素覆盖（`offscreen`/`covered`，借鉴 agent-browser 的“失败而不是假成功”）。返回 `Click dispatched` 仅表示点击已派发，不表示页面已响应、未跳转或已稳定；被遮挡、禁用或引用失效时返回明确的 `not applied` 状态，而不是 UNKNOWN，也不会拆掉中继。点击可能触发导航、表单提交和任意页面脚本，因此每次操作仍走同一套预设与策略判定。发生断连或超时时，已发起操作的状态可能未知，不能自动重试。2026-12-16 的真机全量回归还显示离屏行为不完全一致：同轮测试中 `browser_click` 有过自动滚动后点击成功，也有返回 `outside the viewport` 的情况；`browser_check` 也曾因离屏失败，滚动后重试成功。操作前应先 `browser_scroll` 并重新 `browser_observe`，不要依赖隐式滚动，批量操作尽量串行。

中继由壳层在浏览器实例可用时启动，以独立 Node 进程运行，仅接受具备随机凭据的 loopback 连接；凭据通过应用私有目录交付，不经网页桥或 HTTP。该机制不隔离同 UID 的命令或插件。会话 ID 来自主 GUI 的可见状态，只是供用户核对的标签，不是独立鉴权；会话变更检测有轮询延迟。每次执行前后比较页面代数、标题和地址，但不能排除页面内部状态变化或变化后恢复。

## 隔离与限制

**浏览器当前是全局共享实例，不按 DSH 会话隔离**：切换会话会停止中继，但页面与浏览器数据（cookie/localStorage）保留，新会话连上后看到的是同一个页面。切换会话不是隐私边界；需要清空时用主界面后台状态条的「停止」或浏览器工具条的「清数据」。不要在预期会话隔离的场景中使用。

顶层导航限制 HTTP(S) 不等于网络隔离：页面仍可能访问本机、内网或加载子资源。独立 controller 也不能证明 Cookie 存储隔离。2026-12-16 的 21 工具真机回归已覆盖导航、观察、截图、Shadow DOM、同源 iframe、鼠标/键盘/表单、滚动、拖拽、上传下载和错误拒绝；JS 对话框交互（当前没有处理接口，本轮刻意未触发）、硬件权限请求、私有凭据权限、profile 依赖解析及设备生命周期仍未逐项覆盖。网页内容不能当作 Agent 指令。

## 可用操作

| 工具 | 参数 | 语义 |
| --- | --- | --- |
| `browser_open` | `url` | 提交导航；页面开始/结束后由壳层自动确认并重绑，期间后续操作被拒绝 |
| `browser_observe` | `viewportOnly`?, `scopeRef`? | 只读快照：标题、地址、文本与带 `ref` 的控件；支持仅视口过滤与按前次 `ref` 聚焦子树 |
| `browser_text` | `offset`, `limit` | 只读正文提取（默认 0/4000，上限 8000），可翻页；不含表单值与隐藏内容 |
| `browser_scroll` | `direction: up/down` | 滚动整页 400 vp（固定页面脚本） |
| `browser_scroll_element` | `ref`, `direction: up/down` | 滚动局部溢出容器（抽屉、侧栏、长列表、表格） |
| `browser_click` | `ref` | 点击；离屏处理不一致（可能自动滚动后成功，也可能返回 outside the viewport），应先滚动并重新 observe；被遮挡、隐藏或禁用会失败而不是假成功 |
| `browser_click_at` | `x`, `y` | 按视口坐标（0–10000 整数）点击，用于 Canvas、地图或非标准命中区（配合 `browser_screenshot` 使用） |
| `browser_dblclick` | `ref` | 双击元素（触发完整指针/鼠标序列及 `dblclick`） |
| `browser_hover` | `ref` | 在元素中心派发 `mouseover`/`mouseenter`/`mousemove`，展开悬停菜单后需重新快照 |
| `browser_check` | `ref`, `checked` | 幂等设置原生复选框/单选框或 ARIA `checkbox`/`switch`/`radio` 的勾选状态 |
| `browser_drag` | `fromRef`, `toRef` | 将源元素拖拽到目标元素（派发 HTML5 Drag & Pointer 事件序列） |
| `browser_fill` | `ref`, `text` | 清空后填入（原生 setter 或 `contenteditable` `execCommand` + `input`/`change` 事件） |
| `browser_type` | `ref`, `text` | 追加输入，不清空原值（支持 `<input>`/`<textarea>` 与 `contenteditable`） |
| `browser_set_value` | `ref`, `value` | 设置特殊原生表单控件（`date`/`time`/`datetime-local`/`month`/`week`/`range`/`color`）的规范值并派发 `input`/`change` |
| `browser_upload` | `ref`, `paths` | 向 `<input type="file">` 注入 1–5 个本地绝对路径对应的文件（总大小 ≤4 MiB；读取后构造页面 `File`，经 `DataTransfer` 写入 `input.files` 并派发 `input`/`change`，不依赖 `onShowFileSelector` 用户手势） |
| `browser_press` | `key` | 白名单按键及组合键（`Shift+Tab`、`Control+a/c/v/x/z/k`、`Meta+a/c/v/k`）；Enter 在表单控件上会额外请求提交 |
| `browser_select` | `ref`, `value` | 按 value 或精确可见 label 选择原生 `<select>` 选项 |
| `browser_wait` | `mode`, `text`?, `timeoutMs`? | 等待 SPA 渲染稳定（`dom_idle`）、目标文本出现（`text`）或 URL 命中（`url`），宿主侧安全轮询（上限 15 秒） |
| `browser_navigate` | `action: back/forward/refresh` | back/forward 用固定页面脚本调用 `history.back()/forward()`（绕开 ArkWeb 历史干预导致的一次跳多页），refresh 走原生刷新；全部使引用失效 |
| `browser_screenshot` | 无 | 截取当前 Web 视图并压缩为 JPEG 写入私有缓存目录（最多保留最近 5 张）；可见前台用 `ComponentSnapshot`，隐藏或后台优先用 `webPageSnapshot` 取渲染进程当前帧，失败或尺寸比例不符时回退 ComponentSnapshot；返回 `{path, mimeType, bytes, imageWidth, imageHeight, viewportWidth?, viewportHeight?}` |
| `browser_downloads` | 无 | 查询本次会话经 `WebDownloadDelegate` 接管的下载记录（文件名、本地路径、状态、百分比与字节进度，最多保留 20 条）；顶层导航转为附件下载时不会留下未确认的导航状态，下载开始即释放自动确认等待，后续请求仍逐次授权；空白页也可读取下载记录 |

`browser_*` 只在 `auto` / `danger-full-access` 下可用，其它预设直接拒绝；每个操作仍要逐次通过页面、会话、代数和参数绑定检查，危险参数在 `auto` 下会被策略层拒绝。

**文本输入的安全通道**：文本在插件侧编码为 base64 后随中继帧传输，页面程序固定，只在标记位置代入有界整数下标、base64 字面量与枚举词；网页或 Agent 文本从不作为脚本源码拼接。文本上限 512 个 UTF-16 单元；base64 编码在插件、客户端、中继、ArkTS 四层统一放宽到 2048 字符（覆盖 512 个汉字），拒绝控制字符（换行与制表除外）。审批载荷只携带**文本字节长度**，不携带内容，因此密码等敏感输入不会进入审批 UI 或日志。

**可编辑性判定**（借鉴 agent-browser 的 `not_editable`/`read_only`/`disabled` 语义）：`select`、`option`、按钮、`checkbox`/`radio`/`file`/`hidden`/`image`/`button`/`submit`/`reset`/`range`/`color`/日期时间类 input 一律拒绝；`readonly` 与 `disabled` 字段拒绝；拒绝时不修改任何字段值。

**输入后回读**：填入后重新读取字段。一致返回 `Field filled` / `Text appended`；超过 `maxlength` 时工具先按字段上限截断并返回 `truncated`；被页面脚本（如输入掩码）改写返回 `rewritten`。回读只产生状态词，**不回显字段内容**。这些结果只代表读回那一刻，页面之后仍可能改写或跳转。

`browser_press` 派发的是合成键盘事件，**不触发浏览器默认行为**；Enter 在属于表单的控件上会额外调用 `form.requestSubmit()`，可能提交表单并跳转，因此同样走预设与策略判定。Tab 由固定脚本按文档顺序显式移动焦点（近似原生 Tab，不处理 tabindex 排序），其余按键仍只是合成事件。`browser_select` 只支持原生 `<select>`：自定义 ARIA 下拉（Radix、Headless UI 等）请先 `browser_click` 打开再点击选项。value 与 label 同时命中不同选项、或同一 label 对应多个选项时返回 `ambiguous`。

**快照截断**：一次快照最多 80 个可交互元素 / 4000 个节点 / 24 KB JSON。任一上限触及时返回 `truncated: true`，并在结果后附一句提示——避免把局部视图误当成整页。真实网页常常超过 80 个控件，此时应先滚动或缩小范围再观察。

`browser_hover` 只派发合成指针事件，**不移动真实光标**：依赖真实 `mousemove` 坐标的页面（部分富文本编辑器、地图）只能部分生效；返回的 `Hover dispatched` 不代表菜单已展开，需要重新 `browser_observe` 确认。

`browser_text` 与 `browser_observe` 走同一套可见性判断：`display:none`、`visibility:hidden`、`opacity:0`、`aria-hidden`、`script`/`style`、可编辑子树都不会进入结果。真机确认 `contenteditable` 内容不会由 `browser_text` 返回；`browser_fill`/`browser_type` 可以写入，但不能靠 `browser_text`/`browser_observe` 回读，需用截图或页面自身状态核对。长文章用 `offset` 翻页，返回的 `total` 是完整字符数，`truncated` 表示还有后续。

原生 JS 阻塞弹窗（`alert`/`confirm`/`prompt`）与网页硬件权限请求（`onPermissionRequest`，如相机/麦克风/定位）均已在 ArkWeb 层自动取消/拒绝以避免阻塞自动化流程；`.multiWindowAccess(false)` 保持单实例隔离并将 `<a target="_blank">` 原位导航经 `onLoadIntercept` 校验；`browser_open` 重绑已兼容 HTTP→HTTPS 与跨域名合法重定向；文件上传（页面内 `File` + `DataTransfer` 注入）、下载接管（`WebDownloadDelegate`）与视图截图（前台 `ComponentSnapshot`、隐藏/后台优先 `webPageSnapshot`，失败回退）均已接入。浏览器在应用启动时预挂载。即使从未展开侧栏，也会等控制器挂载且 Web 有实际布局后再启动中继。收起时 Web 位于窗口内的不透明主界面下方，不接收用户触摸和焦点。首次测量前或隐藏期间窗口尺寸变化后，按可用窗口估算面板大小；拿到有效面板矩形后，使用完整宽高而非动画裁剪宽高。首次展开或旋转、分屏后如尺寸变化，坐标点击前应重新截图。2026-12-16 的 21 工具真机全量回归已覆盖截图与坐标点击、同源 iframe、开放 Shadow DOM、鼠标/键盘/表单、滚动、拖拽、上传下载和错误拒绝；JS 对话框当前没有交互接口，本轮未触发。真机验证见 [VALIDATION.md](VALIDATION.md) 中 2026-12-16 的浏览器回归记录。



通过会话模式检查后，插件每次调用还会读取**发起操作的 DSH 会话当前权限预设**：

| 当前会话预设 | 浏览器操作 |
| --- | --- |
| `auto`（自动审查） | 可用；读操作与常规操作自动执行，危险参数由策略层直接拒绝 |
| `danger-full-access`（完全权限） | 可用；包括危险参数在内的请求自动放行 |
| `read-only`、`workspace-write`、`custom` 或读取失败 | 不可用；插件在取凭据、连中继前直接拒绝 |

自动放行不跳过页面、会话、可见性和代数绑定检查；`browser_open` 之后由壳层自动确认并重绑，不需要用户点击。`auto` 预设下的工具调用仍会先经过 DSH 的 `tools/pre-execute` 自动审查，审查拒绝时由 DSH 自己的审批流程处理。

判定规则（`plugins/dsh-harmony-browser/index.js`）刻意保守：

- 预设只从实时 `permissionPresets.current(agent.session)` 读取，绝不接受工具参数、网页或 GUI 自报的模式。
- 初次读取如果不是 `auto`/`danger-full-access`，直接拒绝，不提供手动确认回退。
- 自动路径会在执行中再查一次；预设变化会让自动放行失效，退回原生确认或中止，避免回溯授权。
- 服务缺失、抛错或返回未知值一律拒绝。

在预设之上还有一层**策略分类**（`plugins/dsh-harmony-browser/policy.js`，借鉴 Codex 的三态决策），对每个已校验的请求先归入 `allow`/`prompt`/`forbid`：

| 操作 | 影响 | 无危险参数时 |
| --- | --- | --- |
| `browser_observe`、`browser_text`、`browser_scroll`、`browser_scroll_element`、`browser_wait`、`browser_screenshot`、`browser_downloads` | 只读 | `allow`（隔离实例内不改变页面或外部状态） |
| `browser_fill`、`browser_type`、`browser_select`、`browser_check`、`browser_set_value` | 改变表单状态 | `prompt` |
| `browser_click`、`browser_click_at`、`browser_dblclick`、`browser_hover`、`browser_drag`、`browser_upload`、`browser_press`、`browser_navigate`、`browser_open` | 可能导航/提交/上传或触发页面脚本 | `prompt` |

危险请求（非 `http(s)`、带凭据的 URL、缺失或畸形的编码文本/键/引用）**不会在任何预设下静默通过**：`auto` 预设直接 `forbid`；只有显式选择 `danger-full-access` 才放行（策略层记为 `prompt`，由完全权限的自动授权执行）。策略判定发生在取凭据和连接中继之前，拒绝不会产生任何网络或页面副作用。

这减少了但**不能消除**跨进程竞态：权限读取与原生执行之间仍有窗口，页面内 JS 也可能在滚动的同一时刻改变状态。会话切换会让整个桥停止。

## 审计留痕

每次请求产生一行 JSONL，写在 `$DSH_HOME/browser-audit.jsonl`（目录 0700、文件 0600），可用 `DSH_BROWSER_AUDIT=0` 关闭：

- 记录：时间、操作、策略决策（`allow`/`prompt`/`forbid`）及原因、结果（`ok`/`error`/`unknown`/`forbid`）、元素引用、滚动方向、导航动作、文本窗口、输入字节长度；
- 对 URL 只记录 **scheme 与 hostname**，路径与查询串（可能含 token）一律丢弃；
- 绝不记录页面内容、输入文本、凭据或会话标识；
- 单个文件超过 512 KB 时轮转为 `browser-audit.jsonl.1`（覆盖上一份），磁盘占用上限约 1 MB；
- 写入失败被吞掉，不影响请求。

## 参考的开源设计

- [Vercel agent-browser](https://github.com/vercel-labs/agent-browser)：参考其先观察再操作、页面变化后刷新快照的交互模型，以及[不可信内容边界和输出上限](https://agent-browser.dev/security)。本项目的随机边界是纵深防御，不保证阻止提示注入。
- [NexoAgent 浏览器快照](https://github.com/NexoBridge/NexoAgent/blob/b3ca6056d3b70fdb2768d2956e92c42ce745bf15/electron/server/browser-ax.ts)：参考页面生命周期与快照绑定的设计。其实现依赖 Electron/CDP，不能直接用于 ArkWeb；其中可能返回的表单值不应照搬。
- [Browser Use 可见性与交互实现](https://github.com/browser-use/browser-use/blob/main/browser_use/ax.py)：参考 `display: contents` 元素无自身盒子但其文本可能可见的处理；该项目的 CDP 交互与自动接受对话框策略未在此照搬。
- [OpenAI Codex 审批与沙箱策略](https://github.com/openai/codex)：参考 `codex-rs/core/src/safety.rs` 的 `SafetyCheck`（`AutoApprove`/`AskUser`/`Reject{reason}`）三态与 `codex-rs/core/src/exec_policy.rs` 的 `Decision`（`Allow`/`Prompt`/`Forbidden`）决策矩阵。据此新增 `policy.js`：危险请求在任何预设下都不会被静默放行（`danger-full-access` 最多降为 `Prompt`，其余一律 `Forbid`），且拒绝带有具体原因。只读操作在隔离实例内归为 `Allow`，会改变页面或对外产生副作用的操作归为 `Prompt`，再由实时预设决定放行或拒绝。Codex 的进程级沙箱（bwrap/Seatbelt）无法直接用于 ArkWeb，本项目的隔离依靠独立 Web 实例、loopback 绑定与按实时预设的三态策略判定。

- [Microsoft Playwright](https://github.com/microsoft/playwright)（Apache-2.0）：适配其 `packages/injected/src/` 中的 Shadow DOM 穿透命中检测（`expectHitTarget`）、祖先 `inert` / `<fieldset disabled>` 禁用继承（`isElementInert`）、安全无障碍名称计算（`aria-labelledby` / 关联 `<label>` / `img[alt]` / `svg > title`，严格不读取表单值与 `placeholder`），以及 Shadow DOM / 同源 iframe `activeElement` 穿透。

上述来自 Microsoft Playwright（Apache-2.0）、Vercel Labs agent-browser（Apache-2.0，关联 `<label>` 点击命中关系）与 Browser-Use（MIT，`dom_idle` 动画样式节流与无变化属性写入过滤）的适配代码均在根目录 [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) 登记，完整许可证原文存放在 `LICENSES/`（并随 HAP 同步打包至 `resources/rawfile/notices/LICENSES/`）。

# Agent 浏览器真机验证清单

Node 侧宿主测试（Windows 上 369 项：304 通过 / 65 项 POSIX-only 跳过）只覆盖协议与固定脚本的语义，**不能替代 ArkWeb 真机行为**。以下清单用于在设备上逐项确认。

> 最新真机全量回归（2026-12-16）：全部 21 个 `browser_*` 工具通过，未发现阻断性故障；环境、逐类结果和保留限制见 [VALIDATION.md](VALIDATION.md) 顶部。

## 0. 构建与安装

1. DevEco Studio 打开工程，确认 SDK 与设备 API 版本匹配。
2. 构建：
   ```bash
   hvigorw --mode module -p product=default assembleHap
   ```
3. 安装（未签名包按 debug 构建）：
   ```bash
   hdc install -r entry/build/default/outputs/default/entry-default-signed.hap
   ```
4. 确认开关状态：Agent 浏览器默认已启用（无需手动打开；如需禁用，可在 `$DSH_HOME/harmony-native.json` 中设置 `browserAgent: false`）。
5. 确认权限预设：先用 `read-only` 验证工具调用被直接拒绝（不弹确认面板、不取凭据、不连中继），再切到 `auto` 验证可用。

## 0.1 界面与返回手势（v5 起）

| 检查 | 期望 |
| --- | --- |
| 工具列表 | `browser_open` / `browser_observe` / `browser_text` 等 21 个工具都在（不再因 schema 报错整批消失） |
| 地址栏左侧 | 返回/前进是完整的矢量折线箭头，不是一条细缝、不被裁切 |
| 地址栏输入 `example.com` | 自动补成 `https://example.com` 并加载；输入 `file:///x` 仍被拒绝 |
| 浏览网页时按系统返回手势 | 只收起右侧栏；重新展开后页面、滚动位置与 Agent 连接都还在 |
| 收起后再按一次返回 | 交给 Web/GUI 自己的返回逻辑，不会把浏览器销毁 |
| 点 tab 上的 × | 只关闭共享浏览器标签；浏览器、页面和中继保留，顶部出现后台浏览器状态条 |
| 浏览器可见时点工具栏「关闭」 | 同样只关闭标签，不停止中继或清空页面 |
| 点后台状态条的「查看」 | 用户主动打开并选中共享浏览器标签，仍是原页面 |
| 点后台状态条的「停止」 | 停止中继、清空该浏览器数据、关闭对应标签，状态条消失 |

## 0.2 自动确认、iframe 坐标与后台截图

| 检查 | 期望 |
| --- | --- |
| 打开持续加载/慢页面后调用 `browser_wait` 至超时 | 返回带 `page navigation is still unconfirmed` 的普通超时，不再只是 `denied`；超时释放挂起状态，随后 `observe` 或 `browser_open` 可重新执行并通过正常检查 |
| `browser_open` 到附件下载地址并开始下载 | 下载开始即释放自动确认等待，随后 `browser_downloads` 直接列出已完成文件；空白页也可读下载记录，无需重开页面 |
| 下载后 `browser_wait` 超时 | 返回可重试的超时并释放 pending，不再长期停留在 `page is not confirmed` |
| 导航未确认时调用 `browser_observe` | 提示明确是“导航仍在等待确认”，并建议 `browser_wait` 或重新 `browser_open` |
| 空白页调用 `browser_observe` / `browser_wait` | 提示明确是“无可观察页面”，并建议 `browser_open`；`browser_downloads` 仍可读取。注意 `browser_open` 拒绝 `about:blank`，不能用来构造此检查；空白页来自初始、下载或清理后的内部状态 |
| 内嵌技能同步 | 启动后 DSH 的 skill 目录出现 `pocket-harness-browser`、`pocket-harness-documents`、`pocket-harness-python-docs`，描述可被模型看到；加载浏览器技能后含引用时效、等待上限、截图旧帧、下载/空白页和导航竞态等限制。三份技能每次启动校验覆盖，已有同名非归属目录不被写入 |
| `viewportOnly: true` 观察同源 iframe 内的按钮 | `box` 已包含外层 iframe 的 x/y 偏移；用 box 中心换算 `browser_click_at` 能命中目标 |
| 收起侧栏或切到后台后滚动页面并截图 | 返回的图片应是滚动后的当前帧，不应连续是上一页旧帧；图片尺寸与 CSS viewport 按比例换算后点击能命中 |
| 隐藏/后台截图返回异常尺寸或超时 | 自动回退到 ComponentSnapshot，不应让整个截图请求挂起或令中继断开 |


## 1. 冒烟流程（10 分钟）

按顺序执行，任一步失败即停止并记录：

| 步骤 | 操作 | 期望 |
| --- | --- | --- |
| 0 | 不打开右侧栏，直接 `browser_open` | 壳层自动创建隐藏实例并启动中继；侧栏保持关闭 |
| 0.1 | 关闭浏览器 tab 后再次查看或后台调用工具 | 标签关闭不停止也不清空浏览器，原页面仍在；点状态条「停止」后再调用工具才回到空白页与重新连接的路径 |
| 1 | `browser_open` 到一个简单页面 | `auto` 下自动确认并重绑，不再弹确认面板；页面加载后 `browser_observe` 可用 |
| 2 | `browser_observe` | 返回标题、URL、带 `e0…` 引用的控件与可见文本 |
| 3 | `browser_text` | 返回正文文本，`total` 大于 `limit` 时带截断提示 |
| 4 | `browser_scroll` 下滚 | 页面实际滚动 |
| 5 | `browser_click` 一个链接 | 返回 `Click dispatched`；页面跳转后旧引用失效 |
| 6 | `browser_navigate` back | 只返回上一页（不再一次跳多页），并要求重新观察 |

## 2. 逐工具检查

- **browser_observe**：长页面超过 80 个控件时返回 `truncated: true`；隐藏元素、`aria-hidden`、`display:none` 不出现；输入框的**值**不出现。
- **browser_text**：正文按文档顺序；表单值、`script`/`style`、隐藏区域不出现；`offset` 翻页衔接无重复无丢失。
- **contenteditable**：`browser_text`/`browser_observe` 不提取可编辑子树文本（按设计）；`browser_fill`/`browser_type` 可以写入，需用截图或页面自身状态确认内容。
- **browser_fill / browser_type**：在 React/Vue 受控输入框里能写入；超过 `maxlength` 时字段被截断并返回 `truncated`；输入掩码改写返回 `rewritten`；回读**不回显内容**。
- **browser_press**：Enter 在表单里触发提交（返回 `submitted`）；Tab 按文档顺序移动焦点（固定脚本近似，不处理 tabindex 排序）。
- **browser_select**：按 value 与按 label 都能选中；歧义时返回 `ambiguous`。
- **browser_hover**：在带下拉菜单的站点上悬停后重新 observe，菜单项出现（若未出现，记录站点名——合成 hover 不移动真实光标）。
- **browser_click**：离屏行为不一致——2026-12-16 真机回归中有自动滚动后成功，也有返回 `outside the viewport`；操作前先滚动并重新 observe。被浮层遮挡时返回 `covered`（工具输出 `not applied: another element covers it`）而不是假成功，也不会把中继拆掉。
- **browser_check**：离屏时可能失败；先滚动并重新 observe 后重试，批量操作尽量串行。
- **browser_navigate**：back/forward/refresh 均生效；back/forward 只走一格；导航后旧 `ref` 一律 `stale`（返回明确的 `not applied` 状态）。

## 3. 安全与失败路径

- `browser_open` 传 `file://`、`javascript:`、带用户名密码的 URL → 被拒，且**不发起任何网络请求**。
- `browser_fill` 传 600 字符 → 被拒。
- 导航后立刻点击旧 `ref` → `stale`。
- 打开原生确认面板（仅预设中途变化时的兜底路径），检查面板上**没有**输入文本内容（只有元素标签与文本长度）。
- 用 `auto` 预设执行 `browser_open` 到 `file://` 或带凭据 URL → 参数校验直接拒绝，任何预设都不发起网络请求；`auto` 下其它危险参数由策略层拒绝，`danger-full-access` 才自动放行。
- 断网或杀掉 relay 进程 → 返回 `UNKNOWN`，且不自动重试。
- 让一个页面动作返回失败状态（例如点击被遮挡元素）后，代理浏览器仍可继续 observe/操作，不需要重新打开面板。
- auto 预设下把应用切到后台，再触发一次中继重建：已经打开的浏览器实例应能自动重连；启动请求只处理已同步的当前会话。

## 3.1 数据隔离与清理（2026-11-30 起）

- Agent 浏览器 Web 使用 ArkWeb `incognitoMode: true`，cookie、localStorage、IndexedDB 等与 DSH Web GUI 的默认 profile 隔离；GUI 的登录 cookie 不会被清理。
- **切换 DSH 会话不会清数据，也不重置页面**：用户可能只是切到另一个会话看一眼，页面与登录态保留；Agent 中继在会话变化时停止，新会话要操作需重新连接。
- 主界面后台状态条「停止」（真正停止浏览器）或浏览器工具条「清数据」会执行 `WebCookieManager.clearAllCookiesSync(true)` + `WebStorage.deleteAllData(true)`，只清 incognito 容器，清后退历史/SSL 缓存/客户端证书缓存，并把页面退回 `about:blank`。关闭浏览器标签本身不清理数据。
- 真机验收：清数据后 DSH GUI 不掉登录；A 会话留下登录态后切到 B，页面与登录态仍在（设计如此），点「清数据」后清空；按状态条「停止」后再打开浏览器是空白页，只关闭标签再查看仍是原页；清数据后当前会话可重新登录目标站点。
- **旧数据**：升级前版本写在默认 profile 里的 Agent 浏览器数据无法选择性识别；SDK 没有按 URL 删 cookie 的接口，默认 profile 全清会让 GUI 掉登录，因此不在本次自动清理范围内。
- **SDK 限制**：当前 SDK（HarmonyOS 26.0.1，API 26）没有命名 profile / storage partition / `loadWithNamedRef` 接口，API 只有应用级布尔开关与全局 incognito 清理接口，没有按会话/分区区分的参数，因此无法同时保留多个会话各自的 cookie jar。实现上同一时间只有一个会话使用 Agent 浏览器；切换会话保留页面与数据，需要清理时用「停止」或「清数据」。若后续 SDK 提供命名容器，应改为每会话独立容器。

## 4. 必须在真机确认的风险点

这些是 Node 模拟无法覆盖的，逐条记录实际结果：

1. `loadWithNamedRef` / 命名 profile：已在 SDK 26.0.1 确认不存在；`incognitoMode` 的隔离效果与清理仍需真机确认（见 3.1）。
2. 原生 value setter（`HTMLInputElement.prototype` 的 `value` 描述符）在 ArkWeb 内核是否与 Chromium 一致——受控组件能否收到 `input` 事件。
3. `scrollIntoView({block:'center'})` 在 ArkWeb 的滚动行为与同步性。
4. 合成 `MouseEvent('mouseenter')` 是否触发常见前端框架的悬停逻辑。
5. `document.elementFromPoint` 在缩放/`devicePixelRatio` 非 1 时返回的元素是否准确。
6. 页面在 `runJavaScript` 执行期间发生导航时的返回值与异常形态。

## 5. 失败排查

```bash
# 应用日志
hdc shell hilog | grep -iE 'browser|relay'
# 中继进程
hdc shell ps -ef | grep relay
```

常见原因：

- **relay 未启动**：`browserAgent` 默认已启用，请检查是否在 `$DSH_HOME/harmony-native.json` 中显式设置了 `browserAgent: false`，或启动时被权限预设拒绝。
- **每次操作都失败**：会话不可见（切到后台），`visibleSessionId` 不匹配。
- **引用一直 stale**：页面有定时刷新或 SPA 重渲染，需要在操作前立即 observe。
- **输入不生效**：确认 ref 指向 `<input>`/`<textarea>`/`contenteditable`，检查工具返回的自检状态，并用截图或页面状态核对；`contenteditable` 文本不会出现在 `browser_text` 中，但 `browser_fill`/`browser_type` 可以写入。

## 6. 验证记录模板

| 项 | 设备/系统 | 结果 | 备注 |
| --- | --- | --- | --- |
| open | | | |
| observe 截断 | | | |
| text 翻页 | | | |
| fill 受控组件 | | | |
| hover 菜单 | | | |
| click 自动滚动 | | | |
| 危险 URL 拒绝 | | | |
| 审批不含文本 | | | |

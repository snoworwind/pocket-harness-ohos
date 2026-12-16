'use strict';
// Agent 浏览器数据隔离的静态契约：
//   - Agent 浏览器 Web 必须跑在 ArkWeb incognito 容器里，与 DSH GUI 的默认 profile 分开；
//   - 清数据只能清 incognito（API 的第二个参数必须为 true），不能清默认 profile；
//   - 切换会话不得清数据/重置页面（用户可能只是切过去看一眼）；
//   - 关闭浏览器与手动“清数据”才清 incognito 并把页面退回 about:blank。
// 真机行为仍需按 docs/BROWSER-VERIFY.md 验证。
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const browser = fs.readFileSync(path.join(root, 'entry/src/main/ets/pages/Browser.ets'), 'utf8');
const data = fs.readFileSync(path.join(root, 'entry/src/main/ets/pages/BrowserData.ets'), 'utf8');
const index = fs.readFileSync(path.join(root, 'entry/src/main/ets/pages/Index.ets'), 'utf8');
const runtime = fs.readFileSync(path.join(root, 'entry/src/main/ets/platform/NativeRuntime.ets'), 'utf8');
const agents = fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/agents/AGENTS.md'), 'utf8');

assert.match(browser, /@Watch\('sessionChanged'\) @Prop sessionId: string = ''/);
assert.match(browser, /Web\(\{ src: 'about:blank', controller: this\.controller, incognitoMode: true \}\)/);
assert.match(browser, /\.onControllerAttached\(\(\) => \{\s*clearAgentBrowserData\(\);\s*this\.controllerReady = true;/);
assert.match(browser, /private sessionChanged\(\): void \{/);
// 切会话不清理：会话切换只是「换个对话看看」，数据与页面都应保留。
const sessionChangedBody = browser.match(/private sessionChanged\(\): void \{[\s\S]*?\n  \}/)[0];
assert.doesNotMatch(sessionChangedBody, /clearSessionData\(/);
assert.doesNotMatch(sessionChangedBody, /clearAgentBrowserData\(/);
assert.doesNotMatch(sessionChangedBody, /resetPage\(/);
assert.match(browser, /private clearSessionData\(showNotice: boolean\): void \{/);
assert.match(browser, /private resetPage\(\): void \{/);
assert.match(browser, /this\.controller\.loadUrl\('about:blank'\)/);
assert.match(browser, /this\.controller\.clearHistory\(\)/);
assert.match(browser, /this\.controller\.clearSslCache\(\)/);
assert.match(browser, /this\.controller\.clearClientAuthenticationCache\(\)/);
// removeCache 是应用级接口，会把 DSH GUI 的缓存一起清掉，禁止使用。
assert.doesNotMatch(browser, /\.removeCache\(/);
assert.doesNotMatch(browser, /WebviewController\.removeAllCache\(/);
assert.match(browser, /Button\('清数据'\)/);
assert.match(browser, /this\.clearSessionData\(true\)/);
assert.match(browser, /aboutToDisappear\(\): void \{[\s\S]*?clearAgentBrowserData\(\);[\s\S]*?\}/);

// 只允许 incognito 清理；漏掉 true 会删掉 DSH GUI 的登录 cookie 和 localStorage。
assert.match(data, /webview\.WebCookieManager\.clearAllCookiesSync\(true\)/);
assert.match(data, /webview\.WebStorage\.deleteAllData\(true\)/);
assert.doesNotMatch(data, /clearAllCookiesSync\(\s*\)/);
assert.doesNotMatch(data, /deleteAllData\(\s*\)/);
assert.doesNotMatch(data, /clearAllCookies\(/);

// DSH GUI 自己的 Web 不能进 incognito，否则登录态和设置会被隔离/清理波及。
assert.doesNotMatch(index, /incognitoMode/);
assert.match(index, /sessionId: this\.browserSessionId/);

// 内置全局说明要告诉 Agent：浏览器数据只随关闭/清数据清除，切换会话不清。
assert.match(agents, /浏览器数据属于浏览器实例/);
assert.match(agents, /切换 DSH 会话不会清/);
assert.match(agents, /browserAllowIntranet/);
assert.match(agents, /browserAllowAllPrivate/);
assert.match(agents, /No automatic retry/);
assert.doesNotMatch(agents, /relay request failed/);
// 内置说明要与 21 项工具链和后台可操作性同步，不能再停在旧的 11 项流程。
for (const tool of ['browser_open', 'browser_observe', 'browser_scroll', 'browser_scroll_element',
  'browser_click', 'browser_click_at', 'browser_dblclick', 'browser_hover', 'browser_check',
  'browser_drag', 'browser_text', 'browser_fill', 'browser_type', 'browser_set_value',
  'browser_upload', 'browser_press', 'browser_select', 'browser_navigate', 'browser_wait',
  'browser_screenshot', 'browser_downloads']) {
  assert.ok(agents.includes(tool), '内置 AGENTS.md must mention ' + tool);
}
assert.match(agents, /viewportWidth\/imageWidth/);
assert.match(agents, /viewportHeight\/imageHeight/);
assert.doesNotMatch(agents, /先确认会话、应用在前台且浏览器面板可见/);
assert.match(agents, /每次 `browser_observe` 都会重新分配 `e0…` 引用/);
assert.match(agents, /`browser_wait` 单次 `timeoutMs` 上限 15000/);
assert.match(agents, /应用在后台、浏览器面板不可见或页面刚完成导航尚未重绘时，`browser_screenshot` 偶发仍显示上一帧/);
assert.match(agents, /no observable page/);
assert.match(agents, /navigation is still waiting to be confirmed/);
assert.match(agents, /`browser_downloads` 只读查看本次浏览器下载记录/);
assert.match(agents, /同源 iframe 内元素支持引用与坐标操作/);
assert.match(agents, /关闭「共享浏览器」标签不会销毁页面或停止中继/);

// 每次启动只在内容变化时重写，但仍会覆盖用户/Agent 的改动。
assert.match(runtime, /fs\.readTextSync\(target\) === text\) \{ return; \}/);

console.log('agent browser incognito isolation static contract passed');

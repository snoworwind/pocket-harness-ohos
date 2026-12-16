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
const browserManual = fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/agents/manuals/browser.md'), 'utf8');
const documentsManual = fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/agents/manuals/documents.md'), 'utf8');
const pythonManual = fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/agents/manuals/python.md'), 'utf8');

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

// 每次对话读到的是短导航页；浏览器详细说明按需读取，数据隔离约定放在手册里。
assert.ok(Buffer.byteLength(agents, 'utf8') < 3000, 'AGENTS.md must stay a short index');
for (const manual of ['manuals/browser.md', 'manuals/documents.md', 'manuals/python.md']) {
  assert.ok(agents.includes(manual), 'AGENTS.md must link to ' + manual);
}
assert.match(agents, /只在任务涉及相应主题时读取对应手册/);
assert.ok(agents.includes('$DSH_HOME/.pocket-harness/manuals/*.md'));
assert.ok(agents.includes('$DSH_HOME/.pocket-harness/manuals/browser.md'));
assert.doesNotMatch(agents, /browser_open|browser_observe|document_convert/);
assert.match(browserManual, /浏览器数据属于浏览器实例/);
assert.match(browserManual, /切换 DSH 会话不会清/);
assert.match(browserManual, /browserAllowIntranet/);
assert.match(browserManual, /browserAllowAllPrivate/);
assert.match(agents, /No automatic retry/);
assert.doesNotMatch(agents, /relay request failed/);
// 按需手册要与 21 项工具链和后台可操作性同步，不能再停在旧的 11 项流程。
for (const tool of ['browser_open', 'browser_observe', 'browser_scroll', 'browser_scroll_element',
  'browser_click', 'browser_click_at', 'browser_dblclick', 'browser_hover', 'browser_check',
  'browser_drag', 'browser_text', 'browser_fill', 'browser_type', 'browser_set_value',
  'browser_upload', 'browser_press', 'browser_select', 'browser_navigate', 'browser_wait',
  'browser_screenshot', 'browser_downloads']) {
  assert.ok(browserManual.includes(tool), 'browser manual must mention ' + tool);
}
assert.match(browserManual, /viewportWidth\/imageWidth/);
assert.match(browserManual, /viewportHeight\/imageHeight/);
assert.doesNotMatch(browserManual, /先确认会话、应用在前台且浏览器面板可见/);
assert.match(browserManual, /每次 `browser_observe` 都会重新分配 `e0…` 引用/);
assert.match(browserManual, /单次 `timeoutMs` 上限 15000/);
assert.match(browserManual, /应用在后台、浏览器面板不可见或页面刚完成导航尚未重绘时，`browser_screenshot` 偶发仍显示上一帧/);
assert.match(browserManual, /no observable page/);
assert.match(browserManual, /navigation is still waiting to be confirmed/);
assert.match(browserManual, /`browser_downloads` 只读查看本次浏览器下载记录/);
assert.match(browserManual, /同源 iframe 内元素支持引用与坐标操作/);
assert.match(browserManual, /关闭「共享浏览器」标签不会销毁页面或停止中继/);
assert.match(documentsManual, /document_convert/);
assert.match(documentsManual, /原生图表不可用/);
assert.match(pythonManual, /python-docx/);
assert.match(pythonManual, /Pillow/);

// 每次启动也覆盖按需手册；仍只在内容变化时改写，避免重复刷盘。
assert.match(runtime, /const manuals = \['browser\.md', 'documents\.md', 'python\.md'\];/);
assert.match(runtime, /const root = home \+ '\/\.pocket-harness';/);
assert.match(runtime, /const dir = root \+ '\/manuals';/);
assert.match(runtime, /const marker = root \+ '\/\.builtin-manuals';/);
assert.match(runtime, /this\.installBuiltinText\('agents\/manuals\/' \+ name, dir \+ '\/' \+ name\)/);
assert.match(runtime, /markerStat\.isSymbolicLink\(\) \|\| !markerStat\.isFile\(\) \|\| fs\.readTextSync\(marker\) !== markerText/);
assert.match(runtime, /if \(fs\.listFileSync\(root\)\.length > 0\)/);
assert.match(runtime, /if \(dirStat\.isSymbolicLink\(\) \|\| !dirStat\.isDirectory\(\)\) \{ return; \}/);
assert.doesNotMatch(runtime, /home \+ '\/manuals'/);
assert.match(runtime, /installBuiltinText\(resource: string, target: string\)/);
assert.match(runtime, /fs\.readTextSync\(target\) === text\) \{ return; \}/);

console.log('agent browser incognito isolation static contract passed');

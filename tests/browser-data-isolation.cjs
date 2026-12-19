'use strict';
// Agent 浏览器数据隔离的静态契约：
//   - Agent 浏览器 Web 必须跑在 ArkWeb incognito 容器里，与 DSH GUI 的默认 profile 分开；
//   - 清数据只能清 incognito（API 的第二个参数必须为 true），不能清默认 profile；
//   - 切换会话不得清数据/重置页面（用户可能只是切过去看一眼）；
//   - 关闭浏览器与手动“清数据”才清 incognito 并把页面退回 about:blank。
// 静态检查不能替代真机验证，实测结果见 docs/VALIDATION.md。
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const browser = fs.readFileSync(path.join(root, 'entry/src/main/ets/pages/Browser.ets'), 'utf8');
const data = fs.readFileSync(path.join(root, 'entry/src/main/ets/pages/BrowserData.ets'), 'utf8');
const index = fs.readFileSync(path.join(root, 'entry/src/main/ets/pages/Index.ets'), 'utf8');
const runtime = fs.readFileSync(path.join(root, 'entry/src/main/ets/platform/NativeRuntime.ets'), 'utf8');
const agents = fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/agents/AGENTS.md'), 'utf8');
const browserSkill = fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/agents/skills/pocket-harness-browser/SKILL.md'), 'utf8');
const documentsSkill = fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/agents/skills/pocket-harness-documents/SKILL.md'), 'utf8');
const pythonSkill = fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/agents/skills/pocket-harness-python-docs/SKILL.md'), 'utf8');
const wasmSkill = fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/agents/skills/pocket-harness-wasm/SKILL.md'), 'utf8');
const linuxSkill = fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/agents/skills/pocket-harness-linux/SKILL.md'), 'utf8');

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

// 支持本地技能的预设读到短说明；详细用法只按需加载。
assert.ok(Buffer.byteLength(agents, 'utf8') < 3000, 'AGENTS.md must stay a short index');
assert.match(agents, /只在相关任务时用 `skill` 工具按名称加载/);
assert.ok(agents.includes('$DSH_HOME/skills/pocket-harness-*'));
assert.doesNotMatch(agents, /browser_open|browser_observe|document_convert|--invoke|--dir=/);
const builtinSkills = new Map([
  ['pocket-harness-browser', browserSkill],
  ['pocket-harness-documents', documentsSkill],
  ['pocket-harness-python-docs', pythonSkill],
  ['pocket-harness-wasm', wasmSkill],
  ['pocket-harness-linux', linuxSkill],
]);
for (const [name, text] of builtinSkills) {
  assert.ok(agents.includes(name), 'AGENTS.md must name ' + name);
  const frontmatter = text.replace(/\r\n/g, '\n').match(/^---\n([\s\S]*?)\n---\n/);
  assert.ok(frontmatter, name + ' must start with YAML frontmatter');
  assert.match(frontmatter[1], new RegExp('^name: ' + name + '$', 'm'));
  assert.match(frontmatter[1], /^description: Use /m);
}
assert.match(browserSkill, /浏览器数据属于浏览器实例/);
assert.match(browserSkill, /切换 DSH 会话不会清/);
assert.match(browserSkill, /browserAllowIntranet/);
assert.match(browserSkill, /browserAllowAllPrivate/);
assert.match(agents, /No automatic retry/);
assert.doesNotMatch(agents, /relay request failed/);
// 按需技能要与 21 项工具链和后台可操作性同步，不能再停在旧的 11 项流程。
for (const tool of ['browser_open', 'browser_observe', 'browser_scroll', 'browser_scroll_element',
  'browser_click', 'browser_click_at', 'browser_dblclick', 'browser_hover', 'browser_check',
  'browser_drag', 'browser_text', 'browser_fill', 'browser_type', 'browser_set_value',
  'browser_upload', 'browser_press', 'browser_select', 'browser_navigate', 'browser_wait',
  'browser_screenshot', 'browser_downloads']) {
  assert.ok(browserSkill.includes(tool), 'browser skill must mention ' + tool);
}
assert.match(browserSkill, /viewportWidth\/imageWidth/);
assert.match(browserSkill, /viewportHeight\/imageHeight/);
assert.doesNotMatch(browserSkill, /先确认会话、应用在前台且浏览器面板可见/);
assert.match(browserSkill, /每次 `browser_observe` 都会重新分配 `e0…` 引用/);
assert.match(browserSkill, /单次 `timeoutMs` 上限 15000/);
assert.match(browserSkill, /应用在后台、浏览器面板不可见或页面刚完成导航尚未重绘时，`browser_screenshot` 偶发仍显示上一帧/);
assert.match(browserSkill, /no observable page/);
assert.match(browserSkill, /navigation is still waiting to be confirmed/);
assert.match(browserSkill, /`browser_downloads` 只读查看本次浏览器下载记录/);
assert.match(browserSkill, /同源 iframe 内元素支持引用与坐标操作/);
assert.match(browserSkill, /关闭「共享浏览器」标签不会销毁页面或停止中继/);
assert.match(documentsSkill, /document_convert/);
assert.match(documentsSkill, /原生图表不可用/);
assert.match(pythonSkill, /python-docx/);
assert.match(pythonSkill, /Pillow/);
assert.match(wasmSkill, /WASI Preview 1/);
assert.match(wasmSkill, /wasm --invoke add math\.wasm 10 20/);
assert.match(wasmSkill, /wasm --dir=data --env=LANG=zh_CN app\.wasm data\/input\.txt/);
assert.match(wasmSkill, /允许读写和删除/);

// 技能写入 DSH 官方 user-level skills 目录；只管理带归属标记的 pocket-harness-* 子目录。
const installed = runtime.match(/const skills = \[([^\]]+)\];/)[1];
assert.deepEqual([...installed.matchAll(/'([^']+)'/g)].map(match => match[1]), [...builtinSkills.keys()]);
assert.match(runtime, /this\.installBuiltinSkills\(home\);/);
assert.match(runtime, /const root = home \+ '\/skills';/);
assert.match(runtime, /const marker = dir \+ '\/\.pocket-harness-builtin';/);
assert.match(runtime, /this\.installBuiltinText\('agents\/skills\/' \+ name \+ '\/SKILL\.md', target\);/);
assert.match(runtime, /markerStat\.isSymbolicLink\(\) \|\| !markerStat\.isFile\(\) \|\| fs\.readTextSync\(marker\) !== markerText/);
assert.match(runtime, /if \(dirStat\.isSymbolicLink\(\) \|\| !dirStat\.isDirectory\(\)\) \{ continue; \}/);
assert.match(runtime, /if \(targetStat\.isSymbolicLink\(\) \|\| !targetStat\.isFile\(\)\) \{ continue; \}/);
assert.doesNotMatch(runtime, /installBuiltinManuals|\.pocket-harness\/manuals|_manuals/);
assert.match(runtime, /installBuiltinText\(resource: string, target: string\)/);
assert.match(runtime, /fs\.readTextSync\(target\) === text\) \{ return true; \}/);

console.log('agent browser incognito isolation static contract passed');

'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const index = fs.readFileSync('entry/src/main/ets/pages/Index.ets', 'utf8');
const browser = fs.readFileSync('entry/src/main/ets/pages/Browser.ets', 'utf8');
const bridge = fs.readFileSync('entry/src/main/ets/platform/BrowserBridge.ets', 'utf8');
const client = fs.readFileSync('entry/src/main/resources/rawfile/tools/harmony-terminal/client.js', 'utf8');

test('native control and a same-UID launch request may start the browser; credentials stay private', () => {
  assert.ok((index.match(/this\.startBrowserAgent\(\)/g) || []).length >= 2);
  assert.match(index, /onStartAgent: \(\) => \{ this\.startBrowserAgent\(\); \}/);
  assert.match(browser, /Button\(this\.agentConnected \? '断开 Agent' : '连接 Agent'\)/);
  assert.doesNotMatch(index, /BrowserCredentials|credentialVerifier|publisher\.deliverReady/);
  const ready = index.match(/deliverReady: async[\s\S]*?\n      },/)[0];
  assert.match(ready, /epoch !== this\.browserAgentEpoch/);
  assert.match(ready, /!this\.browserAvailable\(\)/);
  assert.doesNotMatch(ready, /credential|write|runJavaScript/i);
});

test('the hidden web stays mounted so a background launch can rebind', () => {
  assert.match(index, /@State private showBrowser: boolean = true;/);
  const close = index.match(/private closeBrowser\(\): void \{[\s\S]*?\n  \}/)[0];
  assert.match(close, /this\.browserControl\.reset\(\)/);
  assert.doesNotMatch(close, /this\.showBrowser = false/);
  assert.doesNotMatch(close, /this\.browserSessionId = ''/);
  const op = index.match(/op === 'browserClose'\) \{[\s\S]*?\n      \} else if/)[0];
  assert.match(op, /this\.browserControl\.reset\(\)/);
  assert.doesNotMatch(op, /this\.showBrowser = false/);
  assert.match(browser, /reset\(\): void \{/);
});

test('a launch request is validated and never reveals the sidebar by itself', () => {
  const poll = index.match(/private pollBrowserLaunch\(\): void \{[\s\S]*?\n  \}/)[0];
  const launch = index.match(/private handleBrowserLaunch\(file: string, expectedId: string\): boolean \{[\s\S]*?\n  \}/)[0];
  assert.match(launch, /request\['version'\] !== 1/);
  assert.match(launch, /lstatSync\(file\)/);
  assert.match(launch, /isSymbolicLink\(\)/);
  assert.match(launch, /size > 1024/);
  // 后台也轮询 launch：中继关闭后已经打开的浏览器实例可以重连；只有
  // 需要新开面板的路径才按前台拒绝。
  assert.doesNotMatch(poll, /!this\.browserHostForeground/);
  assert.match(launch, /session !== this\.browserSessionId && this\.browserSessionId !== '' &&\s*!this\.browserHostForeground/);
  assert.match(poll, /launch-request\.json/);
  assert.match(launch, /deadline <= now\) \{\s*if \(expectedId !== ''\) \{ fs\.unlinkSync\(file\)/);
  assert.match(launch, /session !== this\.browserSessionId/);
  assert.match(launch, /!this\.browserBridge && this\.startBrowserAgent\(\)\) \{\s*this\.browserLaunchSession = ''/);
  assert.match(launch, /const sessionAvailable = this\.browserSessionId === '' \|\| this\.browserSessionId === session/);
  assert.match(launch, /opened === 'true' && Date\.now\(\) < deadline && fs\.accessSync\(file\) && sessionAvailable/);
  assert.match(launch, /opened = JSON\.parse\(opened\) as string/);
  assert.match(launch, /if \(this\.browserSessionId === ''\) \{\s*this\.browserSessionId = session;\s*this\.browserVisible = false;/);
  assert.match(launch, /this\.showBrowser = true;[\s\S]{0,300}this\.browserControl\.setVisible\(true\)/);
  assert.doesNotMatch(launch, /browserVisible = true/);
  // The page-side helper only remembers the request. It selects the existing
  // tab after the user has opened the right sidebar, never by expanding it.
  const helper = client.match(/window\.__dshOpenAgentBrowser = function \(sessionId\) \{[\s\S]*?\n        \};/)[0];
  assert.doesNotMatch(helper, /openTabIn|open\(\)|aria-label="打开侧边栏"/);
  assert.match(client, /querySelector\('\[aria-label="收起右侧边栏"\]'\)/);
});

test('session change, lifecycle and relay closure revoke authorization', () => {
  assert.match(index, /sessionId !== this\.browserSessionId[\s\S]*?stopBrowserAgent\('当前会话已变化/);
  // 切后台不再停桥：中继与浏览器实例保留，auto / danger-full-access 下后台与前台一致。
  const hide = index.match(/onPageHide\(\): void \{[\s\S]*?\n  \}/)[0];
  assert.match(hide, /this\.browserHostForeground = false;/);
  assert.doesNotMatch(hide, /stopBrowserAgent/);
  // 后台可用性不再依赖前台；需要人工确认的路径单独按前景失败关闭。
  assert.match(index, /private browserAvailable\(\): boolean \{[\s\S]*?return this\.webReady && this\.showBrowser && this\.browserSessionId !== ''/);
  assert.match(index, /if \(!this\.browserHostForeground\) \{[\s\S]*?后台无法弹出确认/);
  // 自动预设导航结束后自动重绑，不再要求用户点按钮。
  assert.match(bridge, /automaticConfirmed/);
  assert.match(bridge, /private armAutoConfirmIfNeeded\(\): void \{/);
  assert.match(bridge, /AUTO_CONFIRM_TIMEOUT_MS/);
  // 超时只换慢速重试，不能停止：冷启动的慢页面常在通知之后才结束。
  assert.match(bridge, /AUTO_CONFIRM_RETRY_MS/);
  assert.match(bridge, /private confirmPendingAutomatic\(\): void \{/);
  assert.match(index, /onClosed: \(\): void => \{[\s\S]*?this\.browserConsent\.cancel\(\)/);
  assert.match(index, /运行时修复，浏览器 Agent 已停止/);
  assert.match(index, /运行时重启，浏览器 Agent 已停止/);
});

test('the system back gesture collapses the sidebar instead of closing the browser', () => {
  const back = index.match(/onBackPress\(\): boolean \{[\s\S]*?\n  \}/)[0];
  assert.match(back, /if \(this\.browserActuallyVisible\(\)\) \{[\s\S]{0,400}?this\.collapseRightSidebar\(\);/);
  // 收起在前、关闭只作为超时兜底，顺序不能反过来。
  assert.ok(back.indexOf('this.collapseRightSidebar();') < back.indexOf('this.closeBrowser();'));
  // 页面没响应时仍要能退出浮层，否则返回会变成死键。
  assert.match(back, /setTimeout\(\(\) => \{[\s\S]{0,200}this\.browserActuallyVisible\(\)[\s\S]{0,80}this\.closeBrowser\(\);[\s\S]{0,40}\}, 800\)/);
});

test('the browser Web keeps its full-open size across sidebar visibility and transitions', () => {
  // Web 尺寸必须取侧栏完整矩形，不能按 browserClip* 或显隐/hidden 的 400x600 缩放。
  assert.match(index, /stageWidth: this\.browserOpenWidth\(\),/);
  assert.match(index, /stageHeight: this\.browserOpenHeight\(\),/);
  assert.doesNotMatch(index, /stageWidth: this\.browserActuallyVisible\(\) \? this\.browserClipWidth\(\) : 400/);
  assert.doesNotMatch(index, /stageHeight: this\.browserActuallyVisible\(\) \? this\.browserClipHeight\(\) : 600/);
  assert.match(index, /const hasRect = width > 1 && height > 1;/);
  assert.match(index, /if \(hasRect\) \{[\s\S]{0,300}this\.browserWidth = width;[\s\S]{0,100}this\.browserHeight = height;/);
  assert.match(index, /private browserOpenWidth\(\): number \{[\s\S]*?this\.browserWidth > 1[\s\S]*?Math\.min\(this\.stageWidth, this\.browserWidth\)/);
  assert.match(browser, /\.width\(this\.stageWidth\)\r?\n    \.height\(this\.stageHeight\)/);
  assert.match(index, /presented: this\.browserActuallyVisible\(\)/);
  assert.match(browser, /\.zIndex\(this\.presented \? 0 : -1\)/);
  assert.match(browser, /\.hitTestBehavior\(this\.presented \? HitTestMode\.Default : HitTestMode\.None\)/);
  assert.match(browser, /\.focusable\(this\.presented\)/);
  assert.match(browser, /\.accessibilityLevel\(this\.presented \? 'auto' : 'no-hide-descendants'\)/);
  assert.match(index, /stageLeft: this\.browserStageLeft\(\),/);
  assert.doesNotMatch(browser, /@Prop visible: boolean/);
  assert.doesNotMatch(browser, /\.visibility\(this\.visible \? Visibility\.Visible : Visibility\.Hidden\)/);
});

test('a never-opened sidebar has an in-window viewport; rotation drops stale measurements', () => {
  const ts = require('typescript');
  const methods = index.slice(index.indexOf('  private browserClipLeft()'), index.indexOf('  private closeBrowser()'));
  const js = ts.transpileModule(`class Layout {${methods}}`, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
  const layout = require('node:vm').runInNewContext(js + '\nnew Layout()');
  Object.assign(layout, { stageWidth: 390, stageHeight: 844, insetTop: 30, insetBottom: 16,
    browserWidth: 0, browserHeight: 0, browserVisible: false, browserLeft: 0, browserTop: 0,
    measuredWindowWidth: 0, measuredWindowHeight: 0, webReady: true, showBrowser: true, browserSessionId: 's' });
  const geometry = () => [layout.browserStageLeft(), layout.browserOpenWidth(), layout.browserOpenHeight()];
  assert.equal(layout.browserAvailable(), true);
  assert.equal(layout.browserActuallyVisible(), false);
  assert.deepEqual(geometry(), [0, 390, 760]);
  Object.assign(layout, { browserVisible: true, browserWidth: 388, browserHeight: 758, browserLeft: 185,
    browserTop: 38, measuredWindowWidth: 390, measuredWindowHeight: 798 });
  assert.deepEqual(geometry(), [185, 388, 758]);
  Object.assign(layout, { browserVisible: false, browserLeft: 390 });
  assert.deepEqual(geometry(), [2, 388, 758]);
  Object.assign(layout, { stageWidth: 1000, stageHeight: 520 });
  assert.deepEqual(geometry(), [550, 450, 436]);
  Object.assign(layout, { stageWidth: 320, stageHeight: 610 });
  assert.deepEqual(geometry(), [0, 320, 526]);
});

test('cold launch waits for both controller attachment and a positive web area, not for a tab', () => {
  assert.match(index, /this\.browserLaunchSession === session && this\.browserSurfaceReady && this\.stageWidth > 1/);
  assert.match(browser, /this\.controllerReady = true;\s*this\.onSurfaceReady\(this\.webHasArea\)/);
  assert.match(browser, /this\.onSurfaceReady\(this\.controllerReady && hasArea\)/);
  assert.match(index, /width <= 1 \|\| height <= 1\) \{ return; \}\s*this\.stageWidth = width;/);
});

test('browser status messages overlay the Web instead of resizing its viewport', () => {
  const stackAt = browser.indexOf('Stack({ alignContent: Alignment.TopStart })');
  assert.ok(stackAt > 0);
  const beforeStack = browser.slice(0, stackAt);
  assert.doesNotMatch(beforeStack, /if \(this\.agentMessage !== ''\) \{/);
  assert.doesNotMatch(beforeStack, /if \(this\.notice !== ''\) \{/);
  const webStack = browser.slice(stackAt);
  assert.match(webStack, /if \(this\.agentMessage !== '' \|\| this\.error !== '' \|\| this\.notice !== ''\) \{/);
  assert.match(webStack, /hitTestBehavior\(HitTestMode\.None\)/);
});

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
  assert.match(close, /this\.browserInUse = false/);
  assert.match(close, /this\.closeBrowserTab\(\)/);
  assert.doesNotMatch(index, /op === 'browserClose'/);
  assert.match(browser, /reset\(\): void \{/);
});

test('a launch request is validated and never reveals the sidebar by itself', () => {
  const poll = index.match(/private pollBrowserLaunch\(\): void \{[\s\S]*?\n  \}/)[0];
  const launch = index.match(/private handleBrowserLaunch\(file: string, expectedId: string\): boolean \{[\s\S]*?\n  \}/)[0];
  assert.match(launch, /request\['version'\] !== 1/);
  assert.match(launch, /lstatSync\(file\)/);
  assert.match(launch, /isSymbolicLink\(\)/);
  assert.match(launch, /size > 1024/);
  // 前后台都只处理当前会话的启动请求。
  assert.doesNotMatch(poll, /!this\.browserHostForeground/);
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
  // The page-side helper only validates the current visible session.
  // It must never expand the sidebar, open/select a tab, or defer a pending reveal.
  const helper = client.match(/window\.__dshOpenAgentBrowser = function \(sessionId\) \{[\s\S]*?\n        \};/)[0];
  assert.doesNotMatch(helper, /openTabIn|openTab\(|open\(\)|aria-label="打开侧边栏"|__dshPendingAgentBrowser/);
  assert.doesNotMatch(client, /__dshPendingAgentBrowser|revealPendingBrowser/);
  const show = client.match(/window\.__dshShowAgentBrowser = function \(sessionId\) \{[\s\S]*?\n        \};/)[0];
  assert.match(show, /ctx\.sidebarRight\.openTabIn\(sessionId, 'browser-harmony'\)/);
  const closeTabs = client.match(/window\.__dshCloseAgentBrowserTabs = function \(sessionId\) \{[\s\S]*?\n        \};/)[0];
  assert.match(closeTabs, /tab\.kind === 'browser-harmony'/);
  assert.match(closeTabs, /ctx\.sidebarRight\.closeIn\(sessionId, tab\.id\)/);
  assert.doesNotMatch(closeTabs, /browserClose|browserControl|stopBrowserAgent/);
});

test('newer foreign launch cannot starve a current session reconnect', async () => {
  const ts = require('typescript');
  const methods = index.slice(index.indexOf('  private pollBrowserLaunch('), index.indexOf('  private pressEscape('));
  const js = ts.transpileModule(`class Host {${methods}}`, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
  const names = ['a', 'b'].map(c => `launch-request-${c.repeat(32)}.json`);
  const fake = { accessSync: () => true, listFileSync: () => names.slice(),
    lstatSync: p => ({ isDirectory: () => true, isFile: () => true, isSymbolicLink: () => false,
      size: 145, mtime: p.endsWith(names[1]) ? 2 : 1 }),
    readTextSync: p => JSON.stringify({ version: 1, id: p.split('-').pop().slice(0,32), deadline: Date.now()+18000,
      sessionId: p.endsWith(names[1]) ? 'foreign' : 'current' }) };
  for (const foreground of [true, false]) {
    const host = require('node:vm').runInNewContext(js + '\nnew Host()', { fs: fake });
    let starts = 0;
    const scripts = [];
    Object.assign(host, { context: { filesDir: '/test' }, browserHostForeground: foreground,
      browserSessionId: 'current', browserSurfaceReady: true, stageWidth: 390, stageHeight: 710,
      browserAvailable: () => true, browserControl: { currentGeneration: () => 2, setVisible() {} },
      controller: { runJavaScript: async s => { scripts.push(s); return String(s.includes('"current"')); } },
      startBrowserAgent: () => { starts++; return true; } });
    host.pollBrowserLaunch();
    await new Promise(resolve => setImmediate(resolve));
    host.pollBrowserLaunch();
    assert.equal(starts, 1);
    assert.equal(scripts.length, 1);
    assert.match(scripts[0], /"current"/);
  }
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

test('the system back gesture collapses a docked sidebar without destroying a floating browser', () => {
  const back = index.match(/onBackPress\(\): boolean \{[\s\S]*?\n  \}/)[0];
  assert.match(back, /if \(this\.browserActuallyVisible\(\) && !this\.browserFloating\) \{[\s\S]{0,400}?this\.collapseRightSidebar\(\);/);
  // 收起在前、关闭只作为超时兜底，顺序不能反过来。
  assert.ok(back.indexOf('this.collapseRightSidebar();') < back.indexOf('this.closeBrowserTab();'));
  // 页面没响应时仍要能退出浮层，否则返回会变成死键；兜底只关标签，不停止浏览器。
  assert.match(back, /if \(this\.browserConsent\.isPending\(\)\) \{[\s\S]{0,80}this\.browserConsent\.cancel\(\);[\s\S]{0,40}return true;/);
  assert.match(back, /const triggerStageId = this\.browserStageId;\s*const triggerGen = this\.browserStageGeneration;\s*const triggerSession = this\.browserSessionId;/);
  assert.match(back, /setTimeout\(\(\) => \{[\s\S]{0,400}this\.browserActuallyVisible\(\) && !this\.browserFloating && !this\.webOverlayOpen[\s\S]{0,250}this\.closeBrowserTab\(\);[\s\S]{0,40}\}, 800\)/);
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
  assert.match(index, /floating: this\.browserFloating,/);
  assert.doesNotMatch(index, /(?:BrowserConsentView\(\{ control: this\.browserConsent \}\)|onClose: \(\) => \{ this\.closeBrowserTab\(\); \}\s*\}\))\s*\.zIndex/);
  const consent = fs.readFileSync('entry/src/main/ets/pages/BrowserConsent.ets', 'utf8');
  assert.match(consent, /this\.actions\(this\.token\)[\s\S]*?\.zIndex\(10\)/);
  assert.match(index, /\.zIndex\(8\)/);
  assert.match(index, /\.zIndex\(5\)/);
  assert.match(index, /shellHostVisible: this\.webReady && !this\.webOverlayOpen,/);
  assert.match(index, /@State private browserSessionId: string = '';/);
  const terminal = fs.readFileSync('entry/src/main/ets/pages/Terminal.ets', 'utf8');
  assert.match(terminal, /\.focusable\(this\.visible\)/);
  assert.match(terminal, /\.hitTestBehavior\(this\.visible \? HitTestMode\.Default : HitTestMode\.None\)/);
  assert.match(browser, /\.position\(\{ x: this\.stageLeft, y: this\.stageTop \}\)\s*(?:\/\/[^\n]*\n\s*)*\.zIndex\(this\.presented \? \(this\.floating \? 2 : 1\) : -1\)/);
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
  assert.doesNotMatch(index, /!\(this\.showTerminal && this\.termVisible\)/);
  Object.assign(layout, { stageWidth: 390, stageHeight: 844, insetTop: 30, insetBottom: 16,
    browserWidth: 0, browserHeight: 0, browserVisible: false, browserLeft: 0, browserTop: 0,
    browserStageId: '', webOverlayOpen: false,
    measuredWindowWidth: 0, measuredWindowHeight: 0, webReady: true, showBrowser: true, browserSessionId: 's' });
  const geometry = () => [layout.browserStageLeft(), layout.browserOpenWidth(), layout.browserOpenHeight()];
  assert.equal(layout.browserAvailable(), true);
  assert.equal(layout.browserActuallyVisible(), false);
  assert.deepEqual(geometry(), [0, 390, 760]);
  Object.assign(layout, { browserStageId: 'bs-1', browserVisible: true, browserWidth: 388, browserHeight: 758, browserLeft: 185,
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
  assert.match(index, /this\.browserLaunchSession === session && this\.browserSessionId === session &&\s*this\.browserSurfaceReady && this\.stageWidth > 1/);
  assert.match(browser, /this\.controllerReady = true;\s*this\.onSurfaceReady\(this\.webHasArea\)/);
  assert.match(browser, /this\.onSurfaceReady\(this\.controllerReady && hasArea\)/);
  assert.match(index, /width <= 1 \|\| height <= 1\) \{ return; \}\s*this\.stageWidth = width;/);
});

test('browser status messages use a fixed in-flow row without covering the Web', () => {
  const stackAt = browser.indexOf('Stack({ alignContent: Alignment.TopStart })');
  assert.ok(stackAt > 0);
  const beforeStack = browser.slice(0, stackAt);
  const webStack = browser.slice(stackAt);
  const statusStart = beforeStack.lastIndexOf('Row() {');
  const statusRow = beforeStack.slice(statusStart);
  assert.ok(statusStart > beforeStack.indexOf('.height(30).padding({ left: 12, right: 8 })'));
  for (const field of ['agentMessage', 'error', 'notice']) {
    assert.match(statusRow, new RegExp('if \\(this\\.' + field + " !== ''\\)"));
  }
  assert.match(statusRow, /\.width\('100%'\)\.height\(30\)\.padding\(\{ left: 12, right: 12 \}\)/);
  assert.doesNotMatch(statusRow, /\.position\(|\.height\(this\.(agentMessage|error|notice)/);
  assert.doesNotMatch(webStack, /Text\(this\.(agentMessage|error|notice)\)/, 'messages must not be drawn over the Web');
});

test('background browser status bar reserves layout, and only its Stop button closes the browser', () => {
  assert.match(index, /@State private browserInUse: boolean = false;/);
  assert.match(index, /private browserStatusBarVisible\(\): boolean \{[\s\S]*?this\.browserInUse && !this\.browserVisible/);
  assert.match(index, /private browserStatusBarHeight\(\): number \{[\s\S]*?browserStatusBarVisible\(\) \? 36 : 0/);
  assert.match(index, /if \(this\.browserStatusBarVisible\(\)\) \{[\s\S]*?Text\('Agent 浏览器后台运行中'\)[\s\S]*?Button\('查看'\)[\s\S]*?this\.showBrowserTab\(\);[\s\S]*?Button\('停止'\)[\s\S]*?this\.closeBrowser\(\);/);
  assert.match(index, /\.padding\(\{ top: this\.insetTop \+ this\.browserStatusBarHeight\(\), bottom: this\.insetBottom \}\)/);
  assert.match(index, /offsetTop: this\.insetTop \+ this\.browserStatusBarHeight\(\),/);
  assert.match(index, /stageTop: this\.stage\.top \+ this\.offsetTop,/);
  assert.match(index, /onClose: \(\) => \{ this\.closeBrowserTab\(\); \}/);
  const closeTab = index.match(/private closeBrowserTab\(\): void \{[\s\S]*?\n  \}/)[0];
  assert.match(closeTab, /__dshCloseAgentBrowserTabs/);
  assert.doesNotMatch(closeTab, /browserControl\.reset|stopBrowserAgent/);
  assert.match(index, /private showBrowserTab\(\): void \{[\s\S]*?__dshShowAgentBrowser/);
  assert.equal((index.match(/this\.closeBrowser\(\)/g) || []).length, 1, 'status bar Stop is the only browser stop control');
  assert.match(index, /this\.browserInUse = false;/);
});

test('Index.ets bridge enforces stage generation ordering, multi-component coexistence, overlay hiding, and background relay survival', () => {
  const ts = require('typescript');
  const start = index.indexOf('  private onShellStage(');
  const end = index.indexOf('  private applyBars(');
  assert.ok(start > 0 && end > start);
  const shell = index.slice(index.indexOf('class ShellStage'), index.indexOf('@Component', index.indexOf('class ShellStage')));
  const methods = index.slice(start, end);
  const js = ts.transpileModule(`${shell} class Host {${methods}}`, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
  const host = require('node:vm').runInNewContext(js + '\nnew Host()');
  let stopCount = 0;
  let resetCount = 0;
  let lastControlVisible = null;
  Object.assign(host, {
    bridgeNonce: 'n1',
    webReady: true,
    showBrowser: true,
    shellStages: [],
    agentChannels: new Map(), agentKeys: [], activeAgentKey: '',
    stageWidth: 1000, stageHeight: 800, insetTop: 0, insetBottom: 0,
    browserLeft: 0, browserTop: 0, browserWidth: 0, browserHeight: 0,
    measuredWindowWidth: 0, measuredWindowHeight: 0,
    browserVisible: false, browserFloating: false, browserStageId: '', browserStageGeneration: 0, browserStageSeq: 0,
    browserSessionId: 'sess-1', browserBridge: { active: true },
    browserAgentConnected: true, browserAgentMessage: '', browserInUse: false, url: 'http://127.0.0.1:8080/',
    webMenu: false, webDialog: false, webRight: false, webNav: false, webOverlayOpen: false,
    backFallbackTimer: -1,
    browserControl: {
      reset() { resetCount++; },
      setVisible(v) { lastControlVisible = v; },
    },
    stopBrowserAgent(msg) { stopCount++; host.browserBridge = undefined; host.browserAgentConnected = false; host.browserAgentMessage = msg; },
    openExternal() {},
    getUIContext() { return { getFocusController() { return { requestFocus() {} }; } }; },
  });
  const send = payload => host.onTermBridge('DSH_TERM:n1:' + JSON.stringify(payload));

  // 1. Background browser with no stage mounted: available to Agent, not presented to user.
  assert.equal(host.browserAvailable(), true);
  assert.equal(host.browserActuallyVisible(), false);
  assert.equal(host.browserStatusBarVisible(), false, 'unused pre-mounted browser stays invisible');

  // 2. Terminal mounts & operates while Browser stays in background -> relay untouched.
  send({ op: 'open', owner: 'shell-1' });
  send({ op: 'bounds', owner: 'shell-1', left: 500, top: 40, width: 500, height: 760, visible: true });
  assert.equal(host.shellStages.some(stage => stage.visible), true);
  assert.equal(host.browserActuallyVisible(), false);
  assert.equal(host.browserAvailable(), true);
  assert.equal(host.browserStatusBarVisible(), false, 'terminal-only use does not show an unused browser bar');
  assert.equal(stopCount, 0);

  const first = host.shellStages[0];
  send({ op: 'open', owner: 'shell-2', cwd: '/other' });
  send({ op: 'visible', owner: 'shell-1', visible: false });
  send({ op: 'bounds', owner: 'shell-2', left: 40, top: 20, width: 320, height: 240, visible: true });
  assert.equal(first.started, true);
  assert.equal(first.visible, false);
  assert.equal(first.width, 500);
  assert.equal(host.shellStages[1].cwd, '/other');
  assert.equal(host.shellStages[1].visible, true);
  send({ op: 'bounds', owner: 'shell-1', left: 500, top: 40, width: 500, height: 760, visible: true });
  send({ op: 'close', owner: 'shell-2' });
  send({ op: 'bounds', owner: 'shell-2', left: 0, top: 0, width: 320, height: 240, visible: true });
  assert.equal(host.shellStages.length, 1);
  assert.equal(host.shellStages[0], first);
  assert.equal(first.visible, true);

  // 3. Browser stage A mounts in split pane alongside Terminal -> BOTH coexist without mutual exclusion!
  send({ op: 'browserOpen', stageId: 'bs-1', generation: 1, seq: 1 });
  send({ op: 'browserBounds', stageId: 'bs-1', generation: 1, seq: 2, left: 200, top: 40, width: 300, height: 760, visible: true, sessionId: 'sess-1' });
  assert.equal(host.shellStages.some(stage => stage.visible), true);
  assert.equal(host.browserActuallyVisible(), true);
  assert.equal(host.browserStageLeft(), 200);
  assert.equal(host.browserInUse, true);
  assert.equal(host.browserStatusBarVisible(), false);

  // 4. Closing Terminal tab does NOT affect Browser or its Agent relay.
  send({ op: 'close', owner: 'shell-1' });
  assert.equal(host.shellStages.some(stage => stage.visible), false);
  assert.equal(host.browserActuallyVisible(), true);
  assert.equal(stopCount, 0);
  assert.equal(resetCount, 0);

  // 5. Opening Settings/Menu/Nav hides native Browser overlay while keeping relay alive.
  send({ op: 'ui', nav: false, dialog: true, menu: false, right: true });
  assert.equal(host.webOverlayOpen, true);
  assert.equal(host.browserActuallyVisible(), false);
  assert.equal(host.browserAvailable(), true);
  assert.equal(stopCount, 0);
  send({ op: 'ui', nav: false, dialog: false, menu: false, right: true });
  assert.equal(host.browserActuallyVisible(), true);

  // 6. Stage B mounts (gen 2); late messages & unmount cleanup from Stage A (gen 1) are completely ignored!
  send({ op: 'browserOpen', stageId: 'bs-2', generation: 2, seq: 1 });
  send({ op: 'browserBounds', stageId: 'bs-2', generation: 2, seq: 2, left: 600, top: 40, width: 400, height: 760, visible: true, sessionId: 'sess-1' });
  assert.equal(host.browserActuallyVisible(), true);
  assert.equal(host.browserLeft, 600);

  // Stale gen 1 bounds (different session + hidden + wrong rect) & stale gen 1 unmount cleanup:
  send({ op: 'browserBounds', stageId: 'bs-1', generation: 1, seq: 99, left: 0, top: 0, width: 50, height: 50, visible: false, sessionId: 'sess-stale' });
  send({ op: 'browserVisible', stageId: 'bs-1', generation: 1, seq: 100, visible: false, unmounted: true });
  assert.equal(host.browserActuallyVisible(), true);
  assert.equal(host.browserStageId, 'bs-2');
  assert.equal(host.browserLeft, 600);
  assert.equal(host.browserSessionId, 'sess-1');
  assert.equal(stopCount, 0);

  // Out-of-order seq on current stage is also ignored.
  send({ op: 'browserBounds', stageId: 'bs-2', generation: 2, seq: 1, left: 10, top: 10, width: 100, height: 100, visible: false, sessionId: 'sess-1' });
  assert.equal(host.browserActuallyVisible(), true);
  assert.equal(host.browserLeft, 600);

  // 7. Zero-size rect hides presentation without losing measured open width/height.
  send({ op: 'browserBounds', stageId: 'bs-2', generation: 2, seq: 3, left: 0, top: 0, width: 0, height: 0, visible: false, sessionId: 'sess-1' });
  assert.equal(host.browserActuallyVisible(), false);
  assert.equal(host.browserWidth, 400);
  assert.equal(host.browserHeight, 760);

  // 8. Same-session unmount (switched to File Preview / Code Editor) -> remount keeps relay & data intact!
  send({ op: 'browserVisible', stageId: 'bs-2', generation: 2, seq: 4, visible: false, unmounted: true });
  assert.equal(host.browserStageId, '');
  assert.equal(host.browserActuallyVisible(), false);
  assert.equal(host.browserAvailable(), true);
  assert.equal(lastControlVisible, true);
  assert.equal(stopCount, 0);
  assert.equal(resetCount, 0);
  assert.equal(host.browserInUse, true);
  assert.equal(host.browserStatusBarVisible(), true);
  assert.equal(host.browserStatusBarHeight(), 36);

  send({ op: 'browserOpen', stageId: 'bs-3', generation: 3, seq: 1 });
  send({ op: 'browserBounds', stageId: 'bs-3', generation: 3, seq: 2, left: 600, top: 40, width: 400, height: 760, visible: true, sessionId: 'sess-1' });
  assert.equal(host.browserActuallyVisible(), true);
  assert.equal(stopCount, 0);
  assert.equal(resetCount, 0);

  // 9. Session switch stops old relay without resetting shared browser data.
  send({ op: 'browserBounds', stageId: 'bs-3', generation: 3, seq: 3, left: 600, top: 40, width: 400, height: 760, visible: true, sessionId: 'sess-2' });
  assert.equal(host.browserSessionId, 'sess-2');
  assert.equal(stopCount, 1);
  assert.equal(resetCount, 0);

  // 10. Malformed/DoS inputs and legacy browserClose messages are ignored; a page message cannot stop the browser.
  send({ op: 'browserOpen', stageId: 'bs-dos', generation: Number.MAX_SAFE_INTEGER, seq: 1 });
  send({ op: 'browserOpen', stageId: 'bs-jump', generation: 200, seq: 1 });
  send({ op: 'browserClose' });
  send({ op: 'browserClose', generation: 0 });
  send({ op: 'browserClose', generation: 1 });
  send({ op: 'browserClose', generation: 4 });
  send({ op: 'browserBounds', stageId: 'bs-3', generation: 3, seq: 4, left: null, top: '', width: 300, height: 400, visible: true, sessionId: 'sess-2' });
  host.onTermBridge('DSH_TERM:n1:' + 'x'.repeat(9000));
  assert.equal(stopCount, 1);
  assert.equal(resetCount, 0);
  assert.equal(host.browserActuallyVisible(), true);
  assert.equal(host.browserStageId, 'bs-3');
  assert.equal(host.browserLeft, 600);

  // Floating state is tracked from browserBounds and cleared on close/reset (along with measured dimensions).
  send({ op: 'browserBounds', stageId: 'bs-3', generation: 3, seq: 5, left: 600, top: 40, width: 400, height: 760, visible: true, isFloating: true, sessionId: 'sess-2' });
  assert.equal(host.browserFloating, true);

  // 11. Closing the browser tab only hides the stage. The user status bar owns viewing and stopping.
  send({ op: 'browserVisible', stageId: 'bs-3', generation: 3, seq: 6, visible: false, unmounted: true });
  assert.equal(host.browserStageId, '');
  assert.equal(host.browserInUse, true, 'closing a tab must not discard browser state');
  assert.equal(host.browserStatusBarVisible(), true);
  assert.equal(host.browserStatusBarHeight(), 36);
  const scripts = [];
  host.controller = { runJavaScript(script) { scripts.push(script); return Promise.resolve('true'); } };
  host.showBrowserTab();
  assert.match(scripts.at(-1), /__dshShowAgentBrowser/);
  assert.match(scripts.at(-1), /"sess-2"/);
  assert.equal(stopCount, 1);
  assert.equal(resetCount, 0);
  host.closeBrowserTab();
  assert.match(scripts.at(-1), /__dshCloseAgentBrowserTabs/);
  assert.match(scripts.at(-1), /"sess-2"/);
  assert.equal(stopCount, 1);
  assert.equal(resetCount, 0);
  host.closeBrowser();
  assert.equal(stopCount, 2);
  assert.equal(resetCount, 1);
  assert.equal(host.browserInUse, false);
  assert.equal(host.browserActuallyVisible(), false);
  assert.equal(host.browserFloating, false);
  assert.equal(host.browserStageId, '');
  assert.equal(host.measuredWindowWidth, 0);
  assert.equal(host.measuredWindowHeight, 0);
  assert.equal(host.showBrowser, true);
  assert.equal(host.browserStatusBarVisible(), false);

  // 12. Page reload resets stage generation & overlay flags; late browserBounds without browserOpen is ignored.
  host.webDialog = true;
  host.webOverlayOpen = true;
  host.resetBrowserStageState();
  assert.equal(host.webDialog, false);
  assert.equal(host.webOverlayOpen, false);
  send({ op: 'browserBounds', stageId: 'bs-9', generation: 9, seq: 2, left: 500, top: 40, width: 500, height: 760, visible: true, sessionId: 'sess-2' });
  assert.equal(host.browserStageId, '');
  assert.equal(host.browserStageGeneration, 0);
  assert.equal(host.browserActuallyVisible(), false);

  // Fresh page starting at generation 1 with browserOpen is accepted cleanly.
  send({ op: 'browserOpen', stageId: 'bs-1', generation: 1, seq: 1 });
  send({ op: 'browserBounds', stageId: 'bs-1', generation: 1, seq: 2, left: 500, top: 40, width: 500, height: 760, visible: true, sessionId: 'sess-2' });
  assert.equal(host.browserActuallyVisible(), true);
  assert.equal(host.browserStageId, 'bs-1');
});

test('uiWatchScript ignores hidden or non-modal dialogs/menus and detects visible modal overlays', () => {
  const vm = require('node:vm');
  const match = index.match(/private readonly uiWatchScript: string =\s*([\s\S]*?);\r?\n\r?\n  private sampleUiState/);
  assert.ok(match, 'uiWatchScript found');
  const script = vm.runInNewContext(match[1]);

  function runWithNodes(nodesBySelector) {
    const getComputedStyle = el => Object.assign({ display: 'block', visibility: 'visible', opacity: '1' }, el.style || {});
    const document = {
      querySelector(sel) {
        const list = nodesBySelector[sel] || [];
        return list[0] || null;
      },
      querySelectorAll(sel) {
        return nodesBySelector[sel] || [];
      },
    };
    return JSON.parse(vm.runInNewContext(script, { document, getComputedStyle }));
  }

  const makeNode = ({ hidden = false, ariaHidden = null, ariaModal = null, style = {}, width = 300, height = 200 } = {}) => ({
    hidden,
    style,
    getAttribute: name => (name === 'aria-hidden' ? ariaHidden : (name === 'aria-modal' ? ariaModal : null)),
    getBoundingClientRect: () => ({ width, height }),
  });

  const dialogSel = '[role=dialog]:not([aria-label="导航"]):not([aria-label="Navigation"]),[role=alertdialog]';
  const menuSel = '[role=menu]';
  const rightSel = '[aria-label="收起右侧边栏"],[aria-label="Collapse right sidebar"]';
  const makeNodeFull = ({ role = null, hidden = false, ariaHidden = null, ariaModal = null, style = {}, width = 300, height = 200, parentElement = null, closestHidden = false } = {}) => ({
    nodeType: 1,
    hidden,
    style,
    parentElement,
    closest: () => (closestHidden ? {} : null),
    getAttribute: name => (name === 'role' ? role : (name === 'aria-hidden' ? ariaHidden : (name === 'aria-modal' ? ariaModal : null))),
    getBoundingClientRect: () => ({ width, height }),
  });

  // Hidden, ancestor-opacity-0, or non-modal dialogs and hidden menus must NOT trigger overlay hiding.
  const fadedParent = makeNodeFull({ style: { opacity: '0' } });
  const hiddenRes = runWithNodes({
    [dialogSel]: [
      makeNodeFull({ ariaModal: 'true', style: { display: 'none' } }),
      makeNodeFull({ ariaModal: null }),
      makeNodeFull({ ariaModal: 'true', ariaHidden: 'true' }),
      makeNodeFull({ ariaModal: 'true', parentElement: fadedParent }),
      makeNodeFull({ ariaModal: 'true', closestHidden: true }),
    ],
    [menuSel]: [
      makeNodeFull({ style: { visibility: 'hidden' } }),
      makeNodeFull({ width: 0, height: 0 }),
    ],
  });
  assert.equal(hiddenRes.dialog, false);
  assert.equal(hiddenRes.menu, false);
  assert.equal(hiddenRes.right, false);

  // Visible alertdialog (even without aria-modal), visible menu, and English right sidebar button ARE detected.
  const visibleRes = runWithNodes({
    [dialogSel]: [makeNodeFull({ role: 'alertdialog', ariaModal: null })],
    [menuSel]: [makeNodeFull({})],
    [rightSel]: [makeNodeFull({ width: 28, height: 28 })],
  });
  assert.equal(visibleRes.dialog, true);
  assert.equal(visibleRes.menu, true);
  assert.equal(visibleRes.right, true);

  // harmony-compat client.js stays byte-identical with rawfile copy and uses matching overlay checks.
  const compatSrc = fs.readFileSync('plugins/harmony-compat/lib/client.js', 'utf8');
  assert.equal(compatSrc, fs.readFileSync('entry/src/main/resources/rawfile/tools/harmony-compat/lib/client.js', 'utf8'));
  assert.match(compatSrc, /isVisibleOverlay/);
  assert.match(compatSrc, /role=alertdialog/);
});

test('onBackPress prioritizes consent cancel, collapses docked browser, and preserves floating browser', () => {
  const ts = require('typescript');
  const backSrc = index.slice(index.indexOf('  onBackPress(): boolean {'), index.indexOf('  private isLocalUrl('));
  const layoutSrc = index.slice(index.indexOf('  private browserClipLeft()'), index.indexOf('  private closeBrowser()'));
  const js = ts.transpileModule(`class BackHost {${layoutSrc}\n${backSrc}}`, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
  const scheduled = [];
  let now = 10000;
  const host = require('node:vm').runInNewContext(js + '\nnew BackHost()', {
    setTimeout(fn, ms) { scheduled.push({ fn, ms }); return scheduled.length; },
    clearTimeout() {},
    Date: { now: () => now },
  });
  let consentCancelled = 0;
  let collapsed = 0;
  let closed = 0;
  let closedTab = 0;
  let consentPending = true;
  Object.assign(host, {
    webReady: true, showBrowser: true, browserStageId: 'bs-1', browserStageGeneration: 1,
    activeAgentKey: '',
    browserVisible: true, browserFloating: false, webOverlayOpen: false, browserSessionId: 's1',
    stageWidth: 800, stageHeight: 600, insetTop: 0, insetBottom: 0,
    browserLeft: 400, browserTop: 0, browserWidth: 400, browserHeight: 600,
    backFallbackTimer: -1,
    url: 'http://127.0.0.1:8080/',
    uiAliveAt: 10000,
    webMenu: false, webDialog: false, webNav: false, webRight: false, shellStages: [],
    controller: { getUrl: () => 'http://127.0.0.1:8080/', accessBackward: () => false },
    isLocalUrl: () => true,
    browserConsent: { isPending: () => consentPending, cancel() { consentCancelled++; consentPending = false; } },
    collapseRightSidebar() { collapsed++; },
    closeBrowser() { closed++; },
    closeBrowserTab() { closedTab++; },
  });

  // 1. Pending consent dialog takes top priority on back press.
  assert.equal(host.onBackPress(), true);
  assert.equal(consentCancelled, 1);
  assert.equal(collapsed, 0);

  // 2. Docked browser collapses right sidebar instead of immediately closing.
  assert.equal(host.onBackPress(), true);
  assert.equal(collapsed, 1);
  assert.equal(closed, 0);
  assert.equal(scheduled.length, 1);
  now = 10800;
  scheduled[0].fn();
  assert.equal(closedTab, 1, 'fallback closes only the tab');
  assert.equal(closed, 0, 'fallback never stops or clears the browser');

  // 3. Floating browser bypasses docked-sidebar collapse and 800ms close fallback.
  host.browserFloating = true;
  assert.equal(host.onBackPress(), false);
  assert.equal(collapsed, 1);
  assert.equal(closed, 0);
});

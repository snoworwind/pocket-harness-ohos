'use strict';
// Run with node scripts/test-browser-bridge.cjs; executes both real ETS classes.
const fs = require('fs');
const vm = require('vm');
const ts = require('typescript');
const assert = require('assert');
function load(path, imports) {
  const source = fs.readFileSync(path, 'utf8');
  const js = ts.transpileModule(source, { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 } }).outputText;
  const module = { exports: {} };
  vm.runInNewContext(js, { module, exports: module.exports, require: name => {
    if (!(name in imports)) throw Error('Unexpected import ' + name);
    return imports[name];
  }, setTimeout, clearTimeout, setInterval, clearInterval, URL, console }, { filename: path });
  return module.exports;
}
const browserScripts = load('entry/src/main/ets/pages/BrowserObserveScript.ets', {});
const { BrowserRelay } = load('entry/src/main/ets/platform/BrowserRelay.ets', { '@kit.ArkTS': { url: { URL } }, '../pages/BrowserObserveScript': browserScripts });
const { BrowserBridge } = load('entry/src/main/ets/platform/BrowserBridge.ets', { './BrowserRelay': { BrowserRelay }, '../pages/BrowserObserveScript': browserScripts });
const tick = () => new Promise(resolve => setImmediate(resolve));
const ready = { type: 'ready', version: 1, host: '127.0.0.1', port: 1234, credential: 'a'.repeat(64) };
function setup(authorize = async () => true) {
  const state = { generation: 1, visible: true, session: 'session1', title: 'Title', url: 'https://page.test/', requests: [], writes: [], results: [], opens: [], closed: false, notifications: 0, ready: null };
  state.snapshotCalls = 0;
  state.snapshot = async () => JSON.stringify({ title: 'ignored', url: 'ignored', items: [{ type: 'text', text: 'Hello' }] });
  const control = {
    currentGeneration: () => state.visible ? state.generation : null,
    observe: generation => state.visible && generation === state.generation ? { generation, title: state.title, url: state.url } : null,
    snapshot: async () => { state.snapshotCalls++; return state.snapshot(); },
    waitFor: async (generation, mode, text, timeoutMs) => { state.waitBudget = timeoutMs; return 'ready'; },
    armRebind: generation => state.visible && generation === state.generation,
    rebindPage: () => state.rebindReady && state.visible ? { generation: state.generation, title: state.title, url: state.url } : null,
    consumeRebind: () => { state.rebindReady = false; },
    scroll: (generation, direction) => { if (!state.visible || generation !== state.generation) throw Error('binding'); (state.scrolls ||= []).push(direction); },
    open: (generation, target) => { if (!state.visible || generation !== state.generation) return false; state.opens.push(target); state.generation++; return true; },
    click: async (generation, ref) => { if (!state.visible || generation !== state.generation) throw Error('binding'); (state.clicks ||= []).push(ref); return state.clickStatus || 'clicked'; },
    input: async (generation, ref, text, mode) => { if (!state.visible || generation !== state.generation) throw Error('binding'); (state.inputs ||= []).push({ ref, text, mode }); return state.inputStatus || (mode === 'fill' ? 'filled' : 'typed'); },
    press: async (generation, key) => { if (!state.visible || generation !== state.generation) throw Error('binding'); (state.presses ||= []).push(key); return 'pressed'; },
    select: async (generation, ref, text) => { if (!state.visible || generation !== state.generation) throw Error('binding'); (state.selects ||= []).push({ ref, text }); return 'selected'; },
    text: async (generation, offset, limit) => { if (!state.visible || generation !== state.generation) throw Error('binding'); (state.texts ||= []).push({ offset, limit }); return state.textResult || JSON.stringify({ text: 'body', total: 4, offset, truncated: false }); },
    navigate: (generation, action) => { if (!state.visible || generation !== state.generation) throw Error('binding'); (state.navigations ||= []).push(action); },
    downloads: async generation => { if (!state.visible || generation !== state.generation) throw Error('binding'); state.downloadsCalls = (state.downloadsCalls || 0) + 1; return JSON.stringify({ downloads: [] }); }
  };
  const runtime = { startBrowserRelay(output, exit) { state.output = output; state.exit = exit; return {
    close() { state.closed = true; },
    async write(text) {
      const frame = JSON.parse(text);
      state.writes.push(frame);
      if (frame.type === 'result') state.results.push(frame);
      if (frame.type === 'policy-check') {
        state.policyChecks = (state.policyChecks || 0) + 1;
        // The native side waits for this reply; answer off the write stack.
        Promise.resolve().then(() => state.output(JSON.stringify({ type: 'policy', id: frame.id, automatic: state.automatic === true }) + '\n'));
      }
    }
  }; } };
  const bridge = new BrowserBridge(runtime, control, {
    visibleSessionId: () => state.session,
    authorize: async details => { state.requests.push(details); return authorize(details); },
    deliverReady: async info => { state.ready = info; },
    onClosed: () => { state.notifications++; },
    automaticConfirmed: () => { state.confirmed = (state.confirmed || 0) + 1; },
    automaticConfirmationFailed: () => { state.confirmFailures = (state.confirmFailures || 0) + 1; }
  });
  state.bridge = bridge;
  state.send = frame => state.output(JSON.stringify(frame) + '\n');
  return state;
}
async function start(s) { s.bridge.start(); s.send(ready); await tick(); }
async function request(s, id, operation = 'observe', sessionId = 'session1', url) {
  const frame = { type: 'request', id, sessionId, operation };
  if (url !== undefined) frame.url = url;
  s.send(frame);
  for (let i = 0; i < 8; i++) { await tick(); }
}
(async () => {
  // Execute the actual control class separately from ArkUI's declarative syntax.
  const browserSource = fs.readFileSync('entry/src/main/ets/pages/Browser.ets', 'utf8').split('// 独立 Web 实例')[0];
  const browserJs = ts.transpileModule(browserSource, { compilerOptions: { module: ts.ModuleKind.CommonJS } }).outputText;
  const browserModule = { exports: {} };
  vm.runInNewContext(browserJs, { module: browserModule, exports: browserModule.exports, require: () => ({}) });
  const control = new browserModule.exports.BrowserControl();
  let currentUrl = 'https://target.test/';
  control.attach(() => true, () => true, () => ({ generation: 0, title: 'T', url: currentUrl }));
  control.setVisible(true);
  assert(control.armRebind(control.currentGeneration()));
  assert.strictEqual(control.rebindPage(), null);
  control.pageEnd(currentUrl); assert.strictEqual(control.rebindPage(), null);
  control.pageBegin(currentUrl); assert.strictEqual(control.rebindPage(), null);
  control.pageEnd('https://old.test/'); assert.strictEqual(control.rebindPage(), null);
  control.pageEnd(currentUrl); assert(control.rebindPage());
  control.pageBegin('https://new.test/');
  control.pageEnd(currentUrl); assert(control.rebindPage(), 'redirected end rebinds to the newly observed URL');
  control.navigationChanged(); assert.strictEqual(control.rebindPage(), null);
  control.pageBegin(currentUrl); control.pageEnd(currentUrl); assert(control.rebindPage());
  control.setVisible(false); control.setVisible(true); assert.strictEqual(control.rebindPage(), null);
  assert(control.armRebind(control.currentGeneration()));
  control.pageBegin(currentUrl); control.pageEnd(currentUrl);
  currentUrl = 'about:blank'; assert.strictEqual(control.rebindPage(), null);
  control.consumeRebind(); control.detach();
  const { buildObserveScript } = await import('../plugins/dsh-harmony-browser/observe.js');
  const resource = fs.readFileSync('entry/src/main/ets/pages/BrowserObserveScript.ets', 'utf8');
  const generated = resource.match(/export const BROWSER_OBSERVE_SCRIPT: string = (".*");/);
  assert(generated); assert.strictEqual(JSON.parse(generated[1]), buildObserveScript());
  const { buildClickScriptTemplate, CLICK_INDEX_PLACEHOLDER } = await import('../plugins/dsh-harmony-browser/observe.js');
  const clickTemplate = resource.match(/export const BROWSER_CLICK_SCRIPT_TEMPLATE: string = (".*");/);
  assert(clickTemplate); assert.strictEqual(JSON.parse(clickTemplate[1]), buildClickScriptTemplate());
  const clickPlaceholder = resource.match(/export const BROWSER_CLICK_INDEX_PLACEHOLDER: string = (".*");/);
  assert(clickPlaceholder); assert.strictEqual(JSON.parse(clickPlaceholder[1]), CLICK_INDEX_PLACEHOLDER);
  const text = value => ({ nodeType: 3, nodeValue: value });
  const element = (tag, children = [], attrs = {}, editable = false) => ({
    nodeType: 1, tagName: tag, childNodes: children, isContentEditable: editable,
    getAttribute: key => attrs[key] ?? null, getClientRects: () => [{ width: 10, height: 10 }]
  });
  const body = element('BODY', [text('visible'), element('DIV', [text('editable secret')], { contenteditable: '' }),
    element('DIV', [text('plaintext secret')], { contenteditable: 'plaintext-only' }),
    element('DIV', [text('aria secret')], { role: 'searchbox' }),
    element('DIV', [text('aria secret 2')], { role: 'textbox' }),
    element('DIV', [text('inherited editable secret')], {}, true)]);
  const doc = { title: 'Title', location: { href: 'https://page.test/' }, body };
  const view = { getComputedStyle: () => ({ display: 'block', visibility: 'visible', opacity: '1' }) };
  const observed = JSON.parse(vm.runInNewContext(JSON.parse(generated[1]), { document: doc, window: view }));
  assert.deepStrictEqual(observed.items, [
    { type: 'text', text: 'visible' },
    { type: 'element', tag: 'div', role: 'textbox', ref: 'e0' },
    { type: 'element', tag: 'div', role: 'textbox', ref: 'e1' },
    { type: 'element', tag: 'div', role: 'searchbox', ref: 'e2' },
    { type: 'element', tag: 'div', role: 'textbox', ref: 'e3' },
    { type: 'element', tag: 'div', role: 'textbox', ref: 'e4' }
  ]);
  assert.doesNotMatch(JSON.stringify(observed), /secret/);
  let s = setup();
  assert.strictEqual(s.output, undefined, 'must not start implicitly');
  await start(s);
  assert.strictEqual(s.ready.credential, ready.credential);
  await request(s, 'a');
  assert.deepStrictEqual(JSON.parse(s.results[0].value), { untrusted: true, title: 'Title', url: 'https://page.test/', items: [{ type: 'text', text: 'Hello' }] });
  assert.deepStrictEqual(JSON.parse(JSON.stringify(s.requests[0])), { operation: 'observe', sessionId: 'session1', pageTitle: 'Title', pageUrl: 'https://page.test/', targetUrl: '', direction: '', ref: '', key: '', action: '', textLength: 0 });
  await request(s, 'b', 'open', 'session1', 'https://target.test/');
  assert.strictEqual(s.opens.length, 1);
  assert.match(s.results[1].value, /submitted.*not confirmed/i);
  assert.strictEqual(s.requests[1].targetUrl, 'https://target.test/');
  await request(s, 'c');
  assert.strictEqual(s.results[2].ok, false, 'navigation fuses subsequent actions');
  assert.strictEqual(s.bridge.confirmCurrentPage(), false, 'no completed navigation');
  s.rebindReady = true;
  s.session = 'other'; assert.strictEqual(s.bridge.confirmCurrentPage(), false);
  s.session = 'session1'; assert.strictEqual(s.bridge.confirmCurrentPage(), true);
  await request(s, 'd');
  assert.strictEqual(s.results[3].ok, true);
  assert.strictEqual(s.requests.length, 3, 'recovery does not bypass per-request approval');
  assert.strictEqual(s.bridge.confirmCurrentPage(), false, 'confirmation is single-use');
  s.bridge.stop(); assert(s.closed);
  assert.throws(() => s.bridge.start());

  s = setup(); await start(s); await request(s, 'a', 'observe', 'other');
  assert.strictEqual(s.requests.length, 0); assert.strictEqual(s.results[0].ok, false); s.bridge.stop();
  for (const change of ['generation', 'visible', 'session', 'title', 'url', 'stop', 'exit', 'deny']) {
    let resolve;
    s = setup(() => new Promise(r => { resolve = r; })); await start(s);
    s.send({ type: 'request', id: 'a', sessionId: 'session1', operation: 'open', url: 'https://target.test/' });
    await tick();
    if (change === 'generation') s.generation++;
    if (change === 'visible') s.visible = false;
    if (change === 'session') s.session = 'other';
    if (change === 'title') s.title = 'Changed';
    if (change === 'url') s.url = 'https://page.test/spa';
    if (change === 'stop') s.bridge.stop();
    if (change === 'exit') s.exit(1);
    resolve(change !== 'deny'); await tick(); await tick();
    assert.strictEqual(s.opens.length, 0, change);
    if (change !== 'stop' && change !== 'exit') assert.strictEqual(s.results[0].ok, false, change);
    else { assert.strictEqual(s.results.length, 0); assert.strictEqual(s.notifications, 1); }
    s.bridge.stop(); s.bridge.stop();
    assert.strictEqual(s.notifications, 1);
    assert.throws(() => s.bridge.start());
  }
  for (const change of ['generation', 'visible', 'session', 'title', 'url', 'stop', 'exit']) {
    let resolve;
    s = setup(); s.snapshot = () => new Promise(r => { resolve = r; }); await start(s);
    s.send({ type: 'request', id: 'a', sessionId: 'session1', operation: 'observe' });
    await tick(); assert.equal(s.snapshotCalls, 1);
    if (change === 'generation') s.generation++;
    if (change === 'visible') s.visible = false;
    if (change === 'session') s.session = 'other';
    if (change === 'title') s.title = 'Changed';
    if (change === 'url') s.url = 'https://page.test/spa';
    if (change === 'stop') s.bridge.stop();
    if (change === 'exit') s.exit(1);
    resolve(JSON.stringify({ items: [{ type: 'text', text: 'secret' }] })); await tick(); await tick();
    assert.strictEqual(s.results.length, 0, change);
    assert(s.closed, change);
    s.bridge.stop();
  }
  s = setup(); await start(s);
  s.send({ type: 'request', id: 'scroll1', sessionId: 'session1', operation: 'scroll', direction: 'up' });
  await tick(); await tick();
  assert.deepStrictEqual(s.scrolls, ['up']); assert.strictEqual(s.requests[0].direction, 'up');
  assert.match(s.results[0].value, /submitted.*not confirmed/i); s.bridge.stop();
  s = setup(); await start(s);
  assert.strictEqual(await s.bridge.authorize({ id: 'one', sessionId: 'session1', operation: 'scroll', direction: 'up' }), true);
  await assert.rejects(s.bridge.scroll('down')); assert.strictEqual(s.scrolls, undefined); s.bridge.stop();
  s = setup(); await start(s);
  s.bridge.control.scroll = () => { throw Error('native failure'); };
  s.send({ type: 'request', id: 'fail', sessionId: 'session1', operation: 'scroll', direction: 'up' });
  await tick(); await tick(); assert(s.closed); assert.strictEqual(s.results.length, 0); s.bridge.stop();
  for (const change of ['generation', 'visible', 'session', 'title', 'url', 'stop']) {
    let resolve;
    s = setup(() => new Promise(r => { resolve = r; })); await start(s);
    s.send({ type: 'request', id: 'scroll', sessionId: 'session1', operation: 'scroll', direction: 'down' });
    await tick();
    if (change === 'generation') s.generation++;
    if (change === 'visible') s.visible = false;
    if (change === 'session') s.session = 'other';
    if (change === 'title') s.title = 'changed';
    if (change === 'url') s.url = 'https://other.test/';
    if (change === 'stop') s.bridge.stop();
    resolve(true); await tick(); await tick();
    assert.strictEqual(s.scrolls, undefined, change); s.bridge.stop();
  }
  s = setup(); s.url = 'about:blank'; await start(s);
  s.send({ type: 'request', id: 'scroll', sessionId: 'session1', operation: 'scroll', direction: 'down' });
  await tick(); await tick(); assert.strictEqual(s.results[0].ok, false); assert.strictEqual(s.scrolls, undefined); s.bridge.stop();
  s = setup(); s.url = 'about:blank'; await start(s); await request(s, 'a');
  assert.strictEqual(s.snapshotCalls, 0); assert.strictEqual(s.results[0].ok, false);
  assert.strictEqual(s.results[0].error, 'PageUnavailable');
  await request(s, 'b', 'open', 'session1', 'https://target.test/');
  assert.strictEqual(s.opens.length, 1); s.bridge.stop();
  s = setup(); s.url = 'about:blank'; await start(s); await request(s, 'dlblank', 'downloads');
  assert.strictEqual(s.results.at(-1).ok, true, 'read-only download history remains available on about:blank');
  assert.strictEqual(s.downloadsCalls, 1);
  s.bridge.stop();
  s = setup(); s.automatic = true; await start(s);
  await request(s, 'np1', 'open', 'session1', 'https://pending.test/');
  await request(s, 'np2');
  assert.strictEqual(s.results.at(-1).ok, false);
  assert.strictEqual(s.results.at(-1).error, 'NavigationPending');
  s.bridge.stop();
  s = setup(); s.snapshot = async () => JSON.stringify({ items: Array.from({ length: 75 }, () => ({ type: 'text', text: 'x'.repeat(280) })) });
  await start(s); await request(s, 'a');
  const bounded = JSON.parse(s.results[0].value);
  assert.strictEqual(bounded.truncated, true); assert(bounded.items.length < 75);
  assert(s.results[0].value.length <= 16000); s.bridge.stop();
  for (const malformed of ['x'.repeat(150001), JSON.stringify({ items: [{ type: 'text', text: 'x'.repeat(301) }] }), JSON.stringify({ items: [{ type: 'element', tag: 'bad tag' }] })]) {
    s = setup(); s.snapshot = async () => malformed; await start(s); await request(s, 'a');
    assert(s.closed); assert.strictEqual(s.results.length, 0); assert.strictEqual(s.snapshotCalls, 1); s.bridge.stop();
  }
  s = setup(async () => { throw Error('failure'); }); await start(s); await request(s, 'a');
  assert(s.closed); assert.strictEqual(s.results.length, 0); s.bridge.stop();

  // Automatic approval skips only the human dialog. Binding checks, single-use
  // approvals and failure handling stay identical.
  s = setup(); s.automatic = true; await start(s); await request(s, 'a');
  assert.strictEqual(s.requests.length, 0, 'automatic mode must not open the dialog');
  assert.strictEqual(s.policyChecks, 2, 'automatic mode rechecks right before execution');
  assert.strictEqual(s.results[0].ok, true);
  assert.strictEqual(s.snapshotCalls, 1);
  s = setup(); s.automatic = true; await start(s); await request(s, 'a', 'observe', 'other');
  assert.strictEqual(s.requests.length, 0); assert.strictEqual(s.results[0].ok, false, 'session binding still applies');
  s = setup(async () => false); s.automatic = false; await start(s); await request(s, 'a');
  assert.strictEqual(s.requests.length, 1); assert.strictEqual(s.policyChecks, 1);
  assert.strictEqual(s.results[0].ok, false, 'manual denial unchanged');
  // --- fill / type / press / select / navigate -------------------------------
  const sendAction = async (state, frame) => { state.send(frame); for (let i = 0; i < 10; i++) await tick(); };
  const b64 = value => Buffer.from(value, 'utf8').toString('base64');

  s = setup(); await start(s);
  await sendAction(s, { type: 'request', id: 'f1', sessionId: 'session1', operation: 'fill', ref: 'e2', text: b64('hello') });
  assert.strictEqual(s.inputs.length, 1);
  assert.strictEqual(s.inputs[0].ref, 'e2');
  assert.strictEqual(s.inputs[0].mode, 'fill');
  assert.strictEqual(Buffer.from(s.inputs[0].text, 'base64').toString('utf8'), 'hello');
  assert.match(s.results[0].value, /Field filled/);
  assert.strictEqual(s.requests[0].textLength, 5, 'approval carries length, not content');
  assert.strictEqual(JSON.stringify(s.requests[0]).includes('hello'), false, 'text never reaches the approval payload');
  s.bridge.stop();

  s = setup(); s.inputStatus = 'truncated'; await start(s);
  await sendAction(s, { type: 'request', id: 't1', sessionId: 'session1', operation: 'type', ref: 'e1', text: b64('abcdef') });
  assert.strictEqual(s.inputs[0].mode, 'type');
  assert.match(s.results[0].value, /truncated/);
  s.bridge.stop();

  s = setup(); s.inputStatus = 'not_editable'; await start(s);
  await sendAction(s, { type: 'request', id: 'n1', sessionId: 'session1', operation: 'fill', ref: 'e1', text: b64('x') });
  assert.strictEqual(s.closed, false, 'a normal page refusal must not tear down the relay');
  assert.strictEqual(s.results[0].ok, true);
  assert.match(s.results[0].value, /not applied.*not an editable input/);
  s.bridge.stop();

  s = setup(); s.inputStatus = 'readonly'; await start(s);
  await sendAction(s, { type: 'request', id: 'ro1', sessionId: 'session1', operation: 'fill', ref: 'e1', text: b64('x') });
  assert.strictEqual(s.closed, false);
  assert.match(s.results[0].value, /read-only/);
  s.bridge.stop();

  s = setup(); s.clickStatus = 'covered'; await start(s);
  await sendAction(s, { type: 'request', id: 'cv1', sessionId: 'session1', operation: 'click', ref: 'e1' });
  assert.strictEqual(s.closed, false);
  assert.match(s.results[0].value, /not applied.*covers/);
  s.bridge.stop();

  s = setup(); await start(s);
  await sendAction(s, { type: 'request', id: 'tx1', sessionId: 'session1', operation: 'text', offset: 0, limit: 100 });
  assert.deepStrictEqual(JSON.parse(s.results[0].value), { text: 'body', total: 4, offset: 0, truncated: false });
  s.textResult = JSON.stringify(JSON.stringify({ text: 'quoted', total: 6, offset: 0, truncated: true }));
  await sendAction(s, { type: 'request', id: 'tx2', sessionId: 'session1', operation: 'text', offset: 0, limit: 100 });
  const quoted = JSON.parse(s.results[1].value);
  assert.strictEqual(quoted.text, 'quoted');
  assert.strictEqual(quoted.truncated, true, 'a JSON-encoded ArkWeb result is unwrapped');
  s.bridge.stop();

  s = setup(); s.snapshot = async () => JSON.stringify({ items: [{ type: 'text', text: 'partial' }], truncated: true });
  await start(s); await request(s, 'tr1');
  assert.strictEqual(JSON.parse(s.results[0].value).truncated, true, 'page-level truncation survives normalization');
  s.bridge.stop();

  s = setup(); await start(s);
  await sendAction(s, { type: 'request', id: 'p1', sessionId: 'session1', operation: 'press', key: 'Enter' });
  assert.deepStrictEqual(s.presses, ['Enter']);
  await sendAction(s, { type: 'request', id: 's1', sessionId: 'session1', operation: 'select', ref: 'e4', text: b64('cn') });
  assert.strictEqual(s.selects[0].ref, 'e4');
  await sendAction(s, { type: 'request', id: 'n2', sessionId: 'session1', operation: 'navigate', action: 'back' });
  assert.deepStrictEqual(s.navigations, ['back']);
  assert.match(s.results[s.results.length - 1].value, /fresh snapshot/);
  // 历史导航打开了 rebind 门：确认按钮现在能恢复绑定，而不是永远失败。
  s.rebindReady = true;
  assert.strictEqual(s.bridge.confirmCurrentPage(), true, 'history navigation can be rebound');
  s.bridge.stop();

  s = setup(); await start(s);
  s.bridge.control.navigate = () => { throw Error('Navigation unavailable'); };
  await sendAction(s, { type: 'request', id: 'nh1', sessionId: 'session1', operation: 'navigate', action: 'back' });
  assert.strictEqual(s.closed, false, 'no history is a page state, not a transport failure');
  assert.strictEqual(s.results[0].ok, true);
  assert.match(s.results[0].value, /no history entry/);
  s.bridge.stop();

  // --- 自动预设：导航结束自动重绑，无需用户点按钮 ------------------------------
  s = setup(); s.automatic = true; await start(s);
  await request(s, 'au1', 'open', 'session1', 'https://auto.test/');
  assert.strictEqual(s.opens.length, 1);
  assert.strictEqual(s.requests.length, 0, 'automatic preset skips the native dialog');
  s.rebindReady = true;
  for (let i = 0; i < 40; i++) { await new Promise(resolve => setTimeout(resolve, 20)); await tick(); }
  await request(s, 'au2');
  assert.strictEqual(s.results[s.results.length - 1].ok, true, 'auto-confirmed navigation allows the next action');
  s.bridge.stop();

  // --- 自动确认超时后继续重试：慢页面在失败通知之后加载完仍能恢复 -------------------
  // The production deadline is 20s/1s; shrink them so the test stays fast. Only
  // the compiler enforces readonly, so the override is a deliberate test seam.
  const savedTimeout = BrowserBridge.AUTO_CONFIRM_TIMEOUT_MS;
  const savedRetry = BrowserBridge.AUTO_CONFIRM_RETRY_MS;
  try {
    BrowserBridge.AUTO_CONFIRM_TIMEOUT_MS = 40;
    BrowserBridge.AUTO_CONFIRM_RETRY_MS = 20;
    s = setup(); s.automatic = true; await start(s);
    await request(s, 'sl1', 'open', 'session1', 'https://slow.test/');
    // The fast pace is one tick every 250ms, so the notice lands on the first tick.
    await new Promise(resolve => setTimeout(resolve, 350));
    assert.strictEqual(s.confirmFailures, 1, 'a page that is not ready yet is reported once, not repeatedly');
    await request(s, 'sl2');
    assert.strictEqual(s.results[s.results.length - 1].ok, false, 'an unconfirmed page is still refused');
    s.rebindReady = true;
    await new Promise(resolve => setTimeout(resolve, 120));
    await request(s, 'sl3');
    assert.strictEqual(s.results[s.results.length - 1].ok, true, 'the late retry rebinds a slow page instead of staying fused');
    assert.strictEqual(s.confirmed, 1, 'the host is told once when the page finally confirms');
    assert.strictEqual(s.confirmFailures, 1);
    s.bridge.stop();

    // The retry is slow after the notice; a request arriving between ticks must
    // check once itself instead of reporting a denial.
    BrowserBridge.AUTO_CONFIRM_TIMEOUT_MS = 20;
    BrowserBridge.AUTO_CONFIRM_RETRY_MS = 1000000;
    s = setup(); s.automatic = true; await start(s);
    await request(s, 'lz1', 'open', 'session1', 'https://late.test/');
    await new Promise(resolve => setTimeout(resolve, 60));
    s.rebindReady = true;
    await request(s, 'lz2');
    assert.strictEqual(s.results[s.results.length - 1].ok, true, 'a request confirms a finished page without waiting for the retry');
    assert.strictEqual(s.confirmed, 1);
    s.bridge.stop();

    s = setup(); s.automatic = true; await start(s);
    await request(s, 'waitOpen', 'open', 'session1', 'https://slow.test/');
    s.send({ type: 'request', id: 'waitReady', sessionId: 'session1', operation: 'wait', mode: 'dom_idle', text: '', timeoutMs: 2000 });
    await tick();
    assert.strictEqual(s.results.length, 1, 'wait must not be denied immediately during an automatic navigation');
    s.rebindReady = true;
    for (let i = 0; i < 50 && s.results.length < 2; i++) await new Promise(resolve => setTimeout(resolve, 20));
    assert.strictEqual(s.results[1]?.ok, true);
    assert.ok(s.waitBudget >= 200 && s.waitBudget < 2000, 'navigation and DOM probe share the timeout');
    assert.strictEqual(s.policyChecks, 4, 'policy must still be checked twice per request');
    s.bridge.stop();

    // wait 超时释放卡住的自动确认，不把页面标成已确认；后续请求重新过策略检查。
    s = setup(); s.automatic = true; await start(s);
    await request(s, 'to1', 'open', 'session1', 'https://slow-timeout.test/');
    s.send({ type: 'request', id: 'to2', sessionId: 'session1', operation: 'wait', mode: 'dom_idle', text: '', timeoutMs: 200 });
    await new Promise(resolve => setTimeout(resolve, 300));
    const timeoutResult = s.results.find(result => result.id === 'to2');
    assert.ok(timeoutResult && timeoutResult.ok, 'a pending-navigation wait reports a normal timeout result');
    assert.match(timeoutResult.value, /still unconfirmed/);
    assert.strictEqual(s.waitBudget, undefined, 'DOM wait is not run against an unconfirmed page');
    await request(s, 'to3');
    assert.strictEqual(s.results.at(-1).ok, true, 'a fresh observe can re-check the page after timeout');
    assert.strictEqual(s.confirmed, undefined, 'timeout is not treated as page confirmation');
    s.bridge.stop();

    // 顶层导航变成附件下载时没有新页面的 onPageEnd；下载开始就释放挂起状态。
    s = setup(); s.automatic = true; await start(s);
    await request(s, 'dl1', 'open', 'session1', 'https://download.test/attachment');
    assert.strictEqual(s.results.at(-1).ok, true);
    s.bridge.onDownloadStarted();
    await request(s, 'dl2', 'downloads');
    assert.strictEqual(s.results.at(-1).ok, true, 'downloads available after an attachment navigation starts');
    assert.strictEqual(s.downloadsCalls, 1);
    assert.strictEqual(s.confirmed, undefined, 'download release does not claim the old page was confirmed');
    s.bridge.stop();

    // Manual presets keep the status-quo behaviour: the human button confirms,
    // and a pending navigation is never confirmed by a request.
    BrowserBridge.AUTO_CONFIRM_TIMEOUT_MS = 20;
    BrowserBridge.AUTO_CONFIRM_RETRY_MS = 1000000;
    s = setup(async () => true); s.automatic = false; await start(s);
    await request(s, 'mn1', 'open', 'session1', 'https://manual.test/');
    await new Promise(resolve => setTimeout(resolve, 60));
    s.rebindReady = true;
    await request(s, 'mn2');
    assert.strictEqual(s.results[s.results.length - 1].ok, false, 'manual presets still require the confirm button');
    assert.strictEqual(s.bridge.confirmCurrentPage(), true);
    await request(s, 'mn3');
    assert.strictEqual(s.results[s.results.length - 1].ok, true);
    s.bridge.stop();
  } finally {
    BrowserBridge.AUTO_CONFIRM_TIMEOUT_MS = savedTimeout;
    BrowserBridge.AUTO_CONFIRM_RETRY_MS = savedRetry;
  }

  // --- 卡住的导航可被新的 open 取代，桥不会永久锁死 ------------------------------
  s = setup(); await start(s);
  await request(s, 'st1', 'open', 'session1', 'https://first.test/');
  await request(s, 'st2', 'open', 'session1', 'https://second.test/');
  assert.strictEqual(s.opens.length, 2, 'a fresh open supersedes a navigation that never finished');
  assert.match(s.results[1].value, /submitted/i);
  s.bridge.stop();

  for (const frame of [
    { type: 'request', id: 'x1', sessionId: 'session1', operation: 'press', key: 'F12' },
    { type: 'request', id: 'x2', sessionId: 'session1', operation: 'fill', ref: 'e80', text: b64('x') },
    { type: 'request', id: 'x3', sessionId: 'session1', operation: 'fill', ref: 'e1', text: '";alert(1)//' },
    { type: 'request', id: 'x4', sessionId: 'session1', operation: 'navigate', action: 'eval' },
    { type: 'request', id: 'x5', sessionId: 'session1', operation: 'fill', ref: 'e1', text: b64('x'), extra: 1 }
  ]) {
    s = setup(); await start(s); await sendAction(s, frame);
    assert.strictEqual(s.closed, true, 'invalid frame must close the relay');
    assert.strictEqual(s.requests.length, 0, 'no authorization for invalid frames');
    s.bridge.stop();
  }

  console.log('BrowserBridge host simulation passed');
})().catch(error => { console.error(error); process.exitCode = 1; });

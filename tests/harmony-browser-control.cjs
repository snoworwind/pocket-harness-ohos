'use strict';
// BrowserControl logic simulation; not an ArkUI or ArkWeb integration test.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('typescript');
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/pages/Browser.ets'), 'utf8');
const begin = source.indexOf('export interface BrowserObservation');
const end = source.indexOf('// 独立 Web 实例');
assert.ok(begin >= 0 && end > begin);
const js = ts.transpileModule(source.slice(begin, end), { compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS } }).outputText;
const sandbox = { exports: {}, setTimeout, clearTimeout, Date, BROWSER_ALLOWED_WAIT_MODES: ['dom_idle', 'text', 'url'], BROWSER_WAIT_PROBE_SCRIPT_TEMPLATE: 'probe(__PH_WAIT_MODE__,__PH_TEXT__)', BROWSER_WAIT_MODE_PLACEHOLDER: '__PH_WAIT_MODE__', BROWSER_TEXT_PLACEHOLDER: '__PH_TEXT__' }; vm.runInNewContext(js, sandbox);
const { BrowserControl } = sandbox.exports;
test('control requires visible attached browser and matching generation', () => {
  const c = new BrowserControl(); let shown = true, opened = 0;
  c.attach(() => shown, () => { opened++; return true; }, () => ({ generation: 0, title: 'title', url: 'https://example.test/' }));
  assert.equal(c.currentGeneration(), null); c.setVisible(true);
  const first = c.currentGeneration(); assert.notEqual(first, null);
  assert.equal(c.open(first, 'https://example.test/'), true); assert.equal(opened, 1);
  assert.equal(c.observe(first).generation, first);
  c.navigationChanged(); assert.equal(c.open(first, 'https://example.test/'), false); assert.equal(c.observe(first), null);
  const second = c.currentGeneration(); c.setVisible(false); assert.equal(c.currentGeneration(), null);
  c.setVisible(true); assert.notEqual(c.currentGeneration(), second);
  shown = false; assert.equal(c.currentGeneration(), null);
  c.detach(); shown = true; assert.equal(c.currentGeneration(), null);
});
test('native scroll has fixed offsets and rejects stale or invalid input', async () => {
  const c = new BrowserControl(), offsets = [];
  c.attach(() => true, () => true, () => ({ generation: 0, title: 't', url: 'https://test/' }), async () => '', n => offsets.push(n));
  c.setVisible(true); const generation = c.currentGeneration();
  await c.scroll(generation, 'up'); await c.scroll(generation, 'down');
  assert.deepEqual(offsets, [-400, 400]);
  assert.throws(() => c.scroll(generation, 'left'));
  c.pageBegin('https://new.test/'); assert.throws(() => c.scroll(generation, 'up'));
  assert.deepEqual(offsets, [-400, 400]);
});
test('snapshot fails if browser generation changes while pending', async () => {
  const c = new BrowserControl(); let resolve;
  c.attach(() => true, () => true, () => ({ generation: 0, title: 'title', url: 'https://example.test/' }),
    () => new Promise(r => { resolve = r; }));
  c.setVisible(true); const generation = c.currentGeneration();
  const pending = c.snapshot(generation); c.navigationChanged(); resolve('data');
  await assert.rejects(pending, /binding changed/);
});
test('manual rebind requires matching begin, end, visible URL and a fresh generation', () => {
  const c = new BrowserControl(); let visible = true, current = 'https://first.test/';
  c.attach(() => visible, () => true, () => ({ generation: 0, title: 'title', url: current }));
  c.setVisible(true); const generation = c.currentGeneration();
  assert.equal(c.armRebind(generation), true);
  assert.equal(c.rebindPage(), null);
  c.pageEnd(current); assert.equal(c.rebindPage(), null);
  c.pageBegin('https://next.test/'); c.pageEnd('https://old.test/');
  current = 'https://next.test/'; assert.equal(c.rebindPage(), null);
  c.pageEnd(current); assert.equal(c.rebindPage().url, current);
  visible = false; assert.equal(c.rebindPage(), null);
  visible = true; c.consumeRebind(); assert.equal(c.rebindPage(), null);
});

test('navigation during observation invalidates result', () => {
  const c = new BrowserControl();
  c.attach(() => true, () => true, () => { c.navigationChanged(); return { generation: 0, title: 'old', url: 'https://example.test/' }; });
  c.setVisible(true); const epoch = c.currentGeneration();
  assert.equal(c.observe(epoch), null);
});

test('address bar completes a missing scheme and rejects explicit non-HTTP schemes', () => {
  const { normalizeBrowserAddress } = sandbox.exports;
  assert.equal(normalizeBrowserAddress('example.com'), 'https://example.com');
  assert.equal(normalizeBrowserAddress('  example.com/a?b=1  '), 'https://example.com/a?b=1');
  assert.equal(normalizeBrowserAddress('http://example.com'), 'http://example.com');
  assert.equal(normalizeBrowserAddress('HTTPS://example.com'), 'HTTPS://example.com');
  assert.equal(normalizeBrowserAddress('https:example.com'), 'https://example.com');
  assert.equal(normalizeBrowserAddress('https:/example.com'), 'https://example.com');
  assert.equal(normalizeBrowserAddress('localhost:3000'), 'https://localhost:3000');
  for (const raw of ['', '   ', 'file:///etc/passwd', 'javascript:alert(1)', 'data:text/html,x', 'about:blank']) {
    assert.equal(normalizeBrowserAddress(raw), '', raw);
  }
});

test('scroll rejects when browser generation changes during async scrollPage', async () => {
  const c = new BrowserControl();
  let resolveScroll;
  c.attach(
    () => true,
    () => true,
    () => ({ generation: 0, title: 't', url: 'https://test/' }),
    async () => '',
    () => new Promise(r => { resolveScroll = r; })
  );
  c.setVisible(true);
  const generation = c.currentGeneration();
  const pending = c.scroll(generation, 'down');
  c.navigationChanged();
  resolveScroll();
  await assert.rejects(pending, /binding changed/);
});

test('upload rejects sensitive paths and waitFor enforces deadline on hanging probe', async () => {
  const c = new BrowserControl();
  c.attach(
    () => true,
    () => true,
    () => ({ generation: 0, title: 't', url: 'https://test/' }),
    undefined, undefined, undefined, undefined, undefined, undefined, undefined,
    undefined, undefined, undefined, undefined, undefined, undefined, undefined,
    () => new Promise(() => {})
  );
  c.setVisible(true);
  const generation = c.currentGeneration();
  await assert.rejects(() => c.upload(generation, 'e1', ['/tmp/.ssh/id_rsa']), /Invalid upload path/);
  const result = await c.waitFor(generation, 'dom_idle', '', 200);
  assert.equal(result, 'timeout');
});

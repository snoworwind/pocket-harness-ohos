// Full protocol simulation on Node: real relay, provider, client and transpiled
// native bridge. The BrowserControl and native approval UI are fakes, not ArkWeb.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { spawn } from 'node:child_process';
import { createRequire } from 'node:module';
const require = createRequire(import.meta.url);
const ts = require(process.env.TYPESCRIPT_PATH || 'typescript');
import { registerRelayTools } from './index.js';
import { createCredentialProvider } from './credential-provider.js';

function load(file, modules) {
  const source = fs.readFileSync(file, 'utf8');
  const js = ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS } }).outputText;
  const module = { exports: {} };
  // The bridge arms a retry timer and reports host notices, so the sandbox needs
  // the same globals the ArkTS runtime provides.
  vm.runInNewContext(js, { module, exports: module.exports, setTimeout, clearTimeout, setInterval, clearInterval,
    URL, console,
    require(name) { if (!(name in modules)) throw Error('Unexpected import'); return modules[name]; } });
  return module.exports;
}
const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const relayPath = path.join(repoRoot, 'plugins/dsh-harmony-browser/relay.cjs');
const browserScripts = load(path.join(repoRoot, 'entry/src/main/ets/pages/BrowserObserveScript.ets'), {});
const { BrowserRelay } = load(path.join(repoRoot, 'entry/src/main/ets/platform/BrowserRelay.ets'), { '@kit.ArkTS': { url: { URL } }, '../pages/BrowserObserveScript': browserScripts });
const { BrowserBridge } = load(path.join(repoRoot, 'entry/src/main/ets/platform/BrowserBridge.ets'), { './BrowserRelay': { BrowserRelay }, '../pages/BrowserObserveScript': browserScripts });
const browserSource = fs.readFileSync(path.join(repoRoot, 'entry/src/main/ets/pages/Browser.ets'), 'utf8');
const controlSource = browserSource.slice(browserSource.indexOf('export interface BrowserObservation'), browserSource.indexOf('// 独立 Web 实例'));
const controlJs = ts.transpileModule(controlSource, { compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS } }).outputText;
const controlModule = { exports: {} }; vm.runInNewContext(controlJs, { module: controlModule, exports: controlModule.exports, BROWSER_ALLOWED_KEYS: browserScripts.BROWSER_ALLOWED_KEYS });
const { BrowserControl } = controlModule.exports;

// 凭据发布依赖 POSIX 语义（O_NOFOLLOW/O_EXCL、getuid、目录 0700）：Windows 上 relay
// 会直接 publication unavailable，这些端到端用例只能等在 Linux CI/真机。
const posixOnly = process.platform === 'win32' ? 'relay publication requires POSIX semantics' : false;

test('real relay dispatches scroll under the auto preset and preserves direction', { skip: posixOnly }, async t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'browser-native-flow-'));
  const home = path.join(root, 'harness-home'); fs.mkdirSync(home, { mode: 0o700 });
  const prior = process.env.DSH_HOME; process.env.DSH_HOME = home;
  const agent = { id: 'session-native-test', session: { id: 'session-native-test' } };
  const definitions = [], actions = [], notices = [];
  const ctx = { agents: { get: id => id === agent.id ? agent : undefined },
    get: name => name === 'permissionPresets' ? { current: () => 'auto' } : undefined,
    tools: { register: d => definitions.push(d) } };
  const capability = createCredentialProvider(ctx);
  registerRelayTools(ctx, d => d, undefined, capability);
  let processHandle, readyResolve; const ready = new Promise(resolve => { readyResolve = resolve; });
  const runtime = { startBrowserRelay(output, exit) {
    const child = spawn(process.execPath, ['--jitless', relayPath, '--publish-ready'],
      { env: { ...process.env, DSH_HOME: home }, stdio: ['pipe', 'pipe', 'pipe'] });
    processHandle = child; child.stderr.resume(); child.stdout.setEncoding('utf8'); child.stdout.on('data', output);
    child.stdin.on('error', () => {}); child.on('exit', code => exit(code ?? -1));
    return { write: text => new Promise((resolve, reject) => child.stdin.write(text, error => error ? reject(error) : resolve())), close: () => child.kill() };
  } };
  const control = { currentGeneration: () => 1, consumeRebind() {},
    observe: generation => ({ generation, title: 'Page', url: 'https://example.test/' }),
    scroll(generation, direction) { actions.push({ generation, direction }); } };
  const bridge = new BrowserBridge(runtime, control, { visibleSessionId: () => agent.id,
    authorize: async () => { throw Error('the auto preset must not open the dialog'); },
    automaticApproved: details => { notices.push(details); },
    deliverReady: async () => { readyResolve(); } });
  t.after(() => { try { bridge.stop(); } finally { processHandle?.kill(); if (prior === undefined) delete process.env.DSH_HOME; else process.env.DSH_HOME = prior; fs.rmSync(root, { recursive: true, force: true }); } });
  bridge.start(); await ready;
  const tool = definitions.find(def => def.name === 'browser_scroll'); assert.ok(tool);
  const signal = new AbortController().signal;
  assert.match(await tool.execute({ direction: 'up' }, { agent, signal }), /submitted/i);
  const result = await tool.execute({ direction: 'down' }, { agent, signal });
  assert.match(result, /submitted/i);
  assert.deepEqual(actions, [{ generation: 1, direction: 'up' }, { generation: 1, direction: 'down' }]);
  assert.equal(notices.length, 2); assert.equal(notices[1].direction, 'down');
  assert.equal(notices[1].sessionId, agent.id);
});

test('real relay requires visible-page confirmation between open and observe', { skip: posixOnly }, async t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'browser-open-flow-'));
  const home = path.join(root, 'harness-home'); fs.mkdirSync(home, { mode: 0o700 });
  const prior = process.env.DSH_HOME; process.env.DSH_HOME = home;
  const agent = { id: 'session-open-test', session: { id: 'session-open-test' } }, definitions = [];
  let confirmed = 0;
  const ctx = { agents: { get: id => id === agent.id ? agent : undefined },
    get: name => name === 'permissionPresets' ? { current: () => 'auto' } : undefined,
    tools: { register: d => definitions.push(d) } };
  registerRelayTools(ctx, d => d, undefined, createCredentialProvider(ctx));
  let child, readyResolve; const ready = new Promise(resolve => { readyResolve = resolve; });
  const runtime = { startBrowserRelay(output, exit) {
    child = spawn(process.execPath, ['--jitless', relayPath, '--publish-ready'],
      { env: { ...process.env, DSH_HOME: home }, stdio: ['pipe', 'pipe', 'pipe'] });
    child.stderr.resume(); child.stdout.setEncoding('utf8'); child.stdout.on('data', output);
    child.stdin.on('error', () => {}); child.on('exit', code => exit(code ?? -1));
    return { write: text => new Promise((resolve, reject) => child.stdin.write(text, error => error ? reject(error) : resolve())), close: () => child.kill() };
  } };
  let currentUrl = 'about:blank', title = '';
  const control = new BrowserControl();
  control.attach(() => true, target => { control.navigationChanged(); currentUrl = target; title = 'Example'; return true; },
    () => ({ generation: 0, title, url: currentUrl }),
    async () => JSON.stringify({ items: [{ type: 'text', text: 'Visible example' }] }));
  control.setVisible(true);
  const bridge = new BrowserBridge(runtime, control, { visibleSessionId: () => agent.id,
    authorize: async () => { throw Error('the auto preset must not open the dialog'); },
    automaticConfirmed: () => { confirmed++; },
    deliverReady: async () => { readyResolve(); } });
  t.after(() => { try { bridge.stop(); } finally { child?.kill(); if (prior === undefined) delete process.env.DSH_HOME; else process.env.DSH_HOME = prior; fs.rmSync(root, { recursive: true, force: true }); } });
  bridge.start(); await ready;
  const signal = new AbortController().signal;
  const open = definitions.find(d => d.name === 'browser_open'), observe = definitions.find(d => d.name === 'browser_observe');
  const opened = await open.execute({ url: 'https://example.test/' }, { agent, signal });
  assert.match(opened, /submitted/i);
  // The page has not reported its end yet, so every later request is refused.
  await assert.rejects(observe.execute({}, { agent, signal }), /Native browser refused/);
  assert.equal(confirmed, 0); assert.equal(bridge.confirmCurrentPage(), false);
  control.pageBegin(currentUrl); control.pageEnd(currentUrl);
  // The auto preset rebinds without the native button once the page finishes.
  await new Promise(resolve => setTimeout(resolve, 400));
  assert.equal(confirmed, 1);
  const observed = await observe.execute({}, { agent, signal });
  assert.match(observed, /Visible example/);
});

test('only Auto or full access reaches the relay; stricter presets are refused early', { skip: posixOnly }, async t => {
  for (const [preset, allowed] of [['auto', true], ['danger-full-access', true], ['workspace-write', false], ['read-only', false]]) {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'browser-mode-'));
    const home = path.join(root, 'harness-home'); fs.mkdirSync(home, { mode: 0o700 });
    const prior = process.env.DSH_HOME; process.env.DSH_HOME = home;
    const agent = { id: 'session-mode-test', session: { id: 'session-mode-test' } };
    const definitions = [], dialogs = [], automaticNotices = [];
    const ctx = {
      agents: { get: id => id === agent.id ? agent : undefined },
      get: name => name === 'permissionPresets' ? { current: () => preset } : undefined,
      tools: { register: d => definitions.push(d) }
    };
    registerRelayTools(ctx, d => d, undefined, createCredentialProvider(ctx));
    let child, readyResolve; const ready = new Promise(resolve => { readyResolve = resolve; });
    const runtime = { startBrowserRelay(output, exit) {
      child = spawn(process.execPath, ['--jitless', relayPath, '--publish-ready'],
        { env: { ...process.env, DSH_HOME: home }, stdio: ['pipe', 'pipe', 'pipe'] });
      child.stderr.resume(); child.stdout.setEncoding('utf8'); child.stdout.on('data', output);
      child.stdin.on('error', () => {}); child.on('exit', code => exit(code ?? -1));
      return { write: text => new Promise((resolve, reject) => child.stdin.write(text, error => error ? reject(error) : resolve())), close: () => child.kill() };
    } };
    const scrolls = [];
    const control = { currentGeneration: () => 1, consumeRebind() {},
      observe: generation => ({ generation, title: 'Page', url: 'https://example.test/' }),
      scroll(generation, direction) { scrolls.push(direction); } };
    const bridge = new BrowserBridge(runtime, control, {
      visibleSessionId: () => agent.id,
      authorize: async details => { dialogs.push(details); return true; },
      automaticApproved: details => { automaticNotices.push(details); },
      deliverReady: async () => { readyResolve(); } });
    try {
      bridge.start();
      const tool = definitions.find(d => d.name === 'browser_scroll');
      const signal = new AbortController().signal;
      if (!allowed) {
        // Refused before a credential is fetched and before any frame reaches
        // the relay: no dialog, no notice, no scroll.
        await assert.rejects(tool.execute({ direction: 'down' }, { agent, signal }), /auto or danger-full-access/);
        assert.equal(dialogs.length, 0, preset + ' never asks the dialog');
        assert.equal(automaticNotices.length, 0, preset + ' never reaches the bridge');
        assert.deepEqual(scrolls, [], preset);
        continue;
      }
      await ready;
      const result = await tool.execute({ direction: 'down' }, { agent, signal });
      assert.match(result, /submitted/i);
      assert.equal(dialogs.length, 0, preset + ' skips the native dialog');
      assert.equal(automaticNotices.length, 1, preset + ' notifies the host once');
      assert.deepEqual(scrolls, ['down'], preset);
    } finally {
      bridge.stop(); child?.kill();
      if (prior === undefined) delete process.env.DSH_HOME; else process.env.DSH_HOME = prior;
      fs.rmSync(root, { recursive: true, force: true });
    }
  }
});

test('real relay carries fill/press/select/navigate without leaking text to host notices', { skip: posixOnly }, async t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'browser-actions-flow-'));
  const home = path.join(root, 'harness-home'); fs.mkdirSync(home, { mode: 0o700 });
  const prior = process.env.DSH_HOME; process.env.DSH_HOME = home;
  const agent = { id: 'session-actions-test', session: { id: 'session-actions-test' } };
  const definitions = [], actions = [], notices = [];
  const ctx = { agents: { get: id => id === agent.id ? agent : undefined },
    get: name => name === 'permissionPresets' ? { current: () => 'auto' } : undefined,
    tools: { register: d => definitions.push(d) } };
  registerRelayTools(ctx, d => d, undefined, createCredentialProvider(ctx));
  let child, readyResolve; const ready = new Promise(resolve => { readyResolve = resolve; });
  const runtime = { startBrowserRelay(output, exit) {
    child = spawn(process.execPath, ['--jitless', relayPath, '--publish-ready'],
      { env: { ...process.env, DSH_HOME: home }, stdio: ['pipe', 'pipe', 'pipe'] });
    child.stderr.resume(); child.stdout.setEncoding('utf8'); child.stdout.on('data', output);
    child.stdin.on('error', () => {}); child.on('exit', code => exit(code ?? -1));
    return { write: text => new Promise((resolve, reject) => child.stdin.write(text, error => error ? reject(error) : resolve())), close: () => child.kill() };
  } };
  const control = { currentGeneration: () => 1, consumeRebind() {}, armRebind: () => true,
    rebindPage: () => ({ generation: 1, title: 'Page', url: 'https://example.test/' }),
    observe: generation => ({ generation, title: 'Page', url: 'https://example.test/' }),
    async input(generation, ref, text, mode) { actions.push(['input', ref, Buffer.from(text, 'base64').toString('utf8'), mode]); return mode === 'fill' ? 'filled' : 'typed'; },
    async press(generation, key) { actions.push(['press', key]); return 'pressed'; },
    async select(generation, ref, text) { actions.push(['select', ref, Buffer.from(text, 'base64').toString('utf8')]); return 'selected'; },
    async hover(generation, ref) { actions.push(['hover', ref]); return 'hovered'; },
    async click(generation, ref) { actions.push(['click', ref]); return 'covered'; },
    async text(generation, offset, limit) { actions.push(['text', offset, limit]); return JSON.stringify({ text: 'readable body', total: 13, offset, truncated: false }); },
    navigate(generation, action) { actions.push(['navigate', action]); } };
  const bridge = new BrowserBridge(runtime, control, { visibleSessionId: () => agent.id,
    authorize: async () => { throw Error('the auto preset must not open the dialog'); },
    automaticApproved: details => { notices.push(details); },
    deliverReady: async () => { readyResolve(); } });
  t.after(() => { try { bridge.stop(); } finally { child?.kill(); if (prior === undefined) delete process.env.DSH_HOME; else process.env.DSH_HOME = prior; fs.rmSync(root, { recursive: true, force: true }); } });
  bridge.start(); await ready;
  const signal = new AbortController().signal;
  const call = (name, args) => definitions.find(def => def.name === name).execute(args, { agent, signal });

  const filled = await call('browser_fill', { ref: 'e1', text: 'sensitive-value' });
  assert.match(filled, /Field filled/);
  assert.equal(JSON.stringify(notices).includes('sensitive-value'), false, 'host notice must not contain text');
  assert.equal(notices[0].textLength, Buffer.byteLength('sensitive-value', 'utf8'));
  assert.equal(notices[0].ref, 'e1');

  assert.match(await call('browser_type', { ref: 'e1', text: ' tail' }), /Text appended/);
  assert.match(await call('browser_press', { key: 'Enter' }), /Key events dispatched/);
  assert.match(await call('browser_select', { ref: 'e2', value: 'cn' }), /Option selected/);
  assert.match(await call('browser_hover', { ref: 'e3' }), /Hover dispatched/);
  const refused = await call('browser_click', { ref: 'e4' });
  assert.match(refused, /not applied: another element covers it/);
  assert.match(refused, /Native approval is not verified/);
  const body = await call('browser_text', { offset: 0, limit: 100 });
  assert.match(body, /UNTRUSTED browser result/);
  assert.match(body, /readable body/);
  assert.equal(JSON.stringify(notices).includes('readable body'), false, 'host notice must not contain page text');
  assert.match(await call('browser_navigate', { action: 'back' }), /fresh snapshot/);

  assert.deepEqual(actions, [
    ['input', 'e1', 'sensitive-value', 'fill'],
    ['input', 'e1', ' tail', 'type'],
    ['press', 'Enter'],
    ['select', 'e2', 'cn'],
    ['hover', 'e3'],
    ['click', 'e4'],
    ['text', 0, 100],
    ['navigate', 'back']
  ]);
  assert.equal(notices.length, 8, 'every action is announced to the host once');

  // Invalid arguments are refused before any relay request is made.
  await assert.rejects(call('browser_press', { key: 'F12' }), /no automatic retry|Unsupported key/);
  await assert.rejects(call('browser_fill', { ref: 'e1', text: 'x'.repeat(600) }), /no automatic retry|too long/);
  await assert.rejects(call('browser_navigate', { action: 'eval' }), /no automatic retry|back, forward/);
});

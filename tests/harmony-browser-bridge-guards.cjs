'use strict';
// Approval-time races on the native side.
//
// BrowserBridge must re-validate the session, page and binding generation
// *after* the user approves, because the approval dialog can stay open while
// the world moves underneath it. These tests drive the real relay and the
// transpiled ArkTS bridge, and change the world from inside authorize().
//
// 工具层现在只允许 auto / danger-full-access，这两种预设都走自动放行，不会弹原生
// 对话框；因此这里绕开插件，用 client-relay 直接说中继协议，专门守住仍然保留的
// 手动确认路径（纵深防御，预设放宽时才会被用到）。
// POSIX-only（relay 凭据发布：O_NOFOLLOW/fsync/0600/getuid）：Windows 上整组跳过。
const test = require('./posix-only.cjs');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const vm = require('node:vm');
const { spawn } = require('node:child_process');
const ts = require('typescript');

const root = path.join(__dirname, '..');
const at = relative => path.join(root, relative);

function load(file, modules) {
  const source = fs.readFileSync(file, 'utf8');
  const js = ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const module = { exports: {} };
  vm.runInNewContext(js, {
    module, exports: module.exports, setTimeout, clearTimeout, setInterval, clearInterval,
    require(name) {
      if (!(name in modules)) throw new Error('Unexpected import ' + name);
      return modules[name];
    }
  });
  return module.exports;
}

const browserScripts = load(at('entry/src/main/ets/pages/BrowserObserveScript.ets'), {});
const { BrowserRelay } = load(at('entry/src/main/ets/platform/BrowserRelay.ets'), {
  '@kit.ArkTS': { url: { URL } }, '../pages/BrowserObserveScript': browserScripts
});
const { BrowserBridge } = load(at('entry/src/main/ets/platform/BrowserBridge.ets'), {
  './BrowserRelay': { BrowserRelay }, '../pages/BrowserObserveScript': browserScripts
});

async function harness(t, options = {}) {
  const { connectRelay } = await import(pathToFileURL(path.join(root, 'plugins/dsh-harmony-browser/client-relay.js')).href);

  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'browser-bridge-guard-'));
  const home = path.join(dir, 'home');
  fs.mkdirSync(home, { mode: 0o700 });
  const prior = process.env.DSH_HOME;
  process.env.DSH_HOME = home;

  const sessionId = 'session-guard-test';
  const actions = [];
  const approvals = [];

  const state = {
    session: sessionId,
    title: 'Page',
    url: 'https://example.test/',
    generation: 1
  };

  let processHandle;
  let readyResolve;
  const ready = new Promise(resolve => { readyResolve = resolve; });
  const runtime = {
    startBrowserRelay(output, exit) {
      const child = spawn(process.execPath, ['--jitless', path.resolve(root, 'plugins/dsh-harmony-browser/relay.cjs'), '--publish-ready'],
        { env: { ...process.env, DSH_HOME: home }, stdio: ['pipe', 'pipe', 'pipe'] });
      processHandle = child;
      child.stderr.resume();
      child.stdout.setEncoding('utf8');
      child.stdout.on('data', output);
      child.stdin.on('error', () => {});
      child.on('exit', code => exit(code ?? -1));
      return {
        write: text => new Promise((resolve, reject) => child.stdin.write(text, error => (error ? reject(error) : resolve()))),
        close: () => child.kill()
      };
    }
  };

  const control = {
    currentGeneration: () => state.generation,
    consumeRebind() {},
    observe: () => ({ generation: state.generation, title: state.title, url: state.url }),
    scroll(generation, direction) { actions.push({ generation, direction }); },
    click(generation, ref) { actions.push({ generation, ref }); return 'clicked'; }
  };

  const bridge = new BrowserBridge(runtime, control, {
    visibleSessionId: () => state.session,
    authorize: async details => {
      approvals.push(details);
      if (options.duringApproval) options.duringApproval(state);
      return options.allow !== false;
    },
    deliverReady: async () => { readyResolve(); }
  });

  let client;
  t.after(() => {
    try { client?.close(); } catch {}
    try { bridge.stop(); } finally {
      processHandle?.kill();
      if (prior === undefined) delete process.env.DSH_HOME; else process.env.DSH_HOME = prior;
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  bridge.start();
  await ready;
  // The relay publishes its loopback port and one-shot credential here; the
  // plugin's credential provider is deliberately bypassed with it.
  const published = JSON.parse(fs.readFileSync(path.join(dir, 'browser-managed', 'ready.json'), 'utf8'));
  client = await connectRelay({ host: published.host, port: published.port, credential: published.credential, sessionId });
  return { state, actions, approvals, client, sessionId };
}

test('a session switch during approval cancels the action', async t => {
  const h = await harness(t, { duringApproval: state => { state.session = 'another-session'; } });
  const result = await h.client.request('scroll', { direction: 'down' });
  assert.equal(result.ok, false, 'the native side must refuse after the session changed');
  assert.equal(result.error, 'Denied');
  assert.deepEqual(h.actions, [], 'the scroll must not reach the page after the session changed');
  assert.equal(h.approvals.length, 1, 'the dialog was shown once, then invalidated');
});

test('a page change during approval cancels the action', async t => {
  const h = await harness(t, { duringApproval: state => { state.url = 'https://evil.test/'; } });
  const result = await h.client.request('scroll', { direction: 'up' });
  assert.equal(result.ok, false);
  assert.deepEqual(h.actions, [], 'a scroll approved for one page must not run on another');
});

test('a title change during approval cancels the action', async t => {
  const h = await harness(t, { duringApproval: state => { state.title = 'Totally different page'; } });
  const result = await h.client.request('click', { ref: 'e0' });
  assert.equal(result.ok, false);
  assert.deepEqual(h.actions, [], 'title is part of the approved page identity');
});

test('a rebind during approval cancels the action', async t => {
  const h = await harness(t, { duringApproval: state => { state.generation += 1; } });
  const result = await h.client.request('scroll', { direction: 'down' });
  assert.equal(result.ok, false);
  assert.deepEqual(h.actions, [], 'a new browser binding invalidates the approval');
});

test('each request needs its own approval and runs exactly once', async t => {
  const h = await harness(t);
  const down = await h.client.request('scroll', { direction: 'down' });
  const up = await h.client.request('scroll', { direction: 'up' });
  assert.deepEqual([down.ok, up.ok], [true, true]);
  assert.equal(h.approvals.length, 2, 'no approval is reused between requests');
  assert.deepEqual(h.actions.map(a => a.direction), ['down', 'up'], 'each approved request runs once');
});

test('a refused approval produces no side effect and no retry', async t => {
  const h = await harness(t, { allow: false });
  const result = await h.client.request('click', { ref: 'e1' });
  assert.equal(result.ok, false);
  assert.equal(result.error, 'Denied');
  assert.deepEqual(h.actions, []);
  assert.equal(h.approvals.length, 1);
});

test('C1: uploadPaths is forwarded into BrowserBridgeApproval', async t => {
  const h = await harness(t, { allow: false });
  const uploadRes = await h.client.request('upload', { ref: 'e1', paths: ['/tmp/demo.txt'] });
  assert.equal(uploadRes.ok, false);
  assert.equal(uploadRes.error, 'Denied');
  assert.equal(h.approvals.at(-1).operation, 'upload');
  assert.deepEqual(Array.from(h.approvals.at(-1).uploadPaths), ['/tmp/demo.txt']);
});

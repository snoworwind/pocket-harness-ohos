import { test } from 'node:test';
import assert from 'node:assert/strict';
import { apply, createBrowserCore, registerBrowserTools, validateUrl } from './index.js';
import { BrowserDecision, classifyHost, classifyOperation, detectDanger } from './policy.js';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { auditFile, encodedTextLength, recordAudit, urlAuditFields } from './audit.js';

test('plugin is inert and URL validation fails closed', () => {
  apply({ tools: { register() { throw Error('unexpected registration'); } } });
  for (const url of ['file:///tmp/x', 'javascript:alert(1)', 'http://a:b@example.com/', 'https://example.com/\n']) assert.throws(() => validateUrl(url));
  assert.equal(validateUrl('https://example.com'), 'https://example.com/');
});
test('serial execution, explicit approval and bounded queue', async () => {
  let release; const gate = new Promise(r => { release = r; }); const events = [];
  const core = createBrowserCore({ authorize: async r => { events.push('authorize ' + r.operation); return true; }, execute: async r => { events.push('execute ' + r.operation); if (r.operation === 'open') await gate; return 'ok'; } }, { maxPending: 2 });
  const a = core.request('open', { url: 'https://example.com' });
  const b = core.request('observe');
  await assert.rejects(core.request('observe'), /full/);
  release(); assert.equal(await a, 'ok'); assert.equal(await b, 'ok');
  assert.deepEqual(events, ['authorize open', 'execute open', 'authorize observe', 'execute observe']);
  core.close(); await assert.rejects(core.request('observe'), /closed/);
});
test('denial, input bounds and response bounds', async () => {
  let executed = 0;
  const denied = createBrowserCore({ authorize: async () => false, execute: async () => { executed++; } });
  await assert.rejects(denied.request('observe'), /denied/); assert.equal(executed, 0);
  await assert.rejects(denied.request('observe', { url: 'x' }), /arguments/);
  const big = createBrowserCore({ authorize: async () => true, execute: async () => 'x'.repeat(65537) });
  await assert.rejects(big.request('observe'), /oversized/);
});
test('active cancellation closes bridge, queued request never executes', async () => {
  let executed = 0;
  const core = createBrowserCore({ authorize: async () => true, execute: async () => { executed++; return new Promise(() => {}); } });
  const controller = new AbortController();
  const a = core.request('observe', {}, { signal: controller.signal });
  const b = core.request('observe'); await Promise.resolve(); controller.abort();
  await assert.rejects(a, /aborted/); await assert.rejects(b, /closed/);
  await assert.rejects(core.request('observe'), /closed/); assert.equal(executed, 1);
});
test('registration adapter registers twenty-one definitions', async () => {
  const defs = []; const session = { id: 'session-a' }; const seen = [];
  const core = createBrowserCore({ authorize: async (r, options) => { seen.push(options.agent); return true; }, execute: async (r, options) => { seen.push(options.agent); return r.operation; } });
  registerBrowserTools({ tools: { register: d => defs.push(d) }, agents: { get: id => id === session.id ? session : undefined } }, d => d, core);
  assert.deepEqual(defs.map(d => d.name), ['browser_open', 'browser_observe', 'browser_scroll', 'browser_scroll_element', 'browser_click', 'browser_dblclick', 'browser_hover', 'browser_check', 'browser_drag', 'browser_text', 'browser_fill', 'browser_type', 'browser_press', 'browser_select', 'browser_navigate', 'browser_wait', 'browser_click_at', 'browser_set_value', 'browser_upload', 'browser_screenshot', 'browser_downloads']);
  // dsh-tools 的隐式参数 schema 只接受省略 required 或 required: true；一旦写出
  // required: false，defineTool 就抛错，整批浏览器工具随之注册失败（真机事故）。
  for (const definition of defs) {
    for (const [key, parameter] of Object.entries(definition.parameters)) {
      assert.ok(parameter.required === undefined || parameter.required === true,
        `${definition.name}.${key} must omit required or set it to true`);
    }
  }
  assert.throws(() => defs[1].execute({}, { signal: new AbortController().signal }), /Session/);
  assert.throws(() => defs[1].execute({}, { agent: { id: 'session-a' } }), /live agent Session/);
  assert.equal(await defs[1].execute({}, { agent: session, signal: new AbortController().signal }), 'observe');
  assert.deepEqual(seen, [session, session]);
});

// Codex-derived invariant: a dangerous request is never silently allowed.
// Non-http(s) schemes, credentialed URLs, and unknown/prototype operations are
// hard-forbidden under every preset including danger-full-access.
test('policy: danger is never silently allowed under any preset', () => {
  for (const url of ['javascript:alert(1)', 'file:///etc/passwd', 'data:text/html,<b>x', 'http://user:pass@example.com/']) {
    for (const preset of ['', 'read-only', 'workspace-write', 'auto', 'danger-full-access', 'custom']) {
      assert.equal(classifyOperation('open', { url }, { preset }).decision, BrowserDecision.Forbid);
    }
  }
  for (const protoOp of ['toString', 'constructor', '__proto__', 'valueOf']) {
    for (const preset of ['', 'auto', 'danger-full-access']) {
      assert.equal(classifyOperation(protoOp, {}, { preset }).decision, BrowserDecision.Forbid);
    }
  }
});
test('policy: reads are allowed, mutations and external actions are prompted', () => {
  assert.equal(classifyOperation('observe', {}, {}).decision, BrowserDecision.Allow);
  assert.equal(classifyOperation('scroll', { direction: 'down' }, {}).decision, BrowserDecision.Allow);
  for (const [op, req] of [['fill', { ref: 'e1', text: 'aGk=' }], ['type', { ref: 'e1', text: 'aGk=' }], ['select', { ref: 'e1', text: 'aGk=' }], ['click', { ref: 'e1' }], ['press', { key: 'Enter' }], ['navigate', { action: 'refresh' }]]) {
    assert.equal(classifyOperation(op, req, {}).decision, BrowserDecision.Prompt);
  }
  assert.equal(classifyOperation('click', { ref: 'e1' }, { preset: 'auto' }).decision, BrowserDecision.Allow);
});
test('policy: rejections carry a concrete reason, malformed requests fail closed', () => {
  const r = classifyOperation('open', { url: 'file:///etc/passwd' }, { preset: 'auto' });
  assert.equal(r.decision, BrowserDecision.Forbid);
  assert.match(r.reason, /file:/);
  assert.match(classifyOperation('wat', {}, {}).reason, /unsupported/);
  assert.equal(detectDanger('observe', {}), null);
  assert.match(detectDanger('click', { ref: 'zz' }), /reference/);
  assert.match(detectDanger('fill', { ref: 'e1' }), /encoded text/);
  assert.match(detectDanger('press', {}), /key/);
});

test('audit trail is append-only, allowlisted and disableable', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'browser-audit-'));
  const prior = process.env.DSH_HOME; process.env.DSH_HOME = dir;
  try {
    recordAudit({ operation: 'open', decision: 'prompt', outcome: 'ok', scheme: 'https', host: 'example.test',
      url: 'https://example.test/?token=secret', text: 'secret', cookie: 'sid=1' });
    recordAudit({ operation: 'fill', decision: 'prompt', outcome: 'ok', textLength: 6 });
    const lines = fs.readFileSync(auditFile(), 'utf8').trim().split('\n').map(JSON.parse);
    assert.equal(lines.length, 2);
    const raw = JSON.stringify(lines);
    assert.equal(raw.includes('secret'), false, 'page text or URL secrets must never be logged');
    assert.equal(raw.includes('token'), false);
    assert.equal(raw.includes('cookie'), false);
    assert.equal(lines[0].host, 'example.test');
    assert.equal(lines[0].scheme, 'https');
    assert.equal(lines[1].textLength, 6);
    process.env.DSH_BROWSER_AUDIT = '0';
    recordAudit({ operation: 'observe' });
    assert.equal(fs.readFileSync(auditFile(), 'utf8').trim().split('\n').length, 2, 'DSH_BROWSER_AUDIT=0 disables writes');
    delete process.env.DSH_BROWSER_AUDIT;
  } finally {
    if (prior === undefined) delete process.env.DSH_HOME; else process.env.DSH_HOME = prior;
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('audit helpers drop identifying URL parts and never echo text', () => {
  assert.deepEqual(urlAuditFields('https://user:pw@example.test/a/b?token=1#x'), { scheme: 'https', host: 'example.test' });
  assert.deepEqual(urlAuditFields('not a url'), {});
  assert.equal(encodedTextLength(Buffer.from('secret').toString('base64')), 6);
  assert.equal(encodedTextLength(null), undefined);
});

test('policy: H1 blocks IPv6 reserved ranges, zone IDs, and IPv4 shorthand', () => {
  const blocked = [
    'http://[::]/',
    'http://[::1]/',
    'http://[::127.0.0.1]/',
    'http://[::7f00:1]/',
    'http://[::ffff:127.0.0.1]/',
    'http://[::ffff:0:0:1.2.3.4]/',
    'http://[64:ff9b::1]/',
    'http://[64:ff9b:1::127.0.0.1]/',
    'http://[64:ff9b:1::1]/',
    'http://[2001::1]/',
    'http://[2001:0::1]/',
    'http://[2002::1]/',
    'http://[fc00::1]/',
    'http://[fd12:3456::1]/',
    'http://[fe80::1]/',
    'http://[fec0::1]/',
    'http://[ff02::1]/',
    'http://[100::1]/',
    'http://[fe80::1%25eth0]/',
    'http://127.1/',
    'http://10.1/',
    'http://127.0.1/'
  ];
  for (const url of blocked) {
    assert.equal(classifyOperation('open', { url }, { preset: 'auto' }).decision, BrowserDecision.Forbid, url);
  }
  assert.equal(classifyHost('[2001:4860:4860::8888]'), 'public');
  assert.equal(classifyHost('[64:ff9b:1::127.0.0.1]'), 'invalid');
  assert.equal(classifyHost('[2001::1]'), 'invalid');
  assert.equal(classifyHost('127.1'), 'invalid');
  assert.equal(classifyHost('10.1'), 'invalid');
  assert.equal(classifyHost('[fe80::1%eth0]'), 'invalid');
  assert.equal(classifyHost('0178.0.0.1'), 'invalid');
  assert.equal(classifyHost('019.0.0.1'), 'invalid');
  assert.equal(classifyOperation('open', { url: 'http://0178.0.0.1/' }, { preset: 'auto' }).decision, BrowserDecision.Forbid);
  assert.equal(classifyOperation('open', { url: 'http://019.0.0.1/' }, { preset: 'auto' }).decision, BrowserDecision.Forbid);
});

test('policy: C1 blocks sensitive upload paths under all presets', () => {
  const sensitive = [
    '/data/user/.ssh/id_rsa',
    '/data/user/.gnupg/secring.gpg',
    '/data/user/.aws/credentials',
    '/tmp/harness-home/state.json',
    '//tmp//harness-home//note.txt',
    '/data/browser-managed/ready.json',
    '/tmp/logs/app.log',
    '/var/run/state.json',
    '/home/user/.git-credentials',
    '/home/user/.netrc',
    '/home/user/.npmrc',
    '/proc/self/environ',
    '///proc//1/cmdline'
  ];
  for (const p of sensitive) {
    for (const preset of ['', 'auto', 'danger-full-access']) {
      assert.equal(classifyOperation('upload', { ref: 'e1', paths: [p] }, { preset }).decision, BrowserDecision.Forbid, `${preset}: ${p}`);
    }
  }
  const benign = [
    '/tmp/state.json.example',
    '/tmp/my-logs/app.txt',
    '/tmp/proc/notes.txt'
  ];
  for (const p of benign) {
    assert.equal(classifyOperation('upload', { ref: 'e1', paths: [p] }, { preset: 'auto' }).decision, BrowserDecision.Allow, `benign path should be allowed: ${p}`);
  }
});

test('index: realpathSync blocks symlinked parent dir to sensitive path and UTF-8 truncation is byte-safe', async () => {
  const { createBrowserCore, renderUntrustedBrowserResult } = await import('./index.js');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'browser-upload-sec-'));
  const sshDir = path.join(dir, '.ssh');
  const linkDir = path.join(dir, 'innocent');
  fs.mkdirSync(sshDir, { mode: 0o700 });
  fs.writeFileSync(path.join(sshDir, 'secret.txt'), 'secret');
  fs.symlinkSync(sshDir, linkDir);
  try {
    let called = false;
    const core = createBrowserCore({
      authorize: async () => true,
      execute: async () => { called = true; return 'ok'; }
    });
    await assert.rejects(() => core.request('upload', { ref: 'e1', paths: [path.join(linkDir, 'secret.txt')] }));
    assert.equal(called, false, 'symlinked sensitive path must be blocked before relay');

    const chinese = '中'.repeat(30000);
    const rendered = renderUntrustedBrowserResult(chinese, 1024);
    assert.ok(Buffer.byteLength(rendered, 'utf8') <= 1024 + 512);
    assert.match(rendered, /truncated/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

// Real local relay + private file + client; the native browser is simulated.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';
import { createInterface } from 'node:readline';
import { createCredentialProvider } from './credential-provider.js';
import { connectRelay } from './client-relay.js';

// 凭据发布依赖 POSIX 语义（O_NOFOLLOW/O_EXCL、process.getuid、目录 0700），
// Windows 上 relay 会直接报 "publication unavailable"；设备与 CI 都是 Linux。
test('published private credentials connect an approved simulated operation',
  { skip: process.platform === 'win32' ? 'relay publication requires POSIX semantics' : false }, async t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'browser-published-'));
  const home = path.join(root, 'harness-home'); fs.mkdirSync(home, { mode: 0o700 });
  const prior = process.env.DSH_HOME; process.env.DSH_HOME = home;
  // URL.pathname 在 Windows 上带前导斜杠（"/D:/..."），必须用 fileURLToPath。
  const child = spawn(process.execPath, ['--jitless', fileURLToPath(new URL('./relay.cjs', import.meta.url)), '--publish-ready'], {
    env: { ...process.env, DSH_HOME: home }, stdio: ['pipe', 'pipe', 'pipe']
  });
  child.stderr.resume(); child.stdin.on('error', () => {});
  const lines = createInterface({ input: child.stdout }); const queue = [], waiters = [];
  lines.on('line', line => { const frame = JSON.parse(line); const waiter = waiters.shift(); waiter ? waiter(frame) : queue.push(frame); });
  const next = () => queue.length ? Promise.resolve(queue.shift()) : new Promise(resolve => waiters.push(resolve));
  t.after(() => { child.kill(); lines.close(); if (prior === undefined) delete process.env.DSH_HOME; else process.env.DSH_HOME = prior; fs.rmSync(root, { recursive: true, force: true }); });
  const ready = await next(); assert.equal(ready.type, 'ready');
  const agent = { id: 'session-test' }, signal = new AbortController().signal;
  const provider = createCredentialProvider({ agents: { get: id => id === agent.id ? agent : undefined } });
  const credentials = await provider.getCredentials({ agent, signal });
  assert.equal(credentials.port, ready.port); assert.equal(credentials.credential, ready.credential);
  const client = await connectRelay({ ...credentials, sessionId: agent.id }); t.after(() => client.close());
  const pending = client.request('observe', { signal });
  const request = await next(); assert.equal(request.sessionId, agent.id); assert.equal(request.operation, 'observe');
  child.stdin.write(JSON.stringify({ type: 'result', id: request.id, ok: true, value: 'simulated title' }) + '\n');
  assert.equal((await pending).value, 'simulated title');
  client.close(); child.stdin.end();
});

test('published relay retires after a device sleep advances only the wall clock',
  { skip: process.platform === 'win32', timeout: 15000 }, async t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'browser-resume-'));
  const home = path.join(root, 'harness-home');
  fs.mkdirSync(home, { mode: 0o700 });
  const clock = path.join(root, 'clock.cjs');
  fs.writeFileSync(clock, [
    "const fs = require('node:fs');",
    'const now = Date.now;',
    "Date.now = () => now() + (fs.existsSync('resume') ? 301000 : 0);",
  ].join('\n'));
  const child = spawn(process.execPath, ['--require', clock, fileURLToPath(new URL('./relay.cjs', import.meta.url)), '--publish-ready'],
    { cwd: root, env: { ...process.env, DSH_HOME: home }, stdio: ['pipe', 'pipe', 'ignore'] });
  t.after(() => { child.kill(); fs.rmSync(root, { recursive: true, force: true }); });
  const exited = once(child, 'exit');
  await once(child.stdout, 'data');
  const ready = path.join(root, 'browser-managed', 'ready.json');
  assert.ok(fs.existsSync(ready));
  fs.writeFileSync(path.join(root, 'resume'), '');
  await exited;
  assert.equal(fs.existsSync(ready), false);
});

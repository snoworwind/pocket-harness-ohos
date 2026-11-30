import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, readFile, rm, lstat, readdir, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { requestBrowserLaunch } from './launch.js';

test('launch publishes the session and removes its request after credentials arrive', { skip: typeof process.getuid !== 'function' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'browser-launch-'));
  const previous = process.env.DSH_HOME;
  process.env.DSH_HOME = path.join(root, 'home');
  await mkdir(process.env.DSH_HOME);
  try {
    const dir = path.join(root, 'browser-managed');
    await mkdir(dir, { mode: 0o700 });
    const staleId = '0'.repeat(32);
    const staleName = `launch-request-${staleId}.json`;
    await writeFile(path.join(dir, staleName), JSON.stringify({
      version: 1, id: staleId, sessionId: 'session-1', deadline: Date.now() - 1000,
    }), { mode: 0o600 });
    let file;
    let calls = 0;
    const agent = { id: 'session-1' };
    const expected = { host: '127.0.0.1', port: 10, credential: 'x' };
    const provider = { async getCredentials() {
      const names = (await readdir(dir)).filter(name => name !== staleName);
      assert.equal(names.length, 1);
      file = path.join(dir, names[0]);
      const request = JSON.parse(await readFile(file, 'utf8'));
      assert.equal(request.sessionId, agent.id);
      assert.equal(request.version, 1);
      assert.match(request.id, /^[a-f0-9]{32}$/);
      assert.equal(names[0], `launch-request-${request.id}.json`);
      if (++calls === 1) throw new Error('not ready');
      return expected;
    } };
    assert.deepEqual(await requestBrowserLaunch(provider, { agent, signal: new AbortController().signal }), expected);
    await assert.rejects(lstat(file), { code: 'ENOENT' });
    assert.deepEqual(await readdir(dir), [staleName]);
  } finally {
    if (previous === undefined) delete process.env.DSH_HOME; else process.env.DSH_HOME = previous;
    await rm(root, { recursive: true, force: true });
  }
});

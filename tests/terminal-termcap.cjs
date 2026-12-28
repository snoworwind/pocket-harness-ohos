'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const ts = require('typescript');
const vm = require('node:vm');

test('only the native interactive terminal advertises Readline multiline capabilities', () => {
  const source = fs.readFileSync('entry/src/main/ets/platform/NativeRuntime.ets', 'utf8');
  const method = source.match(/  private buildEnv\([\s\S]*?\n  \}/)[0];
  const getter = source.match(/  get terminalEnvironment\([\s\S]*?\n  \}/)[0];
  const code = ts.transpile('class Runtime {\n' + method + '\n' + getter + '\n}', {
    target: ts.ScriptTarget.ES2022,
  });
  const runtime = vm.runInNewContext(code + '\nnew Runtime()', { fs: { accessSync: () => false } });
  runtime.root = '/runtime';
  runtime.context = { filesDir: '/files' };
  const env = runtime.terminalEnvironment;
  assert.equal(env.TERM, 'xterm-256color');
  const caps = env.TERMCAP.split(':');
  assert.ok(caps.shift().split('|').includes(env.TERM));
  for (const cap of ['am', 'up=\\E[A', 'ce=\\E[K', 'cr=^M', 'le=^H']) {
    assert.ok(caps.includes(cap), cap);
  }
  const plain = runtime.buildEnv();
  assert.equal(plain.TERM, 'dumb');
  assert.equal(plain.TERMCAP, undefined);
});

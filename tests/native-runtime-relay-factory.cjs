'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const text = fs.readFileSync('entry/src/main/ets/platform/NativeRuntime.ets', 'utf8');
const factory = text.slice(text.indexOf('  startBrowserRelay('), text.indexOf('  // 非交互命令'));
const preparation = text.slice(text.indexOf('  private prepareBrowserDirectory()'), text.indexOf('  startBrowserRelay('));
assert.match(text.slice(text.indexOf('async ensure('), text.indexOf('this.installBuiltinAgents();')), /this\.prepareBrowserDirectory\(\)/);
assert(factory.includes('const base = this.prepareBrowserDirectory();'));
// Exercise startup recovery with a fake filesystem, including an upgrade from
// a permissive directory and an unexpired publication from a stopped process.
const calls = [];
let symlink = false;
const prepare = require('node:vm').runInNewContext('(function() ' + preparation.slice(preparation.indexOf('{'), preparation.lastIndexOf('}') + 1) + ')', {
  fs: {
    lstatSync: () => ({ isSymbolicLink: () => symlink, isDirectory: () => true }),
    accessSync: () => true, unlinkSync: file => calls.push(['unlink', file]),
  },
  legacyFileIo: { chmodSync: (dir, mode) => calls.push(['chmod', dir, mode]) },
});
const runtime = { context: { filesDir: '/files' }, ensureDir: () => {} };
assert.equal(prepare.call(runtime), '/files/browser-managed');
assert.deepEqual(calls, [['chmod', '/files/browser-managed', 0o700], ['unlink', '/files/browser-managed/ready.json']]);
calls.length = 0;
assert.throws(() => prepare.call({ ...runtime, browserRelay: {} }));
symlink = true;
assert.throws(() => prepare.call(runtime));
assert.deepEqual(calls, []);
assert(factory.includes('if (!this.ready)'));
assert(factory.includes("installRawfileFile('tools/harmony-browser/relay.cjs', path)"));
assert(factory.indexOf('installRawfileFile(') < factory.indexOf('new NativeProcess('));
assert(factory.includes("['--jitless', path, '--publish-ready']"));
assert(factory.includes("name.indexOf('relay-') === 0"));
assert(factory.indexOf('this.prepareBrowserDirectory()') < factory.indexOf('fs.mkdirSync(dir)'));
assert(factory.includes('this.context.filesDir, this.buildEnv(), output'));
assert(!/appendLog|writeLog|console\./.test(factory));
assert(text.indexOf('this.ready = false;', text.indexOf('async repair(')) < text.indexOf('await pause(300)', text.indexOf('async repair(')));
console.log('native runtime relay factory static checks passed');

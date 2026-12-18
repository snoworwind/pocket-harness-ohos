'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const posix = require('./posix-only.cjs');
const ts = require('typescript');
const vm = require('node:vm');

const main = path.resolve(__dirname, '../entry/src/main');
const raw = path.join(main, 'resources/rawfile');
const skill = 'pocket-harness-wasm';
const source = path.join(raw, 'agents/skills', skill);
const text = file => fs.readFileSync(file, 'utf8');
const index = text(path.join(source, 'SKILL.md'));
const pages = fs.readdirSync(path.join(source, 'references')).sort();
const runtime = text(path.join(main, 'ets/platform/NativeRuntime.ets'));
const methods = runtime.slice(runtime.indexOf('  private installBuiltinSkills('), runtime.indexOf('  private installFetchPolyfill('));
const js = ts.transpileModule('class Installer {\n' + methods + '\n}', {
  compilerOptions: { target: ts.ScriptTarget.ES2020 },
}).outputText;

// Run the actual installer against temporary files, substituting the OHOS APIs.
function fixture(t) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'ph-skills-'));
  const dir = path.join(home, 'skills', skill);
  const refs = path.join(dir, 'references');
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const writes = [];
  const host = vm.runInNewContext(js + '\nnew Installer()', {
    fs: { accessSync: fs.existsSync, readTextSync: text, listFileSync: fs.readdirSync,
      lstatSync: fs.lstatSync, mkdirSync: fs.mkdirSync, unlinkSync: fs.unlinkSync, rmdirSync: fs.rmdirSync,
      renameSync(from, to) { fs.renameSync(from, to); writes.push(path.normalize(to)); } },
    util: { TextDecoder: { create: () => ({ decodeToString: bytes => bytes.toString('utf8') }) } },
    writeTxtFile(file, data) { fs.writeFileSync(file, data); return 0; },
    installRawfileFile(resource, target) {
      if (resource === host.fail) return 1;
      fs.copyFileSync(path.join(raw, resource), target);
      return 0;
    },
  });
  host.ensureDir = file => fs.mkdirSync(file, { recursive: true });
  host.context = { resourceManager: { getRawFileContentSync: name => fs.readFileSync(path.join(raw, name)) } };
  return { dir, refs, host, writes, install: () => host.installBuiltinSkills(home) };
}

test('Wasm skill indexes each packaged reference once and installs it before the index', t => {
  assert.deepEqual(Array.from(index.matchAll(/`references\/([a-z-]+\.md)`/g), m => m[1]).sort(), pages);
  assert.ok(pages.length && Buffer.byteLength(index) < 3000);
  assert.match(index, /无 JIT/);
  assert.match(index, /LibreOffice/);
  const { dir, refs, writes, install } = fixture(t);
  install();
  assert.deepEqual(fs.readdirSync(refs).sort(), pages);
  for (const page of pages) {
    assert.equal(text(path.join(refs, page)), text(path.join(source, 'references', page)));
    assert.ok(writes.indexOf(path.join(refs, page)) < writes.indexOf(path.join(dir, 'SKILL.md')));
  }
  assert.equal(text(path.join(dir, 'SKILL.md')), index);
  writes.length = 0;
  install();
  assert.deepEqual(writes, []);
});

test('upgrade preserves the previous index on page failure and retries only missing or changed files', t => {
  const { dir, refs, host, writes, install } = fixture(t);
  const target = path.join(dir, 'SKILL.md');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(target, 'old');
  fs.writeFileSync(path.join(dir, '.pocket-harness-builtin'), 'pocket-harness builtin skill v1\n');
  host.fail = 'agents/skills/' + skill + '/references/node.md';
  install();
  assert.equal(text(target), 'old');
  host.fail = undefined;
  install();
  assert.equal(text(target), index);
  const page = path.join(refs, 'python.md');
  fs.writeFileSync(page, 'stale');
  fs.writeFileSync(path.join(refs, 'custom.md'), 'mine');
  writes.length = 0;
  install();
  assert.deepEqual(writes, [page]);
  assert.equal(text(path.join(refs, 'custom.md')), 'mine');
});

test('a user-owned skill with the same name is not modified', t => {
  const { dir, install } = fixture(t);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'SKILL.md'), 'mine');
  install();
  assert.deepEqual(fs.readdirSync(dir), ['SKILL.md']);
  assert.equal(text(path.join(dir, 'SKILL.md')), 'mine');
});

posix('reference directory links, dangling page links and hard links never redirect writes', t => {
  const { dir, refs, install } = fixture(t);
  install();
  const outside = path.join(dir, 'other');
  fs.renameSync(refs, outside);
  fs.symlinkSync(outside, refs);
  fs.writeFileSync(path.join(outside, 'node.md'), 'other');
  install();
  assert.equal(text(path.join(outside, 'node.md')), 'other');
  fs.unlinkSync(refs);
  fs.mkdirSync(refs);
  const page = path.join(refs, 'node.md');
  const missing = path.join(outside, 'no-file');
  fs.symlinkSync(missing, page);
  install();
  assert.equal(fs.existsSync(missing), false);
  fs.unlinkSync(page);
  fs.linkSync(path.join(outside, 'node.md'), page);
  install();
  assert.equal(text(path.join(outside, 'node.md')), 'other');
  assert.equal(text(page), text(path.join(source, 'references/node.md')));
});

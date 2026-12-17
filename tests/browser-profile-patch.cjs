'use strict';
// 浏览器登记块的纯文本改写测试。真机事故：profile 里块内多一个空行，逐字节
// 匹配的旧实现删不掉旧行、又在守卫处 return，导致新 HAP 永远升不到新插件。
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('typescript');

const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/platform/BrowserProfilePatch.ets'), 'utf8');
const js = ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS } }).outputText;
const sandbox = { exports: {} };
vm.runInNewContext(js, sandbox);
const { browserPatchRow, rewriteBrowserPatch, BROWSER_PATCH_BEGIN, BROWSER_PATCH_END } = sandbox.exports;

const CURRENT = '@local/dsh-harmony-browser-v7';
const row = browserPatchRow(CURRENT);

function block(name, extra = '') {
  return BROWSER_PATCH_BEGIN + '\n- insert:\n    - id: harmony-native-browser\n      name: \'' + name +
    '\'\n' + extra + '      config:\n        enabled: true\n' + BROWSER_PATCH_END + '\n';
}

function countBlocks(text) {
  return text.split(BROWSER_PATCH_BEGIN).length - 1;
}

test('a canonical old block is replaced by the current row', () => {
  const original = block('@local/dsh-harmony-browser-v4');
  const rewrite = rewriteBrowserPatch(original, row);
  assert.ok(rewrite);
  assert.equal(rewrite.textWithRow, row);
  assert.equal(rewrite.textWithoutRow, '');
  assert.equal(countBlocks(rewrite.textWithRow), 1);
});

test('the v6 registration upgrades to v7', () => {
  const original = block('@local/dsh-harmony-browser-v6');
  const rewrite = rewriteBrowserPatch(original, row);
  assert.ok(rewrite);
  assert.equal(rewrite.textWithRow, row);
});

test('a blank line inside the old block still upgrades (real device regression)', () => {
  // 设备上的实际形态：enabled: true 与 end 标记之间多一个空行。
  const original = block('@local/dsh-harmony-browser-v4', '\n');
  const rewrite = rewriteBrowserPatch(original, row);
  assert.ok(rewrite, 'blank line must not defeat the upgrade');
  assert.equal(rewrite.textWithRow, row);
});

test('indentation and CRLF differences are tolerated', () => {
  const original = ('# pocket-harness-browser begin\r\n- insert:\r\n  - id: harmony-native-browser\r\n' +
    '    name: \'@local/dsh-harmony-browser-v3\'\r\n    config:\r\n      enabled: true\r\n' +
    '# pocket-harness-browser end\r\n');
  const rewrite = rewriteBrowserPatch(original, row);
  assert.ok(rewrite);
  assert.equal(rewrite.textWithRow, row);
});

test('a legacy block without config is replaced too', () => {
  const original = BROWSER_PATCH_BEGIN + '\n- insert:\n    - id: harmony-native-browser\n' +
    '      name: \'@local/dsh-harmony-browser\'\n' + BROWSER_PATCH_END + '\n';
  const rewrite = rewriteBrowserPatch(original, row);
  assert.ok(rewrite);
  assert.equal(rewrite.textWithRow, row);
});

test('unrelated profile content around the block is preserved byte for byte', () => {
  const before = '- insert:\n    - id: my-plugin\n      name: \'@local/other\'\n';
  const after = '\n- remove:\n    - id: something\n';
  const original = before + block('@local/dsh-harmony-browser-v4') + after;
  const rewrite = rewriteBrowserPatch(original, row);
  assert.ok(rewrite);
  assert.equal(rewrite.textWithRow, before + row + after);
  assert.equal(rewrite.textWithoutRow, before + after);
});

test('an empty document or [] becomes just the row', () => {
  for (const original of ['', '[]\n', '[]']) {
    const rewrite = rewriteBrowserPatch(original, row);
    assert.ok(rewrite, JSON.stringify(original));
    assert.equal(rewrite.textWithRow, row);
  }
});

test('a document without our markers gains the row and keeps its content', () => {
  const original = '- insert:\n    - id: other\n      name: \'@local/other\'\n';
  const rewrite = rewriteBrowserPatch(original, row);
  assert.ok(rewrite);
  assert.equal(rewrite.textWithRow, original + row);
});

test('two blocks, a truncated block, or a user-edited block are left alone', () => {
  const two = block('@local/dsh-harmony-browser-v4') + block('@local/dsh-harmony-browser-v3');
  assert.equal(rewriteBrowserPatch(two, row), null);

  const truncated = BROWSER_PATCH_BEGIN + '\n- insert:\n    - id: harmony-native-browser\n';
  assert.equal(rewriteBrowserPatch(truncated, row), null);

  const edited = BROWSER_PATCH_BEGIN + '\n- insert:\n    - id: harmony-native-browser\n' +
    '      name: \'@local/dsh-harmony-browser-v4\'\n      config:\n        enabled: true\n' +
    '        autoReview: true\n' + BROWSER_PATCH_END + '\n';
  assert.equal(rewriteBrowserPatch(edited, row), null, 'unknown keys inside the block must block the rewrite');
});

test('an unknown plugin name inside our markers is not overwritten', () => {
  const unknown = block('@local/someone-elses-browser');
  assert.equal(rewriteBrowserPatch(unknown, row), null);
});

test('a stray registration outside the markers blocks the rewrite', () => {
  const original = '- insert:\n    - id: harmony-native-browser\n      name: \'@local/dsh-harmony-browser-v4\'\n';
  assert.equal(rewriteBrowserPatch(original, row), null);
});

test('a third-party config referencing the guide id does not block the upgrade (real device regression)', () => {
  const tail = '- id: better-sidebar\n  name: dsh-better-sidebar\n  config:\n' +
    '    guideOrder:\n      - harmony-native-browser::new\n' +
    '    guideHidden:\n      harmony-native-browser::new: false\n';
  const original = block('@local/dsh-harmony-browser-v6') + tail;
  const rewrite = rewriteBrowserPatch(original, row);
  assert.ok(rewrite);
  assert.equal(rewrite.textWithRow, row + tail);
  assert.equal(rewrite.textWithoutRow, tail);
});

test('commented empty array [] is replaced cleanly without leaving broken YAML', () => {
  const original = '# user comment\n[]\n';
  const rewrite = rewriteBrowserPatch(original, row);
  assert.ok(rewrite);
  assert.equal(rewrite.textWithRow, '# user comment\n' + row);
  assert.equal(rewrite.textWithoutRow, '# user comment\n[]\n');
});

test('marker text embedded inside another comment line is not treated as a patch block', () => {
  const original = '# note: see # pocket-harness-browser begin for details\n- insert:\n    - id: other\n';
  const rewrite = rewriteBrowserPatch(original, row);
  assert.ok(rewrite);
  assert.equal(rewrite.textWithRow, original + row);
});

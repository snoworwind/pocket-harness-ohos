'use strict';
// 宿主测试：LibreOffice 补丁清单一致性。
//
// native/libreoffice/build.sh 是自动应用补丁的唯一入口；漏列一个补丁会让新构建
// 悄悄缺少修复（文档清单同样容易漏）。这里要求补丁目录、build.sh 与构建文档三处
// 完全一致，且顺序与目录编号一致。
const test = require('node:test');
const assert = require('node:assert/strict');
const { readdirSync, readFileSync } = require('node:fs');
const { join } = require('node:path');

const root = join(__dirname, '..');
const dir = join(root, 'native/libreoffice/patches');

function patchNames() {
  return readdirSync(dir).filter((name) => /^\d{4}-.*\.patch$/.test(name)).sort();
}

test('build.sh applies every LibreOffice patch in order', () => {
  const patches = patchNames();
  assert.ok(patches.length > 0, 'no LibreOffice patches found');

  const build = readFileSync(join(root, 'native/libreoffice/build.sh'), 'utf8');
  const listed = [...build.matchAll(/--extra-patches\s+"\$ROOT\/native\/libreoffice\/patches\/([^"]+)"/g)]
    .map((match) => match[1]);

  assert.deepEqual(listed, patches);
});

test('build documentation lists every LibreOffice patch', () => {
  const patches = patchNames();
  const doc = readFileSync(join(root, 'docs/LIBREOFFICE-OHOS-BUILD.md'), 'utf8');

  const missing = patches.filter((name) => !doc.includes(`native/libreoffice/patches/${name}`));
  assert.deepEqual(missing, []);
});
'use strict';
// 引擎文件清单校验器的自测：用临时依赖树验证「已登记的包必须完整」这条规则，
// 它就是 pi-ai 1.7.0 漏打四个文件（设备上 ERR_MODULE_NOT_FOUND）的回归门。
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const checker = path.join(__dirname, '..', 'scripts', 'engine-prune', 'check-ship-list.mjs');

function fixture() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'ship-list-'));
  const modules = path.join(root, 'node_modules');
  const write = (rel, text = '') => {
    const file = path.join(modules, rel);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, text);
  };
  write('@scope/shipped/package.json', '{}');
  write('@scope/shipped/index.js', '');
  write('@scope/shipped/dist/api/one.js', '');
  write('@scope/shipped/dist/api/one.d.ts', '');
  write('@scope/shipped/dist/api/one.map', '');
  write('@scope/shipped/prebuilds/native.node', '');
  write('plain-dep/package.json', '{}');
  write('plain-dep/lib/index.js', '');
  // 整包不在清单里（例如其它平台的可选依赖）：不应被判为缺文件。
  write('@scope/other-platform/package.json', '{}');
  write('@scope/other-platform/bin/tool', '');
  return { root, modules };
}

function run(modules, entries) {
  const root = path.dirname(modules);
  const list = path.join(root, 'ship.txt');
  fs.writeFileSync(list, entries.join('\n') + '\n');
  const result = spawnSync(process.execPath, [checker, modules, list], { encoding: 'utf8' });
  return { status: result.status, out: (result.stdout || '') + (result.stderr || '') };
}

const COMPLETE = [
  '@scope/shipped/package.json',
  '@scope/shipped/index.js',
  '@scope/shipped/dist/api/one.js',
  'plain-dep/package.json',
  'plain-dep/lib/index.js'
];

test('a complete list passes and skipped artifacts are not demanded', () => {
  const { root, modules } = fixture();
  try {
    const result = run(modules, COMPLETE);
    assert.equal(result.status, 0, result.out);
    assert.match(result.out, /0 missing/);
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('a file present in a listed package but absent from the list fails', () => {
  const { root, modules } = fixture();
  try {
    const result = run(modules, COMPLETE.filter(entry => entry !== '@scope/shipped/dist/api/one.js'));
    assert.equal(result.status, 1, result.out);
    assert.match(result.out, /未列入清单：@scope\/shipped\/dist\/api\/one\.js/);
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('a whole package missing from the list stays out of scope', () => {
  const { root, modules } = fixture();
  try {
    // @scope/other-platform 整包不在清单里：平台可选依赖不随包分发是正常决定。
    const result = run(modules, COMPLETE);
    assert.equal(result.status, 0, result.out);
    assert.doesNotMatch(result.out, /other-platform/);
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('Office SKILL.md is required at runtime while the package README is optional', () => {
  const { root, modules } = fixture();
  try {
    const pkg = '@deepseek-ai/dsh-skill-office';
    const skill = `${pkg}/assets/office/SKILL.md`;
    fs.mkdirSync(path.dirname(path.join(modules, skill)), { recursive: true });
    fs.writeFileSync(path.join(modules, skill), '');
    fs.writeFileSync(path.join(modules, pkg, 'package.json'), '{}');
    fs.writeFileSync(path.join(modules, pkg, 'README.md'), '');
    const entries = [...COMPLETE, `${pkg}/package.json`];
    const missing = run(modules, entries);
    assert.equal(missing.status, 1, missing.out);
    assert.ok(missing.out.includes(skill));
    const complete = run(modules, [...entries, skill]);
    assert.equal(complete.status, 0, complete.out);
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('runtime skills, assets, references, and docs/DETAIL*.md are required while README.md stays optional', () => {
  const { root, modules } = fixture();
  try {
    const required = [
      '@deepseek-ai/dsh-plugin-recommendations/skills/official-plugins.md',
      '@deepseek-ai/dsh-creation-recommendations/skills/personalized-pages.md',
      '@deepseek-ai/dsh-creation-recommendations/references/main-page.md',
      '@deepseek-ai/dsh-cua/assets/computer-use.md',
      '@deepseek-ai/dsh-skill-badge/assets/dsh-badge.md',
      '@deepseek-ai/dsh-experimental-inspector/skills/inspector-trace/SKILL.md',
      '@deepseek-ai/dsh-experimental-auto-review/docs/DETAIL.md',
      '@deepseek-ai/dsh-experimental-auto-review/docs/DETAIL.zh.md',
    ];
    const pkgs = new Set();
    for (const rel of required) {
      const pkg = rel.split('/').slice(0, 2).join('/');
      pkgs.add(pkg);
      fs.mkdirSync(path.dirname(path.join(modules, rel)), { recursive: true });
      fs.writeFileSync(path.join(modules, rel), '# doc\n');
      fs.writeFileSync(path.join(modules, pkg, 'package.json'), '{}');
      fs.writeFileSync(path.join(modules, pkg, 'README.md'), '# readme\n');
    }
    const base = [...COMPLETE, ...[...pkgs].map(pkg => `${pkg}/package.json`)];
    const missing = run(modules, base);
    assert.equal(missing.status, 1, missing.out);
    for (const rel of required) {
      assert.ok(missing.out.includes(rel), `expected missing: ${rel}`);
    }
    const complete = run(modules, [...base, ...required]);
    assert.equal(complete.status, 0, complete.out);
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('a listed package directory that disappeared is reported as stale', () => {
  const { root, modules } = fixture();
  try {
    const result = run(modules, [...COMPLETE, '@scope/gone/package.json']);
    assert.equal(result.status, 1, result.out);
    assert.match(result.out, /树里没有：@scope\/gone/);
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

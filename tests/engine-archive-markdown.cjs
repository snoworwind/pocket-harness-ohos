'use strict';
// 回归测试：官方引擎清单与归档必须保留运行期读取的技能/资产/参考/详情 Markdown（Issue #34, #36）。
const test = require('node:test');
const assert = require('node:assert/strict');
const { existsSync, readFileSync } = require('node:fs');
const { join } = require('node:path');
const { spawnSync } = require('node:child_process');

const root = join(__dirname, '..');
const shipListPath = join(root, 'scripts', 'engine-ship-files.txt');
const archivePath = join(root, 'entry', 'src', 'main', 'resources', 'rawfile', 'tools', 'official-engine.tar.gz');

const REQUIRED_MARKDOWN = [
  '@deepseek-ai/dsh-plugin-recommendations/skills/official-plugins.md',
  '@deepseek-ai/dsh-creation-recommendations/skills/personalized-pages.md',
  '@deepseek-ai/dsh-creation-recommendations/references/main-page.md',
  '@deepseek-ai/dsh-cua/assets/computer-use.md',
  '@deepseek-ai/dsh-skill-badge/assets/dsh-badge.md',
  '@deepseek-ai/dsh-experimental-inspector/skills/inspector-trace/SKILL.md',
  '@deepseek-ai/dsh-skill-office/assets/office/SKILL.md',
  '@deepseek-ai/dsh-agent-preset/skills/dsh-doc/SKILL.md',
  '@deepseek-ai/dsh-experimental-auto-review/docs/DETAIL.md',
  '@deepseek-ai/dsh-experimental-auto-review/docs/DETAIL.zh.md',
];

/**
 * Verify that every required runtime markdown file is present and non-empty.
 * @param {Map<string, number>} fileSizes - map from ship-list-relative path to byte size (> 0)
 */
function assertRequiredMarkdownPresent(fileSizes) {
  const missing = [];
  const empty = [];
  for (const rel of REQUIRED_MARKDOWN) {
    if (!fileSizes.has(rel)) missing.push(rel);
    else if (fileSizes.get(rel) <= 0) empty.push(rel);
  }
  assert.deepEqual(missing, [], `missing required runtime markdown: ${missing.join(', ')}`);
  assert.deepEqual(empty, [], `empty required runtime markdown: ${empty.join(', ')}`);
}

test('removing any required runtime markdown file fails the regression check', () => {
  const full = new Map(REQUIRED_MARKDOWN.map((rel) => [rel, 128]));
  assertRequiredMarkdownPresent(full);

  const withoutSkill = new Map(full);
  withoutSkill.delete('@deepseek-ai/dsh-plugin-recommendations/skills/official-plugins.md');
  assert.throws(() => assertRequiredMarkdownPresent(withoutSkill), /official-plugins\.md/);

  const withoutDetail = new Map(full);
  withoutDetail.delete('@deepseek-ai/dsh-experimental-auto-review/docs/DETAIL.zh.md');
  assert.throws(() => assertRequiredMarkdownPresent(withoutDetail), /DETAIL\.zh\.md/);

  const withEmpty = new Map(full);
  withEmpty.set('@deepseek-ai/dsh-cua/assets/computer-use.md', 0);
  assert.throws(() => assertRequiredMarkdownPresent(withEmpty), /computer-use\.md/);
});

test('scripts/engine-ship-files.txt includes all required runtime and detail markdown files', () => {
  const entries = new Set(
    readFileSync(shipListPath, 'utf8')
      .split(/\r?\n/)
      .filter(Boolean)
  );
  const present = new Map();
  for (const rel of REQUIRED_MARKDOWN) {
    if (entries.has(rel)) present.set(rel, 1);
  }
  assertRequiredMarkdownPresent(present);
});

test('official-engine.tar.gz ships all required markdown files as non-empty', {
  skip: !existsSync(archivePath) ? 'official-engine.tar.gz not present' : false,
}, (t) => {
  let listing = '';
  const tarZstd = spawnSync('tar', ['--zstd', '-tvf', archivePath], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  if (tarZstd.status === 0) {
    listing = tarZstd.stdout;
  } else {
    const zstd = spawnSync('zstd', ['-dc', archivePath], { maxBuffer: 512 * 1024 * 1024 });
    if (zstd.status !== 0) {
      t.skip('neither tar --zstd nor zstd CLI is available on this host');
      return;
    }
    const tar = spawnSync('tar', ['-tvf', '-'], { input: zstd.stdout, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
    assert.equal(tar.status, 0, tar.stderr);
    listing = tar.stdout;
  }

  const archiveSizes = new Map();
  for (const line of listing.split(/\r?\n/)) {
    if (!line) continue;
    const match = /\s(\d+)\s+(?:\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}(?::\d{2})?|[A-Z][a-z]{2}\s+\d{1,2}\s+(?:\d{2}:\d{2}|\d{4}))\s+(.+)$/.exec(line);
    if (!match) continue;
    const size = Number(match[1]);
    let entryPath = match[2].replace(/^\.\//, '');
    if (entryPath.startsWith('node_modules/')) entryPath = entryPath.slice('node_modules/'.length);
    archiveSizes.set(entryPath, size);
  }
  assertRequiredMarkdownPresent(archiveSizes);
});

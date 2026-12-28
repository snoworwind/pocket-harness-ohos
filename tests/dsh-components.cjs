'use strict';
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const { existsSync, readFileSync } = require('node:fs');
const { join } = require('node:path');
const test = require('node:test');

const tools = join(__dirname, '../entry/src/main/resources/rawfile/tools');
const archive = process.env.ENGINE_ARCHIVE || join(tools, 'official-engine.tar.gz');
const shipped = new Set(readFileSync(join(__dirname, '../scripts/engine-ship-files.txt'), 'utf8').split(/\r?\n/));
const searchSql = '@deepseek-ai/dsh-session-search-sqlite/resources/sql/';

test('DSH ships the component versions and runtime files used by the Harmony profile', () => {
  const { packages } = require('../scripts/engine-install-lock.json');
  const { engineVersion } = require(join(tools, 'runtime-manifest.json'));
  const components = new Set([
    '@deepseek-ai/dsh', '@deepseek-ai/dsh-tools', '@deepseek-ai/dsh-home-paths',
    '@deepseek-ai/dsh-experimental-terminal-bundle', '@deepseek-ai/dsh-experimental-auto-review',
    '@deepseek-ai/dsh-auxiliary-model', '@deepseek-ai/dsh-session-search-sqlite',
    '@deepseek-ai/dsh-attachment-local', '@deepseek-ai/dsh-ptc-runtime-node'
  ]);
  for (const plugin of ['harmony-terminal', 'harmony-compat']) {
    const { dsh } = require(join(tools, plugin, 'package.json'));
    for (const dependency of dsh.client.inject) components.add(dependency);
  }
  for (const name of components) {
    assert.equal(packages['node_modules/' + name]?.version, engineVersion, name);
    assert.ok(shipped.has(name + '/package.json'), name);
  }
  for (const file of [
    '@deepseek-ai/dsh-auxiliary-model/lib/slot.js',
    '@deepseek-ai/dsh-ptc-runtime-node/lib/persistent-process.js',
    'unicode-case-folding/index.mjs', searchSql + 'schema.sql',
    searchSql + 'index/add-bigrams.sql', searchSql + 'search/postings.sql'
  ]) assert.ok(shipped.has(file), file);
});

// A profile dump alone never opens the search database. Exercise the actual
// shipped schema, including both FTS5 tokenizers, with no user session data.
test('shipped session search indexes CJK pairs and Latin trigrams', {
  skip: !existsSync(archive) && 'official engine archive not present'
}, t => {
  const sqlite = process.getBuiltinModule?.('node:sqlite');
  if (!sqlite) return t.skip('requires node:sqlite');
  const result = spawnSync('tar', ['-xOf', archive, './node_modules/' + searchSql + 'schema.sql'], { encoding: 'utf8' });
  if (result.error?.code === 'ENOENT' || /zstd.*(?:Cannot exec|not found|No such file)/i.test(result.stderr)) {
    return t.skip('tar with zstd support required');
  }
  assert.equal(result.status, 0, result.stderr);
  const db = new sqlite.DatabaseSync(':memory:');
  t.after(() => db.close());
  db.exec(result.stdout);
  db.prepare('INSERT INTO cjk_fts(rowid, grams) VALUES (?, ?)').run(1, '鸿蒙');
  db.prepare('INSERT INTO docs_fts(rowid, text) VALUES (?, ?)').run(2, 'harness');
  assert.equal(db.prepare('SELECT rowid FROM cjk_fts WHERE cjk_fts MATCH ?').get('鸿蒙').rowid, 1);
  assert.equal(db.prepare('SELECT rowid FROM docs_fts WHERE docs_fts MATCH ?').get('arn').rowid, 2);
});

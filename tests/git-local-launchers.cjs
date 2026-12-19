'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

test('local Git transport helpers use the Git multicall entry in both manifests', () => {
  const root = path.resolve(__dirname, '..');
  const { commands } = require('../entry/src/main/resources/rawfile/tools/runtime-manifest.json');
  const lines = fs.readFileSync(path.join(root, 'scripts/pack-native.sh'), 'utf8').split(/\r?\n/);
  for (const name of ['git', 'git-upload-pack', 'git-receive-pack']) {
    assert.deepEqual(commands.filter(c => c.name === name),
      [{ name, library: 'libgit.so', entry: 'iec_git_main' }]);
    assert.deepEqual(lines.filter(line => line.startsWith(name + '|')),
      [name + '|libgit.so|iec_git_main']);
  }
});

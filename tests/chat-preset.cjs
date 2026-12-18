'use strict';
// Wasm is a CLI, not a global DSH tool. Check the shipped Web composition on
// engine upgrades: chat must inherit neither a shell nor local skill discovery.
const test = require('node:test');
const assert = require('node:assert/strict');
const { existsSync } = require('node:fs');
const { join } = require('node:path');
const { spawnSync } = require('node:child_process');

const archive = process.env.ENGINE_ARCHIVE || join(__dirname, '../entry/src/main/resources/rawfile/tools/official-engine.tar.gz');

test('Web keeps local skills and shell in standard, out of chat and the global host', {
  skip: !existsSync(archive) && 'official-engine.tar.gz not present',
}, t => {
  const readPatch = name => {
    const file = `./node_modules/@deepseek-ai/dsh-web-app/${name}.patch.yml`;
    const result = spawnSync('tar', ['-xOf', archive, file], { encoding: 'utf8' });
    if (result.error?.code === 'ENOENT' || /zstd.*(?:Cannot exec|not found|No such file)/i.test(result.stderr)) {
      t.skip('tar with zstd support required');
      return;
    }
    assert.equal(result.status, 0, result.stderr);
    return result.stdout.replace(/\r\n/g, '\n');
  };
  const host = readPatch('cordis');
  if (host === undefined) return;
  const chat = readPatch('presets/chat');
  const standard = readPatch('presets/standard');
  assert.match(chat, /^\s+id: chat$/m);
  assert.match(chat, /@deepseek-ai\/dsh-tool-web\b/);
  for (const id of ['agent-instructions', 'skill-filesystem', 'tool-skill', 'tool-bash', 'tool-pwsh']) {
    assert.match(host, new RegExp(`^- id: ${id}\\n  disabled: true$`, 'm'));
    assert.match(standard, new RegExp(`@deepseek-ai/dsh-${id}\\b`));
    assert.doesNotMatch(chat, new RegExp(`@deepseek-ai/dsh-${id}\\b`));
  }
});

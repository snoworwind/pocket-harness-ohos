'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('OpenSSH launchers match the seven isolated client entries and retire old commands', () => {
  const { commands } = JSON.parse(read('entry/src/main/resources/rawfile/tools/runtime-manifest.json'));
  const pack = read('scripts/pack-native.sh').split(/\r?\n/);
  const clients = ['ssh', 'scp', 'sftp', 'ssh-keygen', 'ssh-agent', 'ssh-add', 'ssh-keyscan'];
  for (const name of clients) {
    const library = 'libopenssh.so';
    const entry = 'iec_' + name.replaceAll('-', '_') + '_main';
    assert.deepEqual(commands.filter(c => c.name === name), [{ name, library, entry }]);
    assert.equal(pack.filter(line => line === [name, library, entry].join('|')).length, 1);
  }
  assert.doesNotMatch(JSON.stringify(commands), /dropbear|dbclient|libsftpcmd/);
  assert.equal(commands.filter(c => c.library === 'libopenssh.so').length, clients.length);
});

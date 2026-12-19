'use strict';
const test = require('./posix-only.cjs');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { spawnSync } = require('node:child_process');
const { join } = require('node:path');
const os = require('node:os');

const root = join(__dirname, '..');
const library = 'libqemu-aarch64.so';

// Exercise the real copy and preflight paths. Stop before assembling the
// multi-GB engine by deliberately omitting the ship list in this scratch tree.
test('ARM64 requires both QEMU entries before replacing any staged library', t => {
  const dir = fs.mkdtempSync(join(os.tmpdir(), 'iec-pack-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  function write(name, data = '') {
    fs.mkdirSync(join(dir, name, '..'), { recursive: true });
    fs.writeFileSync(join(dir, name), data, { mode: 0o755 });
  }
  for (const file of ['native/iec/scripts/lib/node-version.sh', 'scripts/check-linuxuser.sh']) {
    write(file, fs.readFileSync(join(root, file)));
  }
  const pack = join(root, 'scripts/pack-native.sh');
  const engine = fs.readFileSync(pack, 'utf8').match(/^ENGINE_VERSION="([^"]+)"/m)[1];
  const npm = 'native-root/official-engine/node_modules/@deepseek-ai';
  write(npm + '/dsh/package.json', JSON.stringify({ version: engine }));
  write(npm + '/libreoffice-kit/package.json', '{"version":"0.2.5"}');
  write('lo/src/core/instdir/program/libsofficeapp.so');
  write('lo/out/libdshoffice.so');
  write('bin/readelf', '#!/bin/sh\nfor file do :; done\ncat "$file"\n');
  const input = 'native-root/iec/platform/ohos/har/libs/arm64-v8a/' + library;
  const output = 'entry/libs/arm64-v8a/' + library;
  write(output, 'previous');
  function run(abi, partial = true) {
    const result = spawnSync('bash', [pack, ...(partial ? ['--partial'] : [])], {
      cwd: dir, encoding: 'utf8',
      env: {
        PATH: join(dir, 'bin') + ':' + process.env.PATH, HOME: dir,
        LIB_ARCH: abi, PROJECT: dir, NATIVE_ROOT: join(dir, 'native-root'), LO_WORK: join(dir, 'lo'),
      },
    });
    assert.equal(result.status, 1, result.stderr);
    return result.stderr;
  }
  const arm = 'arm64-v8a';
  const header = 'Class: ELF64\nType: DYN\nMachine: AArch64\n';
  const direct = 'FUNC GLOBAL DEFAULT 12 qemu_entry\n';
  const launcher = 'FUNC GLOBAL DEFAULT 12 iec_linux_main\n';
  for (const partial of [false, true]) assert.match(run(arm, partial), /libqemu-aarch64\.so/);
  for (const [data, reason] of [
    [header.replace('AArch64', 'X86-64') + direct + launcher, /ARM64 ELF64/],
    [header + direct, /iec_linux_main/],
    [header + launcher + direct.replace('12', 'UND'), /qemu_entry/],
  ]) {
    write(input, data);
    assert.match(run(arm, false), reason);
    assert.equal(fs.readFileSync(join(dir, output), 'utf8'), 'previous');
  }
  const valid = header + direct + launcher;
  write(input, valid);
  assert.match(run(arm), /engine-ship-files\.txt/);
  assert.equal(fs.readFileSync(join(dir, output), 'utf8'), valid);
  const stale = 'entry/libs/x86_64/' + library;
  write(stale, 'previous');
  assert.match(run('x86_64'), /engine-ship-files\.txt/);
  assert.equal(fs.existsSync(join(dir, stale)), false);
});

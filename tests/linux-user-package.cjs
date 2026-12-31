'use strict';
const test = require('./posix-only.cjs');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { spawnSync, execFileSync } = require('node:child_process');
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
  const identity = 'native/iec/scripts/lib/linuxuser-id.sh';
  for (const file of [identity, 'native/iec/scripts/lib/linuxuser-source.sh',
    'scripts/ci/native.json', 'scripts/ci/inventory.py', 'scripts/engine-versions.sh',
    'native/iec/scripts/lib/ohos-toolchain.sh', 'native/iec/scripts/optional/linuxuser',
    'native/iec/common', 'native/iec/fs', 'native/iec/exec/shim.c',
    'native/iec/scripts/lib/node-version.sh', 'scripts/check-linuxuser.sh', 'scripts/check-iec-libs.sh']) {
    fs.cpSync(join(root, file), join(dir, file), { recursive: true });
  }
  const fingerprint = () => execFileSync('bash', [join(dir, identity)], { encoding: 'utf8' });
  const id = fingerprint();
  write('native/iec/scripts/env.sh.example', 'IEC_OPENSSL_VER=unrelated:1\n');
  assert.equal(fingerprint(), id);
  const toolchain = 'native/iec/scripts/lib/ohos-toolchain.sh';
  const defaults = fs.readFileSync(join(dir, toolchain), 'utf8');
  write(toolchain, defaults.replace('aarch64-linux-ohos', 'different-target'));
  assert.notEqual(fingerprint(), id);
  write(toolchain, defaults);
  assert.match(id.trim(), /^IEC_LINUXUSER_SHA256=[0-9a-f]{64}$/);
  const pack = join(root, 'scripts/pack-native.sh');
  const engine = fs.readFileSync(pack, 'utf8').match(/^ENGINE_VERSION="([^"]+)"/m)[1];
  const npm = 'native-root/official-engine/node_modules/@deepseek-ai';
  write(npm + '/dsh/package.json', JSON.stringify({ version: engine }));
  const kit = require('../scripts/engine-install-lock.json').packages['node_modules/@deepseek-ai/libreoffice-kit'];
  write(npm + '/libreoffice-kit/package.json', JSON.stringify({ version: kit.version }));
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
    [header + direct + launcher, /指纹/],
  ]) {
    write(input, data);
    assert.match(run(arm, false), reason);
    assert.equal(fs.readFileSync(join(dir, output), 'utf8'), 'previous');
  }
  const valid = header + direct + launcher + id;
  write(input, valid);
  const patch = 'native/iec/scripts/optional/linuxuser/qemu.patch';
  fs.appendFileSync(join(dir, patch), '\nchanged\n');
  assert.match(run(arm), /指纹/);
  write(patch, fs.readFileSync(join(root, patch)));
  const shell = 'entry/libs/arm64-v8a/libbash.so';
  write(shell, header.replace('AArch64', 'X86-64'));
  assert.match(run(arm), /expected ARM64 ELF64/);
  write(shell, header + '1: 0 1 FUNC GLOBAL DEFAULT 12 iec_bash_main\n2: 0 1 FUNC GLOBAL DEFAULT 12 __wrap_read\n3: 0 1 FUNC GLOBAL DEFAULT UND __wrap___read_chk\n');
  assert.match(run(arm), /missing defined function __wrap___read_chk/);
  assert.equal(fs.readFileSync(join(dir, output), 'utf8'), 'previous');
  fs.unlinkSync(join(dir, shell));
  assert.match(run(arm, false), /Missing IEC library.*libnode/);
  const ssh = 'entry/libs/arm64-v8a/libopenssh.so';
  const old = ['libdropbear.so', 'libsftpcmd.so'].map(file => 'entry/libs/arm64-v8a/' + file);
  for (const file of old) write(file, 'old');
  const entries = ['ssh', 'scp', 'sftp', 'ssh_keygen', 'ssh_agent', 'ssh_add', 'ssh_keyscan'];
  const symbols = entries.map(name => '1: 0 1 FUNC GLOBAL DEFAULT 12 iec_' + name + '_main\n').join('');
  write(ssh, header + symbols.replace('12 iec_ssh_agent_main', 'UND iec_ssh_agent_main'));
  assert.match(run(arm), /missing defined function iec_ssh_agent_main/);
  assert.equal(fs.readFileSync(join(dir, output), 'utf8'), 'previous');
  write(ssh, header + symbols);
  assert.match(run(arm), /engine-ship-files\.txt/);
  // Runtime archives need the workspace even when the engine stage never runs.
  assert.ok(fs.statSync(join(dir, 'native-root/pack')).isDirectory());
  assert.equal(fs.existsSync(join(dir, 'native-root/pack/engine')), false);
  for (const file of old) assert.equal(fs.existsSync(join(dir, file)), false);
  assert.equal(fs.readFileSync(join(dir, output), 'utf8'), valid);
  const stale = 'entry/libs/x86_64/' + library;
  write(stale, 'previous');
  assert.match(run('x86_64'), /engine-ship-files\.txt/);
  assert.equal(fs.existsSync(join(dir, stale)), false);
});

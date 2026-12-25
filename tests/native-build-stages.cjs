'use strict';
const test = require('./posix-only.cjs');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { spawnSync } = require('node:child_process');
const { join } = require('node:path');
const { tmpdir } = require('node:os');

// Run the actual scheduler and cache keys without a compiler, SDK or Docker daemon.
test('native resume invalidates stale products and honors explicit Alpine tests', {
  skip: process.platform !== 'linux' || process.arch !== 'x64',
}, t => {
  const dir = fs.mkdtempSync(join(tmpdir(), 'iec-stages-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  function write(name, data = '', mode = 0o644) {
    fs.mkdirSync(join(dir, name, '..'), { recursive: true });
    fs.writeFileSync(join(dir, name), data, { mode });
  }
  const script = 'scripts/build-all-native-linux.sh';
  const source = fs.readFileSync(join(__dirname, '..', script), 'utf8');
  write(script, source);
  write('scripts/engine-versions.sh', fs.readFileSync(join(__dirname, '../scripts/engine-versions.sh')));
  write('scripts/native-build-key.py', fs.readFileSync(join(__dirname, '../scripts/native-build-key.py')));
  write('scripts/pack-native.sh', 'exit 99');
  write('scripts/check-linuxuser.sh', 'test -s "$1"');
  write('scripts/check-iec-libs.sh', 'exit 0');
  write('bin/docker', '#!/bin/sh\nexit 99', 0o755);
  write('bin/sudo', '#!/bin/sh\nexit 99', 0o755);
  write('native/iec/scripts/lib/linuxuser-id.sh', 'sha256sum patch');
  write('native/iec/scripts/optional/build_linuxuser.sh', [
    'echo "$LINUXUSER_TEST_ALPINE" >> calls',
    'if [[ -f fail ]]; then exit 2; fi',
    'cp patch "$LINUXUSER_OUT/libqemu-aarch64.so"',
  ].join('\n'));
  const state = 'root/.build-all-state/';
  const libs = 'root/iec/platform/ohos/har/libs/arm64-v8a/';
  for (const file of ['scripts/ci/native.json', 'scripts/ci/inventory.py'])
    write(file, fs.readFileSync(join(__dirname, '..', file)));
  const outputs = JSON.parse(fs.readFileSync(join(dir, 'scripts/ci/native.json'), 'utf8'));
  for (const name of Object.values(outputs).flat()) write(libs + name);
  for (const path of [state, 'root/logs/build-all', 'sdk', 'lo', 'addon'])
    fs.mkdirSync(join(dir, path), { recursive: true });
  function run(env = {}, step = 'linuxuser', status = 0) {
    const r = spawnSync('bash', [script, '--from-step', step, '--skip-libreoffice'], {
      cwd: dir, encoding: 'utf8', env: {
        HOME: dir, PATH: join(dir, 'bin') + ':' + process.env.PATH,
        NATIVE_ROOT: join(dir, 'root'), OHOS_SDK: join(dir, 'sdk'),
        LO_WORK: join(dir, 'lo'), ADDON_SRC: join(dir, 'addon'), ...env,
      },
    });
    assert.equal(r.status, status, r.stdout + r.stderr);
    return r.stdout + r.stderr;
  }
  write('patch', 'first');
  const oldSsh = ['libdropbear.so', 'libsftpcmd.so'].flatMap(name => [
    libs + name, 'native/iec/platform/ohos/har/libs/arm64-v8a/' + name,
  ]);
  for (const file of oldSsh) write(file, 'old');
  write(state + 'linuxuser.done', 'legacy');
  run();
  for (const file of oldSsh) assert.equal(fs.existsSync(join(dir, file)), false);
  run();
  const alpine = { LINUXUSER_TEST_ALPINE: '1' };
  run(alpine);
  write('patch', 'second');
  assert.match(run({}, 'sync-libs'), /开始阶段: sync-libs/);
  run();
  write(libs + 'libqemu-aarch64.so', 'stale');
  run();
  write('native/iec/scripts/env.sh.example', 'IEC_OPENSSL_VER=unrelated\n');
  run({ CFLAGS: '-O1', PY_VER: 'unrelated' });
  assert.equal(fs.readFileSync(join(dir, 'calls'), 'utf8'), '0\n1\n0\n0\n');
  write('sdk/native/oh-uni-package.json', '{"version":"new-sdk"}');
  run();
  const prebuilt = { LINUXUSER_PREBUILT: join(dir, 'prebuilt') };
  write('prebuilt', 'one');
  run(prebuilt);
  write('prebuilt', 'two');
  run(prebuilt);
  assert.equal(fs.readFileSync(join(dir, libs + 'libqemu-aarch64.so'), 'utf8'), 'two');
  assert.match(run({ ...alpine, ...prebuilt }, 'linuxuser', 1), /取消 LINUXUSER_PREBUILT/);
  assert.match(run(alpine, 'sync-libs', 1), /跳过了请求/);
  write(state + 'pack.done', 'previous');
  write('fail');
  run(alpine, 'linuxuser', 1);
  for (const stage of ['linuxuser', 'sync-libs', 'pack'])
    assert.equal(fs.existsSync(join(dir, state + stage + '.done')), false);
  assert.equal(fs.readFileSync(join(dir, 'calls'), 'utf8'), '0\n1\n0\n0\n0\n1\n');
});

'use strict';
const test = require('./posix-only.cjs');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { join } = require('node:path');
const { tmpdir } = require('node:os');
const { execFileSync, spawnSync } = require('node:child_process');

test('OpenHarmony Go verifies official source, patch and cache offline', t => {
  const dir = fs.mkdtempSync(join(tmpdir(), 'go-pin-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const root = join(__dirname, '..');
  const script = 'scripts/optional/fetch_go_ohos.sh';
  const source = fs.readFileSync(join(root, 'native/iec', script), 'utf8');
  const pin = source.match(/^readonly SOURCE_SHA256=([0-9a-f]{64})$/m)[1];
  const version = source.match(/^readonly VERSION=([\d.]+)$/m)[1];
  assert.ok(fs.readFileSync(join(root, 'docs/SOURCES.md'), 'utf8').includes(pin));
  function write(name, content) {
    fs.mkdirSync(join(dir, name, '..'), { recursive: true });
    fs.writeFileSync(join(dir, name), content);
  }
  const patch = 'scripts/optional/go-ohos/openharmony.patch';
  write(patch, '--- a/target\n+++ b/target\n@@ -1 +1 @@\n-linux\n+openharmony\n');
  write('go/target', 'linux\n');
  write('go/VERSION', 'go' + version + '\n');
  write('go/src/make.bash', 'set -e\ngrep -qx openharmony ../target\nmkdir ../bin\ncp "$GO_BOOTSTRAP" ../bin/go\n');
  const archive = 'downloads/go' + version + '.src.tar.gz';
  fs.mkdirSync(join(dir, 'downloads'));
  execFileSync('tar', ['-czf', archive, 'go'], { cwd: dir });
  const digest = require('node:crypto').createHash('sha256').update(fs.readFileSync(join(dir, archive))).digest('hex');
  write(script, source.replace(pin, digest));
  write('scripts/lib/common.sh', fs.readFileSync(join(root, 'native/iec/scripts/lib/common.sh')));
  write('bin/go', '#!/bin/sh\ncase "$*" in\n"env GOROOT") echo /tmp;;\n"tool dist list") echo openharmony/arm64;;\n*) echo go' + version + ';;\nesac\n');
  write('bin/curl', '#!/bin/sh\nexit 99\n');
  for (const name of ['go', 'curl']) fs.chmodSync(join(dir, 'bin', name), 0o755);
  function run(dest, ...args) {
    return spawnSync('bash', [script, ...args], { cwd: dir, encoding: 'utf8', env: {
      ...process.env, NATIVE_ROOT: dir, GO_BOOTSTRAP: join(dir, 'bin/go'),
      GO_OHOS_DEST: join(dir, dest), PATH: join(dir, 'bin') + ':' + process.env.PATH,
    } });
  }
  const built = run('out');
  assert.equal(built.status, 0, built.stderr);
  assert.equal(run('out', '--verify').status, 0);
  fs.appendFileSync(join(dir, patch), '\n');
  assert.match(run('out', '--verify').stderr, /unverified/);
  write(patch, 'invalid\n');
  assert.notEqual(run('other').status, 0);
  assert.ok(!fs.existsSync(join(dir, 'other')));
  write(archive, 'corrupt');
  assert.match(run('other').stderr, /下载失败/);
});

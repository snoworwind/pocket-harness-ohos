'use strict';
const test = require('./posix-only.cjs');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { join } = require('node:path');
const { tmpdir } = require('node:os');
const { execFileSync, spawnSync } = require('node:child_process');

test('OpenHarmony Go follows the pinned commit, not upstream HEAD or an unverified cache', t => {
  const dir = fs.mkdtempSync(join(tmpdir(), 'go-pin-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const root = join(__dirname, '..');
  const script = 'scripts/optional/fetch_go_ohos.sh';
  const source = fs.readFileSync(join(root, 'native/iec', script), 'utf8');
  const pin = source.match(/^readonly GO_OHOS_COMMIT=([0-9a-f]{40})$/m)[1];
  assert.ok(fs.readFileSync(join(root, 'docs/SOURCES.md'), 'utf8').includes(pin));
  function write(name, content) {
    fs.mkdirSync(join(dir, name, '..'), { recursive: true });
    fs.writeFileSync(join(dir, name), content);
  }
  function git(...args) {
    return execFileSync('git', ['-C', join(dir, 'repo'), '-c', 'user.name=test',
      '-c', 'user.email=test@example.org', '-c', 'commit.gpgsign=false', ...args], { encoding: 'utf8' }).trim();
  }
  write('repo/src/make.bash', 'mkdir -p ../bin; cp "$GO_BOOTSTRAP" ../bin/go; chmod +x ../bin/go');
  git('init', '-q');
  git('add', '.');
  git('commit', '-qm', 'pinned');
  const commit = git('rev-parse', 'HEAD');
  write('repo/src/make.bash', 'exit 99');
  git('commit', '-qam', 'new default');
  write(script, source.replace(pin, commit));
  write('scripts/env.sh', '');
  write('scripts/lib/common.sh', fs.readFileSync(join(root, 'native/iec/scripts/lib/common.sh')));
  write('bin/go', `#!${execFileSync('bash', ['-c', 'command -v bash'], { encoding: 'utf8' }).trim()}\necho go\n`);
  fs.chmodSync(join(dir, 'bin/go'), 0o755);
  function run(src, dest, ...args) {
    return spawnSync('bash', [script, ...args], { cwd: dir, encoding: 'utf8', env: {
      ...process.env, GO_OHOS_REPO: join(dir, 'repo'), GO_BOOTSTRAP: join(dir, 'bin/go'),
      GO_OHOS_SRC: join(dir, src), GO_OHOS_DEST: join(dir, dest),
    } });
  }
  const built = run('src', 'out');
  assert.equal(built.status, 0, built.stderr);
  assert.equal(run('src', 'out', '--verify').status, 0);
  write('out/.go-ohos-commit', git('rev-parse', 'HEAD'));
  assert.match(run('src', 'out', '--verify').stderr, /unverified/);
  assert.ok(run('repo', 'other').stderr.includes(`期望 commit ${commit}`));
  write('src/src/make.bash', 'exit 98');
  assert.match(run('src', 'other').stderr, /dirty/);
});

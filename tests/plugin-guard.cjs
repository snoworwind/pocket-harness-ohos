'use strict';
// 宿主测试：PluginGuard 的隔离/恢复/一次性自动恢复逻辑。
// PluginGuard.ets 依赖 @kit.AbilityKit 与 @kit.CoreFileKit，这里用内存文件系统
// 替换掉 fileIo，只验证纯逻辑（配置保存、目录搬移、失败回滚、自动恢复次数）。
const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const sourcePath = path.join(root, 'entry/src/main/ets/platform/PluginGuard.ets');
const ts = (() => {
  const candidates = [process.env.TYPESCRIPT_PATH, 'typescript', process.env.DEVECO_HOME &&
    path.join(process.env.DEVECO_HOME, 'tools/hvigor/hvigor/node_modules/typescript'),
    'D:/D Program Files/DevEco Studio/tools/hvigor/hvigor/node_modules/typescript'];
  for (const candidate of candidates.filter(Boolean)) {
    try { return require(candidate); } catch (error) { /* try next */ }
  }
  throw new Error('Install TypeScript or set TYPESCRIPT_PATH');
})();

// 最小内存文件系统：只实现 PluginGuard 用到的同步 API。
function makeStore() {
  return { dirs: new Set(['/']), files: new Map(), symlinks: new Set(), fds: new Map(), nextFd: 1 };
}

function ensureDir(store, dir) {
  const parts = dir.split('/').filter(Boolean);
  let current = '';
  for (const part of parts) {
    current += '/' + part;
    store.dirs.add(current);
  }
}

function putFile(store, file, content) {
  ensureDir(store, path.posix.dirname(file));
  store.files.set(file, content);
}

function childrenOf(store, dir) {
  const prefix = dir.endsWith('/') ? dir : dir + '/';
  const names = new Set();
  for (const candidate of [...store.dirs, ...store.files.keys()]) {
    if (candidate === dir || !candidate.startsWith(prefix)) continue;
    const rest = candidate.slice(prefix.length);
    if (rest === '') continue;
    names.add(rest.split('/')[0]);
  }
  return [...names];
}

function makeFileIo(store, hooks = {}) {
  const fsMock = {
    OpenMode: { READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 2, TRUNC: 4 },
    accessSync(target) { return store.dirs.has(target) || store.files.has(target); },
    readTextSync(target) {
      if (!store.files.has(target)) throw new Error('ENOENT ' + target);
      return store.files.get(target);
    },
    openSync(target, mode) {
      const fd = store.nextFd++;
      if (mode & fsMock.OpenMode.TRUNC && store.files.has(target)) store.files.set(target, '');
      if (!store.files.has(target)) store.files.set(target, '');
      store.fds.set(fd, target);
      return { fd };
    },
    writeSync(fd, text) { store.files.set(store.fds.get(fd), String(text)); },
    readSync(fd, buf) {
      const raw = store.files.get(store.fds.get(fd));
      const bytes = Buffer.isBuffer(raw) ? raw : Buffer.from(String(raw ?? ''), 'utf8');
      const view = new Uint8Array(buf);
      const n = Math.min(view.length, bytes.length);
      for (let i = 0; i < n; i++) view[i] = bytes[i];
      return n;
    },
    closeSync(fd) { store.fds.delete(typeof fd === 'object' ? fd.fd : fd); },
    renameSync(from, to) {
      if (hooks.onRename) hooks.onRename(from, to);
      if (store.files.has(from)) {
        const content = store.files.get(from);
        store.files.delete(from);
        store.files.set(to, content);
        return;
      }
      if (!store.dirs.has(from)) throw new Error('ENOENT ' + from);
      const prefix = from + '/';
      for (const file of [...store.files.keys()]) {
        if (file.startsWith(prefix)) {
          const content = store.files.get(file);
          store.files.delete(file);
          store.files.set(to + file.slice(from.length), content);
        }
      }
      for (const dir of [...store.dirs]) {
        if (dir === from) { store.dirs.delete(dir); store.dirs.add(to); continue; }
        if (dir.startsWith(prefix)) {
          store.dirs.delete(dir);
          store.dirs.add(to + dir.slice(from.length));
        }
      }
    },
    listFileSync(dir) {
      if (!store.dirs.has(dir)) throw new Error('ENOENT ' + dir);
      return childrenOf(store, dir);
    },
    lstatSync(target) {
      if (!store.dirs.has(target) && !store.files.has(target) && !store.symlinks.has(target)) throw new Error('ENOENT ' + target);
      return { isDirectory: () => store.dirs.has(target), isFile: () => store.files.has(target), isSymbolicLink: () => store.symlinks.has(target) };
    },
    mkdirSync(dir) { ensureDir(store, dir); },
    rmdirSync(dir) {
      if (childrenOf(store, dir).length > 0) throw new Error('ENOTEMPTY ' + dir);
      store.dirs.delete(dir);
    },
    unlinkSync(file) { store.files.delete(file); }
  };
  return fsMock;
}

function loadGuard(store, hooks) {
  // 每次都重新转译并按当前 store 注入 fileIo，避免测试之间共享模块级状态。
  const code = ts.transpileModule(fs.readFileSync(sourcePath, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  const module = { exports: {} };
  const requireMock = (name) => {
    if (name === '@kit.AbilityKit') return { common: {} };
    if (name === '@kit.CoreFileKit') return { fileIo: makeFileIo(store, hooks) };
    return require(name);
  };
  new Function('require', 'module', 'exports', code)(requireMock, module, module.exports);
  return new module.exports.PluginGuard({ filesDir: '/files' });
}

function seedProfile(store, bundles, pluginDirs) {
  putFile(store, '/files/harness-home/profiles/web/package.json', JSON.stringify({
    name: 'web', dsh: { profile: { bundles } }
  }, null, 2));
  for (const dir of pluginDirs) ensureDir(store, '/files/harness-home/profiles/web/node_modules/' + dir);
}

function readBundles(store) {
  return JSON.parse(store.files.get('/files/harness-home/profiles/web/package.json')).dsh.profile.bundles;
}

test('quarantine 保存完整原配置并只隔离第三方包', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a', '@test/b'],
    ['@test/a', '@test/b']);
  const guard = loadGuard(store);
  const result = guard.quarantine('上次启动未完成');
  assert.deepStrictEqual(result.moved.sort(), ['@test/a', '@test/b']);
  assert.strictEqual(result.error, '');
  assert.deepStrictEqual(readBundles(store), ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app']);
  const state = JSON.parse(store.files.get('/files/harness-home/plugin-quarantine.json'));
  assert.deepStrictEqual(state.records[0].originalBundles,
    ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a', '@test/b']);
  assert.ok(store.dirs.has('/files/harness-home/plugin-quarantine/' + state.records[0].time.replace(/[:.]/g, '-')));
});

test('restore 把包和完整配置都还原，并删除隔离记录', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a', '@test/b'],
    ['@test/a', '@test/b']);
  const guard = loadGuard(store);
  guard.quarantine('上次启动未完成');
  const error = guard.restoreLastQuarantine();
  assert.strictEqual(error, '');
  assert.deepStrictEqual(readBundles(store),
    ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a', '@test/b']);
  assert.strictEqual(guard.hasQuarantine(), false);
  assert.ok(store.dirs.has('/files/harness-home/profiles/web/node_modules/@test/a'));
});

test('一个包目录缺失时保留它的配置，并且不改配置', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/missing'],
    []);
  const guard = loadGuard(store);
  const result = guard.quarantine('上次启动未完成');
  assert.deepStrictEqual(result.moved, []);
  assert.match(result.error, /目录不存在/);
  assert.deepStrictEqual(readBundles(store),
    ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/missing']);
});

test('恢复时源目录丢失会保留记录并返回错误', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a'], ['@test/a']);
  const guard = loadGuard(store);
  guard.quarantine('上次启动未完成');
  // 手工删掉隔离目录里的包（文件和目录都移除），模拟半恢复/文件丢失。
  for (const file of [...store.files.keys()]) {
    if (file.includes('/plugin-quarantine/')) store.files.delete(file);
  }
  for (const dir of [...store.dirs]) {
    if (dir.includes('/plugin-quarantine/')) store.dirs.delete(dir);
  }
  const error = guard.restoreLastQuarantine();
  assert.match(error, /恢复未完成/);
  assert.strictEqual(guard.hasQuarantine(), true);
  assert.strictEqual(guard.quarantineCount(), 1);
});

test('崩溃导致的隔离只自动恢复一次，插件失败导致的隔离不自动恢复', () => {
  const crashStore = makeStore();
  seedProfile(crashStore, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a'], ['@test/a']);
  const crashGuard = loadGuard(crashStore);
  crashGuard.quarantine('上次启动未完成');
  assert.strictEqual(crashGuard.canAutoRestore(), true);
  crashGuard.markAutoRestoreAttempted();
  assert.strictEqual(crashGuard.canAutoRestore(), false);

  const pluginStore = makeStore();
  seedProfile(pluginStore, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a'], ['@test/a']);
  const pluginGuard = loadGuard(pluginStore);
  pluginGuard.quarantine('Cannot find module @test/a');
  assert.strictEqual(pluginGuard.canAutoRestore(), false);
});

test('quarantine 拒绝非法包名（路径遍历与绝对路径）', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '../escape', '/etc/passwd'], []);
  const guard = loadGuard(store);
  const result = guard.quarantine('上次启动未完成');
  assert.deepStrictEqual(result.moved, []);
  assert.match(result.error, /非法包名/);
});

test('quarantine 清理第三方 cordis.patch.yml 并保留内置项，restore 时完整还原', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a'], ['@test/a']);
  const patchFile = '/files/harness-home/profiles/web/cordis.patch.yml';
  const originalPatch = [
    '# builtin',
    '- name: "@deepseek-ai/dsh-harmony-compat"',
    '  config: {}',
    '- name: "@test/a"',
    '  config: { enabled: true }',
    ''
  ].join('\n');
  putFile(store, patchFile, originalPatch);
  const guard = loadGuard(store);
  const res = guard.quarantine('上次启动未完成');
  assert.strictEqual(res.error, '');
  const cleaned = store.files.get(patchFile);
  assert.ok(cleaned.includes('@deepseek-ai/dsh-harmony-compat'));
  assert.ok(!cleaned.includes('@test/a'));

  const restoreErr = guard.restoreLastQuarantine();
  assert.strictEqual(restoreErr, '');
  assert.strictEqual(store.files.get(patchFile), originalPatch);
});

test('restore 拒绝超出 quarantineRoot 的恶意 record.dir', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app'], []);
  putFile(store, '/files/harness-home/plugin-quarantine.json', JSON.stringify({
    version: 2,
    records: [{
      time: '2026-01-01T00:00:00Z',
      reason: 'test',
      bundles: ['@test/a'],
      originalBundles: ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a'],
      dir: '/files/harness-home/plugin-quarantine/../../outside',
      failed: []
    }]
  }));
  const guard = loadGuard(store);
  const err = guard.restoreLastQuarantine();
  assert.match(err, /非法/);
});

test('restoreLastQuarantine 合并多次隔离记录', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a'], ['@test/a']);
  const guard = loadGuard(store);
  guard.quarantine('第一次');
  // 模拟第二次隔离另一个包
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/b'], ['@test/b']);
  // 手动调整第一条记录时间避免同毫秒目录冲突
  const st = JSON.parse(store.files.get('/files/harness-home/plugin-quarantine.json'));
  const oldDir = st.records[0].dir;
  const newDir = oldDir + '-first';
  store.dirs.delete(oldDir);
  store.dirs.add(newDir);
  for (const d of [...store.dirs]) {
    if (d.startsWith(oldDir + '/')) {
      store.dirs.delete(d);
      store.dirs.add(newDir + d.slice(oldDir.length));
    }
  }
  st.records[0].dir = newDir;
  putFile(store, '/files/harness-home/plugin-quarantine.json', JSON.stringify(st));
  guard.quarantine('第二次');
  assert.strictEqual(guard.quarantineCount(), 2);

  const err = guard.restoreLastQuarantine();
  assert.strictEqual(err, '');
  assert.strictEqual(guard.hasQuarantine(), false);
  const bundles = readBundles(store);
  assert.ok(bundles.includes('@test/a'));
  assert.ok(bundles.includes('@test/b'));
});

test('diagnose 拒绝 patch 中的 .. 路径遍历以及不合法 ELF/符号链接的 .node', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/bad'], ['@test/bad']);
  putFile(store, '/files/harness-home/profiles/web/node_modules/@test/bad/package.json', JSON.stringify({
    name: '@test/bad',
    dsh: { bundle: { patch: ['../escape.yml'] } }
  }));
  // 短文件 (< 20 字节)
  putFile(store, '/files/harness-home/profiles/web/node_modules/@test/bad/short.node', Buffer.from([0x7f, 0x45, 0x4c, 0x46]));
  // ELF32 (非 ELF64)
  const elf32 = Buffer.alloc(24);
  elf32[0] = 0x7f; elf32[1] = 0x45; elf32[2] = 0x4c; elf32[3] = 0x46;
  elf32[4] = 1; // 32-bit
  elf32[5] = 1; // little-endian
  elf32[18] = 183; elf32[19] = 0;
  putFile(store, '/files/harness-home/profiles/web/node_modules/@test/bad/arch32.node', elf32);
  // .node 符号链接必须拒绝
  putFile(store, '/files/harness-home/profiles/web/node_modules/@test/bad/linked.node', Buffer.alloc(24));
  store.symlinks.add('/files/harness-home/profiles/web/node_modules/@test/bad/linked.node');
  // 目录符号链接仅跳过递归（不报错，也不深入其下的文件）
  store.dirs.add('/files/harness-home/profiles/web/node_modules/@test/bad/linkdir');
  store.symlinks.add('/files/harness-home/profiles/web/node_modules/@test/bad/linkdir');
  putFile(store, '/files/harness-home/profiles/web/node_modules/@test/bad/linkdir/ignored.node', Buffer.from([1, 2]));
  // 非 .node 普通文件符号链接（如 node_modules/.bin/*）不报错
  putFile(store, '/files/harness-home/profiles/web/node_modules/@test/bad/node_modules/.bin/cli', '#!/bin/sh');
  store.symlinks.add('/files/harness-home/profiles/web/node_modules/@test/bad/node_modules/.bin/cli');

  const guard = loadGuard(store);
  const issues = guard.inspect();
  assert.ok(issues.some(i => i.includes('非法 patch 路径')), '应检测非法 patch 路径: ' + issues.join('; '));
  assert.ok(issues.some(i => i.includes('short.node')), '应检测截断 ELF: ' + issues.join('; '));
  assert.ok(issues.some(i => i.includes('arch32.node')), '应检测非 ELF64: ' + issues.join('; '));
  assert.ok(issues.some(i => i.includes('linked.node') && i.includes('符号链接')), '应拒绝 .node 符号链接: ' + issues.join('; '));
  assert.ok(!issues.some(i => i.includes('linkdir') || i.includes('ignored.node')), '目录符号链接应跳过递归: ' + issues.join('; '));
  assert.ok(!issues.some(i => i.includes('cli')), '非 .node 符号链接不应误报: ' + issues.join('; '));
});

test('restoreLastQuarantine 预检失败（目标已存在或跨记录同名冲突）时不触碰磁盘', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a', '@test/b'],
    ['@test/a', '@test/b']);
  const guard = loadGuard(store);
  guard.quarantine('第一次');
  // 模拟 @test/b 目标目录已存在
  ensureDir(store, '/files/harness-home/profiles/web/node_modules/@test/b');
  const st = JSON.parse(store.files.get('/files/harness-home/plugin-quarantine.json'));
  const qDir = st.records[0].dir;
  const err = guard.restoreLastQuarantine();
  assert.match(err, /目标目录已存在/);
  // @test/a 不应被提前搬离隔离目录
  assert.ok(store.dirs.has(qDir + '/@test+a'), '@test/a 应仍留在隔离目录');
  assert.ok(!store.dirs.has('/files/harness-home/profiles/web/node_modules/@test/a'), '@test/a 不应落到 profile');
  assert.strictEqual(guard.hasQuarantine(), true);

  // 测试跨记录同名包冲突
  const dupStore = makeStore();
  seedProfile(dupStore, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app'], []);
  ensureDir(dupStore, '/files/harness-home/plugin-quarantine/r1/@test+a');
  ensureDir(dupStore, '/files/harness-home/plugin-quarantine/r2/@test+a');
  putFile(dupStore, '/files/harness-home/plugin-quarantine.json', JSON.stringify({
    version: 2,
    records: [
      { time: 't1', reason: 'r1', bundles: ['@test/a'], originalBundles: ['@test/a'], dir: '/files/harness-home/plugin-quarantine/r1', failed: [] },
      { time: 't2', reason: 'r2', bundles: ['@test/a'], originalBundles: ['@test/a'], dir: '/files/harness-home/plugin-quarantine/r2', failed: [] }
    ]
  }));
  const dupGuard = loadGuard(dupStore);
  const dupErr = dupGuard.restoreLastQuarantine();
  assert.match(dupErr, /同名包冲突/);
  assert.ok(dupStore.dirs.has('/files/harness-home/plugin-quarantine/r1/@test+a'));
  assert.ok(dupStore.dirs.has('/files/harness-home/plugin-quarantine/r2/@test+a'));
  assert.ok(!dupStore.dirs.has('/files/harness-home/profiles/web/node_modules/@test/a'));
});

test('restoreLastQuarantine 搬移中途失败时逆序回滚已搬移包', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/a', '@test/b'],
    ['@test/a', '@test/b']);
  const initGuard = loadGuard(store);
  initGuard.quarantine('第一次');
  const st = JSON.parse(store.files.get('/files/harness-home/plugin-quarantine.json'));
  const qDir = st.records[0].dir;

  const guard = loadGuard(store, {
    onRename(from, to) {
      if (to.endsWith('/@test/b')) {
        throw new Error('EACCES mock');
      }
    }
  });
  const err = guard.restoreLastQuarantine();
  assert.match(err, /已回滚/);
  assert.ok(store.dirs.has(qDir + '/@test+a'), '@test/a 应已逆序迁回隔离目录');
  assert.ok(store.dirs.has(qDir + '/@test+b'), '@test/b 应仍在隔离目录');
  assert.ok(!store.dirs.has('/files/harness-home/profiles/web/node_modules/@test/a'));
  assert.ok(!store.dirs.has('/files/harness-home/profiles/web/node_modules/@test/b'));
  assert.strictEqual(guard.hasQuarantine(), true);
});

test('quarantine 仅清理 cordis.patch.yml 时返回 patchQuarantined=true 且 restore 检查备份缺失', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app'], []);
  const patchFile = '/files/harness-home/profiles/web/cordis.patch.yml';
  putFile(store, patchFile, '- name: "@third/only-patch"\n  config: {}\n');
  const guard = loadGuard(store);
  const res = guard.quarantine('上次启动未完成');
  assert.deepStrictEqual(res.moved, []);
  assert.strictEqual(res.patchQuarantined, true);
  assert.strictEqual(res.error, '');

  const st = JSON.parse(store.files.get('/files/harness-home/plugin-quarantine.json'));
  store.files.delete(st.records[0].patchBackup);
  const err = guard.restoreLastQuarantine();
  assert.match(err, /patch 备份文件缺失/);
  assert.strictEqual(guard.hasQuarantine(), true);
});

test('inspect 拒绝非数组 dsh.bundle.patch 与非普通文件 .node', () => {
  const store = makeStore();
  seedProfile(store, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app', '@test/odd'], ['@test/odd']);
  putFile(store, '/files/harness-home/profiles/web/node_modules/@test/odd/package.json', JSON.stringify({
    name: '@test/odd',
    dsh: { bundle: { patch: 'not-an-array' } }
  }));
  const fifoPath = '/files/harness-home/profiles/web/node_modules/@test/odd/fifo.node';
  putFile(store, fifoPath, '');
  const code = ts.transpileModule(fs.readFileSync(sourcePath, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  const mod = { exports: {} };
  const baseIo = makeFileIo(store);
  const customIo = {
    ...baseIo,
    lstatSync(target) {
      const s = baseIo.lstatSync(target);
      if (target === fifoPath) {
        return { isDirectory: () => false, isFile: () => false, isSymbolicLink: () => false };
      }
      return s;
    }
  };
  new Function('require', 'module', 'exports', code)((name) => {
    if (name === '@kit.AbilityKit') return { common: {} };
    if (name === '@kit.CoreFileKit') return { fileIo: customIo };
    return require(name);
  }, mod, mod.exports);
  const guard = new mod.exports.PluginGuard({ filesDir: '/files' });
  const issues = guard.inspect();
  assert.ok(issues.some(i => i.includes('dsh.bundle.patch 必须是数组')), issues.join('; '));
  assert.ok(issues.some(i => i.includes('fifo.node') && i.includes('不是普通文件')), issues.join('; '));
});

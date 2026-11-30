'use strict';
// 构建脚本的静态契约。真机事故：某个 build_*.sh 的 WRAPS 里写了 shim 并不提供的
// fork/vfork/pipe/waitpid/wait，链接期生成 __wrap_* 引用；共享库允许未定义符号，
// 所以打包成功，到设备 dlopen 才报 "Error relocating ... __wrap_fork"（退出码 125）。
// 这里扫描所有构建脚本，而不是只盯某一个命令。
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '..');
const scriptsRoot = path.join(root, 'native/iec/scripts');
const common = fs.readFileSync(path.join(scriptsRoot, 'lib/common.sh'), 'utf8');
const shim = fs.readFileSync(path.join(root, 'native/iec/exec/shim.c'), 'utf8');

function shellScripts(dir) {
  const out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) out.push(...shellScripts(full));
    else if (entry.name.endsWith('.sh')) out.push(full);
  }
  return out;
}

function wrapArrays() {
  const found = [];
  for (const file of shellScripts(scriptsRoot)) {
    const text = fs.readFileSync(file, 'utf8');
    for (const match of text.matchAll(/WRAPS=\(([\s\S]*?)\)/g)) {
      found.push({ file: path.relative(root, file), names: match[1].split(/\s+/).filter(Boolean) });
    }
  }
  return found;
}

test('no build script wraps functions the exec shim never implements', () => {
  const arrays = wrapArrays();
  assert.ok(arrays.length > 0, '至少应扫描到一个 WRAPS 数组');
  for (const { file, names } of arrays) {
    for (const missing of ['fork', 'vfork', 'pipe', 'waitpid', 'wait']) {
      assert.ok(!names.includes(missing), `${file} must not wrap ${missing} (no __wrap_${missing})`);
    }
  }
});

test('the shim really has no fork/pipe wrappers (documents the constraint)', () => {
  for (const name of ['fork', 'pipe', 'waitpid']) {
    assert.doesNotMatch(shim, new RegExp('IEC_EXPORT\\(\\s*' + name + '\\s*\\)'));
  }
  assert.match(shim, /IEC_EXPORT\(\s*execve\s*\)/);
});

test('common.sh keeps the undefined-wrap guard for future build scripts', () => {
  assert.match(common, /iec_check_no_undefined_wraps\(\)/);
  assert.match(common, /__wrap_/);
});

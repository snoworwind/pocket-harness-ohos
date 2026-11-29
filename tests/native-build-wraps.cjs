'use strict';
// 构建脚本的静态契约。真机事故：build_make.sh 的 WRAPS 里写了 shim 并不提供的
// fork/vfork/pipe/waitpid/wait，链接期生成 __wrap_* 引用；共享库允许未定义符号，
// 所以打包成功，到设备 dlopen 才报 "Error relocating ... __wrap_fork"（退出码 125）。
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '..');
const make = fs.readFileSync(path.join(root, 'native/iec/scripts/optional/build_make.sh'), 'utf8');
const common = fs.readFileSync(path.join(root, 'native/iec/scripts/lib/common.sh'), 'utf8');
const shim = fs.readFileSync(path.join(root, 'native/iec/exec/shim.c'), 'utf8');

test('make does not wrap functions the exec shim never implements', () => {
  const wraps = /WRAPS=\(([\s\S]*?)\)\n/.exec(make);
  assert.ok(wraps, 'WRAPS array found');
  const names = wraps[1].split(/\s+/).filter(Boolean);
  // 这几个符号在 native/ 下没有任何 __wrap_ 实现。
  for (const missing of ['fork', 'vfork', 'pipe', 'waitpid', 'wait']) {
    assert.ok(!names.includes(missing), `${missing} must not be wrapped (no __wrap_${missing})`);
  }
  // exec 族仍然必须被 wrap：make 的子命令要经 IEC 执行服务，不能直接 execve。
  for (const needed of ['execve', 'execvp', 'execl']) assert.ok(names.includes(needed), needed);
});

test('the shim really has no fork/pipe wrappers (documents the constraint)', () => {
  for (const name of ['fork', 'pipe', 'waitpid']) {
    assert.doesNotMatch(shim, new RegExp('IEC_EXPORT\\(\\s*' + name + '\\s*\\)'));
  }
  assert.match(shim, /IEC_EXPORT\(\s*execve\s*\)/);
});

test('make build fails loudly when a wrapped symbol is missing from the link', () => {
  assert.match(common, /iec_check_no_undefined_wraps\(\)/);
  assert.match(common, /__wrap_/);
  assert.match(make, /iec_check_no_undefined_wraps "\$CLANG_DIR\/llvm-nm" "\$OUT_DIR\/libmakecmd\.so"/);
});

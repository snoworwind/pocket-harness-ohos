'use strict';
// POSIX-only 套件的测试入口。
//
// relay / mailbox / credential publication 这些代码依赖设备（Linux）才有的文件语义：
// 只读描述符上的 fsync（Windows 返回 EPERM）、符号链接与硬链接、0600/0700 权限、
// process.getuid()。它们在 Windows 上不是逻辑错误而是环境不支持，硬跑只会得到
// 一堆假失败，还会把「整套测试挂死」的噪音混进来。
//
// 用法（CJS）：
//   const test = require('./posix-only.cjs');
// 用法（ESM）：
//   import test from '../tests/posix-only.cjs';
//
// Linux/CI/设备上行为与 node:test 完全一致；Windows 上整组标 skip 并给出原因。
const nodeTest = require('node:test');

const reason = process.platform === 'win32'
  ? 'requires POSIX file semantics (run on Linux/WSL or the device)'
  : false;

function test(name, options, fn) {
  if (typeof options === 'function') return nodeTest(name, { skip: reason }, options);
  const merged = reason === false ? { ...options } : { ...options, skip: options.skip === undefined ? reason : options.skip };
  return nodeTest(name, merged, fn);
}

// 部分用例自己带 skip 条件（例如只在特定版本跳过），保留它们。
test.skipReason = reason;
test.posixOnly = reason !== false;
module.exports = test;

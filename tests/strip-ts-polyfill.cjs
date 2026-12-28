const test = require('node:test');
const assert = require('node:assert/strict');
const cp = require('node:child_process');
const path = require('node:path');
const vm = require('node:vm');

const Module = require('node:module');

const PRELOAD = path.join(__dirname, '..', 'entry', 'src', 'main', 'resources', 'rawfile', 'harmony', 'runtime-preload.cjs');
const SKIP_REASON = typeof Module.stripTypeScriptTypes === 'function'
  ? false
  : 'requires Node.js with module.stripTypeScriptTypes (22.13+ / 24+ / 26+)';

function runStrip(code, extraArgs = []) {
  const res = cp.spawnSync(
    process.execPath,
    [
      ...extraArgs,
      '--require', PRELOAD,
      '--input-type=module',
      '-e',
      'import { stripTypeScriptTypes } from "node:module"; process.stdout.write(stripTypeScriptTypes(process.env.TEST_CODE));',
    ],
    {
      env: { ...process.env, DSH_FORCE_STRIP_TS_POLYFILL: '1', TEST_CODE: code },
      encoding: 'utf8',
    },
  );
  assert.equal(res.status, 0, `strip failed: ${res.stderr}`);
  return res.stdout;
}

test('纯 JS 快路径原样返回（不破坏三元表达式、对象字面量、模板字符串与正则）', { skip: SKIP_REASON }, () => {
  const js = [
    'const ok = true ? { a: 1, b: "x: number" } : { a: 2 };',
    'const re = /foo: bar/g;',
    'const s = `val=${ok.a}`;',
  ].join('\n');
  assert.equal(runStrip(js), js);
});

test('可擦除 TypeScript 语法被等长替换为空格并可被 JS 引擎直接解析执行', { skip: SKIP_REASON }, () => {
  const ts = [
    'interface Item { id: string; count: number; }',
    'type Pair<T> = [T, T];',
    'const x: number = 40;',
    'const m = new Map<string, number>();',
    'function add<T>(a: number, b?: number): number {',
    '  const res = (a + (b ?? 2)) as number;',
    '  return res satisfies number;',
    '}',
    'const arrow = (s: string): number => s.length;',
    'm.set("k", add(x));',
    'm.get("k") + arrow("hi");',
  ].join('\n');
  const stripped = runStrip(ts);
  assert.equal(stripped.length, ts.length, 'must preserve exact character length');
  assert.equal(stripped.split('\n').length, ts.split('\n').length, 'must preserve line count');
  const value = vm.runInNewContext(stripped);
  assert.equal(value, 44);
});

test('PTC scoped-repl 直接擦除包含顶层 await 的程序并保留 inspect 输出', { skip: SKIP_REASON }, async () => {
  const program = [
    'const result: number = await Promise.resolve(42);',
    'inspect({ total: result as number });',
  ].join('\n');
  const stripped = runStrip(program, ['--jitless']);
  assert.deepEqual(stripped.split('\n').map(line => line.length), program.split('\n').map(line => line.length));
  const output = [];
  await vm.runInNewContext(`(async () => {\n${stripped}\n})()`, {
    inspect: value => output.push({ ...value })
  });
  assert.deepEqual(output, [{ total: 42 }]);
});

test('兼容旧版 PTC 的 STRIP_PREFIX + program + STRIP_SUFFIX 切片协议', { skip: SKIP_REASON }, () => {
  const STRIP_PREFIX = 'async function __dsh_program__() {\n';
  const STRIP_SUFFIX = '\n}';
  const program = 'const total: number = 10 + 20;\nreturn { total: total as number };';
  const wrapped = STRIP_PREFIX + program + STRIP_SUFFIX;
  const stripped = runStrip(wrapped);
  assert.equal(stripped.length, wrapped.length);
  const body = stripped.slice(35, stripped.length - 2);
  assert.equal(body.length, program.length);
  const fn = new vm.Script(`(async () => {\n${body}\n})()`).runInNewContext({});
  return fn.then((out) => {
    assert.deepEqual({ ...out }, { total: 30 });
  });
});

test('--jitless 模式下 ESM import { stripTypeScriptTypes } 不再抛 ERR_WEBASSEMBLY_NOT_SUPPORTED', { skip: SKIP_REASON }, () => {
  const program = 'const n: number = 7; n * 6;';
  const stripped = runStrip(program, ['--jitless']);
  assert.equal(stripped.length, program.length);
  assert.equal(vm.runInNewContext(stripped), 42);
});

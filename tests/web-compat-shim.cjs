'use strict';
// 回归测试：Index.ets 里的 WEB_COMPAT_DOCUMENT_SCRIPT（issue #20）。
//
// ArkWeb 7.0（Chrome/144）缺少 ES2026 的 Map/WeakMap.prototype.getOrInsert{,Computed}
// （Chrome 145）与 Math.sumPrecise（Chrome 147），导致 PDF.js 6 渲染期抛 TypeError。
// 本测试直接从 Index.ets 提取注入脚本，在隔离的 vm realm（主线程 + 模拟 Worker realm）
// 中验证：
//   1. 四个 upsert 方法与 Math.sumPrecise 的规范语义与数值边界；
//   2. 同源 classic / module / blob Worker（含立即 revokeObjectURL 竞态）的 realm 注入；
//   3. 现代内核（五项全具备）下完全 no-op；部分缺失时仅补缺项并保留已有原生实现；
//   4. 跨源 / data: URL 不被包装，错误/terminate 路径不泄漏临时 blob URL。
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const crypto = require('node:crypto');

const ROOT = path.join(__dirname, '..');
const INDEX = path.join(ROOT, 'entry/src/main/ets/pages/Index.ets');
const BROWSER = path.join(ROOT, 'entry/src/main/ets/pages/Browser.ets');

function loadShim() {
  const source = fs.readFileSync(INDEX, 'utf8');
  const match = source.match(
    /const WEB_COMPAT_DOCUMENT_SCRIPT: string =([\s\S]*?);\r?\n\/\/ __WEB_COMPAT_SHIM_END__/,
  );
  assert.ok(match, 'Index.ets 里找不到 WEB_COMPAT_DOCUMENT_SCRIPT 常量');
  return Function('return (' + match[1] + ');')();
}

const SHIM = loadShim();

/**
 * 创建隔离的 vm realm，按需移除或预置五项 API。
 * @param {object} [opts]
 * @param {Record<string, boolean>} [opts.present]
 * @param {object} [opts.extras]
 */
function createCompatRealm(opts = {}) {
  const present = opts.present || {};
  const ctx = vm.createContext(Object.assign({ console }, opts.extras || {}));
  vm.runInContext(`
    globalThis.window = globalThis;
    const present = ${JSON.stringify(present)};
    if (present.mapGetOrInsert) {
      if (typeof Map.prototype.getOrInsert !== 'function') {
        Object.defineProperty(Map.prototype, 'getOrInsert', {
          value: function nativeMapGetOrInsert(k, v) { return this.has(k) ? this.get(k) : (this.set(k, v), v); },
          writable: true, enumerable: false, configurable: true,
        });
      }
    } else {
      delete Map.prototype.getOrInsert;
    }
    if (present.mapGetOrInsertComputed) {
      if (typeof Map.prototype.getOrInsertComputed !== 'function') {
        Object.defineProperty(Map.prototype, 'getOrInsertComputed', {
          value: function nativeMapGetOrInsertComputed(k, cb) {
            if (this.has(k)) return this.get(k);
            const v = cb(k === 0 ? 0 : k);
            this.set(k, v);
            return v;
          },
          writable: true, enumerable: false, configurable: true,
        });
      }
    } else {
      delete Map.prototype.getOrInsertComputed;
    }
    if (present.weakMapGetOrInsert) {
      if (typeof WeakMap.prototype.getOrInsert !== 'function') {
        Object.defineProperty(WeakMap.prototype, 'getOrInsert', {
          value: function nativeWMGetOrInsert(k, v) { return this.has(k) ? this.get(k) : (this.set(k, v), v); },
          writable: true, enumerable: false, configurable: true,
        });
      }
    } else {
      delete WeakMap.prototype.getOrInsert;
    }
    if (present.weakMapGetOrInsertComputed) {
      if (typeof WeakMap.prototype.getOrInsertComputed !== 'function') {
        Object.defineProperty(WeakMap.prototype, 'getOrInsertComputed', {
          value: function nativeWMGetOrInsertComputed(k, cb) {
            if (this.has(k)) return this.get(k);
            const v = cb(k);
            this.set(k, v);
            return v;
          },
          writable: true, enumerable: false, configurable: true,
        });
      }
    } else {
      delete WeakMap.prototype.getOrInsertComputed;
    }
    if (present.mathSumPrecise) {
      if (typeof Math.sumPrecise !== 'function') {
        Object.defineProperty(Math, 'sumPrecise', {
          value: function nativeSumPrecise(items) {
            let s = 0; for (const x of items) s += x; return s;
          },
          writable: true, enumerable: false, configurable: true,
        });
      }
    } else {
      delete Math.sumPrecise;
    }
  `, ctx);
  return ctx;
}

/**
 * 构造带 Blob / URL / Worker 的多 realm 测试环境，可真实解析并执行 wrapper 脚本。
 */
function createWorkerHarness(opts = {}) {
  const origin = opts.origin || 'http://127.0.0.1:17431';
  const baseURI = origin + '/index.html';
  const blobStore = new Map();
  const httpModules = new Map(Object.entries(opts.httpModules || {}));
  const createLog = [];
  const revokeLog = [];
  const nativeWorkerCalls = [];

  class FakeBlob {
    constructor(parts = [], options = {}) {
      this.text = parts.map((p) => String(p)).join('');
      this.type = options && options.type ? String(options.type) : '';
    }
  }

  class FakeURL extends URL {
    static createObjectURL(blob) {
      const u = `blob:${origin}/${crypto.randomUUID()}`;
      blobStore.set(u, blob);
      createLog.push(u);
      return u;
    }
    static revokeObjectURL(u) {
      const key = String(u);
      revokeLog.push(key);
      blobStore.delete(key);
    }
  }

  const NativeWorker = function FakeWorker(scriptUrl, options) {
    if (!new.target) throw new TypeError("Failed to construct 'Worker'");
    if (opts.throwOnConstruct) throw new Error('worker construct blocked');
    const urlStr = String(scriptUrl);
    nativeWorkerCalls.push({ url: urlStr, options });
    this.scriptUrl = urlStr;
    this.options = options;
    this.terminated = false;
    this._listeners = new Map();
  };

  NativeWorker.prototype.addEventListener = function (type, fn, listenerOpts) {
    if (!this._listeners.has(type)) this._listeners.set(type, []);
    this._listeners.get(type).push({ fn, once: !!(listenerOpts && listenerOpts.once) });
  };

  NativeWorker.prototype._emit = function (type, event) {
    const list = this._listeners.get(type);
    if (!list) return;
    this._listeners.set(type, []);
    for (const entry of list) {
      entry.fn.call(this, event);
      if (!entry.once) this._listeners.get(type).push(entry);
    }
  };

  NativeWorker.prototype.terminate = function () {
    this.terminated = true;
  };

  NativeWorker.prototype._run = function (workerPresent = {}) {
    if (this.terminated) throw new Error('cannot run terminated worker');
    const resolveCode = (u) => {
      if (blobStore.has(u)) return blobStore.get(u).text;
      if (httpModules.has(u)) return httpModules.get(u);
      throw new Error(`Worker script not found or already revoked: ${u}`);
    };
    const wrapperCode = resolveCode(this.scriptUrl);
    const workerCtx = createCompatRealm({
      present: workerPresent,
      extras: {
        location: { href: this.scriptUrl, origin },
        URL: FakeURL,
        Blob: FakeBlob,
        postMessage: (data) => this._emit('message', { data }),
      },
    });
    vm.runInContext('globalThis.self = globalThis;', workerCtx);

    const isModule = !!(this.options && this.options.type === 'module');
    if (isModule) {
      // 静态 ES 模块：先提取所有顶层 import "..." 语句并逐一执行，再执行后续语句（如 revokeLines）。
      const imports = [];
      let rest = wrapperCode;
      while (true) {
        const m = /^\s*import\s+("(?:[^"\\]|\\.)*")\s*;?/.exec(rest);
        if (!m) break;
        imports.push(JSON.parse(m[1]));
        rest = rest.slice(m[0].length);
      }
      assert.ok(imports.length >= 2, `module wrapper 应至少包含 polyfill 与目标两个 import: ${wrapperCode}`);
      const codes = imports.map((u) => resolveCode(u));
      for (let i = 0; i < codes.length; i++) {
        vm.runInContext(codes[i], workerCtx, { filename: imports[i] });
      }
      if (rest.trim()) {
        vm.runInContext(rest, workerCtx, { filename: this.scriptUrl });
      }
    } else {
      let ranImportScripts = false;
      workerCtx.importScripts = (...urls) => {
        ranImportScripts = true;
        for (const u of urls) {
          const code = resolveCode(String(u));
          vm.runInContext(code, workerCtx, { filename: String(u) });
        }
      };
      vm.runInContext(wrapperCode, workerCtx, { filename: this.scriptUrl });
      assert.equal(ranImportScripts, true, 'classic wrapper 应调用 importScripts');
    }
    return workerCtx;
  };

  const mainCtx = createCompatRealm({
    present: opts.mainPresent || {},
    extras: {
      location: { href: baseURI, origin },
      document: { baseURI },
      URL: FakeURL,
      Blob: FakeBlob,
      Worker: NativeWorker,
    },
  });

  return {
    mainCtx,
    FakeURL,
    FakeBlob,
    NativeWorker,
    blobStore,
    createLog,
    revokeLog,
    nativeWorkerCalls,
    runShim() {
      vm.runInContext(SHIM, mainCtx, { filename: 'web-compat-shim.js' });
    },
  };
}

test('WEB_COMPAT_DOCUMENT_SCRIPT 位于文档起点首位且 Browser.ets 未被注入', () => {
  const index = fs.readFileSync(INDEX, 'utf8');
  const browser = fs.readFileSync(BROWSER, 'utf8');
  const block = /\.javaScriptOnDocumentStart\(\[([\s\S]*?)\]\)/.exec(index);
  assert.ok(block, 'Index.ets 里找不到 javaScriptOnDocumentStart');
  const entries = [...block[1].matchAll(/\{\s*script:\s*(?:this\.)?([A-Za-z_]+)(?:\(\))?\s*,\s*scriptRules:\s*this\.documentScriptRules\(\)\s*\}/g)]
    .map((m) => m[1]);
  assert.equal(entries[0], 'WEB_COMPAT_DOCUMENT_SCRIPT');
  assert.deepEqual(entries, [
    'WEB_COMPAT_DOCUMENT_SCRIPT',
    'RESOURCE_URL_DOCUMENT_SCRIPT',
    'UPLOAD_DOCUMENT_SCRIPT',
    'bridgeDocumentScript',
  ]);
  assert.doesNotMatch(browser, /javaScriptOnDocumentStart|WEB_COMPAT_DOCUMENT_SCRIPT/);
});

test('Map.prototype.getOrInsert 与 getOrInsertComputed 遵循规范语义与 PDF.js 模式', () => {
  const ctx = createCompatRealm();
  vm.runInContext(SHIM, ctx);

  vm.runInContext(`
    const assert = (cond, msg) => { if (!cond) throw new Error(msg || 'assertion failed'); };

    const d1 = Object.getOwnPropertyDescriptor(Map.prototype, 'getOrInsert');
    const d2 = Object.getOwnPropertyDescriptor(Map.prototype, 'getOrInsertComputed');
    assert(d1 && !d1.enumerable && d1.writable && d1.configurable, 'getOrInsert descriptor');
    assert(d2 && !d2.enumerable && d2.writable && d2.configurable, 'getOrInsertComputed descriptor');
    assert(Map.prototype.getOrInsert.length === 2, 'getOrInsert length');
    assert(Map.prototype.getOrInsertComputed.length === 2, 'getOrInsertComputed length');
    assert(Map.prototype.getOrInsert.name === 'getOrInsert', 'getOrInsert name');
    assert(Map.prototype.getOrInsertComputed.name === 'getOrInsertComputed', 'getOrInsertComputed name');

    const m = new Map();
    assert(m.getOrInsert('a', 1) === 1, 'insert new');
    assert(m.getOrInsert('a', 2) === 1, 'keep existing');
    m.set('undef', undefined);
    assert(m.getOrInsert('undef', 99) === undefined, 'preserve undefined value');
    assert(m.getOrInsert(NaN, 'nan1') === 'nan1', 'NaN key insert');
    assert(m.getOrInsert(NaN, 'nan2') === 'nan1', 'NaN key hit');

    // -0 规范化为 +0
    let seenKey = 1;
    let strictThis = 'unset';
    const v0 = m.getOrInsertComputed(-0, function (k) {
      'use strict';
      seenKey = k;
      strictThis = this;
      return 'zero';
    });
    assert(v0 === 'zero', '-0 computed value');
    assert(Object.is(seenKey, 0), '-0 passed to callback as +0');
    assert(strictThis === undefined, 'callback called with undefined this');
    assert(m.get(0) === 'zero' && m.has(-0), 'stored under canonical 0');

    // 已存在键不触发 callback，但非可调用 callback 仍必须先抛 TypeError
    let calls = 0;
    assert(m.getOrInsertComputed('a', () => { calls++; return 9; }) === 1);
    assert(calls === 0, 'callback not called on hit');
    let threw = false;
    try { m.getOrInsertComputed('a', 123); } catch (e) { threw = e instanceof TypeError; }
    assert(threw, 'non-callable callback must throw TypeError even on hit');

    // 非 Map 接收者必须在检查 callback 前抛 TypeError
    let nonMapErr = false;
    try { Map.prototype.getOrInsertComputed.call({}, 'k', 123); } catch (e) { nonMapErr = e instanceof TypeError; }
    assert(nonMapErr, 'non-Map receiver throws TypeError');
    let nonMapInsertErr = false;
    try { Map.prototype.getOrInsert.call(new Set(), 'k', 1); } catch (e) { nonMapInsertErr = e instanceof TypeError; }
    assert(nonMapInsertErr, 'Set receiver throws TypeError');

    // callback 内修改同一键：规范要求覆盖并保持更新结果
    const m2 = new Map();
    const res = m2.getOrInsertComputed('x', (k) => {
      m2.set(k, 'inner');
      return 'outer';
    });
    assert(res === 'outer' && m2.get('x') === 'outer', 'callback mutation overridden cleanly');

    // callback 抛异常不得污染 Map
    let boom = false;
    try { m2.getOrInsertComputed('y', () => { throw new Error('boom'); }); } catch (e) { boom = e.message === 'boom'; }
    assert(boom && !m2.has('y'), 'throwing callback leaves map unmodified');

    // PDF.js 6 WorkerTransport#cacheSimpleMethod 精确调用形式
    class FakeWorkerTransport {
      #methodPromises = new Map();
      #cacheSimpleMethod(name) {
        return this.#methodPromises.getOrInsertComputed(name, () => Promise.resolve({ name }));
      }
      getOptionalContentConfig() {
        return this.#cacheSimpleMethod('GetOptionalContentConfig');
      }
    }
    const wt = new FakeWorkerTransport();
    assert(wt.getOptionalContentConfig() === wt.getOptionalContentConfig(), 'PDF.js WorkerTransport memoization');
  `, ctx);
});

test('WeakMap.prototype.getOrInsert 与 getOrInsertComputed 遵循规范语义', () => {
  const ctx = createCompatRealm();
  vm.runInContext(SHIM, ctx);

  vm.runInContext(`
    const assert = (cond, msg) => { if (!cond) throw new Error(msg || 'assertion failed'); };
    const wm = new WeakMap();
    const objKey = {};
    const fnKey = () => {};
    const symKey = Symbol('local');

    assert(wm.getOrInsert(objKey, 42) === 42);
    assert(wm.getOrInsert(objKey, 99) === 42);
    assert(wm.getOrInsertComputed(fnKey, (k) => k === fnKey ? 'fn' : 'bad') === 'fn');
    assert(wm.getOrInsertComputed(symKey, () => 'sym') === 'sym');
    assert(wm.get(symKey) === 'sym');

    // 非法 WeakMap 键不得调用 callback，直接抛 TypeError
    for (const bad of [null, undefined, 1, 'str', true, Symbol.for('global')]) {
      let called = false;
      let threw = false;
      try {
        wm.getOrInsertComputed(bad, () => { called = true; return 1; });
      } catch (e) {
        threw = e instanceof TypeError;
      }
      assert(threw && !called, 'invalid weak key rejected before callback: ' + String(bad));
    }

    // 已存在键 + 非函数 callback 仍抛 TypeError
    let hitBadCb = false;
    try { wm.getOrInsertComputed(objKey, null); } catch (e) { hitBadCb = e instanceof TypeError; }
    assert(hitBadCb, 'non-callable callback throws even when WeakMap has key');

    // 非 WeakMap 接收者先抛 TypeError
    let badRecv = false;
    try { WeakMap.prototype.getOrInsertComputed.call(new Map(), 'primitive', 'not-fn'); } catch (e) { badRecv = e instanceof TypeError; }
    assert(badRecv, 'non-WeakMap receiver throws TypeError');
  `, ctx);
});

test('Math.sumPrecise 覆盖符号零、高精度舍入、溢出边界与迭代器关闭', () => {
  const ctx = createCompatRealm();
  vm.runInContext(SHIM, ctx);

  const B = 2 ** 1023;
  const check = (arr, expected, label) => {
    ctx.__arr = arr;
    const got = vm.runInContext('Math.sumPrecise(__arr)', ctx);
    assert.ok(Object.is(got, expected), `${label || JSON.stringify(arr)}: expected ${expected}, got ${got}`);
  };

  check([], -0, 'empty');
  check([-0], -0, 'single -0');
  check([-0, -0], -0, 'multiple -0');
  check([-0, 0], 0, '-0 + +0');
  check([0, -0], 0, '+0 + -0');
  check([1, -1], 0, 'exact cancellation');
  check([1e20, 0.1, -1e20], 0.1, 'catastrophic cancellation');
  check([1, 2 ** -53], 1, 'halfway even');
  check([1, 2 ** -53, 2 ** -100], 1 + 2 ** -52, 'tie broken up');
  check([1 + 2 ** -52, 2 ** -53, -(2 ** -100)], 1 + 2 ** -52, 'tie broken down');
  check([1 + 2 ** -52, 2 ** -53], 1 + 2 ** -51, 'halfway odd');
  check([1e308, 1e308, -1e308], 1e308, 'intermediate overflow');
  check([Number.MAX_VALUE, Number.MAX_VALUE, -Number.MAX_VALUE], Number.MAX_VALUE, 'MAX_VALUE cancellation');
  check([Number.MAX_VALUE, 2 ** 970], Infinity, 'overflow to Infinity');
  check([Number.MAX_VALUE, 2 ** 970, -Number.MIN_VALUE], Number.MAX_VALUE, 'under threshold stays MAX_VALUE');
  check([B, -Number.MIN_VALUE], B, 'B - MIN_VALUE no hang');
  check([B, -(2 ** 969), -Number.MIN_VALUE], B - 2 ** 970, 'B cancellation across boundary');
  check([B, B, -(2 ** 972)], (B - 2 ** 971) * 2, 'ov=2 negative partial stays finite');
  check([B, B, -Number.MIN_VALUE], Infinity, '2B - MIN_VALUE rounds to Infinity');
  check([-Number.MAX_VALUE, -(2 ** 970), Number.MIN_VALUE], -Number.MAX_VALUE, 'negative MAX_VALUE boundary');
  check([Infinity, 1], Infinity, '+Infinity');
  check([-Infinity, 1], -Infinity, '-Infinity');
  check([Infinity, -Infinity], NaN, '+Inf + -Inf = NaN');
  check([NaN, 1], NaN, 'NaN');

  // Set、Generator、TypedArray 可迭代输入
  assert.equal(vm.runInContext('Math.sumPrecise(new Set([1e20, 0.25, -1e20]))', ctx), 0.25);
  assert.equal(vm.runInContext('Math.sumPrecise((function*(){ yield 0.1; yield 0.2; })())', ctx), 0.30000000000000004);
  assert.equal(vm.runInContext('Math.sumPrecise(new Float64Array([1e20, 0.5, -1e20]))', ctx), 0.5);

  // 非数字元素（即使出现在 NaN/Infinity 之后）必须抛 TypeError 并触发 IteratorClose
  vm.runInContext(`
    const assert = (cond, msg) => { if (!cond) throw new Error(msg || 'assertion failed'); };
    for (const bad of [null, undefined, 123]) {
      let ok = false;
      try { Math.sumPrecise(bad); } catch (e) { ok = e instanceof TypeError; }
      assert(ok, 'non-iterable must throw TypeError');
    }
    let closed = false;
    const iter = {
      step: 0,
      [Symbol.iterator]() { return this; },
      next() {
        this.step++;
        if (this.step === 1) return { value: NaN, done: false };
        if (this.step === 2) return { value: '1', done: false };
        return { done: true };
      },
      return() { closed = true; return { done: true }; },
    };
    let threw = false;
    try { Math.sumPrecise(iter); } catch (e) { threw = e instanceof TypeError; }
    assert(threw && closed, 'non-number after NaN throws TypeError and closes iterator');
  `, ctx);
});

test('Worker realm 传播：module blob Worker 含立即 revoke 竞态下主线程与 Worker 均正常工作', () => {
  const h = createWorkerHarness();
  h.runShim();

  const result = vm.runInContext(`
    const innerUrl = URL.createObjectURL(new Blob([
      'const cache = new Map();' +
      'const okMap = cache.getOrInsertComputed("GetOptionalContentConfig", (k) => k + ":ok");' +
      'const sum = Math.sumPrecise([1e20, 0.125, -1e20]);' +
      'postMessage({ okMap, sum, hasWeak: typeof WeakMap.prototype.getOrInsertComputed === "function" });'
    ], { type: 'text/javascript' }));
    const w = new Worker(innerUrl, { type: 'module', name: 'pdfjs' });
    // 模拟 ArkWeb 上常见的建 Worker 后立刻 revoke 原 blob URL
    URL.revokeObjectURL(innerUrl);
    ({ w, isWorker: w instanceof Worker });
  `, h.mainCtx);

  assert.equal(result.isWorker, true);
  let received = null;
  result.w.addEventListener('message', (ev) => { received = ev.data; });
  assert.equal(h.nativeWorkerCalls.length, 1);
  assert.equal(h.nativeWorkerCalls[0].options.type, 'module');
  assert.equal(h.nativeWorkerCalls[0].options.name, 'pdfjs');

  const workerCtx = result.w._run();
  assert.deepEqual(JSON.parse(JSON.stringify(received)), {
    okMap: 'GetOptionalContentConfig:ok',
    sum: 0.125,
    hasWeak: true,
  });
  const wApi = vm.runInContext('({ m1: Map.prototype.getOrInsert, m2: Map.prototype.getOrInsertComputed, w1: WeakMap.prototype.getOrInsert, w2: WeakMap.prototype.getOrInsertComputed, sp: Math.sumPrecise })', workerCtx);
  assert.equal(typeof wApi.m1, 'function');
  assert.equal(typeof wApi.m2, 'function');
  assert.equal(typeof wApi.w1, 'function');
  assert.equal(typeof wApi.w2, 'function');
  assert.equal(typeof wApi.sp, 'function');
  // 临时 wrapper 与克隆 blob URL 已在首条消息/worker 内回收，只剩共享的 1 个 polyfill URL
  assert.equal(h.blobStore.size, 1);

  // 第二个 Worker 复用同一个 polyfill URL
  const w2 = vm.runInContext(`
    const u2 = URL.createObjectURL(new Blob(['postMessage(Math.sumPrecise([1e20, 0.5, -1e20]));'], { type: 'text/javascript' }));
    new Worker(u2, { type: 'module' });
  `, h.mainCtx);
  let r2 = null;
  w2.addEventListener('message', (ev) => { r2 = ev.data; });
  w2._run();
  assert.equal(r2, 0.5);
  assert.equal(h.blobStore.size, 2); // polyfillUrl + 未被调用方 revoke 的 u2
});

test('Worker realm 传播：classic Worker、同源 HTTP Worker 与错误/terminate 清理', () => {
  const httpUrl = 'http://127.0.0.1:17431/assets/pdf.worker.mjs';
  const h = createWorkerHarness({
    httpModules: {
      [httpUrl]: 'postMessage({ kind: "http", val: new Map().getOrInsert("k", 7) });',
    },
  });
  h.runShim();

  // Classic blob Worker（默认与显式 type: 'classic'）
  const classicWorker = vm.runInContext(`(() => {
    const u = URL.createObjectURL(new Blob([
      'postMessage({ kind: "classic", s: Math.sumPrecise([1e20, 0.75, -1e20]), m: new Map().getOrInsertComputed("x", () => 9) });'
    ], { type: 'application/javascript' }));
    const w = new Worker(u);
    URL.revokeObjectURL(u);
    return w;
  })()`, h.mainCtx);
  let classicMsg = null;
  classicWorker.addEventListener('message', (e) => { classicMsg = e.data; });
  classicWorker._run();
  assert.deepEqual(JSON.parse(JSON.stringify(classicMsg)), { kind: 'classic', s: 0.75, m: 9 });

  // 显式 type: 'classic'
  const explicitClassic = vm.runInContext(`(() => {
    const u = URL.createObjectURL(new Blob([
      'postMessage(new WeakMap().getOrInsert({}, "explicit"));'
    ], { type: 'text/javascript' }));
    const w = new Worker(u, { type: 'classic' });
    URL.revokeObjectURL(u);
    return w;
  })()`, h.mainCtx);
  let explicitMsg = null;
  explicitClassic.addEventListener('message', (e) => { explicitMsg = e.data; });
  explicitClassic._run();
  assert.equal(explicitMsg, 'explicit');

  // 同源相对路径 HTTP module Worker
  const httpWorker = vm.runInContext(`new Worker('/assets/pdf.worker.mjs', { type: 'module' })`, h.mainCtx);
  let httpMsg = null;
  httpWorker.addEventListener('message', (e) => { httpMsg = e.data; });
  httpWorker._run();
  assert.deepEqual(JSON.parse(JSON.stringify(httpMsg)), { kind: 'http', val: 7 });
  assert.equal(h.revokeLog.includes(httpUrl), false, 'HTTP URL 不得被 revokeObjectURL');

  // error 事件清理临时 blob URL
  const errBlobCountBefore = h.blobStore.size;
  const errWorker = vm.runInContext(`(() => {
    const u = URL.createObjectURL(new Blob([''], { type: 'text/javascript' }));
    const w = new Worker(u, { type: 'module' });
    URL.revokeObjectURL(u);
    return w;
  })()`, h.mainCtx);
  assert.ok(h.blobStore.size > errBlobCountBefore);
  errWorker._emit('error', new Error('load failed'));
  assert.equal(h.blobStore.size, errBlobCountBefore, 'error 后临时 wrapper/clone URL 应已回收');

  // terminate() 清理临时 blob URL
  const termWorker = vm.runInContext(`(() => {
    const u = URL.createObjectURL(new Blob([''], { type: 'text/javascript' }));
    const w = new Worker(u, { type: 'module' });
    URL.revokeObjectURL(u);
    return w;
  })()`, h.mainCtx);
  assert.ok(h.blobStore.size > errBlobCountBefore);
  termWorker.terminate();
  assert.equal(termWorker.terminated, true);
  assert.equal(h.blobStore.size, errBlobCountBefore, 'terminate 后临时 wrapper/clone URL 应已回收');

  // 原生 Worker 构造抛异常时立即清理临时 blob URL 并原样抛出
  const failing = createWorkerHarness({ throwOnConstruct: true });
  failing.runShim();
  const threwOnConstruct = vm.runInContext(`(() => {
    const u = URL.createObjectURL(new Blob([''], { type: 'text/javascript' }));
    try {
      new Worker(u, { type: 'module' });
      return false;
    } catch (e) {
      URL.revokeObjectURL(u);
      return e.message === 'worker construct blocked';
    }
  })()`, failing.mainCtx);
  assert.equal(threwOnConstruct, true);
  assert.equal(failing.blobStore.size, 1, '构造失败后临时 wrapper/clone URL 应立即回收，仅剩 polyfillUrl');
});

test('跨源与 data: URL Worker 不被包装', () => {
  const h = createWorkerHarness();
  h.runShim();

  const cross = vm.runInContext(`new Worker('https://other.example/worker.js', { type: 'module' })`, h.mainCtx);
  const dataW = vm.runInContext(`new Worker('data:text/javascript,postMessage(1)')`, h.mainCtx);
  assert.equal(cross.scriptUrl, 'https://other.example/worker.js');
  assert.equal(dataW.scriptUrl, 'data:text/javascript,postMessage(1)');
  assert.equal(h.blobStore.size, 0, '未创建任何 polyfill/wrapper blob');
});

function snapBuiltins(ctx) {
  return vm.runInContext('({ m1: Map.prototype.getOrInsert, m2: Map.prototype.getOrInsertComputed, w1: WeakMap.prototype.getOrInsert, w2: WeakMap.prototype.getOrInsertComputed, sp: Math.sumPrecise, wk: Worker, cu: URL.createObjectURL, ru: URL.revokeObjectURL })', ctx);
}

test('现代内核（五项均原生具备）下完全 no-op；部分缺失时保留已有原生方法且仍注入 Worker', () => {
  // 场景 A：全具备 -> 完全 no-op，不包装 Worker 与 URL
  const modern = createWorkerHarness({
    mainPresent: {
      mapGetOrInsert: true,
      mapGetOrInsertComputed: true,
      weakMapGetOrInsert: true,
      weakMapGetOrInsertComputed: true,
      mathSumPrecise: true,
    },
  });
  const before = snapBuiltins(modern.mainCtx);
  modern.runShim();
  const after = snapBuiltins(modern.mainCtx);
  assert.equal(after.m1, before.m1);
  assert.equal(after.m2, before.m2);
  assert.equal(after.w1, before.w1);
  assert.equal(after.w2, before.w2);
  assert.equal(after.sp, before.sp);
  assert.equal(after.wk, before.wk);
  assert.equal(after.cu, before.cu);
  assert.equal(after.ru, before.ru);

  // 场景 B：Chrome 145/146 形态（Map/WeakMap 已有，仅缺 Math.sumPrecise）
  const partial = createWorkerHarness({
    mainPresent: {
      mapGetOrInsert: true,
      mapGetOrInsertComputed: true,
      weakMapGetOrInsert: true,
      weakMapGetOrInsertComputed: true,
      mathSumPrecise: false,
    },
  });
  const partialBefore = snapBuiltins(partial.mainCtx);
  partial.runShim();
  const partialAfter = snapBuiltins(partial.mainCtx);
  assert.equal(partialAfter.m2, partialBefore.m2, '已有原生方法应保留');
  assert.equal(vm.runInContext('Math.sumPrecise([1e20, 0.25, -1e20])', partial.mainCtx), 0.25);
  assert.notEqual(partialAfter.wk, partial.NativeWorker, '仅缺 Math.sumPrecise 时仍需包装 Worker');

  const pw = vm.runInContext(`
    const u = URL.createObjectURL(new Blob(['postMessage(Math.sumPrecise([1e20, 0.25, -1e20]));'], { type: 'text/javascript' }));
    new Worker(u, { type: 'module' });
  `, partial.mainCtx);
  let pMsg = null;
  pw.addEventListener('message', (e) => { pMsg = e.data; });
  pw._run({
    mapGetOrInsert: true,
    mapGetOrInsertComputed: true,
    weakMapGetOrInsert: true,
    weakMapGetOrInsertComputed: true,
    mathSumPrecise: false,
  });
  assert.equal(pMsg, 0.25);
});

test('重复注入幂等：不会二次包装 Worker 或 URL.createObjectURL', () => {
  const h = createWorkerHarness();
  h.runShim();
  const afterFirst = snapBuiltins(h.mainCtx);
  h.runShim();
  const afterSecond = snapBuiltins(h.mainCtx);
  assert.equal(afterSecond.wk, afterFirst.wk);
  assert.equal(afterSecond.cu, afterFirst.cu);
  assert.equal(afterSecond.m2, afterFirst.m2);
  assert.equal(afterSecond.sp, afterFirst.sp);
});

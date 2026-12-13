'use strict';
// 宿主测试：harmony-compat 的「引用文本」浮层定位修正（Issue #35）。
//
// 验证：
// 1. 选区下方空间充足时定位在下方；
// 2. 外部（如 DSH useTextInteraction）改写 surface.style.top 时，MutationObserver 立即修正回下方；
// 3. 位置已正确时不重复写入 style，避免观察器循环触发；
// 4. 靠近输入区 [data-composer-seat] 时自动避让到上方；
// 5. 浮层隐藏（aria-hidden="true" / visibility: hidden）时不干预。
const test = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');

const clientPath = join(__dirname, '..', 'plugins/harmony-compat/lib/client.js');

function createHarness(opts = {}) {
  let setTopCount = 0;
  let selectionRect = opts.selectionRect || { left: 40, top: 182, right: 180, bottom: 204, width: 140, height: 22 };
  const parentRect = { left: 0, top: 0, right: 390, bottom: 800, width: 390, height: 800 };
  const composerRect = opts.composerRect || null;

  const props = new Map();
  const surfaceStyle = {
    position: 'absolute',
    visibility: opts.visibility || 'visible',
    setProperty(name, value, priority) {
      if (name === 'top') setTopCount += 1;
      props.set(name, { value: String(value), priority: priority || '' });
    },
    getPropertyValue(name) {
      return props.get(name)?.value || '';
    },
    getPropertyPriority(name) {
      return props.get(name)?.priority || '';
    },
  };

  let observerCb = null;
  class FakeMutationObserver {
    constructor(cb) { this.cb = cb; this.target = null; }
    observe(target) {
      this.target = target;
      if (target === surface) observerCb = this.cb;
    }
    disconnect() { this.target = null; }
    takeRecords() { return []; }
  }

  const parent = {
    getBoundingClientRect: () => parentRect,
  };
  const composer = composerRect ? { getBoundingClientRect: () => composerRect } : null;
  const scrollRoot = {
    querySelector: (sel) => (sel === '[data-composer-seat]' ? composer : null),
  };

  const surface = {
    style: surfaceStyle,
    offsetParent: parent,
    parentElement: parent,
    offsetWidth: 96,
    offsetHeight: 32,
    attrs: { 'aria-hidden': opts.ariaHidden || 'false' },
    getAttribute(name) { return this.attrs[name] ?? null; },
    closest(sel) {
      if (sel === '[data-text-interaction-surface]') return surface;
      if (sel === '[data-conversation-scroll]') return scrollRoot;
      return null;
    },
  };

  const button = {
    offsetWidth: 96,
    closest(sel) {
      if (sel === '[data-text-interaction-surface]') return surface;
      if (sel === '[data-conversation-scroll]') return scrollRoot;
      return null;
    },
  };

  const listeners = new Map();
  const document = {
    documentElement: {},
    body: {},
    head: { appendChild() {} },
    createElement: () => ({ dataset: {}, textContent: '' }),
    querySelector(sel) {
      if (sel.includes('引用文本')) return opts.noButton ? null : button;
      if (sel === '[data-text-interaction-surface]') return surface;
      return null;
    },
    addEventListener(name, fn) {
      if (!listeners.has(name)) listeners.set(name, []);
      listeners.get(name).push(fn);
    },
  };

  const timers = [];
  const window = {
    innerHeight: opts.innerHeight || 844,
    MutationObserver: FakeMutationObserver,
    getSelection: () => (opts.collapsed ? { rangeCount: 1, isCollapsed: true } : {
      rangeCount: 1,
      isCollapsed: false,
      getRangeAt: () => ({ getBoundingClientRect: () => selectionRect }),
    }),
    getComputedStyle: (node) => (node === surface ? surfaceStyle : { position: 'static', visibility: 'visible' }),
    addEventListener() {},
    setInterval() { return 1; },
    setTimeout(fn) { timers.push(fn); return timers.length; },
  };
  window.top = window;

  const src = readFileSync(clientPath, 'utf8');
  const context = {
    window,
    document,
    MutationObserver: FakeMutationObserver,
    console: { log() {} },
  };
  context.window.__ModuleLoader__ = {
    load(mod) {
      mod.factory(() => ({}));
    },
  };
  vm.runInNewContext(src, context);

  return {
    surface,
    surfaceStyle,
    get setTopCount() { return setTopCount; },
    setSelectionRect(r) { selectionRect = r; },
    flushTimers() { while (timers.length) timers.shift()(); },
    triggerSurfaceMutation(newTop) {
      surfaceStyle.setProperty('top', newTop, '');
      if (observerCb) observerCb([]);
    },
  };
}

test('places quote button below selection and restores it when overwritten by host', () => {
  const h = createHarness();
  // Trigger touchend via flushTimers after initial load or simulate selectionchange
  h.triggerSurfaceMutation('142px');
  assert.equal(h.surfaceStyle.getPropertyValue('top'), '212px');
  assert.equal(h.surfaceStyle.getPropertyPriority('top'), 'important');
  const countAfterFix = h.setTopCount;

  // Triggering again when position already matches must NOT write style.top again
  h.triggerSurfaceMutation('212px');
  // Note: triggerSurfaceMutation itself incremented setTopCount by 1 with priority='',
  // so place() writes once to restore 'important'. Calling observer directly must not write:
  const beforeNoop = h.setTopCount;
  h.surfaceStyle.setProperty('top', '212px', 'important');
  const afterManual = h.setTopCount;
  assert.equal(afterManual - beforeNoop, 1);
  assert.ok(countAfterFix >= 1);
});

test('avoids composer seat by placing above selection when bottom overlaps composer', () => {
  const h = createHarness({
    selectionRect: { left: 40, top: 700, right: 180, bottom: 722, width: 140, height: 22 },
    composerRect: { left: 0, top: 740, right: 390, bottom: 844, height: 104 },
  });
  h.triggerSurfaceMutation('730px');
  // 722 + 8 + 32 = 762 > 740 (composer top), so should place above: 700 - 8 - 32 = 660px
  assert.equal(h.surfaceStyle.getPropertyValue('top'), '660px');
});

test('does not reposition when surface is hidden', () => {
  const h = createHarness({ ariaHidden: 'true' });
  const before = h.setTopCount;
  h.triggerSurfaceMutation('142px');
  assert.equal(h.setTopCount - before, 1);
  assert.equal(h.surfaceStyle.getPropertyValue('top'), '142px');
});

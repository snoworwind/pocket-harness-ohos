'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const source = fs.readFileSync('plugins/dsh-harmony-terminal/client.js', 'utf8');
assert.equal(source, fs.readFileSync('entry/src/main/resources/rawfile/tools/harmony-terminal/client.js', 'utf8'));

function createHarness({ nonce = 'test-nonce', child = false, fetch, hitTarget, schedule = setTimeout } = {}) {
  const messages = [];
  const registrations = [];
  const bodies = {};
  const injections = {};
  const closers = {};
  const cleanups = {};
  const timers = new Map();
  const documentListeners = new Map();
  const windowListeners = new Map();
  const rafQueue = new Map();
  let nextTimerId = 0;
  let nextRafId = 0;
  let sidebarOpen = false;
  let openedTabs = 0;
  let closedCount = 0;
  const closedTabs = [];
  const sidebarTabs = [];

  let currentElement = null;
  let currentEffects = [];
  let hookStates = [];
  let hookIndex = 0;

  function resetHooks(states) {
    hookStates = states;
    hookIndex = 0;
    currentEffects = [];
  }

  const React = {
    createElement: (type, props) => {
      if (props && props.ref && currentElement) props.ref.current = currentElement;
      return { type, props };
    },
    useRef: value => {
      const idx = hookIndex++;
      if (hookStates[idx] === undefined) hookStates[idx] = { current: value };
      return hookStates[idx];
    },
    useEffect: (fn, deps) => {
      const idx = hookIndex++;
      const prev = hookStates[idx];
      const changed = !prev || !deps || !prev.deps ||
        deps.length !== prev.deps.length ||
        deps.some((d, i) => !Object.is(d, prev.deps[i]));
      if (changed) {
        hookStates[idx] = { deps, cleanup: prev ? prev.cleanup : undefined };
        currentEffects.push({ idx, fn });
      }
    },
  };

  function makeElement(rect, { styles = {}, parentElement = null, closestMatch = false, connected = true } = {}) {
    const el = {
      nodeType: 1,
      isConnected: connected,
      parentElement,
      _styles: styles,
      getBoundingClientRect: () => rect,
      contains: node => node === el,
      closest: () => (closestMatch ? {} : null),
    };
    return el;
  }

  let hitOverride = hitTarget;
  const docEl = {
    nodeType: 1,
    _styles: { display: 'block', visibility: 'visible', opacity: '1', overflow: 'hidden' },
    getBoundingClientRect: () => ({ left: 0, top: 0, width: 0, height: 0, right: 0, bottom: 0 }),
    parentElement: null,
  };
  const bodyEl = {
    nodeType: 1,
    _styles: { display: 'block', visibility: 'visible', opacity: '1', overflow: 'hidden' },
    getBoundingClientRect: () => ({ left: 0, top: 0, width: 0, height: 0, right: 0, bottom: 0 }),
    parentElement: docEl,
  };
  const document = {
    sessionId: 'session-a',
    visibilityState: 'visible',
    documentElement: docEl,
    body: bodyEl,
    addEventListener(type, fn, capture = false) {
      const key = `${type}:${Boolean(capture)}`;
      if (!documentListeners.has(key)) documentListeners.set(key, new Set());
      documentListeners.get(key).add(fn);
    },
    removeEventListener(type, fn, capture = false) {
      const key = `${type}:${Boolean(capture)}`;
      if (documentListeners.has(key)) documentListeners.get(key).delete(fn);
    },
    querySelector(selector) {
      if (selector === '[aria-label="收起右侧边栏"]') return sidebarOpen ? currentElement : null;
      if (selector === '[data-conversation-session]') return { getAttribute: () => document.sessionId };
      return null;
    },
    elementFromPoint(x, y) {
      if (typeof hitOverride === 'function') return hitOverride(x, y, currentElement);
      return hitOverride !== undefined ? hitOverride : currentElement;
    },
  };

  const getComputedStyle = node => {
    const s = node && node._styles ? node._styles : {};
    const fallbackOv = s.overflow || 'visible';
    return Object.assign({
      display: 'block',
      visibility: 'visible',
      opacity: '1',
      position: 'static',
      overflow: fallbackOv,
      overflowX: s.overflowX || fallbackOv,
      overflowY: s.overflowY || fallbackOv,
    }, s);
  };

  const window = {
    __dshNonce: nonce,
    innerWidth: 800,
    innerHeight: 600,
    getComputedStyle,
    addEventListener(type, fn) {
      if (!windowListeners.has(type)) windowListeners.set(type, new Set());
      windowListeners.get(type).add(fn);
    },
    removeEventListener(type, fn) {
      if (windowListeners.has(type)) windowListeners.get(type).delete(fn);
    },
    setInterval(fn, ms) {
      const id = ++nextTimerId;
      timers.set(id, { fn, ms });
      return id;
    },
    clearInterval(id) {
      timers.delete(id);
    },
    requestAnimationFrame(fn) {
      const id = ++nextRafId;
      rafQueue.set(id, fn);
      return id;
    },
    cancelAnimationFrame(id) {
      rafQueue.delete(id);
    },
  };
  window.top = child ? {} : window;
  window.__ModuleLoader__ = {
    load(module) {
      const plugin = module.factory(name => {
        assert.equal(name, 'react');
        return React;
      });
      plugin.apply({
        effect(fn, name) { cleanups[name] = fn(); },
        inject() { /* 此环境没有 DSH 终端服务，原生标签仍应可用。 */ },
        sidebarRightTabs: { register(value) { registrations.push(value); } },
        sidebarRight: {
          registerCloseHandler(kind, fn) {
            closers[kind] = fn;
            return () => { if (closers[kind] === fn) delete closers[kind]; };
          },
          openTabIn(sessionId, kind) {
            openedTabs++;
            if (!sidebarTabs.some(tab => tab.sessionId === sessionId && tab.kind === kind)) {
              sidebarTabs.push({ id: 'tab-' + String(sidebarTabs.length + 1), sessionId: sessionId, kind: kind });
            }
          },
          tabsIn(sessionId) { return sidebarTabs.filter(tab => tab.sessionId === sessionId); },
          closeIn(sessionId, tabId) {
            const index = sidebarTabs.findIndex(tab => tab.sessionId === sessionId && tab.id === tabId);
            if (index >= 0) sidebarTabs.splice(index, 1);
            closedTabs.push(tabId);
          },
          openTab() { openedTabs++; },
          toggleExpanded() { sidebarOpen = !sidebarOpen; },
          isExpanded() { return sidebarOpen; },
        },
        slots: {
          inject(name, fn) { fn(); },
          register(options, component) {
            bodies[options.key] = component;
            injections[options.key] = options.inject;
          },
        },
      });
    },
  };

  vm.runInNewContext(source, {
    window,
    document,
    fetch, AbortController, setTimeout: schedule, clearTimeout,
    getComputedStyle,
    console: { log: text => messages.push(text) },
  });

  function mountBrowserStage({
    rect = { left: 10, top: 20, width: 300, height: 400, right: 310, bottom: 420 },
    tabInfo = { sidebar: { expanded: true, fullscreen: false }, panel: { id: 'p1', isFloating: false }, tab: { id: 't1', visible: true, actions: { close() { closedCount++; } } } },
    styles = {},
    parentElement = null,
    closestMatch = false,
  } = {}) {
    const el = makeElement(rect, { styles, parentElement, closestMatch });
    const states = [];
    const instance = {
      rect,
      element: el,
      tabInfo,
      render(nextTabInfo) {
        if (nextTabInfo) instance.tabInfo = nextTabInfo;
        currentElement = el;
        resetHooks(states);
        bodies['harmony-native-browser']({ useTabInfo: () => instance.tabInfo });
        const pending = currentEffects.slice();
        for (const item of pending) {
          if (typeof states[item.idx].cleanup === 'function') states[item.idx].cleanup();
          states[item.idx].cleanup = item.fn();
        }
      },
      unmount() {
        for (const st of states) {
          if (st && typeof st.cleanup === 'function') {
            st.cleanup();
            st.cleanup = undefined;
          }
        }
      },
    };
    instance.render();
    return instance;
  }

  function mountTerminalStage(rectOrOpts = { left: 10, top: 20, width: 300, height: 400, right: 310, bottom: 420 }) {
    const isOpts = rectOrOpts && ('rect' in rectOrOpts || 'tabInfo' in rectOrOpts);
    const rect = isOpts ? (rectOrOpts.rect || { left: 10, top: 20, width: 300, height: 400, right: 310, bottom: 420 }) : rectOrOpts;
    const initialTabInfo = isOpts ? rectOrOpts.tabInfo : undefined;
    const el = makeElement(rect);
    const states = [];
    const instance = {
      rect,
      element: el,
      tabInfo: initialTabInfo,
      render(nextTabInfo) {
        if (nextTabInfo !== undefined) instance.tabInfo = nextTabInfo;
        currentElement = el;
        resetHooks(states);
        const props = instance.tabInfo !== undefined ? { useTabInfo: () => instance.tabInfo } : {};
        if (!props.useTabInfo) props.useTabInfo = () => ({ tab: { id: 'term-1', visible: true } });
        const injected = injections['harmony-native-terminal'](rectOrOpts.sessionId || 'session-a');
        bodies['harmony-native-terminal']({ ...props, ...injected });
        const pending = currentEffects.slice();
        for (const item of pending) {
          if (typeof states[item.idx].cleanup === 'function') states[item.idx].cleanup();
          states[item.idx].cleanup = item.fn();
        }
      },
      unmount() {
        for (const st of states) {
          if (st && typeof st.cleanup === 'function') {
            st.cleanup();
            st.cleanup = undefined;
          }
        }
      },
    };
    instance.render();
    return instance;
  }

  return {
    messages,
    registrations,
    closers,
    cleanups,
    document,
    window,
    timers,
    mountBrowserStage,
    mountTerminalStage,
    decoded: () => messages.map(text => JSON.parse(text.slice(`DSH_TERM:${nonce}:`.length))),
    tickAllTimers(msFilter) {
      for (const { fn, ms } of [...timers.values()]) {
        if (msFilter === undefined || ms === msFilter) fn();
      }
    },
    transition(type, target, propertyName = 'transform') {
      for (const cap of [false, true]) {
        for (const fn of [...(documentListeners.get(`${type}:${cap}`) || [])]) fn({ target, propertyName });
      }
    },
    dispatchDocument(type, event = {}) {
      for (const cap of [false, true]) {
        for (const fn of [...(documentListeners.get(`${type}:${cap}`) || [])]) fn(event);
      }
    },
    documentListenerCount() {
      let total = 0;
      for (const set of documentListeners.values()) total += set.size;
      return total;
    },
    raf() {
      const queued = [...rafQueue.values()];
      rafQueue.clear();
      for (const fn of queued) fn(Date.now());
    },
    setHitTarget(fnOrNode) { hitOverride = fnOrNode; },
    setSidebarOpen(open) { sidebarOpen = open; },
    openedTabs: () => openedTabs,
    closedCount: () => closedCount,
    sidebarTabs,
    closedTabs,
  };
}

test('agent launch validates session without opening, switching, or deferring any sidebar tab', () => {
  const app = createHarness();
  const browserReg = app.registrations.find(value => value.kind === 'browser-harmony');
  assert.ok(browserReg);
  assert.equal(browserReg.multiple, false);
  assert.equal(browserReg.keepMounted, false);

  assert.equal(app.window.__dshOpenAgentBrowser('other-session'), false);
  assert.equal(app.window.__dshOpenAgentBrowser(''), false);
  assert.equal(app.window.__dshOpenAgentBrowser('session-a'), true);
  assert.equal(app.window.__dshPendingAgentBrowser, undefined);
  assert.equal(app.openedTabs(), 0);

  // Even after sidebar opens and timers tick repeatedly, no tab is opened or focused.
  app.setSidebarOpen(true);
  for (let i = 0; i < 10; i++) app.tickAllTimers();
  assert.equal(app.openedTabs(), 0);
  assert.equal(app.timers.size, 0);
});

test('BrowserStage reports monotonic stageId/generation/seq and unmount hides without closing the browser', () => {
  const app = createHarness();
  const stage = app.mountBrowserStage();
  assert.deepEqual(app.decoded(), [
    { op: 'browserOpen', stageId: 'bs-1', generation: 1, seq: 1 },
    { op: 'browserBounds', stageId: 'bs-1', generation: 1, seq: 2, left: 10, top: 20, width: 300, height: 400, visible: true, isFloating: false, sessionId: 'session-a' },
  ]);

  // Duplicate tick produces no extra message.
  app.tickAllTimers(300);
  assert.equal(app.messages.length, 2);

  // Session switch updates sessionId.
  app.document.sessionId = 'session-b';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).sessionId, 'session-b');
  assert.equal(app.decoded().at(-1).seq, 3);

  app.document.sessionId = '';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).sessionId, '');

  app.document.visibilityState = 'hidden';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, false);

  // Native close callback invokes DSH tab close action.
  assert.equal(typeof app.window.__dshBrowserClosed, 'function');
  app.window.__dshBrowserClosed();
  assert.equal(app.closedCount(), 1);

  // Unmount sends browserVisible(unmounted:true) and cleans up __dshBrowserClosed, never browserClose.
  stage.unmount();
  assert.equal(app.window.__dshBrowserClosed, undefined);
  assert.deepEqual(app.decoded().at(-1), {
    op: 'browserVisible', stageId: 'bs-1', generation: 1, seq: 6, visible: false, unmounted: true,
  });

  // 标签关闭不再发送任何停止浏览器的桥消息。
  assert.equal(app.closers['browser-harmony'], undefined);
  assert.equal(app.decoded().filter(message => message.op === 'browserClose').length, 0);

  // Nonce / child-frame guard still blocks all messages.
  for (const options of [{ nonce: '' }, { child: true }]) {
    const blocked = createHarness(options);
    const s = blocked.mountBrowserStage();
    s.unmount();
    assert.deepEqual(blocked.messages, []);
  }
});

test('BrowserStage respects DSH useTabInfo visibility, CSS/ancestor clipping, and hit-test occlusion', () => {
  const app = createHarness();
  const parentRect = { left: 0, top: 0, width: 800, height: 600, right: 800, bottom: 600 };
  const parent = {
    nodeType: 1,
    _styles: { display: 'block', visibility: 'visible', opacity: '1', overflow: 'hidden' },
    getBoundingClientRect: () => parentRect,
    parentElement: null,
  };
  const stage = app.mountBrowserStage({ parentElement: parent });
  assert.equal(app.decoded().at(-1).visible, true);

  // DSH tab.visible becomes false (switched to another tab in same pane) -> immediately hidden.
  stage.render({
    sidebar: { expanded: true, fullscreen: false },
    panel: { id: 'p1', isFloating: false },
    tab: { id: 't1', visible: false, actions: { close() {} } },
  });
  assert.equal(app.decoded().at(-1).visible, false);

  // Tab visible again, but docked sidebar collapses -> hidden.
  stage.render({
    sidebar: { expanded: false, fullscreen: false },
    panel: { id: 'p1', isFloating: false },
    tab: { id: 't1', visible: true, actions: { close() {} } },
  });
  assert.equal(app.decoded().at(-1).visible, false);

  // Floating panel stays visible even when docked sidebar is collapsed.
  stage.render({
    sidebar: { expanded: false, fullscreen: false },
    panel: { id: 'p2', isFloating: true },
    tab: { id: 't1', visible: true, actions: { close() {} } },
  });
  assert.equal(app.decoded().at(-1).visible, true);

  // Ancestor display:none / visibility:hidden / opacity:0 hides stage.
  parent._styles.display = 'none';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, false);

  parent._styles.display = 'block';
  parent._styles.opacity = '0';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, false);

  parent._styles.opacity = '1';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, true);

  // Ancestor overflow:hidden clips stage completely.
  parentRect.right = 5;
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, false);

  parentRect.right = 800;
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, true);

  // Menu/dialog/popover covering stage fails elementFromPoint hit-test -> immediately hidden on pointerdown+rAF.
  const overlayEl = { nodeType: 1 };
  app.setHitTarget(overlayEl);
  app.dispatchDocument('pointerdown');
  app.raf();
  assert.equal(app.decoded().at(-1).visible, false);

  // Overlay dismissed -> visible again.
  app.setHitTarget(stage.element);
  app.dispatchDocument('click');
  app.raf();
  assert.equal(app.decoded().at(-1).visible, true);

  stage.unmount();
});

test('stale BrowserStage cleanup and late callbacks do not clobber a newly mounted BrowserStage', () => {
  const app = createHarness();
  const stageA = app.mountBrowserStage();
  const stageB = app.mountBrowserStage();
  const openMsgs = app.decoded().filter(m => m.op === 'browserOpen');
  assert.deepEqual(openMsgs.map(m => [m.stageId, m.generation]), [['bs-1', 1], ['bs-2', 2]]);

  // Unmounting stageA after stageB mounted must NOT delete stageB's __dshBrowserClosed!
  const beforeCloseHandler = app.window.__dshBrowserClosed;
  stageA.unmount();
  assert.equal(app.window.__dshBrowserClosed, beforeCloseHandler);

  // Late transition/rAF events on stageA must emit zero further messages from bs-1.
  app.messages.length = 0;
  stageA.rect.left = 999;
  app.transition('transitionrun', stageA.element);
  app.raf();
  assert.equal(app.decoded().filter(m => m.stageId === 'bs-1').length, 0);

  // StageB continues operating normally.
  stageB.rect.left = 120;
  stageB.rect.right = 420;
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).stageId, 'bs-2');
  assert.equal(app.decoded().at(-1).left, 120);

  stageB.unmount();
});

test('native shells keep separate owners across tabs, remounts and out-of-order cwd results', async () => {
  const requests = [];
  const app = createHarness({
    fetch: () => new Promise(resolve => {
      requests.push(items => resolve({ json: async () => ({ result: { value: { items } } }) }));
    }),
  });
  assert.equal(app.registrations.find(r => r.kind === 'terminal-harmony').multiple, true);
  const mount = (id, sessionId = 'session-a') => app.mountTerminalStage({
    sessionId, tabInfo: { tab: { id, visible: true } },
  });
  const a = mount('one');
  mount('two');
  mount('one', 'session-b');
  app.closers['terminal-harmony']('session-a', { id: 'two' });
  requests[2]([{ sessionId: 'session-b', cwd: '/b' }]);
  requests[1]([{ sessionId: 'session-a', cwd: '/closed' }]);
  await new Promise(resolve => setImmediate(resolve));
  requests[0]([{ sessionId: 'session-a', cwd: '/a' }]);
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(app.decoded().filter(m => m.op === 'open'), [
    { op: 'open', owner: 'shell-3', cwd: '/b' },
    { op: 'open', owner: 'shell-1', cwd: '/a' },
  ]);
  a.unmount();
  mount('one');
  assert.equal(requests.length, 3);
  assert.equal(app.decoded().filter(m => m.op === 'open').length, 2);
  app.window.__dshCloseShell('shell-1');
  assert.deepEqual(app.closedTabs, ['one']);
  app.closers['terminal-harmony']('session-a', { id: 'one' });
  assert.deepEqual(app.decoded().at(-1), { op: 'close', owner: 'shell-1' });
});

test('closing a tab or unloading the plugin aborts pending cwd lookups, remounting keeps them', async () => {
  const signals = [];
  const app = createHarness({
    fetch: (_, { signal }) => new Promise((resolve, reject) => {
      signals.push(signal);
      signal.addEventListener('abort', () => reject(signal.reason), { once: true });
    }),
  });
  app.mountTerminalStage().unmount();
  app.mountTerminalStage();
  app.mountTerminalStage({ tabInfo: { tab: { id: 'other', visible: true } } });
  assert.deepEqual(signals.map(s => s.aborted), [false, false]);
  app.closers['terminal-harmony']('session-a', { id: 'term-1' });
  assert.deepEqual(signals.map(s => s.aborted), [true, false]);
  app.cleanups['harmony-terminal.globals']();
  assert.equal(signals[1].aborted, true);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(app.decoded().some(m => m.op === 'open'), false);
});

test('cwd timeout aborts the request and opens the workspace just once', async () => {
  let pending, timeout;
  const app = createHarness({
    schedule(fn, ms) { assert.equal(ms, 2000); timeout = fn; },
    fetch: (_, { signal }) => new Promise((resolve, reject) => {
      pending = signal;
      signal.addEventListener('abort', () => reject(signal.reason), { once: true });
    }),
  });
  app.mountTerminalStage();
  timeout();
  assert.equal(pending.aborted, true);
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(app.decoded().filter(m => m.op === 'open'), [{ op: 'open', owner: 'shell-1', cwd: '' }]);
});

test('closing one live shell leaves its sibling mounted and reopening allocates a new owner', async () => {
  const app = createHarness();
  const tab = (id, visible) => ({ tab: { id, visible } });
  const a = app.mountTerminalStage({ tabInfo: tab('a', true) });
  const b = app.mountTerminalStage({ tabInfo: tab('b', true) });
  await new Promise(resolve => setImmediate(resolve));
  a.render(tab('a', false));
  app.closers['terminal-harmony']('session-a', { id: 'a' });
  a.unmount();
  b.render(tab('b', false));
  b.render(tab('b', true));
  assert.equal(app.decoded().filter(m => m.op === 'bounds').at(-1).owner, 'shell-2');
  assert.deepEqual(app.decoded().filter(m => m.op === 'close').map(m => m.owner), ['shell-1']);
  app.mountTerminalStage({ tabInfo: tab('a', true) });
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(app.decoded().filter(m => m.op === 'open').map(m => m.owner),
    ['shell-1', 'shell-2', 'shell-3']);
});

test('terminal never borrows a directory from a malformed or unmatched session list', async () => {
  for (const [items, expected] of [
    [[{ sessionId: 42, cwd: '/other' }], ''],
    [[{ sessionId: '', cwd: '/other' }, { cwd: '/legacy' }], ''],
    [[{ sessionId: 'session-b', cwd: '/other' }, { updatedAt: 10, cwd: '/legacy' }], ''],
    [[null, { sessionId: 'session-a', cwd: '/mine' }], '/mine'],
    [[{ sessionId: 'session-a', cwd: {}, projections: { values: { workingDirectory: '/project' } } }], '/project'],
    [[{ sessionId: 'session-a', cwd: '../relative', projections: { values: { workingDirectory: '/safe' } } }], '/safe'],
    [[{ sessionId: 'session-a', cwd: '/bad\x1b[A', projections: { values: { workingDirectory: '/bad\t' } } }], ''],
    [[{ sessionId: 'session-a', cwd: '/bad\x7f' }], ''],
    [[{ sessionId: 'session-a', cwd: "/项目/a b'c" }], "/项目/a b'c"],
    [[null, {}, { cwd: '/older', updatedAt: 'invalid' }, { cwd: '/newer', updatedAt: 5 }], '/newer'],
  ]) {
    const app = createHarness({
      fetch: async () => ({ json: async () => ({ result: { value: { items } } }) }),
    });
    app.mountTerminalStage();
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(app.decoded().filter(m => m.op === 'open').map(m => m.cwd), [expected]);
  }
});

test('terminal queries once and preserves newest-session fallback', async () => {
  let count = 0;
  const app = createHarness({
    fetch: async () => {
      count++;
      const items = [{ updatedAt: '9', cwd: '/older' }, { updatedAt: '10', cwd: '/newer' }];
      return { json: async () => ({ result: { value: { items } } }) };
    },
  });
  app.mountTerminalStage();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(count, 1);
  assert.deepEqual(app.decoded().filter(m => m.op === 'open').map(m => m.cwd), ['/newer']);
});

test('sidebar transitions drive per-frame bounds updates for browser and terminal overlays', async () => {
  const app = createHarness();
  const stage = app.mountBrowserStage();
  const ancestor = { contains: node => node === stage.element };
  app.messages.length = 0;
  stage.rect.left = 40;
  stage.rect.right = 340;
  app.transition('transitionrun', ancestor);
  assert.equal(app.messages.length, 0, 'bounds wait for the animation frame callback');
  app.raf();
  const browserBounds = app.decoded().filter(m => m.op === 'browserBounds');
  assert.equal(browserBounds.length, 1);
  assert.equal(browserBounds[0].left, 40);
  assert.equal(browserBounds[0].width, 300);
  stage.unmount();

  const termApp = createHarness();
  const term = termApp.mountTerminalStage();
  await new Promise(resolve => setImmediate(resolve));
  termApp.messages.length = 0;
  term.rect.left = 55;
  term.rect.right = 355;
  termApp.transition('transitionrun', { contains: node => node === term.element });
  termApp.raf();
  const terminalBounds = termApp.decoded().filter(m => m.op === 'bounds');
  assert.equal(terminalBounds.length, 1);
  assert.equal(terminalBounds[0].left, 55);
  assert.equal(terminalBounds[0].width, 300);
  term.unmount();
});

test('isStageVisible handles fixed floating panels, transform containing block, root elements, visibility override, and null hit-test', () => {
  const app = createHarness();
  // document.body & document.documentElement both have overflow:hidden and 0x0 rect in harness;
  // isRoot must skip clipping them so stage stays visible.
  const collapsedWrapper = {
    nodeType: 1,
    _styles: { display: 'block', visibility: 'visible', opacity: '1', overflow: 'hidden' },
    getBoundingClientRect: () => ({ left: 0, top: 0, width: 0, height: 0, right: 0, bottom: 0 }),
    parentElement: app.document.body,
  };
  const fixedPanel = {
    nodeType: 1,
    _styles: { display: 'block', visibility: 'visible', opacity: '1', position: 'fixed', overflow: 'visible' },
    getBoundingClientRect: () => ({ left: 10, top: 20, width: 300, height: 400, right: 310, bottom: 420 }),
    parentElement: collapsedWrapper,
  };
  const stage = app.mountBrowserStage({
    parentElement: fixedPanel,
    tabInfo: { sidebar: { expanded: false, fullscreen: false }, panel: { id: 'p-float', isFloating: true }, tab: { id: 't1', visible: true, actions: { close() {} } } },
  });
  assert.equal(app.decoded().at(-1).visible, true);
  assert.equal(app.decoded().at(-1).isFloating, true);

  // If collapsedWrapper establishes a fixed containing block (transform != none), its overflow:hidden DOES clip.
  collapsedWrapper._styles.transform = 'translateZ(0)';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, false);
  collapsedWrapper._styles.transform = 'none';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, true);

  // Ancestor display:none above position:fixed still hides the stage.
  collapsedWrapper._styles.display = 'none';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, false);
  collapsedWrapper._styles.display = 'block';

  // Ancestor visibility:hidden with child visibility:visible stays visible; element visibility:hidden hides it.
  collapsedWrapper._styles.visibility = 'hidden';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, true);
  stage.element._styles.visibility = 'hidden';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, false);
  stage.element._styles.visibility = 'visible';
  collapsedWrapper._styles.visibility = 'visible';
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, true);

  // elementFromPoint returning null -> NOT visible.
  app.setHitTarget(null);
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, false);
  app.setHitTarget(stage.element);
  app.tickAllTimers(300);
  assert.equal(app.decoded().at(-1).visible, true);

  stage.unmount();
  assert.equal(app.documentListenerCount(), 0, 'all capture/bubble document listeners cleaned up on unmount');

  // [hidden]/[inert] closest match hides stage.
  const hiddenApp = createHarness();
  const hiddenStage = hiddenApp.mountBrowserStage({ closestMatch: true });
  assert.equal(hiddenApp.decoded().at(-1).visible, false);
  hiddenStage.unmount();

  // Single-axis overflowX:clip with overflowY:visible only clips horizontally, not vertically.
  const axisApp = createHarness();
  const axisParent = {
    nodeType: 1,
    _styles: { overflowX: 'clip', overflowY: 'visible' },
    getBoundingClientRect: () => ({ left: 0, top: 0, width: 800, height: 5, right: 800, bottom: 5 }),
    parentElement: axisApp.document.body,
  };
  const axisStage = axisApp.mountBrowserStage({ parentElement: axisParent });
  assert.equal(axisApp.decoded().at(-1).visible, true, 'overflowY:visible must not clip vertical range');
  axisParent._styles.overflowY = 'hidden';
  axisApp.tickAllTimers(300);
  assert.equal(axisApp.decoded().at(-1).visible, false, 'overflowY:hidden clips vertical range');
  axisStage.unmount();

});

test('explicit user helpers open and close only browser tabs in the active session', () => {
  const app = createHarness();
  assert.equal(app.window.__dshShowAgentBrowser('other-session'), false);
  assert.equal(app.window.__dshShowAgentBrowser(''), false);
  assert.equal(app.openedTabs(), 0);
  assert.equal(app.window.__dshShowAgentBrowser('session-a'), true);
  assert.equal(app.openedTabs(), 1);
  assert.deepEqual(app.sidebarTabs.map(tab => tab.kind), ['browser-harmony']);
  const browserTabId = app.sidebarTabs[0].id;

  app.sidebarTabs.push({ id: 'terminal-a', sessionId: 'session-a', kind: 'terminal-harmony' });
  app.sidebarTabs.push({ id: 'browser-b', sessionId: 'session-b', kind: 'browser-harmony' });
  assert.equal(app.window.__dshCloseAgentBrowserTabs('session-a'), true);
  assert.deepEqual(app.closedTabs, [browserTabId]);
  assert.deepEqual(app.sidebarTabs.map(tab => tab.id), ['terminal-a', 'browser-b']);
  assert.equal(app.messages.length, 0, 'UI-only tab operations never stop or rebind the browser');
  assert.equal(app.window.__dshCloseAgentBrowserTabs('session-b'), false, 'the active session guard blocks stale calls');
});

test('BrowserStage skips forced layout when hidden and ignores normal typing / editable Space+Tab keydown events', () => {
  const app = createHarness();
  const stage = app.mountBrowserStage();
  // Drain the initial mount rAF before counting layout reads.
  app.raf();
  let layoutReads = 0;
  const origGetRect = stage.element.getBoundingClientRect;
  stage.element.getBoundingClientRect = () => { layoutReads++; return origGetRect(); };

  // Normal character typing & Space/Tab inside TEXTAREA must NOT schedule rAF or force layout.
  app.dispatchDocument('keydown', { key: 'a', ctrlKey: false, metaKey: false, altKey: false });
  app.dispatchDocument('keydown', { key: ' ', ctrlKey: false, metaKey: false, altKey: false, target: { tagName: 'TEXTAREA' } });
  app.dispatchDocument('keydown', { key: 'Tab', ctrlKey: false, metaKey: false, altKey: false, target: { tagName: 'INPUT' } });
  app.raf();
  assert.equal(layoutReads, 0);

  // Overlay-affecting key (Escape) schedules rAF and re-checks visibility.
  app.dispatchDocument('keydown', { key: 'Escape', ctrlKey: false, metaKey: false, altKey: false });
  app.raf();
  assert.equal(layoutReads, 1);

  // Color-only CSS transitions on ancestor do not trigger rAF.
  app.transition('transitionrun', stage.element, 'background-color');
  app.raf();
  assert.equal(layoutReads, 1);

  // When tabInfo marks tab hidden, report() fast-paths without calling getBoundingClientRect().
  layoutReads = 0;
  stage.render({
    sidebar: { expanded: true, fullscreen: false },
    panel: { id: 'p1', isFloating: false },
    tab: { id: 't1', visible: false, actions: { close() {} } },
  });
  assert.equal(layoutReads, 0);
  assert.equal(app.decoded().at(-1).visible, false);
  stage.unmount();
  assert.equal(app.documentListenerCount(), 0);
});

test('Terminal Stage respects DSH useTabInfo visibility without 0x0 bounds, premature focus, or unmount PTY kill', async () => {
  const app = createHarness();
  // Mounting hidden does NOT send 0x0 bounds or steal focus.
  const term = app.mountTerminalStage({
    tabInfo: { sidebar: { expanded: false, fullscreen: false }, panel: { id: 'p1', isFloating: false }, tab: { id: 'term-1', visible: false } },
  });
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(app.decoded().map(m => m.op), ['open', 'visible']);
  assert.equal(app.decoded().at(-1).visible, false);

  // Becoming visible sends real bounds + one-time focus.
  term.render({
    sidebar: { expanded: true, fullscreen: false },
    panel: { id: 'p1', isFloating: false },
    tab: { id: 'term-1', visible: true },
  });
  assert.equal(app.decoded().filter(m => m.op === 'bounds').at(-1).visible, true);
  assert.equal(app.decoded().filter(m => m.op === 'focus').length, 1);

  // Corner occlusion does NOT hide Terminal as long as center is hit.
  app.setHitTarget((x, y, el) => (x > 100 && x < 200 ? el : { nodeType: 1 }));
  app.tickAllTimers(300);
  assert.equal(app.decoded().filter(m => m.op === 'bounds').at(-1).visible, true);
  app.setHitTarget(term.element);

  // Switching away from terminal tab sends visible:false (not 0x0 bounds, not close).
  const boundsBefore = app.decoded().filter(m => m.op === 'bounds').length;
  term.render({
    sidebar: { expanded: true, fullscreen: false },
    panel: { id: 'p1', isFloating: false },
    tab: { id: 'term-1', visible: false },
  });
  assert.equal(app.decoded().filter(m => m.op === 'bounds').length, boundsBefore);
  assert.deepEqual(app.decoded().at(-1), { op: 'visible', owner: 'shell-1', visible: false });
  assert.equal(app.decoded().filter(m => m.op === 'close').length, 0);

  // Unmount (e.g. dock <-> float remount) hides view without sending close (only registerCloseHandler closes PTY).
  term.unmount();
  assert.equal(app.decoded().filter(m => m.op === 'close').length, 0);
  assert.equal(app.documentListenerCount(), 0);

  // Explicit close handler sends close.
  app.closers['terminal-harmony']('session-a', { id: 'term-1' });
  assert.deepEqual(app.decoded().at(-1), { op: 'close', owner: 'shell-1' });
});

'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync('plugins/dsh-harmony-terminal/client.js', 'utf8');
assert.equal(source, fs.readFileSync('entry/src/main/resources/rawfile/tools/harmony-terminal/client.js', 'utf8'));
function run({ nonce = 'test-nonce', child = false, fetch } = {}) {
  const messages = [], effects = [], registrations = [], bodies = {}, closers = {};
  let interval, pendingInterval, sessionInterval, sidebarOpen = false, opened = 0;
  const rect = { left: 10, top: 20, width: 300, height: 400, right: 310, bottom: 420 };
  const element = { getBoundingClientRect: () => rect };
  const documentListeners = new Map();
  const rafQueue = new Map();
  let nextRaf = 0;
  const React = {
    createElement: (type, props) => { if (props.ref) props.ref.current = element; return { type, props }; },
    useRef: value => ({ current: value }), useEffect: fn => effects.push(fn),
  };
  const document = { sessionId: 'session-a', visibilityState: 'visible',
    addEventListener(type, fn) {
      if (!documentListeners.has(type)) documentListeners.set(type, new Set());
      documentListeners.get(type).add(fn);
    },
    removeEventListener(type, fn) { if (documentListeners.has(type)) documentListeners.get(type).delete(fn); },
    querySelector(selector) {
      if (selector === '[aria-label="收起右侧边栏"]') return sidebarOpen ? element : null;
      return { getAttribute: () => document.sessionId };
    } };
  const window = {
    __dshNonce: nonce, innerWidth: 800, innerHeight: 600,
    addEventListener() {}, removeEventListener() {},
    setInterval(fn, ms) {
      if (ms === 1200) sessionInterval = fn;
      else if (!pendingInterval) pendingInterval = fn;
      else interval = fn;
      return 1;
    }, clearInterval() {},
    requestAnimationFrame(fn) { const id = ++nextRaf; rafQueue.set(id, fn); return id; },
    cancelAnimationFrame(id) { rafQueue.delete(id); },
  };
  window.top = child ? {} : window;
  window.__ModuleLoader__ = { load(module) {
    const plugin = module.factory(name => { assert.equal(name, 'react'); return React; });
    plugin.apply({ effect(fn) { fn(); },
      sidebarRightTabs: { register(value) { registrations.push(value); } },
      sidebarRight: { registerCloseHandler(kind, fn) { closers[kind] = fn; }, openTabIn() { opened++; } },
      slots: { inject(name, fn) { fn(); }, register(options, component) { bodies[options.key] = component; } },
    });
  } };
  vm.runInNewContext(source, { window, document, fetch, getComputedStyle: () => ({ visibility: 'visible' }), console: { log: text => messages.push(text) } });
  const browser = registrations.find(value => value.kind === 'browser-harmony');
  assert.ok(browser); assert.equal(browser.multiple, false); assert.equal(browser.keepMounted, false);
  let closed = 0;
  bodies['harmony-native-browser']({ useTabInfo: () => ({ tab: { actions: { close() { closed++; } } } }) });
  const cleanup = effects.pop()();
  return { messages, closers, cleanup, rect, element, tick: () => interval(), pendingTick: () => pendingInterval(),
    sessionTick: () => sessionInterval(),
    transition(type, target) {
      for (const fn of [...(documentListeners.get(type) || [])]) fn({ target });
    },
    raf() {
      const queued = [...rafQueue.values()];
      rafQueue.clear();
      for (const fn of queued) fn(Date.now());
    },
    mountTerminal() {
      bodies['harmony-native-terminal']({});
      for (const effect of effects.splice(0)) effect();
    },
    openSidebar: () => { sidebarOpen = true; }, opened: () => opened, document, window, closed: () => closed };
}
function decoded(messages) { return messages.map(text => JSON.parse(text.slice('DSH_TERM:test-nonce:'.length))); }
const instance = run();
assert.equal(instance.window.__dshOpenAgentBrowser('other-session'), false);
assert.equal(instance.window.__dshOpenAgentBrowser('session-a'), true);
instance.pendingTick(); assert.equal(instance.opened(), 0);
instance.openSidebar(); instance.pendingTick(); assert.equal(instance.opened(), 1);
assert.deepEqual(decoded(instance.messages), [
  { op: 'browserOpen' },
  { op: 'browserBounds', left: 10, top: 20, width: 300, height: 400, visible: true, sessionId: 'session-a' },
]);
instance.tick(); assert.equal(instance.messages.length, 2);
instance.document.sessionId = 'session-b'; instance.tick();
assert.equal(decoded(instance.messages).at(-1).sessionId, 'session-b');
instance.document.sessionId = ''; instance.tick();
assert.equal(decoded(instance.messages).at(-1).sessionId, '');
instance.document.visibilityState = 'hidden'; instance.tick();
assert.equal(decoded(instance.messages).at(-1).visible, false);
assert.equal(typeof instance.window.__dshBrowserClosed, 'function');
instance.window.__dshBrowserClosed(); assert.equal(instance.closed(), 1);
instance.closers['browser-harmony'](); instance.cleanup();
assert.equal(instance.window.__dshBrowserClosed, undefined);
assert.deepEqual(decoded(instance.messages).slice(-2), [{ op: 'browserClose' }, { op: 'browserVisible', visible: false }]);
for (const options of [{ nonce: '' }, { child: true }]) {
  const blocked = run(options); blocked.closers['browser-harmony'](); blocked.cleanup();
  assert.deepEqual(blocked.messages, []);
}
console.log('harmony browser plugin tests passed');

require('node:test')('terminal mount fetches cwd once and ignores stale session responses', async () => {
  const requests = [];
  const app = run({ fetch: () => new Promise(resolve => {
    requests.push(items => resolve({ json: async () => ({ result: { value: { items } } }) }));
  }) });
  app.mountTerminal();
  app.sessionTick();
  assert.equal(requests.length, 1);
  assert.deepEqual(decoded(app.messages).slice(-3).map(m => m.op), ['open', 'bounds', 'focus']);
  app.document.sessionId = 'session-b';
  app.sessionTick();
  assert.equal(requests.length, 2);
  requests[1]([{ sessionId: 'session-b', cwd: '/new' }]);
  await new Promise(resolve => setImmediate(resolve));
  requests[0]([{ sessionId: 'session-a', cwd: '/old' }]);
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(decoded(app.messages).filter(m => m.op === 'cwd').map(m => m.cwd), ['/new']);
});

require('node:test')('terminal uses an in-flight session query and preserves newest-session fallback', async () => {
  let count = 0;
  const app = run({ fetch: async () => {
    count++;
    const items = [{ updatedAt: '9', cwd: '/older' }, { updatedAt: '10', cwd: '/newer' }];
    return { json: async () => ({ result: { value: { items } } }) };
  } });
  app.sessionTick();
  app.mountTerminal();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(count, 1);
  assert.deepEqual(decoded(app.messages).filter(m => m.op === 'cwd').map(m => m.cwd), ['/newer']);
});

require('node:test')('sidebar transitions drive per-frame bounds updates for browser and terminal overlays', () => {
  const app = run();
  const ancestor = { contains: node => node === app.element };
  app.messages.length = 0;
  app.rect.left = 40; app.rect.right = 340;
  app.transition('transitionrun', ancestor);
  assert.equal(app.messages.length, 0, 'bounds wait for the animation frame callback');
  app.raf();
  const browserBounds = decoded(app.messages).filter(m => m.op === 'browserBounds');
  assert.equal(browserBounds.length, 1);
  assert.equal(browserBounds[0].left, 40);
  assert.equal(browserBounds[0].width, 300);
  app.cleanup();

  const terminal = run();
  terminal.mountTerminal();
  terminal.messages.length = 0;
  terminal.rect.left = 55; terminal.rect.right = 355;
  terminal.transition('transitionrun', { contains: node => node === terminal.element });
  terminal.raf();
  const terminalBounds = decoded(terminal.messages).filter(m => m.op === 'bounds');
  assert.equal(terminalBounds.length, 1);
  assert.equal(terminalBounds[0].left, 55);
  assert.equal(terminalBounds[0].width, 300);
});

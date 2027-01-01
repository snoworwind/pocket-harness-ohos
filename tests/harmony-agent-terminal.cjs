'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const { setImmediate: settle } = require('node:timers/promises');

const client = fs.readFileSync('plugins/dsh-harmony-terminal/client.js', 'utf8');
const tabKind = 'harmony-agent-terminal';
const bundle = '@deepseek-ai/dsh-experimental-terminal-bundle';
const agent = { origin: 'agent', id: 'one', title: 'build', state: 'running', control: 'agent', cols: 80, rows: 24 };
const second = { ...agent, id: 'two', state: 'exited' };

// A single component instance. Effects run after refs are attached, as in the sidebar.
function mount(component, props, react) {
  const hooks = [];
  const element = { getBoundingClientRect: () => ({ left: 12, top: 24, right: 412, bottom: 324, width: 400, height: 300 }) };
  function render(extra) {
    let index = 0;
    const effects = [];
    react.useState = initial => {
      const i = index++;
      if (!(i in hooks)) hooks[i] = initial;
      return [hooks[i], next => { hooks[i] = typeof next === 'function' ? next(hooks[i]) : next; }];
    };
    react.useRef = initial => hooks[index++] ??= { current: initial };
    react.useEffect = (fn, deps) => {
      const i = index++;
      if (hooks[i] && deps.every((dep, k) => dep === hooks[i].deps[k])) return;
      effects.push(() => {
        hooks[i]?.cleanup?.();
        hooks[i] = { deps, cleanup: fn() };
      });
    };
    const tree = component({ ...props, ...extra });
    if (tree?.props?.ref) tree.props.ref.current = element;
    effects.forEach(effect => effect());
    return tree?.children;
  }
  render();
  return { render, unmount() { for (const hook of hooks) hook?.cleanup?.(); } };
}

async function harness(enabled = true) {
  const streams = [], calls = [], bridge = [], closed = [];
  let registration, slot, Tab, revoke, changed, reset;
  const react = { createElement: (type, props, ...children) => ({ type, props, children }) };
  const channels = new Map();
  async function* frames(signal) {
    while (!signal.aborted) {
      const frame = await new Promise(resolve => channels.set(signal, resolve));
      if (frame) yield frame;
    }
  }
  const remote = {
    $on(event, handler) {
      assert.equal(event, 'plugin-manager/changed');
      changed = handler;
      return () => { changed = undefined; };
    },
    pluginManager: {
      async listBundles({ names }) {
        assert.deepEqual([...names], [bundle]);
        return { ok: true, value: [{ name: bundle, enabled, installed: false }] };
      },
    },
    terminal: {
      environment() { return { ok: true, value: { maxInputBytes: 20, maxCols: 240, maxRows: 100, maxBufferedBytes: 512 } }; },
      watch(session, signal) { calls.push(['watch', session]); return frames(signal); },
      retain(session, id) { calls.push(['retain', session, id]); return [{ type: 'retained' }]; },
      attach(session, id, signal) {
        calls.push(['attach', session, id]);
        return Object.assign(frames(signal), {
          send(cmd) { calls.push(['write', session, id, { ...cmd }]); },
        });
      },
      handBack(session, id, confirmed) {
        calls.push(['handBack', session, id, confirmed]);
        return { ok: true, value: confirmed ? 'returned' : 'needs-confirmation' };
      },
    },
    $stream(options) {
      let controller = new AbortController(), generation = 1, accepted, done;
      const stream = {
        get signal() { return controller.signal; },
        async *[Symbol.asyncIterator]() {
          while (!this.signal.aborted) {
            for await (const value of options.open(this.signal)) {
              try { yield { value, generation, accept() { accepted = true; } }; }
              finally { done(); }
            }
          }
        },
        async push(value, next = 1) {
          if (generation !== next) {
            options.carrierFailed();
            this.dispose();
            generation = next;
            controller = new AbortController();
          }
          await settle();
          accepted = false;
          await new Promise(resolve => { done = resolve; channels.get(this.signal)(value); });
          await settle();
          return accepted;
        },
        dispose() { controller.abort(); channels.get(this.signal)?.(); },
      };
      streams.push(stream);
      return stream;
    },
  };
  const req = name => { assert.equal(name, 'react'); return react; };
  let listener;
  const events = { addEventListener() {}, removeEventListener() {} };
  const window = {
    __dshNonce: 'nonce', ...events, crypto: require('node:crypto'),
    innerWidth: 500, innerHeight: 600,
    setInterval() {}, clearInterval() {}, requestAnimationFrame() {}, cancelAnimationFrame() {},
    __ModuleLoader__: { load(module) {
      module.factory(req).apply({
        remote, effect: fn => fn(), inject(deps, fn) { assert.ok(deps.includes('remote:pluginManager') && deps.includes('remote:terminal')); fn(this); },
        remoteAccess: { whenAccess(action, fn) {
          assert.equal(action, 'pluginManager/listBundles');
          revoke = fn();
        } },
        on(event, handler) {
          assert.equal(event, 'connection/reset');
          reset = handler;
          return () => { reset = undefined; };
        },
        sidebarRightTabs: { register(type) {
          if (type.kind !== tabKind) return;
          assert.equal(registration, undefined);
          registration = type;
          return () => { registration = undefined; };
        } },
        sidebarRight: {
          registerCloseHandler(kind) { assert.notEqual(kind, tabKind); },
          mounted: { subscribe: () => () => {} },
          openTabs: { getSnapshot: () => [
            { sessionId: 'a', kind: tabKind, tabId: 'saved' },
            { sessionId: 'a', kind: 'terminal-harmony', tabId: 'native' },
          ] },
          closeIn(session, tabId) { closed.push([session, tabId]); },
        },
        slots: { inject: (_, fn) => fn(), register(options, body) {
          if (options.key !== tabKind) return;
          slot = options;
          Tab = body;
          return () => { slot = Tab = undefined; };
        } },
      });
    } },
  };
  window.top = window;
  vm.runInNewContext(client, { window, document: events, TextEncoder, console: {
    log(msg) { bridge.push(msg); listener?.(msg); },
  } });
  await settle();
  return {
    get registration() { return registration; },
    calls, streams, bridge, revoke, closed,
    toggle(value, reconnect = false) { enabled = value; return reconnect ? reset() : changed(); },
    tab: (session, visible = true) => Tab({ ...slot.inject(session), useTabInfo: () => ({ tab: { visible } }) }),
    mount: child => mount(child.type, child.props, react),
    window, listen(fn) { listener = fn; },
  };
}

test('Agent tab follows the experimental bundle, connection resets and access revocation', async () => {
  const app = await harness(false);
  assert.equal(app.registration, undefined);
  assert.deepEqual(app.closed, [['a', 'saved']]);
  await app.toggle(true);
  assert.equal(app.registration.kind, tabKind);
  await app.toggle(true);
  await app.toggle(false, true);
  assert.equal(app.registration, undefined);
  assert.deepEqual(app.closed, [['a', 'saved'], ['a', 'saved']]);
  const pending = app.toggle(true);
  app.revoke();
  await pending;
  assert.equal(app.registration, undefined);
  assert.deepEqual(app.calls, []);
});

test('Agent tab scopes its roster to the slot, follows the chosen ID and releases the watch', async () => {
  const app = await harness();
  assert.equal(app.registration.keepMounted, true);
  assert.equal(app.registration.multiple, false);
  assert.ok(app.registration.guide[0].title().includes('Agent'));
  assert.equal(app.tab(''), null);
  assert.notEqual(app.tab('a').props.key, app.tab('b').props.key);
  const list = app.mount(app.tab('a'));
  const [roster] = app.streams;
  assert.equal(await roster.push([{ ...agent, origin: 'user' }]), true);
  assert.equal(list.render().at(-1), '');
  await roster.push([second, agent]);
  const tree = list.render();
  assert.equal(tree.at(-1).props.id, 'one');
  tree.at(-2).children[0].props.onChange({ target: { value: 'two' } });
  await roster.push([agent, second]);
  assert.equal(list.render().at(-1).props.id, 'two');
  await roster.push([agent]);
  assert.equal(list.render().at(-1).props.id, 'one');
  list.unmount();
  assert.equal(roster.signal.aborted, true);
  assert.deepEqual(app.calls, [['watch', 'a']]);
});

test('a restored hidden tab does not claim the writable connection until shown', async () => {
  const app = await harness();
  const list = app.mount(app.tab('session', false));
  await app.streams[0].push([agent]);
  assert.equal(list.render().at(-1), false);
  assert.equal(list.render({ visible: true }).at(-1).props.id, 'one');
  assert.equal(list.render({ visible: false }).at(-1).props.id, 'one');
  list.unmount();
});

const snapshot = { type: 'snapshot', screen: '$ ', sequence: 9, info: agent, writable: true };

test('regaining input releases the old hand-back wait without unlocking a newer request', async () => {
  const app = await harness();
  const list = app.mount(app.tab('session'));
  await app.streams[0].push([agent]);
  const child = list.render().at(-1);
  const replies = [];
  child.props.source.handBack = () => new Promise(resolve => { replies.push(resolve); });
  const screen = app.mount(child);
  const stream = app.streams[1];
  const info = { ...agent, control: 'user' };
  await stream.push({ ...snapshot, info });
  const surface = screen.render().at(-1).children[0].props.agent;
  surface.place(true, { left: 0, top: 0, width: 400, height: 300 });
  const pending = surface.handBack(child.props.source, false);
  await stream.push({ type: 'state', info, writable: false });
  await stream.push({ type: 'state', info, writable: true });
  assert.equal(surface.exchange({ type: 'write', data: 'x' }), true);
  await stream.push({ type: 'ack', sequence: 1 });
  const current = surface.handBack(child.props.source, false);
  assert.equal(replies.length, 2);
  replies[0]({ ok: true, value: 'needs-confirmation' });
  await pending;
  assert.equal(surface.exchange({ type: 'write', data: 'x' }), false);
  replies[1]({ ok: true, value: 'unavailable' });
  await current;
  assert.equal(surface.exchange({ type: 'write', data: 'x' }), true);
  screen.unmount();
  list.unmount();
});

test('a hidden tab cannot reattach when a removed terminal returns to the roster', async () => {
  const app = await harness();
  const list = app.mount(app.tab('session'));
  const [roster] = app.streams;
  await roster.push([agent]);
  assert.equal(list.render().at(-1).props.id, 'one');
  assert.equal(list.render({ visible: false }).at(-1).props.id, 'one');
  await roster.push([]);
  assert.equal(list.render({ visible: false }).at(-1), '');
  await roster.push([agent]);
  assert.equal(list.render({ visible: false }).at(-1), false);
  assert.equal(list.render().at(-1).props.id, 'one');
  list.unmount();
});

test('rejecting an oversized resize preserves the last accepted dimensions and sequence', async () => {
  const app = await harness();
  const list = app.mount(app.tab('session'));
  await app.streams[0].push([agent]);
  const screen = app.mount(list.render().at(-1));
  const stream = app.streams[1];
  const resize = { type: 'resize', cols: 80, rows: 24 };
  const maxBytes = JSON.stringify({ ...resize, sequence: 2 }).length;
  await stream.push({ ...snapshot, inputWindow: { maxBytes } });
  const surface = screen.render().at(-1).children[0].props.agent;
  surface.place(true, { left: 0, top: 0, width: 400, height: 300 });
  assert.equal(surface.exchange({ ...resize, cols: 40 }), true);
  assert.equal(surface.exchange(resize), true);
  assert.equal(surface.exchange({ ...resize, cols: 120 }), false);
  await stream.push({ type: 'ack', sequence: 1 });
  assert.deepEqual(app.calls.at(-1), ['write', 'session', 'one', { ...resize, sequence: 2 }]);
  screen.unmount();
  list.unmount();
});

// Run the actual ArkTS channel, bridge and TerminalView methods with only platform APIs stubbed.
const ts = require('typescript');
const ets = name => fs.readFileSync('entry/src/main/ets/' + name, 'utf8');
const compile = source => ts.transpileModule(source, { compilerOptions: {
  target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS,
} }).outputText;
const moduleExports = {};
vm.runInNewContext(compile(ets('platform/AgentTerminal.ts')), { exports: moduleExports });
const { AgentTerminal } = moduleExports;
const index = ets('pages/Index.ets');
const terminal = ets('pages/Terminal.ets');
const bridgeMethods = index.slice(index.indexOf('  private parseBrowserStageId('), index.indexOf('  private applyBars('));
const hostScript = compile('class Host {' + bridgeMethods + '}');
const viewScript = compile('class View {' +
  terminal.slice(terminal.indexOf('  private writeCd('), terminal.indexOf('  private cellAt(')) + '}');
test('interactive cd accepts quoted absolute paths and rejects terminal control keys', () => {
  const writes = [];
  const view = vm.runInNewContext(viewScript + '\nnew View()', { hilog: { warn() {} } });
  view.session = { write: data => writes.push(data) };
  for (const path of ['', '-', 'relative', '/a\n', '/a\r', '/a\x00', '/a\t', '/a\x1b', '/a\x7f']) {
    view.writeCd(path);
  }
  view.writeCd("/a b'c");
  assert.deepEqual(writes, ["cd '/a b'\\''c'\n"]);
});

async function interactive(initial = snapshot) {
  const app = await harness();
  const list = app.mount(app.tab('session'));
  await app.streams[0].push([agent]);
  const screen = app.mount(list.render().at(-1));
  await settle();
  const stream = app.streams[1];
  const origin = 'http://127.0.0.1:1234';
  const host = vm.runInNewContext(hostScript + '\nnew Host()', { AgentTerminal });
  Object.assign(host, {
    bridgeNonce: 'nonce', webReady: true, browserHostForeground: true,
    agentChannels: new Map(), agentKeys: [], activeAgentKey: '',
    localOrigin: () => origin, isLocalUrl: url => url === origin,
    controller: {
      getUrl: () => origin,
      runJavaScript: async script => JSON.stringify(vm.runInNewContext(script, {
        window: app.window, location: { origin },
      })),
    },
  });
  app.listen(line => host.onTermBridge(line));
  const push = stream.push(initial);
  await settle();
  await settle();
  const pane = () => screen.render().at(-1).children[0];
  const stage = app.mount(pane());
  const key = host.activeAgentKey;
  const input = [], sizes = [], focus = [];
  const view = vm.runInNewContext(viewScript + '\nnew View()', {
    CELL_BYTES: 16, FONT_SIZE: 14, DEFAULT_BG: '#000', hilog: { info() {} },
    term: {
      create(cols, rows) { sizes.push([cols, rows]); return 7; },
      input(handle, bytes) { assert.equal(handle, 7); input.push(Buffer.from(bytes).toString()); },
      readOutput() { return '\x1b[1;1R'; }, // VT replies must never be treated as user input
      resize(handle, cols, rows) { sizes.push([cols, rows]); },
      copyScreen() { return 0; },
    },
  });
  Object.assign(view, {
    agent: host.agentChannels.get(key), active: true, visible: true,
    encoder: { encodeInto: text => new TextEncoder().encode(text) },
    getUIContext: () => ({ getFocusController: () => ({ requestFocus: id => focus.push(id) }), vp2px: n => n }),
    ctx: { width: 400, height: 190, measureText: () => ({ width: 8 }), fillRect() {} },
  });
  assert.ok(view.agent);
  await view.start();
  assert.equal(await push, true);
  await settle();
  const find = name => screen.render()[0]?.children?.find(child => child?.children?.[0] === name);
  return {
    app, stream, host, view, key, pane, input, sizes, focus, find, screen,
    show: visible => stage.render({ visible }),
    click: name => find(name).props.onClick(),
    writes: () => app.calls.filter(call => call[0] === 'write').map(call => call[3]),
    close() { stage.unmount(); screen.unmount(); list.unmount(); },
  };
}

test('late hand-back confirmation cannot lock a newly regained input session', async () => {
  const app = await harness();
  const list = app.mount(app.tab('session'));
  await app.streams[0].push([agent]);
  const child = list.render().at(-1);
  let finish;
  child.props.source.handBack = () => new Promise(resolve => { finish = resolve; });
  const screen = app.mount(child);
  const stream = app.streams[1];
  const info = { ...agent, control: 'user' };
  await stream.push({ ...snapshot, info });
  const surface = screen.render().at(-1).children[0].props.agent;
  surface.place(true, { left: 0, top: 0, width: 400, height: 300 });
  const pending = surface.handBack(child.props.source, false);
  await stream.push({ type: 'state', info, writable: false });
  await stream.push({ type: 'state', info, writable: true });
  finish({ ok: true, value: 'needs-confirmation' });
  await pending;
  assert.equal(surface.exchange({ type: 'write', data: 'x' }), true);
  screen.unmount();
  list.unmount();
});

test('native screen drains raw VT at snapshot size, tracks hidden output and never starts Bash', async () => {
  const data = 'x'.repeat(16383) + '🙂' + '中'.repeat(262144) + '\x1b[3';
  const { app, stream, view, input, sizes, key, host, focus, show, writes, close } =
    await interactive({ ...snapshot, screen: data });
  assert.deepEqual(app.calls, [['watch', 'session'], ['retain', 'session', 'one'], ['attach', 'session', 'one']]);
  assert.deepEqual(sizes, [[80, 24]]);
  assert.equal(view.ready, true);
  assert.equal(input.join(''), data);
  assert.ok(input.every(part => part.length <= 16384));
  assert.equal(host.agentWidth, 400);
  view.openKeyboard();
  assert.deepEqual(focus, [key]);
  assert.deepEqual(writes(), []);
  show(false);
  assert.equal(host.activeAgentKey, '');
  view.send('hidden');
  await stream.push({ type: 'output', sequence: 10, data: '1m密码\x1b[0m' });
  assert.equal(input.join(''), data + '1m密码\x1b[0m');
  assert.deepEqual(writes(), []);
  show(true);
  assert.equal(host.activeAgentKey, key);
  assert.equal(host.agentChannels.get(key), view.agent);
  assert.ok(app.bridge.every(line => /^DSH_TERM:nonce:\{"op":"agent/.test(line) &&
    !/密码|hidden|screen|"data"/.test(line)));
  close();
  assert.equal(host.agentChannels.size, 0);
  assert.equal(stream.signal.aborted, true);
});

test('native resize and typing share ordered ACKs, only typing takes control, hand-back needs explicit consent', async () => {
  const { stream, view, find, click, writes, app, close } = await interactive();
  view.draw();
  view.draw();
  assert.deepEqual(writes(), [{ type: 'resize', cols: 50, rows: 10, sequence: 1 }]);
  assert.equal(find('交还 Agent'), undefined);
  view.send('中文');
  view.send('\x1b[A');
  view.send('\r');
  assert.equal(writes().length, 1);
  await stream.push({ type: 'state', info: { ...agent, cols: 50, rows: 10 }, writable: true });
  await stream.push({ type: 'ack', sequence: 1 });
  await stream.push({ type: 'state', info: { ...agent, cols: 50, rows: 10, control: 'user' }, writable: true });
  assert.equal(find('交还 Agent').props.disabled, true);
  await click('交还 Agent');
  assert.equal(app.calls.at(-1)[0], 'write');
  for (const sequence of [2, 3, 4]) await stream.push({ type: 'ack', sequence });
  assert.deepEqual(writes().slice(1), ['中文', '\x1b[A', '\r'].map((data, n) =>
    ({ type: 'write', data, typed: true, sequence: n + 2 })));
  await click('交还 Agent');
  assert.deepEqual(app.calls.at(-1), ['handBack', 'session', 'one', false]);
  await settle();
  assert.equal(view.agentWritable, false);
  view.send('locked');
  assert.equal(writes().length, 4);
  click('取消');
  assert.equal(find('确认交还'), undefined);
  await settle();
  assert.equal(view.agentWritable, true);
  await click('交还 Agent');
  await click('确认交还');
  assert.deepEqual(app.calls.at(-1), ['handBack', 'session', 'one', true]);
  await stream.push({ type: 'state', info: agent, writable: true });
  assert.equal(find('交还 Agent'), undefined);
  close();
});

test('limits, origin, visibility, lost control and exited states block writes without interrupting output', async () => {
  const { stream, view, host, app, find, writes, input, close } = await interactive();
  view.send('中'.repeat(7));
  host.webOverlayOpen = true;
  view.send('overlay');
  host.webOverlayOpen = false;
  app.window.__dshNonce = 'wrong';
  view.send('wrong');
  app.window.__dshNonce = host.bridgeNonce;
  host.browserHostForeground = false;
  view.send('background');
  host.browserHostForeground = true;
  assert.equal(writes().length, 0);
  view.send('\x03');
  view.send('queued');
  assert.deepEqual(writes(), [{ type: 'write', data: '\x03', typed: true, sequence: 1 }]);
  await stream.push({ type: 'ack', sequence: 1, refusal: 'read-only' });
  assert.equal(view.agentWritable, false);
  view.send('denied');
  view.draw();
  assert.equal(writes().length, 1);
  const released = { ...agent, control: 'user', agentReleased: true };
  await stream.push({ type: 'state', info: released, writable: true });
  assert.equal(find('交还 Agent'), undefined);
  await stream.push({ type: 'state', info: { ...agent, state: 'exited' }, writable: false });
  view.send('done');
  assert.equal(writes().length, 1);
  assert.equal(input.join(''), '$ ');
  close();
});

test('new attachment discards stale callbacks, pending keys and old screen, rejects sequence gaps', async () => {
  const { app, stream, view, host, key, pane, writes, close } = await interactive();
  view.send('a');
  view.send('b');
  await stream.push({ ...snapshot, screen: 'fresh' }, 2);
  view.send('late');
  assert.equal(host.agentChannels.has(key), false);
  assert.equal(app.window.__dshAgentTerminal(key, { type: 'read' }), '');
  const stage = app.mount(pane());
  assert.notEqual(host.activeAgentKey, key);
  const next = host.agentChannels.get(host.activeAgentKey);
  const data = [];
  next.start(frame => data.push(frame.data));
  await settle();
  assert.deepEqual(data, ['fresh']);
  next.write('\t');
  assert.deepEqual(writes().map(cmd => [cmd.sequence, cmd.data]), [[1, 'a'], [1, '\t']]);
  await stream.push({ type: 'output', data: 'skipped', sequence: 11 }, 2);
  assert.equal(stream.signal.aborted, true);
  assert.equal(host.agentChannels.size, 0);
  stage.unmount();
  close();
});

test('resize bursts coalesce and disabling the experimental plugin releases only the attachment', async () => {
  const { app, view, host, writes, stream, close } = await interactive();
  view.send('ok');
  view.draw();
  view.ctx.width = 2400;
  view.draw();
  await stream.push({ type: 'ack', sequence: 1 });
  assert.deepEqual(writes()[1], { type: 'resize', cols: 240, rows: 10, sequence: 2 });
  await app.toggle(false);
  assert.equal(host.agentChannels.size, 0);
  assert.equal(app.window.__dshAgentTerminal, undefined);
  view.send('stale');
  assert.equal(writes().length, 2);
  assert.deepEqual(app.closed, [['a', 'saved']]);
  close();
});

test('channel ignores a late read after closing and reports malformed frames', async () => {
  let finish;
  const channel = new AgentTerminal('old', () => new Promise(resolve => { finish = resolve; }));
  const seen = [];
  channel.start(frame => seen.push(frame));
  channel.close();
  finish(JSON.stringify({ data: 'stale', cols: 80, rows: 24, initializing: false, writable: true, more: false }));
  await settle();
  assert.deepEqual(seen, []);
  const broken = new AgentTerminal('bad', async (_, cmd) => { seen.push(cmd.type); return '{"cols":-1}'; });
  broken.start(frame => seen.push(frame));
  await settle();
  assert.deepEqual(seen, ['read', 'failed']);
});

test('rawfile includes the terminal controller dependency and the same client', () => {
  for (const file of ['package.json', 'client.js']) {
    assert.deepEqual(fs.readFileSync('entry/src/main/resources/rawfile/tools/harmony-terminal/' + file),
      fs.readFileSync('plugins/dsh-harmony-terminal/' + file));
  }
  const manifest = require('../plugins/dsh-harmony-terminal/package.json');
  for (const pkg of ['terminal-controller', 'remote-access', 'remotes']) {
    assert.ok(manifest.dsh.client.inject.includes('@deepseek-ai/dsh-api-' + pkg));
  }
});

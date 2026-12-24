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
  const output = { textContent: '', scrollTop: 0, scrollHeight: 10, clientHeight: 10 };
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
    const pre = tree?.children.find(child => child?.type === 'pre');
    if (pre) pre.props.ref.current = output;
    effects.forEach(effect => effect());
    return tree?.children;
  }
  render();
  return { output, render, unmount() { for (const hook of hooks) hook?.cleanup?.(); } };
}

async function harness(vt, enabled = true) {
  const streams = [], calls = [], timers = new Set(), bridge = [], closed = [];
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
      environment() { return { ok: true, value: { maxInputBytes: 20, maxBufferedBytes: 512 } }; },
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
  req.async = async file => {
    assert.equal(file, './client.vt.js');
    if (vt) return vt;
    return { Terminal: class {
      text = '';
      buffer = { active: { length: 1, getLine: i => i ? undefined : { translateToString: () => this.text } } };
      write(data, done) { this.text += data; done(); }
      resize() {}
      dispose() {}
    } };
  };
  const window = {
    __dshNonce: 'nonce',
    setInterval() {},
    setTimeout(fn) { timers.add(fn); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
    __ModuleLoader__: { load(module) {
      module.factory(req).apply({
        remote, effect: fn => fn(), inject(deps, fn) { assert.ok(deps.includes('remote.terminal')); fn(this); },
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
  vm.runInNewContext(client, { window, TextEncoder, console: { log: msg => bridge.push(msg) } });
  await settle();
  return {
    get registration() { return registration; },
    calls, streams, bridge, revoke, closed,
    toggle(value, reconnect = false) { enabled = value; return reconnect ? reset() : changed(); },
    tab: session => Tab({ ...slot.inject(session), useTabInfo: () => ({ tab: { visible: true } }) }),
    mount: child => mount(child.type, child.props, react),
    paint() { for (const fn of timers) fn(); timers.clear(); },
  };
}

test('Agent tab follows the experimental bundle, connection resets and access revocation', async () => {
  const app = await harness(null, false);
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

test('Agent screen restores history, follows live output across collapse, and resets on reconnect', async () => {
  const app = await harness();
  const list = app.mount(app.tab('a'));
  await app.streams[0].push([agent]);
  const screen = app.mount(list.render().at(-1));
  await settle();
  const stream = app.streams[1];
  const snapshot = { type: 'snapshot', info: agent, screen: 'history', sequence: 5 };
  assert.equal(await stream.push(snapshot), true);
  await stream.push({ type: 'output', data: '<script>', sequence: 6 });
  app.paint();
  assert.equal(screen.output.textContent, 'history<script>');
  screen.render({ visible: false });
  await stream.push({ type: 'output', data: 'hidden', sequence: 7 });
  app.paint();
  assert.equal(screen.output.textContent, 'history<script>');
  screen.render({ visible: true });
  assert.equal(screen.output.textContent, 'history<script>hidden');
  assert.equal(stream.signal.aborted, false);
  assert.equal(app.streams.length, 2);
  assert.equal(await stream.push({ ...snapshot, screen: 'restored' }, 2), true);
  await stream.push({ type: 'output', data: 'gap', sequence: 8 }, 2);
  app.paint();
  assert.equal(screen.output.textContent, 'restored');
  assert.equal(screen.render()[0].children[1].type, 'button');
  screen.unmount();
  list.unmount();
  assert.equal(stream.signal.aborted, true);
  const attached = [['retain', 'a', 'one'], ['attach', 'a', 'one']];
  assert.deepEqual(app.calls, [['watch', 'a'], ...attached, ...attached]);
  assert.deepEqual(app.bridge, []);
});

// Follow the real retain / attach generator. Only the duplex transport is simulated.
async function interactive() {
  const app = await harness();
  const list = app.mount(app.tab('session'));
  await app.streams[0].push([agent]);
  const screen = app.mount(list.render().at(-1));
  await settle();
  const stream = app.streams[1];
  const snapshot = { type: 'snapshot', screen: '$ ', sequence: 9, info: agent, writable: true };
  await stream.push(snapshot);
  const pane = visible => screen.render({ visible }).at(-1);
  const controls = app.mount(pane(true));
  const render = (visible = true) => controls.render(pane(visible).props);
  const find = (tree, name) => tree?.flatMap(row => row?.children || [])
    .find(child => child?.type === name || child?.children?.[0] === name);
  const field = { value: '' };
  find(render(), 'input').props.ref.current = field;
  return {
    stream, snapshot, render, find, field, app, pane, screen,
    click: name => find(render(), name).props.onClick(),
    writes: () => app.calls.filter(call => call[0] === 'write'),
    close() { controls.unmount(); screen.unmount(); list.unmount(); },
  };
}

test('only explicit input takes control, tracks ACKs separately, and confirms hand-back when required', async () => {
  const { stream, render, find, field, click, writes, app, screen, close } = await interactive();
  const enter = isComposing => find(render(), 'input').props.onKeyDown({
    key: 'Enter', nativeEvent: { isComposing }, preventDefault() {}, stopPropagation() {},
  });
  field.value = '中文';
  enter(true);
  find(render(false), '发送').props.onClick();
  assert.deepEqual(writes(), []);
  assert.equal(find(render(), '交还 Agent'), undefined);
  enter(false);
  assert.equal(field.value, '');
  assert.deepEqual(writes(), [['write', 'session', 'one', { type: 'write', sequence: 1, data: '中文\r', typed: true }]]);
  await stream.push({ type: 'state', info: { ...agent, control: 'user' }, writable: true });
  assert.equal(find(render(), '交还 Agent').props.disabled, true);
  click('Ctrl+C');
  assert.equal(writes().length, 1);
  await stream.push({ type: 'ack', sequence: 1 });
  await stream.push({ type: 'output', sequence: 10, data: '中文' });
  app.paint();
  assert.equal(screen.output.textContent, '$ 中文');
  field.value = 'y';
  click('发送');
  assert.deepEqual(writes()[1][3], { type: 'write', sequence: 2, data: 'y', typed: true });
  await stream.push({ type: 'ack', sequence: 2 });
  await click('交还 Agent');
  assert.deepEqual(app.calls.at(-1), ['handBack', 'session', 'one', false]);
  assert.equal(find(render(), 'input').props.disabled, true);
  click('取消');
  assert.equal(find(render(), '确认交还'), undefined);
  await click('交还 Agent');
  await click('确认交还');
  assert.deepEqual(app.calls.at(-1), ['handBack', 'session', 'one', true]);
  await stream.push({ type: 'state', info: agent, writable: true });
  assert.equal(find(render(), '交还 Agent'), undefined);
  assert.deepEqual(app.bridge, []);
  close();
});

test('input respects byte limits, read-only and exited states, and never replays on reconnect', async () => {
  const { stream, snapshot, render, find, field, click, writes, app, pane, close } = await interactive();
  field.value = '中'.repeat(7);
  click('回车');
  assert.equal(writes().length, 0);
  assert.equal(field.value.length, 7);
  const interrupt = find(render(), 'Ctrl+C').props.onClick;
  interrupt();
  assert.deepEqual(writes()[0][3], { type: 'write', sequence: 1, data: '\x03', typed: true });
  await stream.push({ ...snapshot, writable: false }, 2);
  interrupt();
  assert.equal(writes().length, 1);
  const next = app.mount(pane(true));
  const controls = () => next.render(pane(true).props);
  assert.equal(find(controls(), 'input'), undefined);
  const released = { ...agent, control: 'user', agentReleased: true };
  await stream.push({ type: 'state', info: released, writable: true }, 2);
  assert.equal(find(controls(), '交还 Agent'), undefined);
  find(controls(), 'Tab').props.onClick();
  assert.deepEqual(writes()[1][3], { type: 'write', sequence: 1, data: '\t', typed: true });
  await stream.push({ type: 'ack', sequence: 1, refusal: 'read-only' }, 2);
  assert.equal(find(controls(), 'input'), undefined);
  await stream.push({ type: 'state', info: { ...agent, state: 'exited' }, writable: false }, 2);
  assert.equal(controls(), undefined);
  next.unmount();
  close();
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

const archive = 'entry/src/main/resources/rawfile/tools/official-engine.tar.gz';
test('packaged VT parser restores a snapshot and applies split escape sequences in order', {
  skip: !fs.existsSync(archive) && 'official engine archive not present',
}, async t => {
  const { spawnSync } = require('node:child_process');
  const runtime = fs.readFileSync('entry/src/main/ets/platform/NativeRuntime.ets', 'utf8');
  const buildChunk = runtime.match(/const parser = fs\.readTextSync\(this\.root \+ '[^']*xterm-headless\.js'\);[\s\S]*?this\.writeTextIfChanged\(dest \+ '\/client\.vt\.js', chunk\);/)[0];
  const name = require('../plugins/dsh-harmony-terminal/package.json').name;
  const parser = spawnSync('tar', ['-xOf', archive, './node_modules/@xterm/headless/lib-headless/xterm-headless.js'],
    { encoding: 'utf8' });
  if (parser.error?.code === 'ENOENT' || /zstd.*(?:Cannot exec|not found|No such file)/i.test(parser.stderr)) {
    return t.skip('tar with zstd support required');
  }
  assert.equal(parser.status, 0, parser.stderr);
  let script, vt;
  vm.runInNewContext(buildChunk, {
    root: '', dest: '', name, writeTextIfChanged: (_, text) => { script = text; },
    fs: { readTextSync(path) {
      assert.equal(path, '/engine/node_modules/@xterm/headless/lib-headless/xterm-headless.js');
      return parser.stdout;
    } },
  });
  vm.runInNewContext(script, {
    navigator: { platform: 'HarmonyOS', userAgent: 'ArkWeb' }, performance, setTimeout, clearTimeout,
    window: { __ModuleLoader__: { load(chunk) {
      assert.equal(chunk.id, name);
      assert.equal(chunk.chunk, 'client.vt.js');
      vt = chunk.factory();
    } } },
  });
  const app = await harness(vt);
  const list = app.mount(app.tab('a'));
  await app.streams[0].push([agent]);
  const screen = app.mount(list.render().at(-1));
  await settle();
  const stream = app.streams[1];
  await stream.push({ type: 'snapshot', info: agent, screen: '历史\r\n10%', sequence: 0 });
  await stream.push({ type: 'output', data: '\r\x1b[', sequence: 1 });
  await stream.push({ type: 'output', data: '2K完成', sequence: 2 });
  app.paint();
  assert.equal(screen.output.textContent, '历史\n完成');
  screen.unmount();
  list.unmount();
});

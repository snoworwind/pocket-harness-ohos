'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const ts = require('typescript');

// 用实际 ArkTS 方法配合宿主桩，覆盖偏移视图、短写和设置默认值。
function loadMethod(file, signature, globals) {
  const source = fs.readFileSync('entry/src/main/ets/' + file + '.ets', 'utf8');
  const start = source.indexOf('  ' + signature);
  const end = source.indexOf('\n  }', start);
  assert.ok(start >= 0 && end > start);
  const js = ts.transpileModule('class Host {\n' + source.slice(start, end + 4) + '\n}', {
    compilerOptions: { target: ts.ScriptTarget.ES2020 },
  }).outputText;
  return vm.runInNewContext(js + '\nnew Host()', { ...globals });
}

test('download reuses complete buffers and writes only the decoded range on short writes', async () => {
  for (const offset of [0, 3]) {
    const storage = new Uint8Array(7 + 2 * offset).fill(255);
    const bytes = storage.subarray(offset, offset + 7);
    bytes.set([0, 1, 2, 3, 4, 5, 254]);
    const saved = [];
    const host = loadMethod('pages/Index', 'private async saveDownload(', {
      util: { Base64Helper: class { decodeSync() { return bytes; } } },
      picker: { DocumentViewPicker: class { async save() { return ['target']; } } },
      fs: {
        OpenMode: {}, openSync: () => ({ fd: 1 }), closeSync() {}, fsyncSync() {},
        writeSync(fd, buffer) {
          if (!offset && !saved.length) assert.equal(buffer, bytes.buffer);
          const part = new Uint8Array(buffer).subarray(0, 3);
          saved.push(...part);
          return part.length;
        },
      },
    });
    host.context = {};
    host.safeFileName = name => name;
    host.replyDownload = (id, path) => assert.equal(path, 'target');
    await host.saveDownload('id', { name: 'file', parts: ['data'] });
    assert.deepEqual(saved, [...bytes]);
  }
});

test('UI flags share one read per refresh and only accept explicit booleans', () => {
  let reads = 0;
  let text = '{"keepAlive":true,"showSystemBars":"true"}';
  const host = loadMethod('platform/NativeRuntime', 'readUiFlags()', {
    fs: { accessSync: () => true, readTextSync() { reads++; return text; } },
  });
  host.context = { filesDir: '.' };
  assert.deepEqual({ ...host.readUiFlags() }, { keepAlive: true, showSystemBars: false });
  text = '{"showSystemBars":true}';
  assert.deepEqual({ ...host.readUiFlags() }, { keepAlive: false, showSystemBars: true });
  text = 'null';
  assert.deepEqual({ ...host.readUiFlags() }, { keepAlive: false, showSystemBars: false });
  assert.equal(reads, 3);
});

test('hidden terminal keeps PTY size current and repaints the latest screen on reveal', () => {
  const file = 'pages/Terminal';
  const events = [];
  const globals = {
    DEFAULT_BG: '#101113', FONT_SIZE: 14, CELL_BYTES: 16,
    hilog: { info() {} },
    term: {
      resize() {},
      copyScreen(handle, buffer) {
        events.push('screen');
        new DataView(buffer).setUint32(0, 65, true);
        return 2;
      },
      scrollbackCount: () => 0, cursor: () => 0,
    },
  };
  const host = loadMethod(file, 'private draw()', globals);
  Object.assign(host, {
    ready: true, dirty: true, visible: false, handle: 1, cols: 0, rows: 0,
    resizeGrid: loadMethod(file, 'private resizeGrid(', globals).resizeGrid,
    getUIContext: () => ({ vp2px: n => n }),
    ctx: { width: 16, height: 20, measureText: () => ({ width: 8 }), fillRect() {} },
    session: { resize(cols, rows) { events.push([cols, rows]); } },
    cellBuf: new ArrayBuffer(0),
    viewport: new ArrayBuffer(0), selecting: true, holdTimer: -1,
    clearSelection: loadMethod(file, 'private clearSelection()', {}).clearSelection,
    tick: loadMethod(file, 'private tick()', {}).tick,
    decodeCell: loadMethod(file, 'private decodeCell(', { CELL_BYTES: 16 }).decodeCell,
    onVisibilityChange: loadMethod(file, 'onVisibilityChange()', {}).onVisibilityChange,
    drawCell(x, y, ch) { events.push(ch); },
  });
  host.tick();
  assert.deepEqual(events, [[2, 1]]);
  host.visible = true;
  host.onVisibilityChange();
  host.tick();
  host.tick();
  assert.deepEqual(events, [[2, 1], 'screen', 'A', '']);
  assert.equal(host.selecting, false);
  assert.equal(new DataView(host.viewport).getUint32(0, true), 65);
});

test('unchanged CSS colors skip window writes, including the fallback color', async () => {
  let revision = 1;
  const host = loadMethod('pages/Index', 'private syncBarsFromPage()', { windowModeRevision: () => revision });
  host.appliedBarRevision = revision;
  host.normalizeColor = loadMethod('pages/Index', 'private normalizeColor(', {}).normalizeColor;
  host.url = 'local';
  host.barDark = true;
  host.barBg = '#101113';
  const writes = [];
  host.applyBars = (dark, bg) => {
    writes.push([dark, bg]); host.barDark = dark; host.barBg = bg; host.appliedBarRevision = revision;
  };
  let state = { dark: true, bg: 'rgb(16, 17, 19)' };
  host.controller = { runJavaScript: async () => JSON.stringify(state) };
  async function sample() {
    host.syncBarsFromPage();
    await new Promise(resolve => setImmediate(resolve));
  }
  for (let i = 0; i < 30; i++) await sample();
  state.bg = '';
  await sample();
  assert.deepEqual(writes, []);
  state = { dark: false, bg: 'rgb(250, 250, 250)' };
  await sample();
  state.bg = '#fafafa';
  await sample();
  state.dark = true;
  await sample();
  assert.deepEqual(writes, [[false, '#FAFAFA'], [true, '#FAFAFA']]);
  revision++;
  await sample();
  await sample();
  assert.equal(writes.length, 3, 'configuration changes restore the web theme once');
});

test('web server stops updating the splash after resolving its URL but still logs output', async () => {
  let emit, argv, overlay;
  const display = [], log = [];
  const host = loadMethod('platform/NativeRuntime', 'private startWebAttempt(', {
    setTimeout, clearTimeout,
    redactLogText: text => text,
    NativeProcess: class { constructor(cmd, args, cwd, env, stdout) { emit = stdout; argv = args; } },
  });
  host.root = '/runtime';
  host.context = { filesDir: '/files' };
  host.writeFileAtomic = (path, text) => { overlay = { path, text }; };
  host.appendLog = (name, text) => log.push(text);
  const started = host.startWebAttempt(1234, {}, text => display.push(text));
  emit('dsh we');
  emit('b: http://127.0.0.1:1234/\n');
  assert.equal(await started, 'http://127.0.0.1:1234/');
  assert.equal(overlay.path, '/files/pocket-loopback.patch.yml');
  assert.deepEqual(Array.from(argv).slice(1), ['--profile', 'web', '--patch', overlay.path, '--port', '1234', '--no-open']);
  assert.equal(overlay.text, '- id: connection\n  config:\n    trustedHosts: !!js ctx.webStartup.trustedHosts\n    recovery:\n      followBrowserNetwork: false\n');
  emit('another log line');
  assert.deepEqual(log, ['dsh we', 'b: http://127.0.0.1:1234/\n', 'another log line']);
  assert.deepEqual(display, log.slice(0, 2));
});

test('terminal input retains order on short writes, backpressure, and large pastes', () => {
  const EMPTY_INPUT = new Uint8Array();
  const chunks = [];
  const results = [1, 0, 2];
  const host = loadMethod('pages/Terminal', 'write(text:', {});
  host.encoder = { encodeInto: text => new TextEncoder().encode(text) };
  host.pending = EMPTY_INPUT;
  host.flushInput = loadMethod('pages/Terminal', 'private flushInput()', {
    EMPTY_INPUT, execWrite(id, bytes) {
      assert.ok(bytes.length <= 16384);
      const count = results.shift() ?? bytes.length;
      chunks.push(Buffer.from(bytes.subarray(0, count)));
      return count;
    },
  }).flushInput;
  const paste = '中文'.repeat(7500);
  host.write('开始');
  host.flushInput();
  host.write(paste);
  for (let i = 0; i < 4; i++) host.flushInput();
  assert.equal(host.pending, EMPTY_INPUT);
  assert.equal(Buffer.concat(chunks).toString(), '开始' + paste);
});

test('terminal font changes only when bold or italic changes', () => {
  const host = loadMethod('pages/Terminal', 'private drawCell(', { DEFAULT_BG: 'bg', DEFAULT_FG: 'fg' });
  const fonts = [];
  host.ctx = { set font(value) { fonts.push(value); }, fillText() {}, fillRect() {} };
  host.cellFont = '14px monospace';
  host.fontStyle = 0;
  host.colorOf = (value, fallback) => fallback;
  for (const attrs of [0, 0, 1, 1, 3, 5, 4, 0]) host.drawCell(0, 0, 'a', 0, 0, attrs, 1);
  assert.deepEqual(fonts, ['bold ', 'italic bold ', 'italic ', ''].map(prefix => prefix + host.cellFont));
});

test('maintenance runs once after UI readiness and is cancelled when the server stops', () => {
  const file = 'platform/NativeRuntime';
  const tasks = new Map();
  let id = 0;
  const timers = {
    setTimeout(fn, delay) { assert.ok(delay > 0); tasks.set(++id, fn); return id; },
    clearTimeout(key) { tasks.delete(key); },
  };
  const host = loadMethod(file, 'schedulePostBootMaintenance()', timers);
  const events = [];
  Object.assign(host, {
    maintenanceTimer: -1, pruneTimer: -1, webUrl: 'local', webReady: false,
    stopWebUI: loadMethod(file, 'stopWebUI()', timers).stopWebUI,
    markWebReady: loadMethod('pages/Index', 'private markWebReady()', { BuildProfile: { DEBUG: false } }).markWebReady,
    settleQuarantine() {}, readyTimer: -1, absoluteTimer: -1,
    installNotices() { events.push('notices'); },
    pruneOldRuntimes() { events.push('prune'); },
  });
  host.runtime = host;
  host.markWebReady();
  host.markWebReady();
  assert.equal(tasks.size, 1);
  assert.deepEqual(events, []);
  host.stopWebUI();
  assert.equal(tasks.size, 0);
  host.webUrl = 'restarted';
  host.webReady = false;
  host.markWebReady();
  tasks.get(id)();
  assert.deepEqual(events, ['notices', 'prune']);
});

test('retireRuntimeTree renames stale runtime for sliced pruning and falls back on rename failure', () => {
  const renamed = [];
  let allowRename = true;
  let exists = true;
  const host = loadMethod('platform/NativeRuntime', 'private retireRuntimeTree(', {
    fs: {
      accessSync: () => exists,
      renameSync(from, to) {
        if (!allowRename) throw new Error('EXDEV');
        renamed.push([from, to]);
      },
    },
  });
  const removed = [];
  let sliced = 0;
  Object.assign(host, {
    context: { filesDir: '/sandbox/files' },
    pruneQueue: [],
    pruneTimer: -1,
    pruneSlice() { sliced++; },
    removeTree(p) { removed.push(p); },
  });
  host.retireRuntimeTree('/sandbox/files/runtime-1');
  assert.equal(renamed.length, 1);
  assert.equal(renamed[0][0], '/sandbox/files/runtime-1');
  assert.ok(renamed[0][1].startsWith('/sandbox/files/runtime-stale-'));
  assert.deepEqual(host.pruneQueue, [renamed[0][1]]);
  assert.equal(sliced, 1);
  assert.deepEqual(removed, []);

  allowRename = false;
  host.retireRuntimeTree('/sandbox/files/runtime-2');
  assert.deepEqual(removed, ['/sandbox/files/runtime-2']);

  exists = false;
  host.retireRuntimeTree('/sandbox/files/runtime-3');
  assert.equal(removed.length, 1);
});

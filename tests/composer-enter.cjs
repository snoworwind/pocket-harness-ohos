'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { existsSync } = require('node:fs');
const { join } = require('node:path');
const { spawnSync } = require('node:child_process');
const vm = require('node:vm');

const archive = process.env.ENGINE_ARCHIVE || join(__dirname, '../entry/src/main/resources/rawfile/tools/official-engine.tar.gz');

test('composer shortcuts follow the saved preference and unsubscribe on disposal', async () => {
  const { bindEnterShortcuts, patchClient } = await import('../scripts/engine-patch/composer-enter.mjs');
  assert.throws(() => patchClient('unknown upstream version'), /Unexpected conversation bundle/);
  let value, refresh;
  const form = {
    getSnapshot: () => ({ value }),
    subscribe(fn) { refresh = fn; return () => { refresh = null; }; }
  };
  const catalog = new Map();
  const dispose = bindEnterShortcuts({
    registerFixed(command) {
      assert(!catalog.has(command.id));
      catalog.set(command.id, command);
      return () => catalog.delete(command.id);
    }
  }, [
    { id: 'fixed.send' }, { id: 'fixed.complementary' }, { id: 'fixed.slash' },
    { id: 'fixed.newline', keys: ['Shift', 'Enter'], bindings: [{ code: 'Enter', modifiers: ['shift'] }] }
  ], form);
  assert.deepEqual(catalog.get('fixed.newline').keys, ['Enter']);
  assert(!catalog.has('fixed.send'));
  value = { sendOnEnter: true };
  refresh();
  assert(catalog.has('fixed.send') && catalog.has('fixed.complementary'));
  assert.deepEqual(catalog.get('fixed.newline').keys, ['Shift', 'Enter']);
  value.sendOnEnter = false;
  refresh();
  assert(catalog.has('fixed.slash') && !catalog.has('fixed.send'));
  dispose();
  assert.equal(catalog.size, 0);
  assert.equal(refresh, null);
});

test('shipped composer delegates Enter to Lexical until the General switch is enabled', {
  skip: !existsSync(archive) && 'official engine archive not present'
}, async t => {
  const read = file => {
    const result = spawnSync('tar', ['-xOf', archive, './node_modules/@deepseek-ai/dsh-client-ui-conversation/lib/' + file],
      { encoding: 'utf8', maxBuffer: 4 * 1024 * 1024 });
    if (result.error?.code === 'ENOENT' || /zstd.*(?:Cannot exec|not found|No such file)/i.test(result.stderr)) {
      t.skip('tar with zstd support required');
      return;
    }
    assert.equal(result.status, 0, result.stderr);
    return result.stdout;
  };
  const source = read('client.js');
  if (!source) return;
  const { patchClient } = await import('../scripts/engine-patch/composer-enter.mjs');
  assert.match(read('index.js'), /sendOnEnter: z\.boolean\(\)\.default\(false\)/);
  assert.match(source, /回车发送/);
  assert.match(source, /enterKeyHint:sendOnEnter\?"send":"enter"/);
  assert.equal(patchClient(source), source);
  new vm.Script(source);

  // Run the actual bundled handlers, with just the editor and config services stubbed.
  function section(start, end) {
    const i = source.indexOf(start);
    const j = source.indexOf(end, i + start.length);
    assert(i >= 0 && j > i, start);
    return source.slice(i, j);
  }
  const gate = { current: { running: true, steeringAvailable: true, busyEnter: 'steer' } };
  let onEnter, menu = false, row;
  const submitted = [];
  const editor = {
    registerRootListener() {}, registerUpdateListener() {},
    registerCommand(key, handler) { if (key === 'enter') onEnter = handler; }
  };
  const keyboard = {
    arbitrate: () => menu ? 'consumed' : 'pass',
    submit: mode => submitted.push(mode)
  };
  const form = { set(name, enabled) { assert.equal(name, 'sendOnEnter'); gate.current[name] = enabled; } };
  const ctx = { slots: {
    inject: (_, register) => register(),
    register: (spec, component) => { row = { spec, component }; }
  } };
  const jsx = (type, props) => ({ type, props });
  const keymap = section('function registerComposerKeymap(', 'function installDraftKeyboardDismissal(');
  const commands = Object.fromEntries([...keymap.matchAll(/editor\.registerCommand\(([^,]+),/g)]
    .map(([, key]) => [key, key === 'cn$1' ? 'enter' : key]));
  vm.runInNewContext([
    section('function EnterSendRow(', 'function bindEnterShortcuts('),
    section("ctx.slots.inject('settings.general.group.interaction.item'", '},EnterSendRow));') + '},EnterSendRow));',
    section('function resolveSubmitMode(', 'var ComposerSubmissionPolicy'),
    section('function isComposingEvent(', 'function isApplePlatform('),
    keymap,
    section('function installDraftKeymap(', 'function keepDraftFocus('),
    'installDraftKeymap(editor,keyboard,gate)'
  ].join('\n'), { ...commands, editor, keyboard, gate, Eu() {}, ctx, enterConfig: form, NS: 'conversation',
    react_jsx_runtime: { jsx, jsxs: jsx }, EnterBehaviorRow_module_css_default: {},
    _deepseek_ai_dsh_client_ui_primitives_client: { Switch: 'switch' } });
  const props = row.spec.inject();
  assert.equal(props.hooks.enterConfig, form);
  const render = () => row.component({ ...props, t: k => k,
    useEnterConfig: select => select({ value: gate.current, status: 'ready', writable: true })
  }).props.children[1].props;
  const press = (overrides = {}) => onEnter({ getModifierState: () => false, preventDefault() {}, ...overrides });
  assert.equal(render().checked, false);
  assert.equal(press(), false); // Lexical's lower-priority newline command runs.
  assert.equal(onEnter(null), false); // IME newline without a physical key event.
  assert.equal(press({ ctrlKey: true }), false);
  menu = true;
  assert.equal(press(), true);
  menu = false;
  assert.deepEqual(submitted, []);
  render().onChange(true);
  assert.equal(render().checked, true);
  assert.equal(press({ shiftKey: true }), false);
  press({ isComposing: true });
  press({ keyCode: 229 });
  press({ repeat: true });
  assert.deepEqual(submitted, []);
  assert.equal(press(), true);
  press({ metaKey: true });
  assert.deepEqual(submitted, ['steer', 'queue']);
  render().onChange(false);
  assert.equal(press(), false);
  assert.equal(submitted.length, 2);

  // Verify the two downstream paths too. A declined key reaches the built-in
  // plain-text handler. A click dispatches independently of the preference.
  let breaks = 0;
  const lower = section('n.registerCommand(cn$1,e=>', ',0),n.registerCommand(kn,');
  const insert = vm.runInNewContext(lower.slice(lower.indexOf(',') + 1), {
    ur: () => true, Kr: () => ({}), l: false, a: false, d$1: false, s: true,
    Ue$2: 'lineBreak', n: { dispatchCommand(command) { assert.equal(command, 'lineBreak'); breaks++; return true; } }
  });
  const event = { getModifierState: () => false, preventDefault() {} };
  assert.equal(onEnter(event) || insert(event), true);
  assert.equal(breaks, 1);
  const onPrimary = section('const onPrimary=()=>{if(primaryStops)', ';const claimActive=');
  const click = overrides => vm.runInNewContext(onPrimary + ';onPrimary()', {
    primaryStops: false, primaryResumesQueue: false, primaryRetries: false, empty: false, disabled: false,
    machineBusy: false, uploadsPending: false, primarySubmitMode: 'queue',
    keyboard: { submit: (mode, origin) => submitted.push([mode, origin]) },
    ...overrides
  });
  click();
  assert.deepEqual(submitted[2], ['queue', 'click']);

  // A stopped queue changes the same button to Resume, even with an empty draft.
  const transitions = [];
  click({
    primaryResumesQueue: true, resumingQueue: false, empty: true,
    setResumingQueue: value => transitions.push(value),
    resumeQueue: async () => { transitions.push('resume'); }
  });
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(transitions, [true, 'resume', false]);
  assert.equal(submitted.length, 3);
});

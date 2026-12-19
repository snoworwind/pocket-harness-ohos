#!/usr/bin/env node
// Apply to the staged conversation plugin only. Lexical already handles newline
// insertion, selection, IME and undo when the high-priority keymap returns false.
import { readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const marker = '/* pocket-harness: composer sendOnEnter v1 */';

// These functions run in the conversation client module's factory.
function EnterSendRow({ useEnterConfig, setSendOnEnter, t }) {
  const state = useEnterConfig(value => value);
  const jsx = react_jsx_runtime.jsx;
  const css = EnterBehaviorRow_module_css_default;
  const title = t('settings.sendOnEnter.title');
  return react_jsx_runtime.jsxs('div', {
    className: css.row,
    children: [
      react_jsx_runtime.jsxs('div', {
        className: css.rowText,
        children: [
          jsx('div', { className: css.title, children: title }),
          jsx('div', { className: css.desc, children: t('settings.sendOnEnter.description') })
        ]
      }),
      jsx(_deepseek_ai_dsh_client_ui_primitives_client.Switch, {
        checked: state.value?.sendOnEnter === true,
        disabled: state.status !== 'ready' || !state.writable,
        label: title,
        onChange: setSendOnEnter
      })
    ]
  });
}

// Keep the shortcut guide in sync with the saved preference, including edits
// made while a conversation is already open.
export function bindEnterShortcuts(shortcuts, inputs, form) {
  let previous;
  let remove = [];
  const clear = () => { for (const dispose of remove.splice(0)) dispose(); };
  const refresh = () => {
    const enabled = form.getSnapshot().value?.sendOnEnter === true;
    if (enabled === previous) return;
    previous = enabled;
    clear();
    for (const command of inputs) {
      if (!enabled && (command.id === 'fixed.send' || command.id === 'fixed.complementary')) continue;
      const item = !enabled && command.id === 'fixed.newline'
        ? { ...command, keys: ['Enter'], bindings: [{ code: 'Enter', modifiers: [] }, ...command.bindings] }
        : command;
      remove.push(shortcuts.registerFixed(item));
    }
  };
  const off = form.subscribe(refresh);
  refresh();
  return () => { off(); clear(); };
}

const copy = {
  zh: ['回车发送', '默认按回车换行，点击发送按钮发送。开启后按回车发送，Shift+Enter 换行。'],
  en: ['Send with Enter', 'By default, Enter adds a new line. Tap Send to send a message. Turn this on to send with Enter and use Shift+Enter for a new line.'],
  ja: ['Enter キーで送信', '通常は Enter で改行し、送信ボタンで送信します。オンにすると Enter で送信、Shift+Enter で改行します。'],
  es: ['Enviar con Intro', 'Por defecto, Intro inserta una línea. Activa esta opción para enviar con Intro y usar Mayús+Intro para una línea nueva.'],
  fr: ['Envoyer avec Entrée', 'Par défaut, Entrée insère un saut de ligne. Activez cette option pour envoyer avec Entrée et passer à la ligne avec Maj+Entrée.'],
  de: ['Mit Enter senden', 'Standardmäßig fügt Enter eine neue Zeile ein. Bei aktivierter Option sendet Enter die Nachricht und Umschalt+Enter fügt eine neue Zeile ein.'],
  ru: ['Отправлять по Enter', 'По умолчанию Enter переносит строку. Включите, чтобы отправлять по Enter и переносить строку с помощью Shift+Enter.'],
  pt: ['Enviar com Enter', 'Por padrão, Enter insere uma nova linha. Ative para enviar com Enter e usar Shift+Enter para uma nova linha.']
};

function replace(source, anchor, replacement, count = 1) {
  const parts = source.split(anchor);
  if (parts.length !== count + 1) throw new Error(`Unexpected conversation bundle at ${anchor}`);
  return parts.join(replacement);
}

export function patchClient(source) {
  if (source.includes(marker)) return source;
  const edit = (anchor, result, n) => { source = replace(source, anchor, result, n); };
  const schema = 'const ConversationSettingsFields={';
  edit(schema, schema + 'sendOnEnter:Schema.boolean().default(false),');
  const locale = 'ctx.effect(()=>ctx.locale.register(NS,{zh,en,ja,es,fr,de,ru,pt}),`ui-conversation: dictionaries`)';
  edit(locale, `
    ${marker}
    ${EnterSendRow}
    ${bindEnterShortcuts}
    const enterCopy=${JSON.stringify(copy)};
    const dictionaries={zh,en,ja,es,fr,de,ru,pt};
    for(const [lang, [title, description]] of Object.entries(enterCopy)) {
      dictionaries[lang]={...dictionaries[lang], 'settings.sendOnEnter.title':title,
        'settings.sendOnEnter.description':description};
    }
    ctx.effect(()=>ctx.locale.register(NS,dictionaries),'ui-conversation: dictionaries')`);
  const row = 'ctx.slots.inject(`settings.general.group.interaction.item`,()=>ctx.slots.register({name:`settings.general.group.interaction.item`,id:`composer-enter`';
  edit(row, `
    const enterConfig=ctx.configForms.get(CONVERSATION_SETTINGS_NAMESPACE);
    ctx.slots.inject('settings.general.group.interaction.item',()=>ctx.slots.register({
      name:'settings.general.group.interaction.item',id:'composer-send-on-enter',order:-1,locale:NS,
      inject:()=>({hooks:{enterConfig},setSendOnEnter:enabled=>{void enterConfig.set('sendOnEnter',enabled)}})
    },EnterSendRow));` + row);
  edit('智能体运行时 Enter 键和发送按钮的行为；Cmd/Ctrl+Enter 使用另一行为',
    '选择智能体运行时的发送方式。开启回车发送后，可按 Cmd/Ctrl+Enter 使用另一种方式。');
  edit('What Enter and the Send button do while the agent is running; Cmd/Ctrl+Enter uses the other behavior',
    'Choose how to send while the agent is running. With Send with Enter enabled, Cmd/Ctrl+Enter uses the other option.');
  // Both the empty workspace and an active session render an InputBar.
  edit('hooks:{stopShortcut,busyEnter:', 'hooks:{stopShortcut,enterConfig,busyEnter:', 2);
  edit('useBusyEnter,useFileUploads', 'useBusyEnter,useEnterConfig,useFileUploads');
  edit('const busyEnter=useBusyEnter(s=>s);',
    'const busyEnter=useBusyEnter(s=>s);const sendOnEnter=useEnterConfig(s=>s.value?.sendOnEnter===true);');
  edit('steeringAvailable,busyEnter,intakeFiles', 'steeringAvailable,busyEnter,sendOnEnter,intakeFiles', 2);
  edit('workspaceTrigger,workspacePickerOpen,onWorkspaceKeyDown,hint,showPlaceholder',
    'workspaceTrigger,workspacePickerOpen,onWorkspaceKeyDown,hint,sendOnEnter,showPlaceholder', 2);
  edit('ComposerContentEditable,{editor:workspaceTrigger?null:editor,editable,',
    'ComposerContentEditable,{editor:workspaceTrigger?null:editor,editable,enterKeyHint:sendOnEnter?"send":"enter",');
  edit('registerComposerKeymap(editor,{arbitrate:', 'registerComposerKeymap(editor,{sendOnEnter:()=>gate.current.sendOnEnter,arbitrate:');
  // Keep command/mention selection and composition ahead of the send decision.
  const menu = 'if(handlers.arbitrate(`enter`,false)!==`pass`){event?.preventDefault();return true}';
  edit(menu, menu + 'if(!handlers.sendOnEnter())return false;');
  edit('for(const command of fixedInputs)scope.effect(()=>scope.shortcuts.registerFixed(command),`ui-conversation: ${command.id}`);',
    'scope.effect(()=>bindEnterShortcuts(scope.shortcuts,fixedInputs,enterConfig),"ui-conversation: input shortcuts");');
  return source;
}

export function patchConversation(dir) {
  const hostFile = join(dir, 'index.js');
  const clientFile = join(dir, 'client.js');
  const host = readFileSync(hostFile, 'utf8');
  const client = readFileSync(clientFile, 'utf8');
  const field = 'const ConversationSettingsFields = { ';
  const config = 'const Config = z.object({';
  const nextHost = host.includes(marker) ? host : replace(
    replace(host, field, marker + '\n' + field + 'sendOnEnter: z.boolean().default(false), '),
    config, config + '\n\tsendOnEnter: ConversationSettingsFields.sendOnEnter.volatile(),');
  const nextClient = patchClient(client);
  if (nextClient !== client) writeFileSync(clientFile, nextClient);
  if (nextHost !== host) writeFileSync(hostFile, nextHost);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  patchConversation(resolve(process.argv[2]));
}

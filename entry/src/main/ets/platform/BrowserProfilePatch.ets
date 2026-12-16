// 浏览器插件在 DSH profile 里的登记块（`cordis.patch.yml`）的纯文本处理。
//
// 这段逻辑曾经按「逐字节全等」匹配旧登记行，结果是：profile 里只要多一个空行
// （真实设备上就发生过），旧行就匹配不到、删不掉，后面的守卫看到
// `harmony-native-browser` 又直接 return，于是新版本既不落盘也不改登记——
// 装上新 HAP 仍然永远用旧的坏插件。
//
// 这里改成按标记块 + 行语义识别：允许空行与缩进差异，只改写完全属于本程序的块，
// 其它内容一个字节都不动；任何不确定的情况一律返回 null（调用方保持原样）。

export const BROWSER_PATCH_BEGIN: string = '# pocket-harness-browser begin';
export const BROWSER_PATCH_END: string = '# pocket-harness-browser end';

// 历史版本都认识，遇到就替换；不在这个表里的名字一律当成用户自己的配置。
export const BROWSER_PATCH_NAMES: string[] = [
  '@local/dsh-harmony-browser',
  '@local/dsh-harmony-browser-v2',
  '@local/dsh-harmony-browser-v3',
  '@local/dsh-harmony-browser-v4',
  '@local/dsh-harmony-browser-v5',
  '@local/dsh-harmony-browser-v6',
  '@local/dsh-harmony-browser-v7'
];

export interface BrowserPatchRewrite {
  // 只去掉旧块（关闭浏览器插件时写回的形态）
  textWithoutRow: string;
  // 用当前版本的登记行替换旧块（正常升级时的形态）
  textWithRow: string;
}

export function browserPatchRow(name: string): string {
  return BROWSER_PATCH_BEGIN + '\n- insert:\n    - id: harmony-native-browser\n      name: \'' + name +
    '\'\n      config:\n        enabled: true\n' + BROWSER_PATCH_END + '\n';
}

// 块内只允许这几种行（已 trim、去掉空行）：本程序的 id、已知版本名、可选的
// config/enabled。多任何一行都说明这块被用户改过，不归我们改。
function isOwnedBlockBody(body: string): boolean {
  const lines: string[] = [];
  for (const raw of body.split('\n')) {
    const line = raw.trim();
    if (line !== '') { lines.push(line); }
  }
  if (lines.length < 3) { return false; }
  if (lines[0] !== '- insert:') { return false; }
  if (lines[1] !== '- id: harmony-native-browser') { return false; }
  const nameLine = lines[2];
  if (nameLine.indexOf('name: \'') !== 0 || !nameLine.endsWith('\'')) { return false; }
  if (BROWSER_PATCH_NAMES.indexOf(nameLine.slice(7, nameLine.length - 1)) < 0) { return false; }
  const rest = lines.slice(3);
  if (rest.length === 0) { return true; }
  return rest.length === 2 && rest[0] === 'config:' && rest[1] === 'enabled: true';
}

function appendRow(text: string, row: string): string {
  let body = text;
  // 只处理整个文档是空数组的情况；嵌套或其它用户 YAML 保持原样。
  if (body.trim() === '[]') { body = ''; }
  if (body.length > 0 && !body.endsWith('\n')) { body += '\n'; }
  return body + row;
}

// 块外只有真正的 id/name 登记行才算重复登记；第三方配置里出现
// `harmony-native-browser::new` 这类引导项引用不能阻断升级（真机 better-sidebar 配置）。
function hasStrayBrowserRegistration(text: string): boolean {
  const lines = text.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (/^(?:-\s*)?id:\s*['"]?harmony-native-browser['"]?\s*(?:#.*)?$/.test(line) ||
      /^(?:-\s*)?name:\s*['"]?@local\/dsh-harmony-browser(?:-v[0-9]+)?['"]?\s*(?:#.*)?$/.test(line)) {
      return true;
    }
  }
  return false;
}

// 返回 null 表示无法安全改写（多个块、块内容不像我们写的、块外还有相关登记）。
export function rewriteBrowserPatch(original: string, row: string): BrowserPatchRewrite | null {
  const text = typeof original === 'string' ? original : '';
  const begin = text.indexOf(BROWSER_PATCH_BEGIN);
  if (begin < 0) {
    // 没有标记块时，只有完全没有相关登记才允许追加。
    if (hasStrayBrowserRegistration(text) || text.indexOf('pocket-harness-browser') >= 0) { return null; }
    return { textWithoutRow: text, textWithRow: appendRow(text, row) };
  }
  // 多个块：不知道哪个是当前登记，保持原样交给用户处理。
  if (text.indexOf(BROWSER_PATCH_BEGIN, begin + BROWSER_PATCH_BEGIN.length) >= 0) { return null; }
  const endAt = text.indexOf(BROWSER_PATCH_END, begin);
  if (endAt < 0) { return null; }
  const head = text.slice(0, begin);
  if (hasStrayBrowserRegistration(head) || head.indexOf('pocket-harness-browser') >= 0) { return null; }
  if (!isOwnedBlockBody(text.slice(begin + BROWSER_PATCH_BEGIN.length, endAt))) { return null; }
  let tail = text.slice(endAt + BROWSER_PATCH_END.length);
  if (hasStrayBrowserRegistration(tail) || tail.indexOf('pocket-harness-browser') >= 0) { return null; }
  // 块后紧跟的空行一起吃掉，否则每次升级都会多留一行。
  if (tail.indexOf('\r\n') === 0) { tail = tail.slice(2); } else if (tail.indexOf('\n') === 0) { tail = tail.slice(1); }
  // 原位替换而不是追加到文件末尾：patch 里 insert/remove 的顺序有意义。
  return { textWithoutRow: head + tail, textWithRow: head + row + tail };
}

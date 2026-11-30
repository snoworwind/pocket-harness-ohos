'use strict';
// Static contract only: real DSH profile/client resolution needs device E2E validation.
// 登记块的实际改写逻辑在 BrowserProfilePatch.ets，由 tests/browser-profile-patch.cjs
// 用真实文本覆盖（含真机上「块内多一个空行」的形态）。
const assert = require('node:assert/strict');
const fs = require('node:fs');
const source = fs.readFileSync('entry/src/main/ets/platform/NativeRuntime.ets', 'utf8');
const method = source.slice(source.indexOf('  private installBrowserPlugin(): void {'), source.indexOf('  // 第三方声明随 HAP'));
assert(source.includes('this.installBrowserPlugin();'));
assert(method.includes(".browserAgent === false"));
assert(method.includes("'/harness-home/harmony-native.json'"));
assert(method.includes("'@local/dsh-harmony-browser-v6'"));
// 旧登记不再逐字节比对：交给纯函数按标记块 + 行语义识别（容忍空行/缩进）。
assert(method.includes('const row = browserPatchRow(name);'));
assert(method.includes('const rewrite = rewriteBrowserPatch(original, row);'));
assert(method.includes('if (rewrite === null) { return; }'));
assert(!method.includes('existingRow'));
assert(!method.includes('.includes(candidate)'));
assert(method.includes("fs.mkdirSync(dest); created = true"));
assert(!method.includes('removeTree('));
// 升级 HAP 后同名目录已存在：只新建时写文件会让新插件永远装不进去，必须按 rawfile 覆盖。
assert(method.includes('refreshInstalledBrowserPlugin(dest, marker, markerContent, files, contents)'));
assert(method.includes('private refreshInstalledBrowserPlugin('));
assert(method.includes('fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC'));
assert(method.includes('if (!stale) { return true; }'));
assert(method.indexOf('fs.OpenMode.TRUNC') > method.indexOf('private refreshInstalledBrowserPlugin('));
for (const name of ['package.json', 'index.js', 'client-relay.js', 'relay.cjs', 'credential-provider.js', 'observe.js', 'policy.js', 'audit.js', 'launch.js']) assert(method.includes(`'${name}'`));
assert(method.includes('fs.readTextSync(dest + \'/\' + files[i]) !== contents[i]'));
assert(method.indexOf('this.writeBrowserPatch(patch, rewrite.textWithRow)') > method.indexOf('!== contents[i]'));
assert.equal((method.match(/this\.writeBrowserPatch\(/g) || []).length, 2, '升级路径与关闭路径各写一次');
assert(method.includes('rewrite.textWithoutRow.trim() === \'\' ? \'[]\\n\' : rewrite.textWithoutRow'));
assert(method.includes('directoryStat.isSymbolicLink()'));
assert(method.includes('markerStat.isSymbolicLink()'));
assert(method.includes('stat.isSymbolicLink()'));
assert(source.includes('count <= 0 || count > bytes.length - offset'));
assert(source.includes('this.writeBrowserBytes(out.fd, text)'));
assert(source.includes('fs.listFileSync(dir).length === 0'));
assert(method.includes('this.writeBrowserBytes(out.fd, contents[i])'));
assert(method.includes("this.writeBrowserBytes(out.fd, markerContent)"));
assert(!method.includes('this.normalizeProfilePatch(text)'));
assert(source.includes('真实 DSH profile 的客户端解析尚未'));
console.log('native runtime browser install static contract passed; DSH profile resolution unverified');

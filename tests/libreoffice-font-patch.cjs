'use strict';
// 宿主测试：LibreOffice 鸿蒙 Fontconfig 补丁（系统字体、随包兼容字体、$DSH_HOME/fonts 与别名映射）。
const test = require('node:test');
const assert = require('node:assert/strict');
const cp = require('node:child_process');
const { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } = require('node:fs');
const { tmpdir } = require('node:os');
const { join, posix } = require('node:path');
const vm = require('node:vm');

const root = join(__dirname, '..');
const patchScript = join(root, 'scripts/engine-patch/libreoffice-ohos.mjs');

function makeKitFixture() {
  return `import { mkdir, stat, writeFile } from 'node:fs/promises';
import { isAbsolute, join, posix } from 'node:path';

async function resolveEngine() {
\tconst details = platform === "linux" ? report() : {};
\treturn details;
}

function options(engine) {
\tconst nativeGui = engine.backend === "native" && !platformTarget()?.startsWith("linux-");
\treturn { nativePreview: nativeGui, nativePresentation: nativeGui };
}

function present(engine, child, source) {
\tif (engine.backend !== "native" || platformTarget()?.startsWith("linux-")) throw new Error("unavailable");
\tchild.stdin.write(source);
}

function nativeEnvironment(profile, programDirectory, source = process.env, platform = process.platform) {
\tconst env = {};
\tif (platform === "linux") env.LD_LIBRARY_PATH = programDirectory;
\treturn env;
}

function platformFontDirectories(env = process.env) {
\tconst home = env.HOME || "";
\tconst shared = (env.XDG_DATA_DIRS ?? "/usr/local/share:/usr/share").split(":").filter(Boolean);
\treturn [...new Set([
\t\t...shared.map((path) => posix.join(path, "fonts")),
\t\tposix.join(home, ".fonts")
\t])];
}

async function prepareNativeFontProfile(profile, substitutions, platform = process.platform) {
\tif (platform === "linux") await writeFile(join(profile, "fonts.conf"), nativeFontConfig(substitutions), { flag: "wx", mode: 384 });
\tconst escape = (value) => value;
\treturn { profile, substitutions, escape };
}

function nativeInputArgs(bytes, format) {
\treturn ["--input-bytes", String(bytes.byteLength), "--input-format", format];
}
async function render(engine, source, operation, profile, signal) {
\treturn withNativeEngine(engine, profile, async (engine) => {
\t\tconst child = spawnNative(engine.executable, [...nativeInputArgs(source, operation.extension),]);
\t\tchild.stdin.write(source);
\t\tconst next = async () => {};
\t});
}
async function runNative(engine, input, profile, signal) {
\tconst child = spawnNative(engine.executable, [...nativeInputArgs(input.bytes, input.format),]);
\tchild.stdin.end(input.bytes);
\tconst planned = plan(ready, operation);
\tconst code = await new Promise((resolve, reject) => {
\t\t\t\t\tif (failure) reject(failure);
\t\t\t\t\telse resolve(code);
\t});
\treturn { planned, message: \`invalid response (exit \${code}). \${stderr}\` };
}
`;
}

test('LibreOffice Kit 0.3.0 uses headless OHOS fonts, seekable Office files and PDF stdin', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'lo-font-patch-'));
  try {
    const libDir = join(dir, 'lib');
    mkdirSync(libDir, { recursive: true });
    const indexPath = join(libDir, 'index.js');
    const cliPath = join(libDir, 'cli.js');
    const fixture = makeKitFixture();
    writeFileSync(indexPath, fixture);
    writeFileSync(cliPath, '#!/usr/bin/env node\n' + fixture);

    const res = cp.spawnSync(process.execPath, [patchScript, indexPath], { encoding: 'utf8' });
    assert.equal(res.status, 0, res.stderr);
    assert.ok(readFileSync(cliPath, 'utf8').startsWith('#!/usr/bin/env node\n'));

    for (const target of [indexPath, cliPath]) {
      const patched = readFileSync(target, 'utf8');
      assert.match(patched, /function buildOhosFontconfigXml\(env\)/);
      assert.match(patched, /engine", "libreoffice", "share", "fonts"/);
      assert.match(patched, /env\.DSH_HOME/);
      assert.equal(patched.match(/writeFile\(join\(profile, "fonts.conf"\)/g).length, 1);
      assert.match(patched, /child.stdin.end\(transport.bytes\)/);
      const transport = { join, writes: [], platformTarget: () => 'darwin-arm64' };
      transport.writeFile = (...args) => transport.writes.push(args);
      vm.runInNewContext(patched.replace(/^import .*$/gm, ''), transport);
      const bytes = Buffer.from('test');
      const headless = { backend: 'native', headlessOnly: true };
      assert.equal(transport.options(headless).nativePreview, false);
      assert.equal(transport.options(headless).nativePresentation, false);
      assert.throws(() => transport.present(headless), /unavailable/);
      const desktop = { backend: 'native' };
      assert.equal(transport.options(desktop).nativePresentation, true);
      const writes = [];
      transport.present(desktop, { stdin: { write: data => writes.push(data) } }, bytes);
      assert.deepEqual(writes, [bytes]);
      const signal = new AbortController().signal;
      const prepare = format => transport.prepareOhosInput({ headlessOnly: true }, bytes, format, dir, signal);
      assert.equal((await prepare('pdf')).bytes, bytes);
      assert.equal(transport.writes.length, 0);
      const input = await prepare('xlsx');
      assert.deepEqual([...input.args], ['--input-path', join(dir, 'source.xlsx')]);
      assert.equal(input.bytes, undefined);
      assert.equal(transport.writes[0][1], bytes);
      assert.equal(transport.writes[0][2].flag, 'wx');
      await assert.rejects(prepare('../file'), /Invalid document format/);

      const requests = [];
      transport.withNativeEngine = (engine, profile, run) => run(engine);
      transport.spawnNative = (path, args) => {
        const request = { args: [...args], stdin: [] };
        requests.push(request);
        return { stdin: { write: data => request.stdin.push(data) } };
      };
      await transport.render(headless, bytes, { extension: 'odt' }, dir, signal);
      await transport.render(headless, bytes, { extension: 'pdf' }, dir, signal);
      assert.deepEqual(requests, [
        { args: ['--input-path', join(dir, 'source.odt')], stdin: [] },
        { args: ['--input-bytes', '4', '--input-format', 'pdf'], stdin: [bytes] }
      ]);

      const fnMatch = patched.match(/function buildOhosFontconfigXml\(env\) \{[\s\S]*?\n\}/);
      assert.ok(fnMatch, 'buildOhosFontconfigXml function should be present');
      const context = { join, posix };
      vm.runInNewContext(fnMatch[0], context);

      const xml = context.buildOhosFontconfigXml({
        IEC_SYSROOT: '/data/runtime',
        DSH_HOME: '/data/harness&home'
      });
      assert.ok(xml.startsWith("<?xml version='1.0'?><fontconfig>"));
      assert.ok(xml.includes('<dir>/system/fonts</dir>'));
      assert.ok(xml.includes('<dir>/data/runtime/engine/libreoffice/share/fonts</dir>') ||
        xml.includes('<dir>\\data\\runtime\\engine\\libreoffice\\share\\fonts</dir>') ||
        xml.includes('libreoffice'));
      assert.ok(xml.includes('&amp;home'), 'XML special characters in DSH_HOME should be escaped');
      for (const family of ['Calibri', 'Carlito', 'Cambria', 'Caladea', 'Arial', 'Liberation Sans', 'Times New Roman', 'Liberation Serif', 'Consolas', 'Liberation Mono', 'Symbol', 'OpenSymbol', 'Microsoft YaHei', 'SimSun']) {
        assert.ok(xml.includes(`<family>${family}</family>`), `missing font family ${family}`);
      }

      const dirsMatch = patched.match(/function platformFontDirectories\(env = process\.env\) \{[\s\S]*?\n\}/);
      assert.ok(dirsMatch, 'platformFontDirectories function should be present');
      const dirsCtx = { posix, process };
      vm.runInNewContext(dirsMatch[0], dirsCtx);
      const dirs = dirsCtx.platformFontDirectories({
        HOME: '/home/u',
        IEC_SYSROOT: '/data/runtime',
        DSH_HOME: '/data/harness-home'
      });
      assert.ok(dirs.includes('/system/fonts'));
      assert.ok(dirs.includes('/data/runtime/engine/libreoffice/share/fonts'));
      assert.ok(dirs.includes('/data/harness-home/fonts'));
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

import { readFile, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';

const PATCH_MARKER = '/* pocket-harness-ohos: libreoffice-ohos v2 */';

const [file, mode] = process.argv.slice(2);
if (!file) throw new Error('Expected the bundled LibreOffice Kit lib/index.js path');
if (mode !== undefined && mode !== '--render-only') throw new Error('Unknown LibreOffice Kit patch mode');
const files = [file, join(dirname(file), 'cli.js')];
const patched = await Promise.all(files.map(patchEntry));
await Promise.all(files.map((path, index) => writeFile(path, patched[index])));

async function patchEntry(path) {
  let source = await readFile(path, 'utf8');
  if (source.includes(PATCH_MARKER)) return source;

  function replaceOnce(anchor, replacement) {
    if (source.split(anchor).length !== 2) throw new Error(`LibreOffice Kit source changed in ${path}: ${anchor}`);
    source = source.replace(anchor, () => replacement);
  }

  if (mode !== '--render-only') applyRuntimePatch();
  replaceOnce('const planned = plan(ready, operation);', `let planned;
			try {
				planned = plan(ready, operation);
			} catch (cause) {
				if (!engine.headlessOnly || ready.documentType !== "spreadsheet") throw cause;
				if (cause instanceof ConversionError) throw cause;
				const message = cause instanceof Error ? cause.message : String(cause);
				throw new ConversionError("invalid-document", "Calc tile planning failed before any paint request: " + message, { cause });
			}
			if (engine.headlessOnly && process.env.OFFICE_LOAD_DIAGNOSTICS === "1" && ready.documentType === "spreadsheet")
				console.error("officeRender calc-plan regions=" + planned.regions.length);`);
  // The CLI must keep its hashbang on the very first line.
  return source.replace(/^(#![^\n]*\n)?/, (prefix) => `${prefix}${PATCH_MARKER}\n`);

  function applyRuntimePatch() {
  const resolverStart = '\tconst details = platform === "linux" ? report() : {};';
  replaceOnce(resolverStart, `
	const harmonyRoot = process.env.IEC_SYSROOT;
	if (arch === "arm64" && harmonyRoot && isAbsolute(harmonyRoot)) {
		const root = join(harmonyRoot, "engine", "libreoffice");
		const programDirectory = join(root, "program");
		const executable = join(harmonyRoot, "bin", "dsh-office-worker");
		const [program, launcher] = await Promise.all([stat(programDirectory), stat(executable)]);
		if (!program.isDirectory() || !launcher.isFile() || !(launcher.mode & 73)) {
			throw new Error("Incomplete Pocket Harness LibreOffice installation");
		}
		return { backend: "native", root, programDirectory, executable, headlessOnly: true };
	}
${resolverStart}`);
  // Kit 0.3.0 shares GUI availability between preview and fullscreen presentation.
  replaceOnce('const nativeGui = engine.backend === "native" &&',
    'const nativeGui = engine.backend === "native" && !engine.headlessOnly &&');
  replaceOnce('if (engine.backend !== "native" || platformTarget()?.startsWith("linux-"))',
    'if (engine.headlessOnly || engine.backend !== "native" || platformTarget()?.startsWith("linux-"))');
  replaceOnce('if (platform === "linux") env.LD_LIBRARY_PATH = programDirectory;',
    'if (platform === "linux" && !(source.IEC_SYSROOT || process.env.IEC_SYSROOT)) env.LD_LIBRARY_PATH = programDirectory;');
  const fontProfile = 'async function prepareNativeFontProfile(profile, substitutions, platform = process.platform) {';
  // Kit writes fonts.conf itself with O_EXCL. Select its contents in place.
  replaceOnce('if (platform === "linux") await writeFile(join(profile, "fonts.conf"), nativeFontConfig(substitutions), {',
    'if (process.env.IEC_SYSROOT || platform === "linux") await writeFile(join(profile, "fonts.conf"), process.env.IEC_SYSROOT ? buildOhosFontconfigXml(process.env) : nativeFontConfig(substitutions), {');
  const sharedFonts = '\t\t...shared.map((path) => posix.join(path, "fonts")),';
  replaceOnce(sharedFonts,
    '\t\t...((env.IEC_SYSROOT || process.env.IEC_SYSROOT) ? ["/system/fonts", posix.join(env.IEC_SYSROOT || process.env.IEC_SYSROOT, "engine", "libreoffice", "share", "fonts")] : []),\n' +
    '\t\t...((env.DSH_HOME || process.env.DSH_HOME) ? [posix.join(env.DSH_HOME || process.env.DSH_HOME, "fonts")] : []),\n' +
    sharedFonts);
  replaceOnce(fontProfile, `function buildOhosFontconfigXml(env) {
	const escapeXml = (value) => String(value).replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll("\\"", "&quot;").replaceAll("'", "&apos;");
	const dirs = ["/system/fonts", posix.join(env.IEC_SYSROOT, "engine", "libreoffice", "share", "fonts")];
	if (env.DSH_HOME) dirs.push(posix.join(env.DSH_HOME, "fonts"));
	const aliases = [
		[["Calibri"], ["Carlito", "HarmonyOS Sans SC", "sans-serif"]],
		[["Arial", "Helvetica", "Segoe UI", "Tahoma", "Verdana"], ["Liberation Sans", "HarmonyOS Sans SC", "sans-serif"]],
		[["Microsoft YaHei", "微软雅黑", "SimHei", "黑体", "DengXian", "等线", "PingFang SC"], ["HarmonyOS Sans SC", "Noto Sans CJK SC", "sans-serif"]],
		[["Cambria"], ["Caladea", "HarmonyOS Sans SC", "serif"]],
		[["Times New Roman", "Times", "Georgia"], ["Liberation Serif", "HarmonyOS Sans SC", "serif"]],
		[["SimSun", "宋体", "NSimSun", "新宋体", "FangSong", "仿宋", "KaiTi", "楷体"], ["Noto Serif CJK SC", "HarmonyOS Sans SC", "serif"]],
		[["Consolas", "Courier New", "Courier", "Menlo", "Monaco"], ["Liberation Mono", "monospace"]],
		[["Symbol", "Wingdings", "Webdings"], ["OpenSymbol"]]
	];
	const dirXml = dirs.map((dir) => \`<dir>\${escapeXml(dir)}</dir>\`).join("");
	const aliasXml = aliases.flatMap(([families, prefers]) => {
		const prefer = prefers.map((name) => \`<family>\${escapeXml(name)}</family>\`).join("");
		return families.map((family) => \`<alias><family>\${escapeXml(family)}</family><prefer>\${prefer}</prefer></alias>\`);
	}).join("");
	return \`<?xml version='1.0'?><fontconfig>\${dirXml}\${aliasXml}</fontconfig>\\n\`;
}
${fontProfile}`);
  // The OHOS import filters can require a seekable file with a real URL.
  const inputArgs = 'function nativeInputArgs(bytes, format) {';
  replaceOnce(inputArgs, `async function prepareOhosInput(engine, bytes, format, profile, signal) {
	if (!engine.headlessOnly || format === "pdf") return { args: nativeInputArgs(bytes, format), bytes };
	if (!/^[a-z0-9]+$/i.test(format)) throw new TypeError("Invalid document format");
	const path = join(profile, "source." + format);
	await writeFile(path, bytes, { flag: "wx", mode: 384, signal });
	signal?.throwIfAborted();
	return { args: ["--input-path", path] };
}
${inputArgs}`);
  for (const args of ['input.bytes, input.format', 'source, operation.extension']) {
    const anchor = `...nativeInputArgs(${args}),`;
    const spawn = 'const child = spawnNative(engine.executable, [';
    const start = source.lastIndexOf(spawn, source.indexOf(anchor));
    if (start < 0) throw new Error(`LibreOffice Kit input transport changed: ${args}`);
    source = source.slice(0, start) + `const transport = await prepareOhosInput(engine, ${args}, profile, signal);\n\t\t` + source.slice(start);
    replaceOnce(anchor, '...transport.args,');
  }
  replaceOnce('child.stdin.end(input.bytes);', 'child.stdin.end(transport.bytes);');
  // Presentation also writes source to stdin. Only change the image renderer.
  const renderWrite = 'child.stdin.write(source);\n\t\tconst next = async () => {';
  replaceOnce(renderWrite, renderWrite.replace('child.stdin.write(source);',
    'if (transport.bytes) child.stdin.write(transport.bytes);'));
  const close = '\t\t\t\t\tif (failure) reject(failure);\n\t\t\t\t\telse resolve(code);';
  replaceOnce(close, close.replace('resolve(code)', 'resolve({ code, exitSignal: signal })'));
  replaceOnce('const code = await new Promise((resolve, reject) => {',
    'const { code, exitSignal } = await new Promise((resolve, reject) => {');
  replaceOnce('invalid response (exit ${code}). ${stderr}',
    'invalid response (${exitSignal ? "signal " + exitSignal : "exit " + code}). ${stderr}');
  }
}

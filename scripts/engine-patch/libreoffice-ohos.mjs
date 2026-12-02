import { readFile, writeFile } from 'node:fs/promises';

const [file] = process.argv.slice(2);
if (!file) throw new Error('Expected the bundled LibreOffice Kit lib/index.js path');
let source = await readFile(file, 'utf8');

function replaceOnce(anchor, replacement) {
  if (source.split(anchor).length !== 2) throw new Error(`LibreOffice Kit source changed: ${anchor}`);
  source = source.replace(anchor, () => replacement);
}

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
replaceOnce('nativePreview: engine.backend === "native" && !engine.legacyInputPath,',
  'nativePreview: engine.backend === "native" && !engine.legacyInputPath && !engine.headlessOnly,');
replaceOnce('if (platform === "linux") env.LD_LIBRARY_PATH = programDirectory;',
  'if (platform === "linux" && !source.IEC_SYSROOT) env.LD_LIBRARY_PATH = programDirectory;');
const fontProfile = 'async function prepareNativeFontProfile(profile, substitutions) {';
replaceOnce(fontProfile, `${fontProfile}
	if (process.env.IEC_SYSROOT) {
		await writeFile(join(profile, "fonts.conf"),
			"<?xml version='1.0'?><fontconfig><dir>/system/fonts</dir></fontconfig>\\n", { flag: "wx", mode: 384 });
	}`);
const sharedFonts = '\t\t...shared.map((path) => posix.join(path, "fonts")),';
replaceOnce(sharedFonts, '\t\t...(env.IEC_SYSROOT ? ["/system/fonts"] : []),\n' + sharedFonts);

await writeFile(file, source);

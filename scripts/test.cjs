'use strict';

const fs = require('node:fs');
const path = require('node:path');
const cp = require('node:child_process');

const root = path.resolve(__dirname, '..');

function loadTypeScript() {
  const candidates = [
    process.env.TYPESCRIPT_PATH,
    'typescript',
    process.env.DEVECO_HOME &&
      path.join(process.env.DEVECO_HOME, 'tools/hvigor/hvigor/node_modules/typescript'),
  ].filter(Boolean);

  for (const candidate of candidates) {
    try {
      return require(candidate);
    } catch {
      // Try next candidate
    }
  }
  throw new Error('Install TypeScript or set TYPESCRIPT_PATH to its package directory');
}

function supportsTestTimeout(nodeVersion) {
  const [major, minor] = nodeVersion.replace(/^v/, '').split('.').map(Number);
  return major > 20 || (major === 20 && minor >= 11);
}

function discoverTests() {
  // 排除共享辅助模块（posix-only.cjs）与不走 node:test 的独立脚本（fetch-redirect.cjs，由 package.json 单独执行）
  const excludedRootTests = new Set(['posix-only.cjs', 'fetch-redirect.cjs']);
  const testsDir = path.join(root, 'tests');
  const rootTests = fs
    .readdirSync(testsDir)
    .filter((name) => name.endsWith('.cjs') && !excludedRootTests.has(name))
    .sort()
    .map((name) => path.join(testsDir, name));

  const scriptTests = [
    path.join(root, 'scripts/test-browser-control.cjs'),
    path.join(root, 'scripts/test-browser-bridge.cjs'),
  ].filter((file) => fs.existsSync(file));

  const browserPluginDir = path.join(root, 'plugins/dsh-harmony-browser');
  const browserPluginTests = fs
    .readdirSync(browserPluginDir)
    .filter(
      (name) =>
        name === 'test.mjs' ||
        name.endsWith('.test.mjs') ||
        name.endsWith('.test.cjs')
    )
    .sort()
    .map((name) => path.join(browserPluginDir, name));

  return [...rootTests, ...scriptTests, ...browserPluginTests];
}

const ts = loadTypeScript();

const coreDir = path.join(root, 'entry/src/main/ets/core');
const outDir = path.join(root, '.test-build');
fs.mkdirSync(outDir, { recursive: true });

const coreFiles = fs
  .readdirSync(coreDir)
  .filter((name) => name.endsWith('.ts'))
  .map((name) => path.join(coreDir, name));

const compilerOptions = {
  strict: true,
  target: ts.ScriptTarget.ES2020,
  module: ts.ModuleKind.CommonJS,
  outDir,
  skipLibCheck: true,
  types: [],
};

// Tests require .test-build/<module>.js directly, regardless of the caller's cwd.
const program = ts.createProgram(coreFiles, {
  ...compilerOptions,
  rootDir: coreDir,
  module: ts.ModuleKind.Node16,
  moduleResolution: ts.ModuleResolutionKind.Node16,
});
const diagnostics = ts.getPreEmitDiagnostics(program);
if (diagnostics.length > 0) {
  console.error(
    ts.formatDiagnosticsWithColorAndContext(diagnostics, {
      getCanonicalFileName: (fileName) => fileName,
      getCurrentDirectory: () => root,
      getNewLine: () => '\n',
    })
  );
  process.exit(1);
}
program.emit();

const nativeSource = fs.readFileSync(
  path.join(root, 'entry/src/main/ets/platform/DeepSeek.ets'),
  'utf8'
);
fs.writeFileSync(
  path.join(outDir, 'DeepSeek.js'),
  ts.transpileModule(nativeSource, { compilerOptions }).outputText
);

const nodeArgs = ['--test'];
if (supportsTestTimeout(process.versions.node)) {
  nodeArgs.push('--test-timeout=120000');
}
nodeArgs.push(...discoverTests());

const result = cp.spawnSync(process.execPath, nodeArgs, { stdio: 'inherit' });
process.exit(result.status ?? 1);

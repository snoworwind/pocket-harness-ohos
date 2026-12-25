#!/usr/bin/env node
// 跨平台构建入口（Windows / macOS / Linux 通用），替代原来的 build.ps1。
//
//   node scripts/build.mjs [--deveco-home <path>] [--clean] [--force-ohpm]
//                          [--strict-runtime-manifest] [--release] [--audit-release-assets] [--prebuilt-har]
//
// 每次构建前都会按实际随包的运行时归档重算 runtime-manifest.version（哈希只在
// 构建时临时算，不落盘）；--strict-runtime-manifest（或
// DSH_STRICT_RUNTIME_MANIFEST=1）只校验不写回，供 CI/发布门禁使用：清单与
// 产物不一致时直接失败。
// --release（或 DSH_BUILD_MODE=release）会强制打开严格的清单校验：
// 发布构建不接受“先 sync 再打包”的自动修正，debug 构建行为保持不变。
//
// 只需要一个 Node 18+ 来跑这个脚本；hvigor、ohpm、SDK、JDK 都从 DevEco 安装目录里取，
// 所以 DevEco 可以用命令行工具包或完整安装，不必打开 IDE。
//
// 签名完全交给构建配置本身：签名材料写在 build-profile.json5 的 signingConfigs 里
// （本地填写、不要提交），或由 DevEco 注入。脚本不会改动任何构建配置文件。
import { existsSync, readFileSync, copyFileSync, statSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { homedir } from 'node:os';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const argv = process.argv.slice(2);
const flag = (name) => argv.includes(`--${name}`);
const option = (name) => {
  const i = argv.indexOf(`--${name}`);
  return i >= 0 && argv[i + 1] && !argv[i + 1].startsWith('--') ? argv[i + 1] : undefined;
};

const isWindows = process.platform === 'win32';
const exe = (name) => (isWindows ? `${name}.exe` : name);

function fail(message) {
  console.error(`build: ${message}`);
  process.exit(1);
}

function devecoCandidates() {
  const list = [];
  if (isWindows) {
    const local = process.env.LOCALAPPDATA;
    if (local) {
      const homeFile = join(local, 'Huawei', 'DevEcoStudio6.1', '.home');
      if (existsSync(homeFile)) {
        const text = readFileSync(homeFile, 'utf8').trim();
        if (text) list.push(text);
      }
    }
    list.push('C:\\Program Files\\Huawei\\DevEco Studio');
  } else if (process.platform === 'darwin') {
    list.push('/Applications/DevEco-Studio.app/Contents');
  } else {
    const home = homedir();
    list.push(join(home, 'deveco-studio'), '/opt/deveco-studio', '/usr/local/deveco-studio');
  }
  return list;
}

function findDeveco() {
  const explicit = option('deveco-home') ?? process.env.DEVECO_HOME;
  if (explicit) {
    if (!['tools', ''].some(dir => existsSync(join(explicit, dir, 'hvigor', 'bin', 'hvigorw.js')))) {
      fail(`DEVECO_HOME 下找不到 hvigor：${explicit}`);
    }
    return explicit;
  }
  for (const candidate of devecoCandidates()) {
    if (existsSync(join(candidate, 'tools', 'hvigor', 'bin', 'hvigorw.js'))) return candidate;
  }
  fail('找不到 DevEco 安装目录：用 --deveco-home 或环境变量 DEVECO_HOME 指定');
  return '';
}

const deveco = findDeveco();
const tools = existsSync(join(deveco, 'tools', 'hvigor', 'bin', 'hvigorw.js')) ? join(deveco, 'tools') : deveco;
const hvigor = join(tools, 'hvigor', 'bin', 'hvigorw.js');
const bundledNode = isWindows
  ? join(deveco, 'tools', 'node', 'node.exe')
  : join(deveco, tools === deveco ? 'tool' : 'tools', 'node', 'bin', 'node');
const nodeBin = existsSync(bundledNode) ? bundledNode : process.execPath;
const sdk = join(deveco, 'sdk');
const jbr = join(deveco, 'jbr');
const ohpm = join(tools, 'ohpm', 'bin', isWindows ? 'ohpm.bat' : 'ohpm');

const env = {
  ...process.env,
  DEVECO_SDK_HOME: sdk,
  ...(existsSync(jbr) ? { JAVA_HOME: jbr } : {})
};

function run(command, args, label) {
  const result = spawnSync(command, args, {
    cwd: root,
    env,
    stdio: 'inherit',
    shell: isWindows && /\.(bat|cmd)$/i.test(command)
  });
  if (result.error) fail(`${label}: ${result.error.message}`);
  if (result.status !== 0) fail(`${label}: exit ${result.status}`);
}

// ── 构建配置 ───────────────────────────────────────────────────────────────
// build-profile.json5 被 .gitignore 排除（含证书路径与口令）；首次构建用模板生成。
const profilePath = join(root, 'build-profile.json5');
const examplePath = join(root, 'build-profile.example.json5');
if (!existsSync(profilePath) && existsSync(examplePath)) {
  copyFileSync(examplePath, profilePath);
  console.log('build: 已由 build-profile.example.json5 生成 build-profile.json5');
}

// ── 依赖 ──────────────────────────────────────────────────────────────────
if (!existsSync(join(root, 'entry', 'oh_modules', 'iec')) || flag('force-ohpm')) {
  if (!existsSync(ohpm)) fail(`找不到 ohpm：${ohpm}`);
  run(ohpm, ['install', '--all'], 'ohpm install');
}

// ── 运行时清单 ────────────────────────────────────────────────────────────
// 版本号必须跟本次真正打进 HAP 的运行时归档一致：引擎/npm/python/vim 换了却
// 忘了改 version 时，设备会命中旧 runtime 目录的 .installed，继续用旧运行时。
// 哈希不落盘：只有真正有归档的机器（打包机/本地构建）才能算，CI 上会跳过。
const runtimeManifest = join(root, 'scripts', 'runtime-manifest.mjs');
const buildMode = (option('build-mode') ?? process.env.DSH_BUILD_MODE ?? '').toLowerCase();
const releaseBuild = flag('release') || buildMode === 'release';
const strictRuntimeManifest =
  flag('strict-runtime-manifest') || releaseBuild || process.env.DSH_STRICT_RUNTIME_MANIFEST === '1';
if (releaseBuild) console.log('build: release 构建，强制校验 runtime-manifest');
run(
  process.execPath,
  [runtimeManifest, strictRuntimeManifest ? 'check' : 'sync'],
  strictRuntimeManifest ? 'runtime manifest check' : 'runtime manifest sync'
);

// ── 构建 ──────────────────────────────────────────────────────────────────
const terminalArchive = join(root, 'native', 'terminal', 'libghostty-vt', 'prebuilt', 'lib', 'arm64-v8a', 'libghostty-vt.a');
const har = join(root, 'native', 'iec', 'platform', 'ohos', 'har');
const harProfile = readFileSync(join(har, 'build-profile.json5'), 'utf8');
if (flag('prebuilt-har')) {
  if (/externalNativeOptions/.test(harProfile)) fail('预编译 HAR 模式不能启用原生编译');
  for (const name of ['libc++_shared.so', 'libdsh_terminal.so', 'libiec_server.so', 'libncploader.so']) {
    const file = statSync(join(har, 'libs', 'arm64-v8a', name), { throwIfNoEntry: false });
    if (!file?.isFile() || !file.size) fail(`缺少预编译 HAR 库 ${name}`);
  }
} else if (!existsSync(terminalArchive)) {
  fail('缺少终端内核 libghostty-vt 静态库：先在 WSL 运行 `wsl -u root bash scripts/build-terminal-libghostty-vt-docker.sh`（在全新 Docker 容器内编译，产物不入库）');
}
const abiFilters = harProfile.match(/\babiFilters["']?\s*:\s*\[([^\]]*)\]/)?.[1];
// Prebuilt HAR builds may omit externalNativeOptions entirely.
if (abiFilters ? /["']arm64-v8a["']/.test(abiFilters) : existsSync(join(root, 'entry', 'libs', 'arm64-v8a'))) {
  const manifest = JSON.parse(readFileSync(join(root, 'entry', 'src', 'main', 'resources', 'rawfile', 'tools', 'runtime-manifest.json'), 'utf8'));
  const entryLibs = join(root, 'entry', 'libs', 'arm64-v8a');
  const harLibs = join(har, 'libs', 'arm64-v8a');
  const ssh = statSync(join(entryLibs, 'libopenssh.so'), { throwIfNoEntry: false });
  if (!ssh?.isFile() || !ssh.size || !manifest.commands?.some(command =>
      command.name === 'ssh' && command.library === 'libopenssh.so' && command.entry === 'iec_ssh_main')) {
    fail('ARM64 HAP 缺少 OpenSSH 库或启动器，请按 docs/BUILD.md 同步原生库和清单');
  }
  for (const dir of [entryLibs, harLibs]) {
    for (const name of ['libdropbear.so', 'libsftpcmd.so']) {
      if (existsSync(join(dir, name))) fail(`请先移除旧版 SSH 库 ${join(dir, name)}`);
    }
  }
  const linux = manifest.commands?.filter(command => command.name === 'linux');
  const qemu = statSync(join(root, 'entry', 'libs', 'arm64-v8a', 'libqemu-aarch64.so'), { throwIfNoEntry: false });
  if (linux?.length !== 1 || linux[0].library !== 'libqemu-aarch64.so' ||
      linux[0].entry !== 'iec_linux_main' || !qemu?.isFile() || !qemu.size) {
    fail('ARM64 HAP 缺少 QEMU 库或 linux 启动器配置，请按 docs/LINUX-USER-MVP.md 重新打包原生运行时');
  }
  const hasOfficeLauncher = manifest.commands?.some(command =>
    command.name === 'dsh-office-worker' && command.library === 'libdshoffice.so' && command.entry === 'iec_libreoffice_main');
  const officeLibraries = ['libdshoffice.so', 'libsofficeapp.so', 'libpdfiumlo.so'];
  if (!hasOfficeLauncher || !officeLibraries.every(library => existsSync(join(root, 'entry', 'libs', 'arm64-v8a', library)))) {
    fail('ARM64 HAP 缺少 LibreOffice 运行时或原生库，请先按 docs/LIBREOFFICE-OHOS-BUILD.md 打包原生运行时');
  }
}
if (flag('clean')) {
  run(nodeBin, [hvigor, '--mode', 'module', '-p', 'module=entry@default', 'clean', '--no-daemon'], 'hvigor clean');
}
const hapOptions = [];
if (releaseBuild) hapOptions.push('-p', 'buildMode=release');
else if (buildMode === 'debug') hapOptions.push('-p', 'buildMode=debug');
if (flag('ohos-asan')) hapOptions.push('-p', 'ohos-debug-asan=true');
run(
  nodeBin,
  [hvigor, '--mode', 'module', '-p', 'module=entry@default', '-p', 'product=default', 'assembleHap', ...hapOptions, '--no-daemon'],
  'hvigor assembleHap'
);

const out = join(root, 'entry', 'build', 'default', 'outputs', 'default');
const unsigned = join(out, 'entry-default-unsigned.hap');
const signed = join(out, 'entry-default-signed.hap');
const auditReleaseAssets =
  flag('audit-release-assets') || releaseBuild || process.env.DSH_AUDIT_RELEASE_ASSETS === '1';
if (auditReleaseAssets) {
  const auditScript = join(root, 'scripts', 'audit-release-assets.mjs');
  const auditArgs = [auditScript, '--staged'];
  if (existsSync(unsigned)) auditArgs.push('--hap', unsigned);
  if (existsSync(signed)) auditArgs.push('--hap', signed);
  run(process.execPath, auditArgs, 'release asset privacy audit');
}
if (existsSync(unsigned)) console.log(unsigned);
if (existsSync(signed)) console.log(signed);

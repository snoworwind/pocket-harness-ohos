import { common } from '@kit.AbilityKit';
import { fileIo as fs, hash } from '@kit.CoreFileKit';
// @ohos.file.fs 没有 chmod；旧版 fileio 仍提供 chmodSync，仅用于收紧中继目录权限。
import legacyFileIo from '@ohos.fileio';
import { util } from '@kit.ArkTS';
import { execStart, execPoll, execWrite, execCloseStdin, execTerminate, execRelease,
  initIecResourceManager, installCaBundle, installRawfileFile, probeCaps, startIecServer, unpackResource,
  writeSoLauncher, writeTxtFile } from 'iec';
import { EngineHooks, EnginePipe, OfficialRpc } from '../core/OfficialRpc';
import { Settings } from '../core/Types';
import { isUsableWebPort, isWebPortInUse, webPortCandidates, webPortFromUrl } from '../core/WebOrigin';
import { browserPatchRow, rewriteBrowserPatch } from './BrowserProfilePatch';
import BuildProfile from 'BuildProfile';

interface NativeCommand { name: string; library: string; entry: string; arity?: number }
interface RuntimeManifest { version: string; engineVersion: string; nodeVersion: string; commands: NativeCommand[] }
interface UiFlags { keepAlive: boolean; showSystemBars: boolean }
export interface BrowserNetworkFlags { allowIntranet: boolean; allowAllPrivate: boolean }
interface ServerIdentity { serverInfo: ServerInfo }
interface ServerInfo { name: string; version: string }
// .installed 的新格式；旧版本这里只有一行 manifest.version 文本。
interface InstalledRecord { version: string; schema: number; manifestSha256: string; files: Record<string, string> }

function pause(ms: number): Promise<void> { return new Promise<void>((resolve) => { setTimeout(resolve, ms); }); }

// 启动时抽查的运行时文件（相对 runtime-<版本> 根目录）。只挑体积小且启动必经的
// 文件：node/bash 是文本启动器，bin.js 是 Web 服务入口。libnode.so 等 ELF 在只读
// bundle 目录、由包管理器负责完整性，且体积大，不放进每次启动的抽样范围。
// 本仓库没有 bin/dsh 启动器：Web GUI 走 bin/node + engine/.../lib/bin.js。
const INTEGRITY_FILES: string[] = [
  'engine/node_modules/@deepseek-ai/dsh/lib/bin.js',
  'engine/node_modules/@deepseek-ai/dsh/package.json',
  'bin/node',
  'bin/bash',
  'npm/bin/npm-cli.js',
  'python/lib/python3.12/os.py'
];
const WASM_INTEGRITY_FILES: string[] = [
  'bin/wasm-cc', 'bin/wasm-c++', 'bin/wasm-component', 'python/lib/python3.12/pocket_wasm.py',
  'harmony/wasm-node.cjs', 'harmony/harmony_wasm.node', 'harmony/component/component.mjs',
  'harmony/component/jsco.mjs'
];
// .installed 结构版本；格式变更时必须递增，旧记录会因 schema 不符触发一次重解。
const INSTALLED_SCHEMA = 2;
const LOG_ROTATE_BYTES = 4 * 1024 * 1024;
const LOG_BACKUP_COUNT = 2;
// Web 服务端口必须跨启动稳定。ArkWeb 的 localStorage 按 origin（含端口）隔离，
// 端口每次随机会让「恢复上次会话」和客户端设置（dsh.sessions.current、
// dsh.workspace.view.v5 等）落到不同 origin，表现为重启后回到新对话、部分设置
// 复位。这里持久化第一次选中的端口；被占用时顺延，最后才退回内核随机分配。
const WEB_PORT_DEFAULT = 17431;
const WEB_PORT_ATTEMPTS = 8;
// 旧运行时目录切片删除时，目录的第二次访问用这个不可见后缀标记。
const PRUNE_REVISIT = '\u0000';

// 日志落盘前的统一脱敏（纯函数，Node 侧可单独 transpile 后测试）。
// 只替换值、保留键名，避免把 token/Authorization/密钥写进诊断包。
export function redactLogText(text: string): string {
  if (text.length === 0) { return text; }
  let out = text;
  // Authorization / Cookie / Set-Cookie 头（含 JSON 带引号键与 Basic/Bearer/Token 等任意值形态）。
  out = out.replace(/("?(?:authorization|proxy-authorization|cookie|set-cookie)"?\s*:\s*")([^"]*)(")/gi, '$1***$3');
  out = out.replace(/((?:authorization|proxy-authorization|cookie|set-cookie)\s*:\s*)([^\r\n"']+)/gi, '$1***');
  // 只出现 header 值时仍可能以 "Bearer xxx" 或 "Basic xxx" 形式被打印。
  out = out.replace(/((?:bearer|basic)\s+)[A-Za-z0-9._~+/=-]+/gi, '$1***');
  // JSON/带引号的键："token": "..."、"password": "..."、"credential": "..."。
  out = out.replace(/("(?:[A-Za-z0-9_.-]*(?:token|password|secret|credential|api[_-]?key|access[_-]?key|private[_-]?key))"\s*:\s*")([^"]*)(")/gi, '$1***$3');
  // 键不带引号但值是引号包起来的：password: "..." / secret = '...'。
  out = out.replace(/([A-Za-z0-9_.-]*(?:token|password|secret|credential|api[_-]?key|access[_-]?key|private[_-]?key)[A-Za-z0-9_.-]*\s*[=:]\s*")([^"]*)(")/gi, '$1***$3');
  out = out.replace(/([A-Za-z0-9_.-]*(?:token|password|secret|credential|api[_-]?key|access[_-]?key|private[_-]?key)[A-Za-z0-9_.-]*\s*[=:]\s*')([^']*)(')/gi, "$1***$3");
  // key=value / key: value（URL query、环境变量、命令行赋值）：值截到分隔符。
  out = out.replace(/(^|[^A-Za-z0-9])([A-Za-z0-9_.-]*(?:token|password|secret|credential|api[_-]?key|access[_-]?key|private[_-]?key)[A-Za-z0-9_.-]*\s*[=:]\s*)([^\s&,;"'\\]+)/gi, '$1$2***');
  return out;
}

// 唯一进程入口是 IEC；没有 adb、Linux rootfs 或设备外服务器回退。
export class NativeProcess implements EnginePipe {
  private id: number;
  private timer: number = -1;
  private closeTimer: number = -1;
  private ended: boolean = false;
  private stopping: boolean = false;
  private released: boolean = false;
  private writes: Promise<void> = Promise.resolve();
  private decoder = util.TextDecoder.create('utf-8');
  private errDecoder = util.TextDecoder.create('utf-8');
  private base64 = new util.Base64Helper();
  private stderr: string = '';
  private output: (text: string) => void;
  private errorOutput?: (text: string) => void;
  private exit: (code: number, error: string) => void;
  constructor(command: string, args: string[], cwd: string, env: Record<string, string>,
    output: (text: string) => void, exit: (code: number, error: string) => void,
    errorOutput?: (text: string) => void) {
    this.output = output; this.exit = exit;
    this.errorOutput = errorOutput;
    const handle = execStart({ cmd: command, args: args, cwd: cwd, env: env, envReplace: true,
      keepStdinOpen: true, timeoutMs: 0, maxOutputBytes: 67108864 });
    this.id = handle.id;
    this.timer = setInterval(() => this.poll(), 30);
  }
  private poll(): void {
    if (this.ended) { return; }
    try {
      const chunk = execPoll(this.id, 65536, 65536, 'base64');
      if (chunk.outDropped > 0 || chunk.errDropped > 0) { this.close(); throw new Error('原生进程输出超限，连接已停止'); }
      if (chunk.out) { this.output(this.decoder.decodeToString(this.base64.decodeSync(chunk.out), { stream: true })); }
      if (chunk.err) {
        const errorText = this.errDecoder.decodeToString(this.base64.decodeSync(chunk.err), { stream: true });
        this.stderr = (this.stderr + errorText).slice(-16000);
        this.errorOutput?.(errorText);
      }
      if (!chunk.running && chunk.outEof && chunk.errEof) {
        this.output(this.decoder.decodeToString(new Uint8Array(0), { stream: false }));
        this.ended = true; clearInterval(this.timer); this.timer = -1;
        if (this.closeTimer >= 0) { clearTimeout(this.closeTimer); this.closeTimer = -1; }
        if (!this.released) { this.released = true; execRelease(this.id); }
        this.exit(chunk.code, this.stderr);
      }
    } catch (error) {
      this.close(); this.ended = true; clearInterval(this.timer); this.timer = -1;
      if (this.closeTimer >= 0) { clearTimeout(this.closeTimer); this.closeTimer = -1; }
      if (!this.released) {
        this.released = true;
        try { execRelease(this.id); } catch (ignored) { /* 已释放 */ }
      }
      this.exit(-1, (error as Error).message);
    }
  }
  write(line: string): Promise<void> {
    const task = this.writes.then(async () => {
      // JSON-RPC 层将字符串编码成 ASCII 转义，字节偏移与字符串偏移保持一致。
      if (/[^\x00-\x7f]/.test(line)) { throw new Error('原生协议输入必须使用 JSON ASCII 转义'); }
      let offset = 0; const started = Date.now();
      while (offset < line.length) {
        if (this.ended || this.stopping) { throw new Error('原生进程已停止'); }
        const count = execWrite(this.id, line.slice(offset, offset + 32768));
        if (count < 0) { throw new Error('原生进程输入已关闭'); }
        offset += count;
        if (Date.now() - started > 30000) { throw new Error('原生进程输入超时，不能自动重发'); }
        if (count === 0) { await pause(10); }
      }
    });
    this.writes = task.catch(() => { /* 单次写失败由调用方处理，后续关闭不产生未处理拒绝。 */ });
    return task;
  }
  close(): void {
    if (this.ended || this.stopping) { return; }
    this.stopping = true;
    try { execCloseStdin(this.id); } catch (_ignored) { /* 已关闭 */ }
    try { execTerminate(this.id, 300); } catch (_ignored) { /* 已退出 */ }
    this.closeTimer = setTimeout(() => {
      this.closeTimer = -1;
      if (this.ended) { return; }
      this.ended = true;
      if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
      if (!this.released) {
        this.released = true;
        try { execRelease(this.id); } catch (_ignored) { /* 已释放 */ }
      }
      this.exit(-1, this.stderr || '原生进程关闭超时，已强制回收');
    }, 3000);
  }
}

export class NativeRuntime {
  private context: common.UIAbilityContext;
  private root: string = '';
  private libraries: string = '';
  private ready: boolean = false;
  private hasWasm: boolean = false;
  private integrityFiles: string[] = INTEGRITY_FILES;
  private ensurePromise?: Promise<void>;
  private rpc?: OfficialRpc;
  private process?: NativeProcess;
  private terminal?: NativeProcess;
  private shell?: NativeProcess;
  private web?: NativeProcess;
  // 持有到进程真正退出，而不是 close() 返回：不能并行启动替代中继。
  private browserRelay?: NativeProcess;
  private webUrl: string = '';
  private owned: Set<string> = new Set<string>();
  private env: Record<string, string> = {};
  private installing: boolean = false;
  // 日志轮转用的累计字节数：只在本进程内维护，启动时 stat 一次，
  // 避免每次 appendLog 都 stat（引擎 stdout 很频繁）。
  private logBytes: Record<string, number> = {};
  private logLineBuffer: Record<string, string> = {};
  private logEncoder = new util.TextEncoder();
  engineVersion: string = '';
  // 终端页复用同一个运行时实例：ensure() 已经做过 probeCaps/startIecServer，
  // 再 new 一个实例会在 UI 线程重复探测，造成输入阻塞。
  get rootDir(): string { return this.root; }
  get environment(): Record<string, string> {
    const copy: Record<string, string> = {};
    for (const key of Object.keys(this.env)) { copy[key] = this.env[key]; }
    return copy;
  }
  // 当前是否在整棵解包/重装运行时：启动页据此决定要不要提示「首次启动」。
  get isInstalling(): boolean { return this.installing; }
  constructor(context: common.UIAbilityContext) { this.context = context; }
  async ensure(onInstalling?: (active: boolean) => void): Promise<void> {
    if (this.ensurePromise !== undefined) { return await this.ensurePromise; }
    if (this.ready) { return; }
    const run: Promise<void> = (async (): Promise<void> => {
      await this.ensureUnlocked(onInstalling);
    })();
    this.ensurePromise = run;
    return await run.finally(() => {
      if (this.ensurePromise === run) { this.ensurePromise = undefined; }
    });
  }
  private async ensureUnlocked(onInstalling?: (active: boolean) => void): Promise<void> {
    if (this.ready) { return; }
    const bootT0 = Date.now();
    const perfMark = (stage: string): void => {
      if (BuildProfile.DEBUG) { console.info(`[boot-perf] ${stage} +${(Date.now() - bootT0).toString()}ms`); }
    };
    const manifestBytes = this.context.resourceManager.getRawFileContentSync('tools/runtime-manifest.json');
    const manifest = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(manifestBytes)) as RuntimeManifest;
    if (!/^[a-zA-Z0-9.-]+$/.test(manifest.version)) { throw new Error('原生运行时清单无效'); }
    this.root = this.context.filesDir + '/runtime-' + manifest.version;
    const libraries = this.nativeLibraryDirectory();
    this.libraries = libraries;
    const checkedLibraries = new Set<string>();
    this.hasWasm = manifest.commands.some((command: NativeCommand): boolean => command.name === 'wasm');
    this.integrityFiles = this.hasWasm ? INTEGRITY_FILES.concat(WASM_INTEGRITY_FILES) : INTEGRITY_FILES;
    for (const command of manifest.commands) {
      if (!/^[a-z0-9+_.-]+$/.test(command.name) || !/^lib[a-zA-Z0-9+_.-]+\.so$/.test(command.library)) {
        throw new Error('缺少原生工具：' + command.name);
      }
      if (!checkedLibraries.has(command.library)) {
        if (!fs.accessSync(libraries + command.library)) { throw new Error('缺少原生工具：' + command.name); }
        checkedLibraries.add(command.library);
      }
    }
    initIecResourceManager(this.context.resourceManager);
    const caps = probeCaps();
    if (caps.fork === 0) { throw new Error('此设备未通过原生进程创建探针，不启动替代运行时'); }
    // 上次进程被强杀/覆盖安装时，原生执行服务可能还活着并占着 socket；
    // 先删掉残留的 socket 文件，新进程就能重新 bind（旧进程只是守着旧 inode）。
    for (const name of ['iec-tty.sock', 'iec-exec.sock']) {
      try { fs.unlinkSync(this.context.filesDir + '/' + name); } catch (error) { /* 不存在即可 */ }
    }
    if (!startIecServer()) { throw new Error('原生终端执行服务启动失败'); }
    perfMark('iec.ready');
    this.ensureDir(this.root);
    this.ensureDir(this.root + '/bin');
    this.ensureDir(this.root + '/home');
    this.ensureDir(this.root + '/tmp');
    this.ensureDir(this.context.filesDir + '/harness-home');
    // 插件在请求启动前就检查目录权限，并优先使用未过期的 ready.json。
    // 覆盖安装或异常退出后不能等到 startBrowserRelay 才修复这两种残留。
    try {
      // 首次安装仍由插件以 0700 原子创建，不预建宽权限目录。
      if (fs.accessSync(this.context.filesDir + '/browser-managed')) { this.prepareBrowserDirectory(); }
    } catch (_error) { /* 浏览器不可用不应阻止主服务启动 */ }
    // 持久化用户字体目录（$DSH_HOME/fonts），供 LibreOffice/Fontconfig 跨版本复用。
    this.ensureDir(this.context.filesDir + '/harness-home/fonts');
    this.installBuiltinAgents();
    this.ensureDir(this.context.filesDir + '/home');
    this.ensureDir(this.context.filesDir + '/home/.ssh');
    this.ensureDir(this.context.filesDir + '/home/.config');
    this.ensureDir(this.context.filesDir + '/home/.cache');
    this.ensureDir(this.context.filesDir + '/tmp');
    // 启动时的完整性检查：.installed 保存版本号 + 关键文件的 SHA-256 清单。
    // 构建期清单（scripts/runtime-manifest.mjs）只按归档/so 字节算版本号，
    // 没有逐文件摘要，所以清单由应用在安装完成时按实际落盘文件计算并写入；
    // 启动时抽查关键文件，能发现安装后同 UID 对运行时的篡改。
    // 旧版 .installed 只有一行版本号：无法确认现有文件是否被改过，按未安装处理
    // （fail-closed，整棵重解一次），不把未知状态“补写”成可信基线。
    // 存在性检查保留，用于半棵树（解包中断、沙箱被清一部分）自愈。
    // 校验失败/文件缺失都只重解运行时，不删除 harness-home 用户数据。
    this.prepareLogs();
    let complete = false;
    const installed = this.readInstalled();
    if (installed !== undefined && installed.version === manifest.version) {
      complete = fs.accessSync(this.root + '/engine/node_modules/@deepseek-ai/dsh/lib/bin.js') &&
        fs.accessSync(this.root + '/npm/bin/npm-cli.js') &&
        fs.accessSync(this.root + '/python/lib/python3.12/os.py') &&
        fs.accessSync(this.root + '/vim/runtime/defaults.vim') &&
        await this.verifyInstalled(installed, manifestBytes);
    }
    // 启动页据此决定是否提示「首次启动需要解包」，只有这里为 true 时才是真在解包。
    perfMark(`verify.done complete=${complete ? '1' : '0'}`);
    this.installing = !complete;
    let unpackPromise: Promise<number[]> | undefined = undefined;
    let toyboxTask: Promise<void> | undefined = undefined;
    try {
      if (!complete) {
        // 解包在 NAPI 工作线程进行，先把「正在解包」状态交给界面并让出 2-3 帧，
        // 确保提示首帧渲染后再开始重解包。
        if (onInstalling !== undefined) {
          onInstalling(true);
          await pause(50);
        }
        // 标记与解包结果对不上：先把旧目录原子改名移出（后台切片清理，不阻塞 UI），
        // 再在工作线程并行重解文件互不重叠的运行时归档；同时主线程提前准备启动器、
        // 证书、预加载脚本与 toybox 列表，把这些步骤隐藏在解包窗口内。
        this.retireRuntimeTree(this.root);
        this.ensureDir(this.root);
        this.ensureDir(this.root + '/bin');
        this.ensureDir(this.root + '/home');
        this.ensureDir(this.root + '/tmp');
        this.ensureDir(this.root + '/engine');
        this.ensureDir(this.root + '/vim');
        this.ensureDir(this.root + '/harmony');
        const unpackTasks: Promise<number>[] = [
          unpackResource('tools/official-engine.tar.gz', this.root + '/engine'),
          unpackResource('tools/npm.tar.gz', this.root),
          unpackResource('tools/python-stdlib.tar', this.root),
          unpackResource('tools/vim-runtime.tar.gz', this.root + '/vim')
        ];
        if (this.hasWasm) {
          unpackTasks.push(unpackResource('tools/wasm-cc.tar.zst', this.root));
          unpackTasks.push(unpackResource('tools/wasm-bridge.tar.zst', this.root));
        }
        unpackPromise = Promise.all(unpackTasks);
      }
      // git 的 init 模板目录：缺省会去找 /usr/share/git-core/templates（假根里不存在），
      // 每次 `git init` 都打印 "templates not found"。必须放在 retireRuntimeTree 之后建，
      // 否则整棵运行时被移走后会漏掉。
      this.ensureDir(this.root + '/git-templates/hooks');
      this.ensureDir(this.root + '/git-templates/info');
      this.ensureDir(this.root + '/git-templates/branches');
      const launcherSignature = manifest.version + '\n' + libraries + '\n';
      const lastCommand = manifest.commands.length > 0 ? manifest.commands[manifest.commands.length - 1].name : '';
      const launchersCached = complete && lastCommand !== '' &&
        this.matchesTextFile(this.root + '/.launchers-ok', launcherSignature) &&
        fs.accessSync(this.root + '/bin/' + lastCommand);
      if (!launchersCached) {
        for (const command of manifest.commands) {
          // bash 的入口是 main(argc, argv, envp) 三参形状；按 2 参调用会把 envp 留成
          // 寄存器垃圾，bash 初始化变量时立刻崩溃。其余命令都是两参入口。
          const arity = command.arity === 3 ? 3 : 2;
          if (writeSoLauncher(this.root + '/bin/' + command.name, libraries + command.library, command.entry, arity) !== 0) {
            throw new Error('命令启动器写入失败：' + command.name);
          }
        }
        writeTxtFile(this.root + '/.launchers-ok', launcherSignature);
      }
      if (!fs.accessSync(this.root + '/certs/cacert.pem')) {
        installCaBundle(this.root + '/certs');
      }
      this.installTrustBundle();
      this.installOpensslConfig();
      this.installFetchPolyfill();
      this.installRuntimePreload();
      this.env = this.buildEnv();
      let toyboxSignature = '';
      try {
        const toyStat = fs.statSync(libraries + 'libtoybox.so');
        toyboxSignature = toyStat.size.toString() + ':' + toyStat.mtime.toString() + ':' + libraries + '\n';
      } catch (error) { /* 读不到 stat 时回退到每次探测 */ }
      const toyboxCached = complete && toyboxSignature !== '' &&
        this.matchesTextFile(this.root + '/.toybox-ok', toyboxSignature) &&
        fs.accessSync(this.root + '/bin/ls');
      if (!toyboxCached) {
        const knownCommands = new Set<string>();
        for (const command of manifest.commands) { knownCommands.add(command.name); }
        toyboxTask = this.capture('toybox', ['--long']).then((applets: string) => {
          for (const item of applets.split(/\s+/)) {
            const name = item.slice(item.lastIndexOf('/') + 1);
            if (/^[a-z0-9][a-z0-9+_.-]*$/.test(name) && !knownCommands.has(name)) {
              writeSoLauncher(this.root + '/bin/' + name, libraries + 'libtoybox.so', 'bsh_toybox_main', 2);
            }
          }
          if (toyboxSignature !== '') { writeTxtFile(this.root + '/.toybox-ok', toyboxSignature); }
        });
      }
      if (unpackPromise !== undefined) {
        const codes: number[] = await unpackPromise;
        perfMark('unpack.done');
        if (codes[0] !== 0) {
          this.retireRuntimeTree(this.root + '/engine');
          throw new Error('官方引擎解包失败（unpackResource=' + codes[0].toString() + '）');
        }
        if (codes[1] !== 0) { throw new Error('npm 解包失败（unpackResource=' + codes[1].toString() + '）'); }
        if (codes[2] !== 0) { throw new Error('Python 标准库解包失败（unpackResource=' + codes[2].toString() + '）'); }
        if (codes[3] !== 0) { throw new Error('Vim 运行时解包失败（unpackResource=' + codes[3].toString() + '）'); }
        if (this.hasWasm && (codes[4] !== 0 || codes[5] !== 0)) {
          throw new Error(`Wasm 工具链解包失败（cc=${codes[4]}，bridge=${codes[5]}）`);
        }
        // 安装/重解成功后才写标记：清单里的哈希对应最终字节，写标记前任何一步失败
        // 都会让下次启动重新解包。已通过校验的启动不重写，避免每次开机重复哈希。
        await this.writeInstalled(manifest, manifestBytes);
      }
      if (toyboxTask !== undefined) { await toyboxTask; }
    } catch (error) {
      if (toyboxTask !== undefined) { toyboxTask.catch(() => { /* 优先抛出主流程错误 */ }); }
      throw error as Error;
    } finally {
      if (this.installing) {
        this.installing = false;
        if (onInstalling !== undefined) { onInstalling(false); }
      }
    }
    this.engineVersion = manifest.engineVersion; this.ready = true;
    this.installHarmonyPlugin();
    this.installTerminalPlugin();
    this.installBrowserPlugin();
    // 插件启用状态跨更新保持：显式 true 注册，显式 false 移除；没有显式值时不
    // 擅自改动已有行——旧版本默认装载过的插件（auto-review）说明用户此前就在用，
    // 升级不能替用户关掉。选择会写回 harmony-native.json，后续更新按它执行。
    const autoReview = this.readAutoReviewChoice();
    if (autoReview === true) {
      this.installAutoReviewPlugin();
    } else if (autoReview === false) {
      this.uninstallAutoReviewPlugin();
    } else {
      this.adoptAutoReviewPlugin();
    }
    this.migrateLegacyHomePaths();
    perfMark('ensure.done');
  }
  // 读取 .installed：新格式是 JSON（版本号 + 每文件 sha256 + 清单摘要）；
  // 旧格式只有版本号，返回 undefined 让调用方按未安装处理。
  private readInstalled(): InstalledRecord | undefined {
    try {
      const path = this.root + '/.installed';
      if (!fs.accessSync(path)) { return undefined; }
      const text = fs.readTextSync(path).trim();
      if (text.length === 0 || text.charAt(0) !== '{') { return undefined; }
      const record = JSON.parse(text) as InstalledRecord;
      if (record === null || typeof record.version !== 'string') { return undefined; }
      return record;
    } catch (error) { return undefined; }
  }
  // 抽查 INTEGRITY_FILES 的哈希并核对清单自身的摘要。任何缺失/不可读/不一致
  // 都返回 false，由 ensure() 走整棵重解；这里不删除 harness-home。
  private async verifyInstalled(record: InstalledRecord, manifestBytes: Uint8Array): Promise<boolean> {
    try {
      if (record.schema !== INSTALLED_SCHEMA || record.files === undefined ||
        typeof record.manifestSha256 !== 'string') { return false; }
      const checks: Promise<boolean>[] = this.integrityFiles.map(async (relative: string): Promise<boolean> => {
        const expected = record.files[relative];
        if (typeof expected !== 'string' || expected.length === 0) { return false; }
        const actual = await hash.hash(this.root + '/' + relative, 'sha256');
        return actual.toLowerCase() === expected;
      });
      const results = await Promise.all(checks);
      for (const ok of results) {
        if (!ok) { return false; }
      }
      return this.sha256Bytes(manifestBytes) === record.manifestSha256;
    } catch (error) { return false; }
  }
  // 安装成功后按实际落盘字节生成完整性清单。清单只覆盖关键文件（见
  // INTEGRITY_FILES 的取舍说明）；未列入的文件仍由整包重解恢复。
  private async writeInstalled(manifest: RuntimeManifest, manifestBytes: Uint8Array): Promise<void> {
    const hashes: string[] = await Promise.all(
      this.integrityFiles.map(async (relative: string): Promise<string> => {
        return (await hash.hash(this.root + '/' + relative, 'sha256')).toLowerCase();
      })
    );
    const files: Record<string, string> = {};
    for (let index = 0; index < this.integrityFiles.length; index++) {
      files[this.integrityFiles[index]] = hashes[index];
    }
    const record: InstalledRecord = {
      version: manifest.version, schema: INSTALLED_SCHEMA,
      manifestSha256: this.sha256Bytes(manifestBytes), files: files
    };
    if (writeTxtFile(this.root + '/.installed', JSON.stringify(record) + '\n') !== 0) {
      throw new Error('运行时安装标记写入失败');
    }
  }
  // 对小块的 rawfile 字节算 sha256（用于清单自校验）；大文件走 file.hash。
  private sha256Bytes(bytes: Uint8Array): string {
    const digest = hash.createHash('sha256');
    const buffer = new ArrayBuffer(bytes.length);
    new Uint8Array(buffer).set(bytes);
    digest.update(buffer);
    return digest.digest().toLowerCase();
  }
  // 终端默认落在用户的工作区（DSH 的 home 工作区）而不是沙箱根目录。
  workspaceDirectory(): string {
    const home = this.context.filesDir + '/home';
    try { if (fs.accessSync(home)) { return home; } } catch (error) { /* 未创建 */ }
    return this.context.filesDir;
  }
  private nativeLibraryDirectory(): string {
    // The package manager selects the ABI; the emulator installs x86_64 while
    // physical devices normally install arm64. Older systems may omit this field.
    const reported = this.context.applicationInfo.nativeLibraryPath;
    const candidates: string[] = [];
    if (reported) { candidates.push(reported.endsWith('/') ? reported : reported + '/'); }
    candidates.push('/data/storage/el1/bundle/libs/arm64/', '/data/storage/el1/bundle/libs/x86_64/');
    for (const candidate of candidates) {
      try { if (fs.accessSync(candidate + 'libnode.so')) { return candidate; } } catch (error) { /* Try the next ABI path. */ }
    }
    throw new Error('未找到当前设备架构的原生运行时库');
  }
  // 旧运行时目录里有两万多个文件，一次性递归删除会把 UI 线程卡住超过 6 秒，
  // 触发 THREAD_BLOCK_6S 看门狗（首个升级到新运行时的版本就这样被系统杀掉，
  // 下次启动还会被当成「插件导致启动失败」进安全模式）。这里改成切片删除：
  // 每个宏任务最多删 8ms，剩下的用 setTimeout 让出去，界面保持可响应。
  private pruneQueue: string[] = [];
  private pruneTimer: number = -1;
  private pruneOldRuntimes(): void {
    const base = this.context.filesDir;
    const current = this.root.slice(base.length + 1);
    try {
      for (const name of fs.listFileSync(base)) {
        if (name === current || name.indexOf('runtime-') !== 0) { continue; }
        this.pruneQueue.push(base + '/' + name);
      }
    } catch (error) { /* 清理失败不影响运行 */ }
    if (this.pruneTimer < 0) { this.pruneSlice(); }
  }
  private pruneSlice(): void {
    if (this.pruneQueue.length === 0) { return; }
    const deadline = Date.now() + 8;
    while (this.pruneQueue.length > 0 && Date.now() < deadline) {
      const path = this.pruneQueue.pop() as string;
      if (path.endsWith(PRUNE_REVISIT)) {
        // 子项已经处理完：空目录才删得掉；失败就放弃这一支，避免反复重试。
        try { fs.rmdirSync(path.slice(0, -1)); } catch (error) { /* 非空/已删 */ }
        continue;
      }
      try {
        const stat = fs.lstatSync(path);
        if (!stat.isDirectory()) {
          fs.unlinkSync(path);
          continue;
        }
        const children = fs.listFileSync(path);
        if (children.length === 0) {
          fs.rmdirSync(path);
          continue;
        }
        this.pruneQueue.push(path + PRUNE_REVISIT);
        for (const name of children) { this.pruneQueue.push(path + '/' + name); }
      } catch (error) { /* 已不存在或没权限：跳过 */ }
    }
    if (this.pruneQueue.length > 0) {
      this.pruneTimer = setTimeout(() => { this.pruneTimer = -1; this.pruneSlice(); }, 16);
    }
  }
  // fs.mkdirSync 在目录已存在时会抛 13900015（File exists），即使 recursion=true，
  // 所以这里先探测再创建：重试一次 ensure() 不能因为上次留下的空目录而失败。
  private ensureDir(path: string): void {
    if (!fs.accessSync(path)) { fs.mkdirSync(path, true); }
  }
  // 把待清理的运行时目录毫秒级原子改名移出，并交给切片删除队列在后台清理，
  // 避免在 UI 线程同步删除数万个文件触发 THREAD_BLOCK_6S。
  private retireRuntimeTree(path: string): void {
    if (!fs.accessSync(path)) { return; }
    const suffix = Date.now().toString() + '-' + Math.floor(Math.random() * 100000).toString();
    const stale = this.context.filesDir + '/runtime-stale-' + suffix;
    try {
      fs.renameSync(path, stale);
      this.pruneQueue.push(stale);
      if (this.pruneTimer < 0) { this.pruneSlice(); }
      return;
    } catch (error) { /* 改名失败时回退到同步清理 */ }
    this.removeTree(path);
  }
  // rmdirSync 不递归（目录非空会抛 13900032），这里自己逐层删除。
  private removeTree(path: string): void {
    if (!fs.accessSync(path)) { return; }
    if (!fs.lstatSync(path).isDirectory()) { fs.unlinkSync(path); return; }
    for (const name of fs.listFileSync(path)) { this.removeTree(path + '/' + name); }
    fs.rmdirSync(path);
  }
  // ArkTS 只允许对象字面量对应已声明的接口或类，因此环境变量在这里整体构造。
  private buildEnv(): Record<string, string> {
    // HOME/TMPDIR 放在运行时目录外面：运行时目录换摘要后会整棵删除，
    // 而引擎（尤其是侧栏终端）会把工作目录持久化到会话里，一旦指向被删的
    // runtime-*/home，下次就报 "working-directory: directory does not exist"。
    const stableHome = this.context.filesDir + '/home';
    const stableTmp = this.context.filesDir + '/tmp';
    // 优先用合并后的 bundle（Mozilla 根证书 + 随包附加 CA）；合并失败时退回原 bundle。
    let caFile = this.root + '/certs/cacert.pem';
    try { if (fs.accessSync(this.root + '/certs/bundle.pem')) { caFile = this.root + '/certs/bundle.pem'; } } catch (error) { /* 保持回退 */ }
    const env: Record<string, string> = {
      'PATH': this.root + '/bin',
      'HOME': stableHome,
      'TMPDIR': stableTmp,
      'SHELL': this.root + '/bin/bash',
      'TERM': 'dumb',
      'LANG': 'C.UTF-8',
      'LC_ALL': 'C.UTF-8',
      'IEC_SYSROOT': this.root,
      'IEC_NODE_JITLESS': 'on',
      'NODE_EXTRA_CA_CERTS': caFile,
      'SSL_CERT_FILE': caFile,
      'GIT_SSL_CAINFO': caFile,
      // git 的 remote helper 与内建子命令都从 <sysroot>/bin 的启动器找；
      // 不设这个变量时会去 /usr/libexec/git-core（假根里没有），HTTPS 会失败。
      'GIT_EXEC_PATH': this.root + '/bin',
      // `git init` 的模板目录；空目录即可，见 ensure() 里的说明。
      'GIT_TEMPLATE_DIR': this.root + '/git-templates',
      'CURL_CA_BUNDLE': caFile,
      // libcrypto 的 OPENSSLDIR 是 /etc/ssl（构建机路径不能进设备二进制），默认配置
      // 在沙箱里不存在；`openssl req`/`ca` 找不到配置会直接失败，所以指到随运行时
      // 落盘的 <sysroot>/certs/openssl.cnf。
      'OPENSSL_CONF': this.root + '/certs/openssl.cnf',
      'PYTHONHOME': this.root + '/python',
      'PIP_CACHE_DIR': stableHome + '/.cache/pip',
      'VIMRUNTIME': this.root + '/vim/runtime',
      'PAGER': 'less',
      'GIT_PAGER': 'less',
      'EDITOR': 'vi',
      'VISUAL': 'vi',
      'GIT_EDITOR': 'vi',
      // Go's c-shared runtime and the C tools resolve the shell through PATH.
      'GIT_SSH_COMMAND': this.root + '/bin/ssh',
      'DSH_HOME': this.context.filesDir + '/harness-home',
      'DSH_PRIMARY_RUNTIME': '',
      'DSH_TELEMETRY_DISABLED': '1',
      // Node 在鸿蒙上跑在 --jitless 下，没有 WebAssembly；undici 的 fetch 需要它。
      // 预加载纯 JS 补丁，宿主与终端里的 node 都会用上。
      'NODE_OPTIONS': '--require ' + this.root + '/harmony/runtime-preload.cjs' +
        ' --require ' + this.root + '/harmony/fetch-polyfill.cjs' +
        (this.hasWasm ? ' --require ' + this.root + '/harmony/wasm-node.cjs' : '')
    };

    return env;
  }
  // 鸿蒙适配插件的开关镜像文件（Host 插件写，应用读）。缺省视为关闭：
  // 后台保活要用户在设置里主动打开，才不会一装好就申请定位权限。
  readUiFlags(): UiFlags {
    const flags: UiFlags = { keepAlive: false, showSystemBars: false };
    try {
      const file = this.context.filesDir + '/harness-home/harmony-native.json';
      if (!fs.accessSync(file)) { return flags; }
      const parsed = JSON.parse(fs.readTextSync(file)) as Record<string, boolean>;
      flags.keepAlive = parsed.keepAlive === true;
      flags.showSystemBars = parsed.showSystemBars === true;
    } catch (error) { /* 缺失或无效配置沿用默认关闭 */ }
    return flags;
  }
  readBrowserNetworkFlags(): BrowserNetworkFlags {
    const flags: BrowserNetworkFlags = { allowIntranet: false, allowAllPrivate: false };
    try {
      const file = this.context.filesDir + '/harness-home/harmony-native.json';
      if (!fs.accessSync(file)) { return flags; }
      const parsed = JSON.parse(fs.readTextSync(file)) as Record<string, boolean>;
      flags.allowIntranet = parsed.browserAllowIntranet === true;
      flags.allowAllPrivate = parsed.browserAllowAllPrivate === true;
    } catch (error) { /* 缺失或无效配置沿用默认关闭 */ }
    return flags;
  }
  // L-03：auto-review 是实验性“自动批准”预设（danger-full-access + LLM 裁决），
  // 默认不注册。需要恢复使用过 auto 预设的旧会话时，在
  // <filesDir>/harness-home/harmony-native.json 里写 {"autoReview": true} 再重启应用。
  // 返回 undefined 表示用户从未做过显式选择（旧版本遗留状态）。
  readAutoReviewChoice(): boolean | undefined {
    try {
      const file = this.context.filesDir + '/harness-home/harmony-native.json';
      if (!fs.accessSync(file)) { return undefined; }
      const text = fs.readTextSync(file);
      const parsed = JSON.parse(text) as Record<string, Object>;
      const value = parsed['autoReview'];
      if (value === true) { return true; }
      if (value === false) { return false; }
      return undefined;
    } catch (error) { return undefined; }
  }
  // 只写给应用壳层读的开关，保留 harmony-native.json 里的其它字段（keepAlive、
  // showSystemBars 等由 harmony-compat 插件负责）。原子替换，写一半不会损坏文件。
  private writeHarmonyNativeFlag(key: string, value: boolean): void {
    const dir = this.context.filesDir + '/harness-home';
    const file = dir + '/harmony-native.json';
    let current: Record<string, Object> = {};
    try {
      if (fs.accessSync(file)) {
        const parsed = JSON.parse(fs.readTextSync(file)) as Record<string, Object>;
        if (parsed !== null && typeof parsed === 'object') { current = parsed; }
      }
    } catch (error) { current = {}; }
    current[key] = value;
    this.ensureDir(dir);
    this.writeFileAtomic(file, JSON.stringify(current) + '\n');
  }
  private writeFileAtomic(path: string, text: string): void {
    const temporary = path + '.tmp';
    const out = fs.openSync(temporary, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      try {
        const bytes = this.logEncoder.encodeInto(text);
        let offset = 0;
        while (offset < bytes.length) {
          const count = fs.writeSync(out.fd, bytes.slice(offset).buffer);
          if (count <= 0) { throw new Error('文件写入未完成'); }
          offset += count;
        }
        fs.fsyncSync(out.fd);
      } finally {
        fs.closeSync(out);
      }
      fs.renameSync(temporary, path);
    } catch (error) {
      try { if (fs.accessSync(temporary)) { fs.unlinkSync(temporary); } } catch (_ignored) { /* 忽略 */ }
      throw error as Error;
    }
  }
  // 旧版本曾默认把 auto-review 插入行写进 profile。用户没有显式选择时，磁盘上
  // 已有这行就说明用户此前在用它：认可为开启并固化到 harmony-native.json，
  // 而不是按“默认关闭”把它删掉。其它由壳层托管的插件行同样只补缺、不删用户状态。
  private adoptAutoReviewPlugin(): void {
    const name = '@deepseek-ai/dsh-experimental-auto-review';
    const profileDir = this.context.filesDir + '/harness-home/profiles/web';
    const patchPath = profileDir + '/cordis.patch.yml';
    try {
      if (!fs.accessSync(patchPath)) { return; }
      const text = this.normalizeProfilePatch(fs.readTextSync(patchPath));
      if (text.indexOf(name) < 0) { return; }
      this.writeHarmonyNativeFlag('autoReview', true);
      this.installAutoReviewPlugin();
    } catch (error) { /* 读不到/写不进就维持现状，绝不主动关闭 */ }
  }
  // 一次性迁移：旧版本把 HOME 放在 runtime-<版本>/home，升级后该目录被删，
  // 会话里存的工作目录就失效。把 harness-home 里残留的这种路径改写成稳定路径。
  migrateLegacyHomePaths(): void {
    const base = this.context.filesDir + '/harness-home';
    const marker = this.context.filesDir + '/.harmony-home-migrated';
    try {
      if (fs.accessSync(marker) || !fs.accessSync(base)) { return; }
      const walk = (dir: string): void => {
        for (const name of fs.listFileSync(dir)) {
          const path = dir + '/' + name;
          const stat = fs.lstatSync(path);
          if (stat.isDirectory()) { walk(path); continue; }
          if (name === '.credentials.yaml' || !/\.(json|jsonl|yml|yaml)$/.test(name)) { continue; }
          let text = '';
          try { text = fs.readTextSync(path); } catch (error) { continue; }
          if (text.indexOf('/runtime-') < 0) { continue; }
          const replaced = text.replace(/\/runtime-[A-Za-z0-9.\-]+\/home/g, '/home');
          if (replaced !== text) {
            try {
              const tmp = path + '.migrate.tmp';
              const file = fs.openSync(tmp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
              try { fs.writeSync(file.fd, replaced); } finally { fs.closeSync(file); }
              fs.renameSync(tmp, path);
            } catch (error) { /* 单个文件失败不影响其它 */ }
          }
        }
      };
      walk(base);
      const markerFile = fs.openSync(marker, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try { fs.writeSync(markerFile.fd, 'v1'); } finally { fs.closeSync(markerFile); }
    } catch (error) { /* 迁移失败不影响启动 */ }
  }
  private capture(command: string, args: string[]): Promise<string> {
    return new Promise<string>((resolve, reject) => {
      let text = '';
      let timer: number = -1;
      const process = new NativeProcess(this.root + '/bin/' + command, args, this.root, this.env,
        (part: string) => { text += part; }, (code: number, error: string) => {
          if (timer >= 0) { clearTimeout(timer); }
          if (code === 0) { resolve(text); } else { reject(new Error(error || '原生命令探测失败')); }
        });
      timer = setTimeout(() => { process.close(); reject(new Error('原生命令探测超时')); }, 15000);
    });
  }
  // 端口文件只给应用壳层用，和插件写的 harmony-native.json 分开，避免互相覆盖。
  private webPortFile(): string { return this.context.filesDir + '/harness-home/web-port'; }
  private readWebPort(): number {
    try {
      const file = this.webPortFile();
      if (!fs.accessSync(file)) { return 0; }
      const text = fs.readTextSync(file).trim();
      if (!/^[0-9]{4,5}$/.test(text)) { return 0; }
      const port = Number(text);
      return isUsableWebPort(port) ? port : 0;
    } catch (error) { return 0; }
  }
  private writeWebPort(port: number): void {
    if (!isUsableWebPort(port)) { return; }
    try {
      const dir = this.context.filesDir + '/harness-home';
      this.ensureDir(dir);
      const file = dir + '/web-port';
      this.writeFileAtomic(file, port.toString() + '\n');
    } catch (error) { /* 写不进只影响下次能不能复用端口 */ }
  }
  // 候选顺序：上次成功的端口 → 固定基址起顺延的端口 → 0（内核随机）。
  private webPortPlan(): number[] {
    return webPortCandidates(this.readWebPort(), WEB_PORT_DEFAULT, WEB_PORT_ATTEMPTS);
  }
  // 官方 Web 界面：设备内起的就是 `dsh --profile web`，界面原样加载它打印的
  // http://127.0.0.1:<port>。端口要跨启动复用（见 WEB_PORT_DEFAULT）：换端口就是
  // 换 origin，localStorage 里的上次会话与客户端设置会一起丢。
  async startWebUI(onLog: (text: string) => void,
    onInstalling?: (active: boolean) => void): Promise<string> {
    await this.ensure(onInstalling);
    if (this.webUrl) { return this.webUrl; }
    const env: Record<string, string> = this.buildEnv();
    const candidates: number[] = this.webPortPlan();
    let last = new Error('官方 Web 服务启动失败');
    for (let index = 0; index < candidates.length; index++) {
      try {
        const url = await this.startWebAttempt(candidates[index], env, onLog);
        const port = webPortFromUrl(url);
        if (port > 0) { this.writeWebPort(port); }
        return url;
      } catch (error) {
        last = error as Error;
        if (index === candidates.length - 1 || !isWebPortInUse(last.message)) { throw last; }
        onLog('\n[Web 端口 ' + candidates[index].toString() + ' 不可用，改用下一个端口]\n');
        this.web = undefined;
      }
    }
    throw last;
  }
  private startWebAttempt(port: number, env: Record<string, string>,
    onLog: (text: string) => void): Promise<string> {
    return new Promise<string>((resolve, reject) => {
      // ArkWeb 可能在回环可用时仍报告离线，导致 connection 暂停首次会话同步。
      // 只覆盖内置 web 进程。overlay 替换整个 config，保留上游 webStartup 的主机校验。
      const overlay = this.context.filesDir + '/pocket-loopback.patch.yml';
      this.writeFileAtomic(overlay, '- id: connection\n  config:\n' +
        '    trustedHosts: !!js ctx.webStartup.trustedHosts\n' +
        '    recovery:\n      followBrowserNetwork: false\n');
      let seen = '';
      let settled = false;
      let proc: NativeProcess | undefined = undefined;
      const timer = setTimeout(() => {
        if (settled) { return; }
        settled = true;
        if (this.web === proc) { this.web?.close(); this.web = undefined; this.webUrl = ''; }
        reject(new Error('官方 Web 服务 180 秒内没有就绪：' + redactLogText(seen.slice(-600))));
      }, 180000);
      const binary = this.root + '/engine/node_modules/@deepseek-ai/dsh/lib/bin.js';
      // 用户可调的鸿蒙适配插件仍通过 profile 登记，不放进只读 overlay。
      // --patch 是全局参数，必须在 Web 专属的 --port 之前。
      const args: string[] = [binary, '--profile', 'web', '--patch', overlay, '--port', port.toString(), '--no-open'];
      proc = new NativeProcess(this.root + '/bin/node',
        args, this.context.filesDir, env,
        (text: string) => {
          this.appendLog('dsh.log', text);
          // 服务就绪后继续记录日志，停止更新启动页和扫描启动 URL。
          if (settled) { return; }
          seen = (seen + text).slice(-16000);
          onLog(redactLogText(text));
          // 官方打印形如 "dsh web: http://127.0.0.1:53877/?token=...\n"，要求匹配到
          // 空白/换行，避免 stdout 分片截断 token 导致半截 URL 鉴权失败。
          const match = /dsh web: (\S+)[\r\n\s]/.exec(seen);
          if (match) {
            settled = true; clearTimeout(timer);
            this.webUrl = match[1];
            seen = '';
            resolve(this.webUrl);
          }
        },
        (code: number, error: string) => {
          this.flushLogBuffer('dsh.log');
          this.flushLogBuffer('web-stderr.log');
          if (this.web === proc) {
            this.web = undefined;
            this.webUrl = '';
          }
          if (settled) { return; }
          settled = true; clearTimeout(timer);
          // 引擎的 stderr 可能有几百行，界面只放得下开头几行；完整内容落到文件里，
          // 真机排查时用 hdc 直接取（files/logs/web-error.log）。
          this.writeLog('web-error.log', 'exit=' + code.toString() + '\n' + error + '\n\n--- stdout ---\n' + seen);
          reject(new Error('官方 Web 服务已退出（' + code.toString() + '）：' + redactLogText(error.slice(0, 1200))));
        }, (text: string) => { this.appendLog('web-stderr.log', text); });
      this.web = proc;
    });
  }
  stopWebUI(): void {
    if (this.maintenanceTimer >= 0) { clearTimeout(this.maintenanceTimer); this.maintenanceTimer = -1; }
    if (this.pruneTimer >= 0) { clearTimeout(this.pruneTimer); this.pruneTimer = -1; }
    this.web?.close(); this.web = undefined; this.webUrl = '';
  }
  // 鸿蒙适配插件：随 HAP 以 rawfile 分发（优先），引擎归档里的旧副本只当兜底。
  //
  // 以前只从 runtime 的引擎归档同步：归档是 gitignore 的构建产物，命令行构建机
  // 没跑 `pack-native.sh` 重新打包时，同步进 profile 的仍是旧插件——设置页的
  // 「显示系统状态栏与底部手势条」整行消失，壳层读到缺省 false 就永远只能沉浸式。
  // 改成和终端插件一样随包分发后，插件版本不再依赖归档是否重打。
  //
  // profile 层的行只从 profile 自己的 node_modules 解析，所以还要把包目录同步到
  // profile，并把它的插入行写进 profile 的用户 patch 层（cordis.patch.yml）。
  // 这样它是「用户可编辑」的行，设置表单可写。
  private installHarmonyPlugin(): void {
    const name = '@deepseek-ai/dsh-harmony-compat';
    const profileDir = this.context.filesDir + '/harness-home/profiles/web';
    const dest = profileDir + '/node_modules/' + name;
    try {
      if (!this.syncHarmonyPluginFromRawfile(dest)) {
        const source = this.root + '/engine/node_modules/' + name;
        if (!fs.accessSync(source)) { return; }
        this.removeTree(dest);
        this.ensureDir(dest);
        this.copyTree(source, dest);
      }

      const manifestPath = profileDir + '/package.json';
      if (fs.accessSync(manifestPath)) {
        const manifest = JSON.parse(fs.readTextSync(manifestPath)) as Record<string, Object>;
        const dsh = manifest['dsh'] as Record<string, Object> | undefined;
        const profile = dsh ? dsh['profile'] as Record<string, Object> | undefined : undefined;
        if (profile) {
          const bundles = (profile['bundles'] as string[]) ?? [];
          const filtered = bundles.filter((item: string) => item !== name);
          if (filtered.length !== bundles.length) {
            profile['bundles'] = filtered;
            this.writeFileAtomic(manifestPath, JSON.stringify(manifest, null, 2) + '\n');
          }
        }
      }

      const patchPath = profileDir + '/cordis.patch.yml';
      const row = "- insert:\n    - id: harmony-native\n      name: '" + name + "'\n";
      this.appendProfilePatchRow(patchPath, name, row);
    } catch (error) { /* 同步失败只是插件不出现，不影响引擎 */ }
  }
  private matchesTextFile(path: string, expected: string): boolean {
    try {
      return fs.accessSync(path) && fs.readTextSync(path) === expected;
    } catch (error) { return false; }
  }
  private writeTextIfChanged(path: string, text: string): void {
    if (this.matchesTextFile(path, text)) { return; }
    const out = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try { fs.writeSync(out.fd, text); } finally { fs.closeSync(out); }
  }
  // Web 服务开始监听时前端仍在读会话，等首屏就绪后再做维护。
  private maintenanceTimer: number = -1;
  schedulePostBootMaintenance(): void {
    if (!this.webUrl || this.maintenanceTimer >= 0) { return; }
    this.maintenanceTimer = setTimeout(() => {
      this.maintenanceTimer = -1;
      this.installNotices();
      // 新版运行时已经就绪，旧版本目录没有保留价值（一个版本约 450 MB）。
      // 放在成功之后做：本次解包失败时不动旧的，用户还能降级回上一个包。
      if (this.pruneTimer < 0) { this.pruneOldRuntimes(); }
    }, 1000);
  }
  // 把 rawfile 里的插件文件整包写到 profile；所有文件先读齐再对比，
  // 内容一致时跳过删改；rawfile 缺文件时不会留下半套插件（返回 false 让调用方退回引擎归档副本）。
  private syncHarmonyPluginFromRawfile(dest: string): boolean {
    const files: string[] = [
      'package.json', 'README.md', 'cordis.patch.yml', 'lib/index.js', 'lib/client.js'
    ];
    try {
      const decoder = util.TextDecoder.create('utf-8');
      const texts: string[] = [];
      for (const file of files) {
        const content = this.context.resourceManager.getRawFileContentSync('tools/harmony-compat/' + file);
        texts.push(decoder.decodeToString(content));
      }
      let unchanged = true;
      for (let index = 0; index < files.length; index++) {
        if (!this.matchesTextFile(dest + '/' + files[index], texts[index])) {
          unchanged = false;
          break;
        }
      }
      if (unchanged) { return true; }
      this.removeTree(dest);
      this.ensureDir(dest + '/lib');
      for (let index = 0; index < files.length; index++) {
        const out = fs.openSync(dest + '/' + files[index], fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
        try { fs.writeSync(out.fd, texts[index]); } finally { fs.closeSync(out); }
      }
      return true;
    } catch (error) { return false; }
  }
  // profile 的 cordis.patch.yml 初始内容是一段注释加空数组「[]」。直接在「[]」后面
  // 追加 patch 行会让整份 YAML 解析失败（引擎起不来），追加前必须把这行去掉。
  private normalizeProfilePatch(text: string): string {
    const kept: string[] = [];
    for (const line of text.split('\n')) {
      if (line.trim() === '[]') { continue; }
      kept.push(line);
    }
    return kept.join('\n');
  }
  private appendProfilePatchRow(patchPath: string, marker: string, row: string): void {
    let text = fs.accessSync(patchPath) ? this.normalizeProfilePatch(fs.readTextSync(patchPath)) : '';
    if (text.indexOf(marker) >= 0) { return; }
    if (text.length > 0 && !text.endsWith('\n')) { text += '\n'; }
    text += row;
    this.writeFileAtomic(patchPath, text);
  }
  // 只有 harmony-native.json 的 autoReview=true 才会走到这里（见 ensure()）。
  // 旧会话的权限预设可能记成 "auto"。这个预设由 dsh-experimental-auto-review 提供
  // （registerAuto）；web profile 默认不加载它，恢复会话时会报
  // permission: cannot restore preset "auto" without its active integration，
  // 会话随即从侧栏消失、重启才回来。显式开启后把插入行补进 profile 即可。
  private installAutoReviewPlugin(): void {
    const name = '@deepseek-ai/dsh-experimental-auto-review';
    const source = this.root + '/engine/node_modules/' + name + '/package.json';
    const profileDir = this.context.filesDir + '/harness-home/profiles/web';
    try {
      if (!fs.accessSync(source)) { return; }
      this.appendProfilePatchRow(profileDir + '/cordis.patch.yml', name,
        "- insert:\n    - id: auto-review\n      name: '" + name + "'\n");
    } catch (error) { /* 缺失只影响记了 auto 预设的旧会话恢复 */ }
  }
  // 开关关闭时移除旧版本（或无开关版本）自动写进 profile 的 auto-review 行。
  // 不删的话覆盖升级后旧行仍在，默认关闭就只是“不再新增”，没有真正生效。
  private uninstallAutoReviewPlugin(): void {
    const name = '@deepseek-ai/dsh-experimental-auto-review';
    const profileDir = this.context.filesDir + '/harness-home/profiles/web';
    const patchPath = profileDir + '/cordis.patch.yml';
    try {
      if (!fs.accessSync(patchPath)) { return; }
      const text = this.normalizeProfilePatch(fs.readTextSync(patchPath));
      const row = "- insert:\n    - id: auto-review\n      name: '" + name + "'\n";
      if (text.indexOf(row) < 0) { return; }
      let next = text.split(row).join('');
      if (next.trim().length === 0) { next = '[]\n'; }
      this.writeFileAtomic(patchPath, next);
    } catch (error) { /* 清理失败只意味着旧插入行仍在 */ }
  }
  // 原生终端插件：随 HAP 以 rawfile 分发，启动时同步进 profile 的 node_modules，
  // 交互式 Bash 归壳层。启用「持久终端」后，Web 插件可接管 DSH 的已有终端。
  private installTerminalPlugin(): void {
    const name = '@local/dsh-harmony-terminal';
    const profileDir = this.context.filesDir + '/harness-home/profiles/web';
    const dest = profileDir + '/node_modules/@local/dsh-harmony-terminal';
    const files: string[] = ['package.json', 'index.js', 'client.js', 'cordis.patch.yml'];
    try {
      const decoder = util.TextDecoder.create('utf-8');
      const texts: string[] = [];
      for (const file of files) {
        const content = this.context.resourceManager.getRawFileContentSync('tools/harmony-terminal/' + file);
        texts.push(decoder.decodeToString(content));
      }
      let unchanged = true;
      for (let index = 0; index < files.length; index++) {
        if (!this.matchesTextFile(dest + '/' + files[index], texts[index])) {
          unchanged = false;
          break;
        }
      }
      if (!unchanged) {
        this.removeTree(dest);
        this.ensureDir(profileDir + '/node_modules/@local');
        this.ensureDir(dest);
        for (let index = 0; index < files.length; index++) {
          const out = fs.openSync(dest + '/' + files[index], fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
          try { fs.writeSync(out.fd, texts[index]); } finally { fs.closeSync(out); }
        }
      }

      const patchPath = profileDir + '/cordis.patch.yml';
      const row = "- insert:\n    - id: harmony-native-terminal\n      name: '" + name + "'\n";
      // 保持禁用上游交互界面，避免重复的 shell 入口和自动打开 Agent 标签。
      // web-app 中独立的 terminal-controller 仍为 Agent 终端提供双向流。
      const upstreamName = '@deepseek-ai/dsh-client-ui-sidebar-terminal';
      const upstream = "- id: 'ui-sidebar-terminal'\n  disabled: true\n";
      const stale = "- id: '" + upstreamName + "'\n  disabled: true\n";
      let text = fs.accessSync(patchPath) ? this.normalizeProfilePatch(fs.readTextSync(patchPath)) : '';
      if (text.indexOf(stale) >= 0) { text = text.split(stale).join(''); }
      let changed = false;
      if (text.indexOf(name) < 0) {
        if (text.length > 0 && !text.endsWith('\n')) { text += '\n'; }
        text += row;
        changed = true;
      }
      if (text.indexOf(upstream) < 0) {
        if (text.length > 0 && !text.endsWith('\n')) { text += '\n'; }
        text += upstream;
        changed = true;
      }
      if (changed) {
        this.writeFileAtomic(patchPath, text);
      }
      // DSH 通过 require.async 按需加载插件同目录的 client.*.js。复用引擎
      // 自带的 CommonJS 终端解析器，快照和增量与 Host 使用相同的 VT 语义。
      const parser = fs.readTextSync(this.root + '/engine/node_modules/@xterm/headless/lib-headless/xterm-headless.js');
      const chunk = "window.__ModuleLoader__.load({id:'" + name +
        "',chunk:'client.vt.js',factory:function(){const exports={};\n" + parser + "\nreturn exports;}});\n";
      this.writeTextIfChanged(dest + '/client.vt.js', chunk);
    } catch (error) { /* 插件没装上只是没有侧栏终端入口 */ }
  }
  // browserAgent 默认为启用，harmony-native.json 可用 false 显式关闭。目录 mkdir 是唯一
  // 的独占创建操作：平台没有 EXCL/硬链接，绝不能用 access + open 来认领已有文件。
  // 同 UID 是信任边界；已有目录只有标记和全部字节均匹配时才复用，任何修改或
  // 版本变化均拒绝自动升级，保留用户内容。中断后残留目录也必须由用户手动处理。
  // 这里沿用 terminal 的 profile patch 形状，但真实 DSH profile 的客户端解析尚未
  // 验证；静态/模拟测试不能代替设备上端到端验证。
  // 用独占 mkdir 获得临时目录，再原子替换 patch；绝不复用预存临时路径。
  // 若写入失败，旧 patch 保持原样；同 UID 并发修改仍处于信任边界内。
  private writeBrowserBytes(fd: number, text: string): void {
    const bytes = new util.TextEncoder().encodeInto(text);
    let offset = 0;
    while (offset < bytes.length) {
      const count = fs.writeSync(fd, bytes.slice(offset).buffer);
      if (count <= 0 || count > bytes.length - offset) { throw new Error('browser write failed'); }
      offset += count;
    }
  }
  private writeBrowserPatch(patch: string, text: string): void {
    const dir = patch + '.pocket-browser-tmp';
    fs.mkdirSync(dir);
    const temporary = dir + '/patch';
    try {
      const out = fs.openSync(temporary, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
      try { this.writeBrowserBytes(out.fd, text); } finally { fs.closeSync(out); }
      if (fs.accessSync(patch) && !fs.lstatSync(patch).isFile()) { throw new Error('unsafe browser patch'); }
      fs.renameSync(temporary, patch);
    } finally {
      try { if (fs.accessSync(temporary)) { fs.unlinkSync(temporary); } } catch (error) { /* 保留残留 */ }
      // CoreFileKit rmdirSync 是递归删除；非空时绝不调用，避免清掉意外文件。
      try { if (fs.listFileSync(dir).length === 0) { fs.rmdirSync(dir); } } catch (error) { /* 保留残留 */ }
    }
  }
  private installBrowserPlugin(): void {
    const profile = this.context.filesDir + '/harness-home/profiles/web';
    const patch = profile + '/cordis.patch.yml';
    const name = '@local/dsh-harmony-browser-v7';
    const dest = profile + '/node_modules/' + name;
    const marker = '.pocket-harness-browser-v7';
    const markerContent = 'pocket-harness-browser-v7\n';
    const files: string[] = ['package.json', 'index.js', 'client-relay.js', 'relay.cjs', 'credential-provider.js',
      'observe.js', 'policy.js', 'audit.js', 'launch.js'];
    const row = browserPatchRow(name);
    try {
      // 只删完整且独有的本程序标记块，不规范化或修改其它 patch。
      if (fs.accessSync(patch) && !fs.lstatSync(patch).isFile()) { return; }
      const original = fs.accessSync(patch) ? fs.readTextSync(patch) : '';
      // 按标记块 + 行语义识别旧登记（容忍空行/缩进），不再逐字节比对：
      // 设备上曾经因为块内多一个空行而永远升不到新版本。
      const rewrite = rewriteBrowserPatch(original, row);
      if (rewrite === null) { return; }
      const config = this.context.filesDir + '/harness-home/harmony-native.json';
      if (fs.accessSync(config) &&
        (JSON.parse(fs.readTextSync(config)) as Record<string, boolean>).browserAgent === false) {
        if (rewrite.textWithoutRow !== original) {
          this.writeBrowserPatch(patch, rewrite.textWithoutRow.trim() === '' ? '[]\n' : rewrite.textWithoutRow);
        }
        return;
      }
      const decoder = util.TextDecoder.create('utf-8');
      const contents: string[] = [];
      for (const file of files) {
        contents.push(decoder.decodeToString(this.context.resourceManager.getRawFileContentSync('tools/harmony-browser/' + file)));
      }
      this.ensureDir(profile + '/node_modules/@local');
      let created = false;
      try { fs.mkdirSync(dest); created = true; } catch (error) { /* 已存在或无法创建 */ }
      if (created) {
        for (let i = 0; i < files.length; i++) {
          const out = fs.openSync(dest + '/' + files[i], fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
          try { this.writeBrowserBytes(out.fd, contents[i]); } finally { fs.closeSync(out); }
        }
        const out = fs.openSync(dest + '/' + marker, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
        try { this.writeBrowserBytes(out.fd, markerContent); } finally { fs.closeSync(out); }
      } else if (!this.refreshInstalledBrowserPlugin(dest, marker, markerContent, files, contents)) {
        // 同名目录不是本程序的完整副本：不覆盖它，也不登记。
        return;
      }
      const directoryStat = fs.lstatSync(dest);
      if (directoryStat.isSymbolicLink() || !directoryStat.isDirectory()) { return; }
      const entries = fs.listFileSync(dest);
      if (entries.length !== files.length + 1 || entries.indexOf(marker) < 0) { return; }
      const markerStat = fs.lstatSync(dest + '/' + marker);
      if (markerStat.isSymbolicLink() || !markerStat.isFile() ||
        fs.readTextSync(dest + '/' + marker) !== markerContent) { return; }
      for (let i = 0; i < files.length; i++) {
        if (entries.indexOf(files[i]) < 0) { return; }
        const stat = fs.lstatSync(dest + '/' + files[i]);
        if (stat.isSymbolicLink() || !stat.isFile() || fs.readTextSync(dest + '/' + files[i]) !== contents[i]) { return; }
      }
      // rewriteText 已经处理过 '[]' 与结尾换行；只有内容和原来不同才写盘。
      if (rewrite.textWithRow !== original) { this.writeBrowserPatch(patch, rewrite.textWithRow); }
    } catch (error) { /* fail closed：不覆盖目录，也不登记未确认的插件 */ }
  }
  // 升级 HAP 时 profile 里会留着上一版同名插件目录。旧实现只在“新建目录”时写文件，
  // 于是随包的新插件永远装不进去——真机现象就是应用升级后仍是旧插件的行为（新的
  // 预设门槛和报错文案都不生效）。这里只在该目录确实是本程序的完整副本（标记文件
  // 正确、条目集合一致、没有符号链接）时，按 rawfile 覆盖文件；内容一致则不写，
  // 任何异常都返回 false，由调用方 fail closed。
  private refreshInstalledBrowserPlugin(dest: string, marker: string, markerContent: string,
    files: string[], contents: string[]): boolean {
    const directoryStat = fs.lstatSync(dest);
    if (directoryStat.isSymbolicLink() || !directoryStat.isDirectory()) { return false; }
    const entries = fs.listFileSync(dest);
    if (entries.length !== files.length + 1 || entries.indexOf(marker) < 0) { return false; }
    const markerStat = fs.lstatSync(dest + '/' + marker);
    if (markerStat.isSymbolicLink() || !markerStat.isFile() ||
      fs.readTextSync(dest + '/' + marker) !== markerContent) { return false; }
    let stale = false;
    for (let i = 0; i < files.length; i++) {
      if (entries.indexOf(files[i]) < 0) { return false; }
      const target = dest + '/' + files[i];
      const stat = fs.lstatSync(target);
      if (stat.isSymbolicLink() || !stat.isFile()) { return false; }
      if (!stale && fs.readTextSync(target) !== contents[i]) { stale = true; }
    }
    if (!stale) { return true; }
    for (let i = 0; i < files.length; i++) {
      const out = fs.openSync(dest + '/' + files[i], fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try { this.writeBrowserBytes(out.fd, contents[i]); } finally { fs.closeSync(out); }
    }
    return true;
  }
  // 第三方声明随 HAP 以 rawfile 分发，启动时解到应用沙箱，方便用户/审计直接查看，
  // 也保证分发物里始终带着 MIT / GPL / BSD 等许可证原文。
  private installNotices(): void {
    const dest = this.context.filesDir + '/notices';
    const fallbackLicenses: string[] = [
      'Apache-2.0-LLVM.txt', 'Apache-2.0-OpenSSL.txt', 'Artistic-2.0.txt',
      'CC0-1.0.txt', 'DSH-MIT.txt', 'GPL-2.0.txt', 'GPL-3.0.txt',
      'ISC.txt', 'LGPL-2.1.txt', 'LGPL-3.0.txt',
      'Go-BSD.txt', 'MPL-2.0.txt', 'Node-MIT.txt',
      'Python-PSF.txt', 'agent-browser-Apache-2.0.txt', 'bat-Apache-2.0.txt',
      'bat-MIT.txt', 'binaryen-FP16.txt', 'binaryen.txt',
      'brotli.txt', 'browser-use-MIT.txt', 'bzip2.txt',
      'curl.txt', 'dropbear.txt', 'et_xmlfile.txt',
      'freetype.txt', 'gh.txt', 'git-lfs.txt', 'gnutls.txt',
      'jq.txt', 'leancrypto.txt', 'leancrypto-BSD.txt',
      'leancrypto-GPL-2.0.txt', 'less.txt', 'libarchive.txt',
      'libjpeg-turbo.txt', 'libpng.txt', 'libtomcrypt.txt',
      'libghostty-vt.txt', 'libtommath.txt', 'libwebp.txt',
      'libxml2.txt', 'libxslt.txt', 'lxml.txt', 'mbedtls.txt',
      'lz4.txt', 'msgspec.txt', 'ncurses.txt', 'oniguruma.txt', 'openpyxl.txt',
      'openssh.txt', 'pcre2.txt', 'pillow.txt',
      'pip.txt', 'playwright-Apache-2.0.txt', 'popt.txt',
      'pyahocorasick.txt', 'pypdf.txt', 'python-docx.txt',
      'python-extension-deps.txt', 'python-extensions.txt', 'python-pptx.txt',
      'qemu.txt', 'regex.txt', 'ripgrep-MIT.txt', 'ripgrep-UNLICENSE.txt', 'rsync.txt',
      'setuptools.txt', 'shfmt.txt', 'simde.txt', 'sqlite.txt',
      'stb.txt', 'toybox.txt', 'tree.txt',
      'typing_extensions.txt', 'vim.txt', 'wabt.txt',
      'wamr.txt', 'wasm-cc.txt', 'wheel.txt',
      'xlsxwriter.txt', 'xxhash.txt', 'xz.txt', 'yq.txt',
      'zlib.txt', 'zstd.txt'
    ];
    try {
      this.ensureDir(dest);
      this.ensureDir(dest + '/LICENSES');
      const decoder = util.TextDecoder.create('utf-8');
      const topFiles: string[] = ['THIRD_PARTY_NOTICES.md', 'LICENSE', 'BETTERSH-LICENSE', 'GUNCAT-LICENSE'];
      for (const top of topFiles) {
        try {
          const content = this.context.resourceManager.getRawFileContentSync('notices/' + top);
          this.writeTextIfChanged(dest + '/' + top, decoder.decodeToString(content));
        } catch (_ignored) { /* 可选声明文件不存在时跳过 */ }
      }
      let licenseNames: string[] = [];
      try {
        const dynamicList = this.context.resourceManager.getRawFileListSync('notices/LICENSES');
        for (const entry of dynamicList) {
          if (entry.length > 0 && entry.indexOf('/') < 0 && entry.indexOf('..') < 0) {
            licenseNames.push(entry);
          }
        }
      } catch (_ignored) { /* 动态枚举不可用时退回静态清单 */ }
      if (licenseNames.length === 0) { licenseNames = fallbackLicenses; }
      for (const entry of licenseNames) {
        try {
          const rel = 'LICENSES/' + entry;
          const content = this.context.resourceManager.getRawFileContentSync('notices/' + rel);
          this.writeTextIfChanged(dest + '/' + rel, decoder.decodeToString(content));
        } catch (_ignored) { /* 单个许可文件缺失不影响其余文件 */ }
      }
    } catch (error) { /* 声明文件缺失不影响运行 */ }
  }
  // 鸿蒙上 Node 以 --jitless 运行，WebAssembly 被关掉，内置 undici 的 fetch
  // 因此不可用。把纯 JS 的 fetch 补丁写进运行时，并用 NODE_OPTIONS 预加载。
  // TLS 信任的是「Mozilla 根证书 + 可选附加 CA」合并后的 bundle，不做任何
  // 运行时放宽。附加 CA（rawfile/harmony/extra-ca.pem）只给会拦截 HTTPS 的
  // 开发环境使用，默认不随仓库分发；公开/商店构建保持缺省或换企业根证书。
  private installTrustBundle(): void {
    const dir = this.root + '/certs';
    try {
      let text = fs.readTextSync(dir + '/cacert.pem');
      try {
        const extra = this.context.resourceManager.getRawFileContentSync('harmony/extra-ca.pem');
        const extraText = util.TextDecoder.create('utf-8').decodeToString(extra);
        if (extraText.indexOf('BEGIN CERTIFICATE') >= 0) {
          this.writeTextIfChanged(dir + '/extra-ca.pem', extraText);
          if (!text.endsWith('\n')) { text += '\n'; }
          text += extraText;
        }
      } catch (error) { /* 没有随包附加 CA 时只用 Mozilla 根证书 */ }
      this.writeTextIfChanged(dir + '/bundle.pem', text);
    } catch (error) { /* 合并失败时 buildEnv 会回退到 cacert.pem */ }
  }
  // OpenSSL：libcrypto 里编进去的 OPENSSLDIR 是 /etc/ssl（构建机路径不能进设备），
  // 沙箱里没有那个目录，`openssl req`/`ca` 会因为找不到 openssl.cnf 直接失败。
  // 这里把随包的配置写到 <sysroot>/certs/openssl.cnf，buildEnv() 用 OPENSSL_CONF
  // 指过去；同时建好 `openssl ca` 需要的目录与索引文件。
  private installOpensslConfig(): void {
    const dir = this.root + '/certs';
    try {
      this.ensureDir(dir);
      const content = this.context.resourceManager.getRawFileContentSync('harmony/openssl.cnf');
      const text = util.TextDecoder.create('utf-8').decodeToString(content);
      this.writeTextIfChanged(dir + '/openssl.cnf', text);
      const ca = dir + '/ca';
      this.ensureDir(ca);
      this.ensureDir(ca + '/certs');
      this.ensureDir(ca + '/newcerts');
      this.ensureDir(ca + '/private');
      if (!fs.accessSync(ca + '/index.txt')) { writeTxtFile(ca + '/index.txt', ''); }
      if (!fs.accessSync(ca + '/serial')) { writeTxtFile(ca + '/serial', '1000\n'); }
    } catch (error) { /* 配置缺失只影响 req/ca；其它 openssl 子命令仍可用 */ }
  }
  // DSH 的标准等预设读取 $DSH_HOME/AGENTS.md 并自动发现 $DSH_HOME/skills/<name>/SKILL.md。
  // 聊天预设不加载这些文件。这里写入常驻短说明和 Pocket Harness 内置技能：
  // 每次启动校验，内容不同就覆盖，避免内置规则变成持久记忆；用户自己的规则应
  // 写到工作区的 AGENTS.md（优先级更高）。
  private installBuiltinAgents(): void {
    const home = this.context.filesDir + '/harness-home';
    this.installBuiltinText('agents/AGENTS.md', home + '/AGENTS.md');
    this.installBuiltinSkills(home);
  }
  // 内置技能写入 DSH 官方 user-level skills 目录。只管理带归属标记的
  // pocket-harness-* 子目录，遇到用户已有的同名目录/文件时跳过，不覆盖。
  private installBuiltinSkills(home: string): void {
    const root = home + '/skills';
    const markerText = 'pocket-harness builtin skill v1\n';
    const skills = [
      'pocket-harness-browser', 'pocket-harness-documents', 'pocket-harness-python-docs', 'pocket-harness-wasm',
      'pocket-harness-linux'
    ];
    try {
      if (fs.accessSync(root)) {
        const rootStat = fs.lstatSync(root);
        if (rootStat.isSymbolicLink() || !rootStat.isDirectory()) {
          console.warn('[skills] 用户 skill 目录不是普通目录，跳过内置技能写入');
          return;
        }
      } else {
        this.ensureDir(root);
      }
    } catch (_error) { return; }
    for (const name of skills) {
      try {
        const dir = root + '/' + name;
        const marker = dir + '/.pocket-harness-builtin';
        if (fs.accessSync(dir)) {
          const dirStat = fs.lstatSync(dir);
          if (dirStat.isSymbolicLink() || !dirStat.isDirectory()) { continue; }
          if (!fs.accessSync(marker)) { continue; }
          const markerStat = fs.lstatSync(marker);
          if (markerStat.isSymbolicLink() || !markerStat.isFile() || fs.readTextSync(marker) !== markerText) { continue; }
        } else {
          this.ensureDir(dir);
          if (writeTxtFile(marker, markerText) !== 0) { continue; }
        }
        const target = dir + '/SKILL.md';
        // accessSync 会把断链当成不存在；按目录项检查，避免向链接目标写入。
        if (fs.listFileSync(dir).includes('SKILL.md')) {
          const targetStat = fs.lstatSync(target);
          if (targetStat.isSymbolicLink() || !targetStat.isFile()) { continue; }
        }
        // 先同步参考页再更新索引，旧版只有 SKILL.md 的内置目录也能直接升级。
        if (name === 'pocket-harness-wasm' && !this.installWasmReferences(dir)) { continue; }
        this.installBuiltinText('agents/skills/' + name + '/SKILL.md', target);
      } catch (_error) { /* 单个技能不可写不应阻止其它技能或运行时启动 */ }
    }
  }
  private installWasmReferences(dir: string): boolean {
    const pages = ['runtime.md', 'tools.md', 'cc.md', 'python.md', 'node.md', 'proposals.md', 'network.md', 'component.md'];
    const refs = dir + '/references';
    if (!fs.listFileSync(dir).includes('references')) { fs.mkdirSync(refs); }
    const stat = fs.lstatSync(refs);
    if (stat.isSymbolicLink() || !stat.isDirectory()) { return false; }
    const entries = fs.listFileSync(refs);
    // 仅更新随包同名页，不递归、不删除其它文件。检查完整份清单后再写入。
    for (const page of pages) {
      if (!entries.includes(page)) { continue; }
      const file = fs.lstatSync(refs + '/' + page);
      if (file.isSymbolicLink() || !file.isFile()) { return false; }
    }
    for (const page of pages) {
      if (!this.installBuiltinText('agents/skills/pocket-harness-wasm/references/' + page, refs + '/' + page)) {
        return false;
      }
    }
    return true;
  }
  private installBuiltinText(resource: string, target: string): boolean {
    try {
      const content = this.context.resourceManager.getRawFileContentSync(resource);
      const text = util.TextDecoder.create('utf-8').decodeToString(content);
      if (fs.accessSync(target) && fs.readTextSync(target) === text) { return true; }
    } catch (error) { /* 读不到就交给原生安装路径重写 */ }
    // 原生写入会截断目标。用独占目录暂存后原子替换，不改写其它硬链接的内容。
    const stage = target + '.install-' + Date.now().toString();
    const file = stage + '/content';
    try { fs.mkdirSync(stage); } catch (_error) { return false; }
    try {
      if (installRawfileFile(resource, file) !== 0) { return false; }
      fs.renameSync(file, target);
      return true;
    } catch (_error) {
      console.warn('[agents] 内置说明写入失败：' + resource);
      return false;
    } finally {
      try { if (fs.accessSync(file)) { fs.unlinkSync(file); } } catch (_error) { /* 保留残留 */ }
      try { if (fs.listFileSync(stage).length === 0) { fs.rmdirSync(stage); } } catch (_error) { /* 仅清空目录 */ }
    }
  }
  private installFetchPolyfill(): void {
    const dir = this.root + '/harmony';
    try {
      this.ensureDir(dir);
      const content = this.context.resourceManager.getRawFileContentSync('harmony/fetch-polyfill.cjs');
      const text = util.TextDecoder.create('utf-8').decodeToString(content);
      this.writeTextIfChanged(dir + '/fetch-polyfill.cjs', text);
    } catch (error) { /* 补丁缺失时退回原生 fetch（有 WASM 的设备不受影响） */ }
  }
  // 鸿蒙上 process.report.getReport() 的 CPU 枚举会阻塞事件循环约 30 秒；
  // 原生插件加载器只用它判断 musl/glibc，这里提前短路成最小报告。
  private installRuntimePreload(): void {
    const dir = this.root + '/harmony';
    try {
      this.ensureDir(dir);
      const content = this.context.resourceManager.getRawFileContentSync('harmony/runtime-preload.cjs');
      const text = util.TextDecoder.create('utf-8').decodeToString(content);
      this.writeTextIfChanged(dir + '/runtime-preload.cjs', text);
    } catch (error) { /* 补丁缺失时退回原始 process.report 行为 */ }
  }
  private copyTree(from: string, to: string): void {
    for (const name of fs.listFileSync(from)) {
      const src = from + '/' + name;
      const dst = to + '/' + name;
      if (fs.lstatSync(src).isDirectory()) { this.ensureDir(dst); this.copyTree(src, dst); continue; }
      fs.copyFileSync(src, dst);
    }
  }
  // 运行时目录被改坏时的整棵重建：停掉子进程、删掉这棵目录、把状态归零，
  // 然后重新走 ensure()（它会重新解包并写 .installed）。
  async repair(onInstalling?: (active: boolean) => void): Promise<void> {
    const previous = this.ensurePromise;
    const run: Promise<void> = (async (): Promise<void> => {
      if (previous !== undefined) {
        try { await previous; } catch (_error) { /* 等待已有 ensure/repair 结束再重置 */ }
      }
      // 在任何让出事件循环之前禁止新中继使用即将删除的运行时。
      this.ready = false;
      this.browserRelay?.close();
      this.stopWebUI();
      if (this.root) {
        // 删除旧运行时同样要遍历整棵目录树，先让界面切到「正在解包」再动手。
        if (onInstalling !== undefined) {
          onInstalling(true);
          await pause(300);
        }
        this.retireRuntimeTree(this.root);
      }
      this.ready = false;
      this.root = '';
      this.env = {};
      try {
        await this.ensureUnlocked(onInstalling);
      } finally {
        if (onInstalling !== undefined) { onInstalling(false); }
      }
    })();
    this.ensurePromise = run;
    return await run.finally(() => {
      if (this.ensurePromise === run) { this.ensurePromise = undefined; }
    });
  }
  // 引擎的 stdout/stderr 追加写文件，排查终端/API 报错时能直接看。
  // 落盘前统一脱敏（redactLogText），并按累计字节轮转，避免凭据入盘/磁盘无限增长。
  private appendLog(name: string, text: string): void {
    if (text.length === 0) { return; }
    const combined = (this.logLineBuffer[name] ?? '') + text;
    const lastNewline = combined.lastIndexOf('\n');
    if (lastNewline >= 0) {
      const ready = combined.slice(0, lastNewline + 1);
      const tail = combined.slice(lastNewline + 1);
      if (tail.length > 16384) {
        this.logLineBuffer[name] = '';
        this.writeRedactedLog(name, ready + tail);
      } else {
        this.logLineBuffer[name] = tail;
        this.writeRedactedLog(name, ready);
      }
      return;
    }
    if (combined.length > 16384) {
      this.logLineBuffer[name] = '';
      this.writeRedactedLog(name, combined);
    } else {
      this.logLineBuffer[name] = combined;
    }
  }
  private flushLogBuffer(name: string): void {
    const pending = this.logLineBuffer[name];
    if (pending === undefined || pending.length === 0) { return; }
    this.logLineBuffer[name] = '';
    this.writeRedactedLog(name, pending);
  }
  private writeRedactedLog(name: string, text: string): void {
    try {
      const dir = this.context.filesDir + '/logs';
      if (!fs.accessSync(dir)) { fs.mkdirSync(dir, true); }
      const path = dir + '/' + name;
      const safe = redactLogText(text);
      const bytes = this.logEncoder.encodeInto(safe).length;
      let size = this.logBytes[name];
      if (size === undefined) {
        size = 0;
        try { if (fs.accessSync(path)) { size = fs.statSync(path).size; } } catch (error) { /* 按空文件累计 */ }
      }
      if (size > 0 && size + bytes > LOG_ROTATE_BYTES) {
        this.rotateLog(path);
        size = 0;
      }
      const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.APPEND);
      try { fs.writeSync(file.fd, safe); } finally { fs.closeSync(file); }
      this.logBytes[name] = size + bytes;
    } catch (error) { /* 日志失败不影响运行 */ }
  }
  // 真机排查用：把引擎输出写到 files/logs 下，hdc shell 可以直接读。
  // 这里同样脱敏：dsh.log 会带 token，诊断用的 web-error.log 也不该留明文。
  private writeLog(name: string, text: string): void {
    try {
      const dir = this.context.filesDir + '/logs';
      if (!fs.accessSync(dir)) { fs.mkdirSync(dir, true); }
      const file = fs.openSync(dir + '/' + name, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try { fs.writeSync(file.fd, redactLogText(text)); } finally { fs.closeSync(file); }
    } catch (error) { /* 日志写不进去不能影响主流程 */ }
  }
  // 启动时准备日志目录并检查上次遗留的 dsh.log：连续写入只在累计超限时轮转，
  // 启动这次 stat 用来把“上次已经很大”的文件先转走并给本进程一个准确基数。
  private prepareLogs(): void {
    try {
      const dir = this.context.filesDir + '/logs';
      if (!fs.accessSync(dir)) { fs.mkdirSync(dir, true); }
      for (const name of ['dsh.log', 'web-stderr.log']) {
        const path = dir + '/' + name;
        let size = 0;
        if (fs.accessSync(path)) { size = fs.statSync(path).size; }
        if (size > LOG_ROTATE_BYTES) {
          this.rotateLog(path);
          size = 0;
        }
        this.logBytes[name] = size;
      }
      this.pruneNativeLogs(dir);
    } catch (error) { /* 日志目录不可用时 appendLog 会再尝试 */ }
  }
  // 原生 logger 每次进程启动都会生成新的 iec-<pid>-<时间>.log（含 .1/.2 分片），
  // 进程退出后不再写入。只保留最近 10 个，避免 files/logs 长期累积。
  private pruneNativeLogs(dir: string): void {
    try {
      const entries: string[] = [];
      const times: Record<string, number> = {};
      let count = 0;
      for (const name of fs.listFileSync(dir)) {
        if (!/^iec-.*\.log(\.\d+)?$/.test(name)) { continue; }
        try {
          times[name] = fs.statSync(dir + '/' + name).mtime;
          entries.push(name);
          count += 1;
        } catch (error) { /* 单个文件不可读时跳过 */ }
      }
      if (count <= 10) { return; }
      entries.sort((left: string, right: string) => (times[right] ?? 0) - (times[left] ?? 0));
      for (let index = 10; index < entries.length; index++) {
        try { fs.unlinkSync(dir + '/' + entries[index]); } catch (error) { /* 删不掉就留着 */ }
      }
    } catch (error) { /* 列表失败不影响启动 */ }
  }
  // dsh.log -> dsh.log.1 -> dsh.log.2；超过 LOG_BACKUP_COUNT 的旧分片删除。
  private rotateLog(path: string): void {
    try {
      for (let index = LOG_BACKUP_COUNT - 1; index >= 1; index--) {
        const from = path + '.' + index.toString();
        const to = path + '.' + (index + 1).toString();
        if (!fs.accessSync(from)) { continue; }
        if (fs.accessSync(to)) { fs.unlinkSync(to); }
        fs.renameSync(from, to);
      }
      if (fs.accessSync(path + '.1')) { fs.unlinkSync(path + '.1'); }
      if (fs.accessSync(path)) { fs.renameSync(path, path + '.1'); }
    } catch (error) { /* 轮转失败时保持原文件继续追加 */ }
  }
  async connect(key: string, settings: Settings, hooks: EngineHooks): Promise<OfficialRpc> {
    if (this.rpc) { return this.rpc; }
    const endpoint = settings.endpoint.replace(/\/+$/, '');
    if (!/^https:\/\/[^\s@?#]+$/.test(endpoint)) {
      throw new Error('模型地址必须是有效的 HTTPS 基础地址');
    }
    await this.ensure();
    const env: Record<string, string> = this.buildEnv();
    env.DEEPSEEK_API_KEY = key; env.DEEPSEEK_BASE_URL = endpoint;
    const process = new NativeProcess(this.root + '/bin/node', [this.root + '/engine/node_modules/@deepseek-ai/dsh/lib/bin.js', '--profile', 'sdk'],
      this.context.filesDir, env, (text: string) => { this.rpc?.receive(text); }, (code: number, error: string) => {
        const safe = key.length > 0 ? error.split(key).join('[REDACTED]') : error;
        this.rpc?.dispose('官方引擎已退出（' + code.toString() + '）：' + safe); this.rpc = undefined; this.owned.clear();
      });
    this.process = process; this.rpc = new OfficialRpc(process, hooks);
    try {
      const identity = await this.rpc.request('initialize', {
        cwd: this.context.filesDir, provider: 'deepseek-official', model: settings.model,
        reasoningEffort: settings.thinking ? 'high' : 'off', approvalRequests: true, capabilities: { userQuestions: true }
      }, 60000) as ServerIdentity;
      if (identity.serverInfo.name !== 'deepseek-harness-sdk-runtime') { throw new Error('官方引擎身份不匹配'); }
      return this.rpc;
    } catch (error) { this.stopEngine(); throw new Error((error as Error).message); }
  }
  async prepareSession(id: string, cwd: string, persisted: boolean): Promise<void> {
    if (!this.rpc) { throw new Error('官方引擎未连接'); }
    if (!this.owned.has(id)) {
      if (persisted) { await this.rpc.request('session/resume', { sessionId: id }); }
      await this.rpc.request('session/working-directory/set', { sessionId: id, path: cwd });
      this.owned.add(id);
    }
  }
  async ensureReady(): Promise<void> { await this.ensure(); }
  private prepareBrowserDirectory(): string {
    if (this.browserRelay) { throw new Error('浏览器中继尚未退出'); }
    const base = this.context.filesDir + '/browser-managed';
    this.ensureDir(base);
    const stat = fs.lstatSync(base);
    if (stat.isSymbolicLink() || !stat.isDirectory()) { throw new Error('中继目录无效'); }
    // CoreFileKit 的 mkdir 不保证 0700；插件与中继仍各自校验属主及权限。
    try { legacyFileIo.chmodSync(base, 0o700); } catch (ignored) { /* 后续自检失败关闭 */ }
    if (fs.accessSync(base + '/ready.json')) { fs.unlinkSync(base + '/ready.json'); }
    return base;
  }
  // 仅供未来授权层显式调用；stdout 是私有协议，可能包含凭据，绝不记录。
  // 调用方负责解析帧、授权请求、保管凭据并在不再需要时 close()。
  startBrowserRelay(output: (text: string) => void, exit: (code: number) => void): NativeProcess {
    if (!this.ready) { throw new Error('原生运行时未就绪'); }
    const base = this.prepareBrowserDirectory();
    const dir = base + '/relay-' + Date.now().toString() + '-' + Math.random().toString().slice(2);
    const path = dir + '/relay.cjs';
    let created = false;
    try {
      try {
        for (const name of fs.listFileSync(base)) {
          if (name.indexOf('relay-') === 0 || name.indexOf('.ready-') === 0) {
            try { this.removeTree(base + '/' + name); } catch (ignored) { /* best effort */ }
          }
        }
      } catch (ignored) { /* 目录读取失败时交给 relay 自检 */ }
      // 不复用已有目录或覆盖已有文件；原生安装器检查全部写入及 close。
      fs.mkdirSync(dir);
      created = true;
      if (installRawfileFile('tools/harmony-browser/relay.cjs', path) !== 0) {
        throw new Error('浏览器中继安装失败');
      }
      const process = new NativeProcess(this.root + '/bin/node', ['--jitless', path, '--publish-ready'],
        this.context.filesDir, this.buildEnv(), output, (code: number, _error: string) => {
          this.browserRelay = undefined;
          try { this.removeTree(dir); } catch (ignored) { /* best effort */ }
          // stderr 和内部异常可能包含私有协议数据，不传给日志或调用方。
          exit(code);
        });
      this.browserRelay = process;
      return process;
    } catch (error) {
      if (created) { try { this.removeTree(dir); } catch (ignored) { /* best effort */ } }
      throw new Error('浏览器中继启动失败');
    }
  }
  // 非交互命令：一次 bash -lc，输出按流回传。真正的 PTY 需要 node-pty，见文档的已知边界。
  runShell(command: string, cwd: string, output: (text: string) => void, exit: (code: number, error: string) => void): void {
    if (!this.ready) { exit(-1, '原生运行时未就绪'); return; }
    this.shell?.close();
    this.shell = new NativeProcess(this.root + '/bin/bash', ['-lc', command], cwd, this.env, output, exit);
  }
  stopShell(): void { this.shell?.close(); this.shell = undefined; }
  startTerminal(cwd: string, output: (text: string) => void, exit: (code: number, error: string) => void): void {
    if (!this.ready) { exit(-1, '原生运行时未就绪'); return; }
    this.terminal?.close();
    this.terminal = new NativeProcess(this.root + '/bin/node', [this.root + '/engine/harmony/terminal-host.cjs', cwd],
      cwd, this.env, output, exit);
  }
  terminalWrite(data: string): Promise<void> {
    if (!this.terminal) { return Promise.reject(new Error('终端未启动')); }
    const line = JSON.stringify({ type: 'input', data: data }).replace(/[\u007f-\uffff]/g,
      (ch: string) => '\\u' + ch.charCodeAt(0).toString(16).padStart(4, '0')) + '\n';
    return this.terminal.write(line);
  }
  stopTerminal(): void { this.terminal?.close(); this.terminal = undefined; }
  // 官方引擎只提供 shutdown：先请求退出，1.5 秒内没有结束就强制回收进程。
  stopEngine(): void {
    const rpc = this.rpc; const process = this.process;
    this.rpc = undefined; this.process = undefined; this.owned.clear();
    if (!rpc) { process?.close(); return; }
    rpc.shutdown();
    setTimeout(() => { process?.close(); }, 1500);
  }
}

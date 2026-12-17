import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';

interface ProfileManifest {
  dependencies?: Record<string, string>;
  dsh?: ProfileDsh;
}
interface ProfileDsh {
  profile?: ProfileBundles;
}
interface ProfileBundles {
  bundles?: string[];
}
interface QuarantineRecord {
  time: string;
  reason: string;
  // 实际移进隔离目录的包名。
  bundles: string[];
  // 隔离前的完整 bundle 列表：恢复时按它还原，目录缺失/移动失败的包也不会丢配置。
  originalBundles: string[];
  dir: string;
  // 隔离时没能移动的包及原因；恢复后仍要提示用户。
  failed: string[];
  // 是否已经由壳层自动尝试恢复过（每个安装只尝试一次）。
  autoRestored?: boolean;
  // 若隔离时清理了 cordis.patch.yml，记录隔离目录内的备份路径。
  patchBackup?: string;
}
interface QuarantineState {
  version: number;
  records: QuarantineRecord[];
}
interface QuarantineResult {
  moved: string[];
  patchQuarantined: boolean;
  error: string;
}
interface MovedEntry {
  from: string;
  to: string;
}

const BUILTIN_PATCH_MARKERS: string[] = [
  '@deepseek-ai/dsh-harmony-compat',
  '@local/dsh-harmony-terminal',
  '@local/dsh-harmony-browser',
  '@deepseek-ai/dsh-base',
  '@deepseek-ai/dsh-web-app',
  '@deepseek-ai/dsh-experimental-auto-review',
  'ui-sidebar-terminal'
];

// 用户插件的守门人。
//
// 用户插件装在 `filesDir/harness-home/profiles/web`（profile 层），这个目录跨升级保留，
// 所以插件能跟着升级走；代价是插件一旦和新引擎不兼容，`dsh web` 会整体起不来，
// 而清运行时目录没用。这里做三件事：
//   1. 启动前记一笔“正在启动”，起来后清掉；下次启动看到这笔就说明上次没起来，
//      先按安全模式（只留内置 bundle）启动，保证用户还能进界面处理；
//   2. 隔离：把第三方 bundle 目录移到 plugin-quarantine/<时间>/，并把 profile
//      的 bundle 列表与 cordis.patch.yml 改回内置集合，可一键恢复；
//   3. 体检：缺失目录、坏 package.json、patch 文件不存在、`.node` 不是 AArch64，
//      都在进引擎前就能报出来。
export class PluginGuard {
  private context: common.UIAbilityContext;
  constructor(context: common.UIAbilityContext) { this.context = context; }

  private get home(): string { return this.context.filesDir + '/harness-home'; }
  private get profile(): string { return this.home + '/profiles/web'; }
  private get patchPath(): string { return this.profile + '/cordis.patch.yml'; }
  private get marker(): string { return this.home + '/.boot-in-progress'; }
  private get quarantineState(): string { return this.home + '/plugin-quarantine.json'; }
  private get quarantineRoot(): string { return this.home + '/plugin-quarantine'; }
  // 自动恢复只尝试一次：写一个跨启动保留的标记，避免坏插件导致「隔离→自动恢复→
  // 再崩→再隔离」的循环。用户仍可在界面上手动恢复。
  private get autoRestoreMarker(): string { return this.home + '/.auto-restore-attempted'; }

  private builtin(): string[] { return ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app']; }

  private isValidPackageName(name: string): boolean {
    if (name.length === 0 || name.length > 214) { return false; }
    if (name.startsWith('/') || name.indexOf('\\') >= 0 || /[\x00-\x1f\s]/.test(name)) { return false; }
    const parts = name.split('/');
    if (name.startsWith('@')) {
      if (parts.length !== 2) { return false; }
      const scope = parts[0].slice(1);
      const pkg = parts[1];
      if (scope.length === 0 || pkg.length === 0) { return false; }
      if (scope === '.' || scope === '..' || pkg === '.' || pkg === '..') { return false; }
      return /^[A-Za-z0-9._-]+$/.test(scope) && /^[A-Za-z0-9._-]+$/.test(pkg);
    }
    if (parts.length !== 1) { return false; }
    if (name === '.' || name === '..') { return false; }
    return /^[A-Za-z0-9._-]+$/.test(name);
  }

  private isSafeQuarantineDir(dir: string): boolean {
    const prefix = this.quarantineRoot + '/';
    if (dir.indexOf(prefix) !== 0) { return false; }
    const rest = dir.slice(prefix.length);
    if (rest.length === 0 || rest.indexOf('/') >= 0 || rest.indexOf('\\') >= 0 || rest === '.' || rest === '..') {
      return false;
    }
    return true;
  }

  private isSafeRelativePath(rel: string): boolean {
    if (rel.length === 0 || rel.startsWith('/') || rel.indexOf('\\') >= 0 || /[\x00-\x1f]/.test(rel)) {
      return false;
    }
    const parts = rel.split('/');
    for (const part of parts) {
      if (part === '..' || part === '') { return false; }
    }
    return true;
  }

  private writeFileAtomic(path: string, content: string): void {
    const temporary = path + '.tmp';
    const file = fs.openSync(temporary, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      try {
        fs.writeSync(file.fd, content);
      } finally {
        fs.closeSync(file);
      }
      fs.renameSync(temporary, path);
    } catch (error) {
      try { if (fs.accessSync(temporary)) { fs.unlinkSync(temporary); } } catch (_ignored) { /* ignore */ }
      throw error as Error;
    }
  }

  private readJson(path: string): Record<string, Object> | undefined {
    try {
      if (!fs.accessSync(path)) { return undefined; }
      return JSON.parse(fs.readTextSync(path)) as Record<string, Object>;
    } catch (error) { return undefined; }
  }

  private bundles(): string[] {
    const manifest = this.readJson(this.profile + '/package.json') as ProfileManifest | undefined;
    return manifest?.dsh?.profile?.bundles ?? [];
  }

  private writeBundles(names: string[]): void {
    const path = this.profile + '/package.json';
    const manifest = this.readJson(path) as ProfileManifest | undefined;
    if (!manifest) { throw new Error('profile 的 package.json 缺失或无法解析'); }
    if (!manifest.dsh) { manifest.dsh = {}; }
    if (!manifest.dsh.profile) { manifest.dsh.profile = {}; }
    manifest.dsh.profile.bundles = names;
    this.writeFileAtomic(path, JSON.stringify(manifest, null, 2) + '\n');
  }

  // 回滚用：尽力把配置写回原值，失败也不覆盖原始错误。
  private restoreBundlesQuietly(names: string[]): void {
    try { this.writeBundles(names); } catch (error) { /* 保留原始错误 */ }
  }

  private thirdPartyBundles(): string[] {
    const builtin = this.builtin();
    return this.bundles().filter((name: string) => builtin.indexOf(name) < 0);
  }

  private isBuiltinPatchBlock(block: string): boolean {
    for (const marker of BUILTIN_PATCH_MARKERS) {
      if (block.indexOf(marker) >= 0) { return true; }
    }
    return false;
  }

  // 过滤 cordis.patch.yml 中的第三方条目，保留注释与内置条目。
  // 返回 undefined 表示文件不存在或不包含第三方条目。
  private filterThirdPartyPatch(original: string): string | undefined {
    const lines = original.split('\n');
    const kept: string[] = [];
    let removedAny = false;
    let index = 0;
    while (index < lines.length) {
      const line = lines[index];
      const trimmed = line.trim();
      if (trimmed === '' || trimmed.startsWith('#') || trimmed === '[]') {
        kept.push(line);
        index++;
        continue;
      }
      if (line.startsWith('-')) {
        const blockLines: string[] = [line];
        index++;
        while (index < lines.length) {
          const next = lines[index];
          const nextTrim = next.trim();
          if (next.startsWith('-') || (nextTrim.startsWith('#') && !next.startsWith(' '))) { break; }
          blockLines.push(next);
          index++;
        }
        const block = blockLines.join('\n');
        if (this.isBuiltinPatchBlock(block)) {
          for (const item of blockLines) { kept.push(item); }
        } else {
          removedAny = true;
        }
        continue;
      }
      kept.push(line);
      index++;
    }
    if (!removedAny) { return undefined; }
    let out = kept.join('\n').trim();
    if (out.length === 0) { return '[]\n'; }
    return out + '\n';
  }

  /** 记录「开始启动」；成功拿到 URL 后必须调用 markBootSucceeded。 */
  markBootStarted(): void {
    try {
      const file = fs.openSync(this.marker, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try { fs.writeSync(file.fd, Date.now().toString()); } finally { fs.closeSync(file); }
    } catch (error) { /* 标记失败不影响启动 */ }
  }

  markBootSucceeded(): void {
    try { if (fs.accessSync(this.marker)) { fs.unlinkSync(this.marker); } } catch (error) { /* 忽略 */ }
  }

  /** 上次启动是否没走完（有标记说明上次引擎没起来）。 */
  lastBootFailed(): boolean {
    try { return fs.accessSync(this.marker); } catch (error) { return false; }
  }

  private quarantineSegment(name: string): string {
    return name.replace(/\//g, '+');
  }

  // 读取隔离记录；兼容旧版单条记录（顶层直接是 {dir,bundles,...}）。
  // 解析失败按「没有记录」处理，但调用方不能因此删除磁盘上的隔离目录。
  private readQuarantineRecords(): QuarantineRecord[] {
    const state = this.readJson(this.quarantineState);
    if (!state) { return []; }
    const records: QuarantineRecord[] = [];
    const list = state['records'];
    if (Array.isArray(list)) {
      for (const entry of list as QuarantineRecord[]) {
        if (!entry || typeof entry.dir !== 'string') { continue; }
        const bundles = Array.isArray(entry.bundles) ? entry.bundles : [];
        const original = Array.isArray(entry.originalBundles) ? entry.originalBundles : [];
        const failed = Array.isArray(entry.failed) ? entry.failed : [];
        records.push({
          time: typeof entry.time === 'string' ? entry.time : '',
          reason: typeof entry.reason === 'string' ? entry.reason : '',
          bundles: bundles,
          originalBundles: original,
          dir: entry.dir,
          failed: failed,
          autoRestored: entry.autoRestored === true,
          patchBackup: typeof entry.patchBackup === 'string' ? entry.patchBackup : undefined
        });
      }
      return records;
    }
    const legacyDir = state['dir'];
    if (typeof legacyDir !== 'string' || legacyDir === '') { return []; }
    const legacyNames = Array.isArray(state['bundles']) ? state['bundles'] as string[] : [];
    // 旧记录没有保存原配置：只能按「内置 + 已隔离包」推断。
    records.push({
      time: typeof state['time'] === 'string' ? state['time'] as string : '',
      reason: typeof state['reason'] === 'string' ? state['reason'] as string : '',
      bundles: legacyNames,
      originalBundles: this.builtin().concat(legacyNames),
      dir: legacyDir,
      failed: []
    });
    return records;
  }

  private writeQuarantineRecords(records: QuarantineRecord[]): void {
    const state: QuarantineState = { version: 2, records: records };
    this.writeFileAtomic(this.quarantineState, JSON.stringify(state, null, 2) + '\n');
  }

  /** 安全模式：把第三方 bundle 全部隔离并清理 cordis.patch.yml 中的第三方项，只留内置集合。返回被隔离的包名与失败原因。 */
  quarantine(reason: string): QuarantineResult {
    const original = this.bundles();
    const names = original.filter((name: string) => this.builtin().indexOf(name) < 0);
    let originalPatch: string | undefined = undefined;
    let cleanedPatch: string | undefined = undefined;
    try {
      if (fs.accessSync(this.patchPath)) {
        const text = fs.readTextSync(this.patchPath);
        const filtered = this.filterThirdPartyPatch(text);
        if (filtered !== undefined) {
          originalPatch = text;
          cleanedPatch = filtered;
        }
      }
    } catch (_error) { /* 读不到 patch 时只处理 bundles */ }
    if (names.length === 0 && cleanedPatch === undefined) { return { moved: [], patchQuarantined: false, error: '' }; }
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    const target = this.quarantineRoot + '/' + stamp;
    try {
      this.ensureDir(target);
    } catch (error) {
      return { moved: [], patchQuarantined: false, error: '无法创建隔离目录：' + (error as Error).message };
    }
    const moved: string[] = [];
    const failed: string[] = [];
    for (const name of names) {
      if (!this.isValidPackageName(name)) {
        failed.push(name + '：非法包名');
        continue;
      }
      const from = this.home + '/profiles/web/node_modules/' + name;
      if (!fs.accessSync(from)) {
        failed.push(name + '：包目录不存在');
        continue;
      }
      try {
        fs.renameSync(from, target + '/' + this.quarantineSegment(name));
        moved.push(name);
      } catch (error) {
        failed.push(name + '：移动失败（' + (error as Error).message + '）');
      }
    }
    if (moved.length === 0 && cleanedPatch === undefined) {
      // 一个都没移动成功且没有第三方 patch：配置保持原样，否则包还在、profile 里却没了。
      try { this.removeTree(target); } catch (error) { /* 空目录清理失败无影响 */ }
      return { moved: [], patchQuarantined: false, error: failed.join('；') };
    }
    // 没隔离成功的包继续留在配置里：它们可能仍能启动，不能顺手丢配置。
    const kept = names.filter((name: string) => moved.indexOf(name) < 0);
    const next = this.builtin().concat(kept);
    let patchBackup: string | undefined = undefined;
    try {
      if (originalPatch !== undefined && cleanedPatch !== undefined) {
        patchBackup = target + '/cordis.patch.yml.bak';
        this.writeFileAtomic(patchBackup, originalPatch);
        this.writeFileAtomic(this.patchPath, cleanedPatch);
      }
      if (moved.length > 0) {
        this.writeBundles(next);
      }
      const record: QuarantineRecord = {
        time: stamp, reason: reason, bundles: moved, originalBundles: original,
        dir: target, failed: failed, patchBackup: patchBackup
      };
      this.writeQuarantineRecords(this.readQuarantineRecords().concat([record]));
    } catch (error) {
      // 配置或隔离记录没写成功：把配置、patch 和已移动的包都回滚，保证三者一致。
      if (moved.length > 0) { this.restoreBundlesQuietly(original); }
      if (originalPatch !== undefined) {
        try { this.writeFileAtomic(this.patchPath, originalPatch); } catch (_rollbackError) { /* 尽力而为 */ }
      }
      if (patchBackup !== undefined) {
        try { if (fs.accessSync(patchBackup)) { fs.unlinkSync(patchBackup); } } catch (_rollbackError) { /* 尽力而为 */ }
      }
      for (const name of moved) {
        try {
          fs.renameSync(target + '/' + this.quarantineSegment(name),
            this.home + '/profiles/web/node_modules/' + name);
        } catch (rollbackError) { /* 尽力而为 */ }
      }
      return { moved: [], patchQuarantined: false, error: '隔离状态写入失败，已回滚：' + (error as Error).message };
    }
    return { moved: moved, patchQuarantined: patchBackup !== undefined, error: failed.join('；') };
  }

  /**
   * 有隔离记录时恢复：把所有隔离记录里的包移回 profile，合并还原隔离前的完整
   * bundle 列表与 cordis.patch.yml 备份。任何一步失败都保留记录、返回错误，用户可以重试。
   */
  restoreLastQuarantine(): string {
    const records = this.readQuarantineRecords();
    if (records.length === 0) { return '没有可恢复的隔离记录'; }
    // 阶段 1：只读预检。集中校验所有隔离目录、patch 备份路径、包名、源/目标存在性及跨记录同名包冲突；
    // 有任何错误立即返回且不触碰磁盘。
    const failed: string[] = [];
    const planned: Array<MovedEntry> = [];
    const seenNames: Set<string> = new Set<string>();
    for (const record of records) {
      if (!this.isSafeQuarantineDir(record.dir)) {
        failed.push('非法隔离目录：' + record.dir);
        continue;
      }
      if (record.patchBackup !== undefined) {
        if (record.patchBackup !== record.dir + '/cordis.patch.yml.bak') {
          failed.push('非法 patch 备份路径：' + record.patchBackup);
          continue;
        }
        if (!fs.accessSync(record.patchBackup)) {
          failed.push('patch 备份文件缺失：' + record.patchBackup);
          continue;
        }
      }
      for (const name of record.bundles) {
        if (!this.isValidPackageName(name)) {
          failed.push(name + '：非法包名');
          continue;
        }
        if (seenNames.has(name)) {
          failed.push(name + '：多条隔离记录存在同名包冲突');
          continue;
        }
        seenNames.add(name);
        const from = record.dir + '/' + this.quarantineSegment(name);
        const to = this.home + '/profiles/web/node_modules/' + name;
        if (!fs.accessSync(from)) {
          failed.push(name + '：隔离目录里找不到（' + from + '）');
          continue;
        }
        if (fs.accessSync(to)) {
          failed.push(name + '：目标目录已存在（' + to + '）');
          continue;
        }
        planned.push({ from: from, to: to });
      }
    }
    if (failed.length > 0) {
      return '恢复未完成，隔离记录已保留（可重试）：' + failed.join('；');
    }

    // 阶段 2：搬移阶段。记录已搬移项，任一 renameSync 失败则逆序迁回隔离目录后再返回失败。
    const movedBack: Array<MovedEntry> = [];
    const rollbackMoved = (): void => {
      for (let i = movedBack.length - 1; i >= 0; i--) {
        const moved = movedBack[i];
        try {
          if (fs.accessSync(moved.to) && !fs.accessSync(moved.from)) {
            fs.renameSync(moved.to, moved.from);
          }
        } catch (_rollbackError) { /* 尽力而为 */ }
      }
    };
    for (const entry of planned) {
      try {
        this.ensureDir(entry.to.slice(0, entry.to.lastIndexOf('/')));
        fs.renameSync(entry.from, entry.to);
        movedBack.push(entry);
      } catch (error) {
        rollbackMoved();
        return '恢复未完成，已回滚，隔离记录已保留（可重试）：' + (error as Error).message;
      }
    }

    // 合并多次隔离记录中的 originalBundles 与 bundles，避免丢失后续隔离的包。
    const merged: string[] = [];
    const addUnique = (list: string[]): void => {
      for (const item of list) {
        if (this.isValidPackageName(item) && merged.indexOf(item) < 0) { merged.push(item); }
      }
    };
    for (const record of records) { addUnique(record.originalBundles); }
    for (const record of records) { addUnique(record.bundles); }
    if (merged.length === 0) { addUnique(this.builtin()); }

    let patchBackupToRestore: string | undefined = undefined;
    for (const record of records) {
      if (record.patchBackup !== undefined && fs.accessSync(record.patchBackup)) {
        patchBackupToRestore = record.patchBackup;
        break;
      }
    }
    const previousBundles = this.bundles();
    let bundlesWritten = false;
    let previousPatch: string | undefined = undefined;
    try {
      if (merged.length > 0 && fs.accessSync(this.profile + '/package.json')) {
        this.writeBundles(merged);
        bundlesWritten = true;
      }
      if (patchBackupToRestore !== undefined) {
        if (fs.accessSync(this.patchPath)) { previousPatch = fs.readTextSync(this.patchPath); }
        const restoredPatch = fs.readTextSync(patchBackupToRestore);
        this.writeFileAtomic(this.patchPath, restoredPatch);
      }
    } catch (error) {
      if (previousPatch !== undefined) {
        try { this.writeFileAtomic(this.patchPath, previousPatch); } catch (_rollbackError) { /* 尽力而为 */ }
      }
      if (bundlesWritten) {
        this.restoreBundlesQuietly(previousBundles);
      }
      // 配置没写成：逆序把刚搬回来的包再放回隔离目录，让记录和磁盘保持一致。
      rollbackMoved();
      return '写入 profile 失败，已回滚：' + (error as Error).message;
    }
    try {
      fs.unlinkSync(this.quarantineState);
    } catch (error) {
      // 插件与配置都已恢复；记录删不掉只会让下次恢复提示失败，不阻塞启动。
      return '插件已恢复，但隔离记录删除失败：' + (error as Error).message;
    }
    // 清理 patch 备份文件及空隔离目录，避免占空间。
    for (const record of records) {
      if (record.patchBackup !== undefined) {
        try { if (fs.accessSync(record.patchBackup)) { fs.unlinkSync(record.patchBackup); } } catch (_error) { /* 忽略 */ }
      }
      if (this.isSafeQuarantineDir(record.dir)) {
        try { if (fs.listFileSync(record.dir).length === 0) { fs.rmdirSync(record.dir); } }
        catch (error) { /* 目录非空或已不存在 */ }
      }
    }
    return '';
  }

  hasQuarantine(): boolean {
    try { return fs.accessSync(this.quarantineState); } catch (error) { return false; }
  }

  /** 当前隔离记录里共有多少个包（用于界面提示）。 */
  quarantineCount(): number {
    let count = 0;
    for (const record of this.readQuarantineRecords()) {
      count += record.bundles.length > 0 ? record.bundles.length : (record.patchBackup ? 1 : 0);
    }
    return count;
  }

  /**
   * 是否可以把这次隔离自动恢复掉：
   * - 只处理「上次启动未完成」这种崩溃/看门狗导致的隔离；插件自身 import 失败的
   *   隔离不自动恢复，避免重新把引擎弄挂；
   * - 每次安装只自动尝试一次（`.auto-restore-attempted` 跨启动保留）。
   */
  canAutoRestore(): boolean {
    try { if (fs.accessSync(this.autoRestoreMarker)) { return false; } } catch (error) { /* 未尝试过 */ }
    const records = this.readQuarantineRecords();
    if (records.length === 0) { return false; }
    for (const record of records) {
      if (record.reason.indexOf('上次启动未完成') < 0) { return false; }
      if (record.autoRestored === true) { return false; }
    }
    return true;
  }

  markAutoRestoreAttempted(): void {
    try {
      const file = fs.openSync(this.autoRestoreMarker, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try { fs.writeSync(file.fd, Date.now().toString()); } finally { fs.closeSync(file); }
    } catch (error) { /* 标记失败最多多试一次 */ }
    const records = this.readQuarantineRecords();
    for (const record of records) { record.autoRestored = true; }
    try { this.writeQuarantineRecords(records); } catch (error) { /* 尽力而为 */ }
  }

  /**
   * 进引擎前的体检：第三方 bundle 的目录/清单/patch 是否存在，
   * 以及随包的 `.node` 是不是 AArch64（x86/glibc 预编译包一律报出来）。
   */
  inspect(): string[] {
    const problems: string[] = [];
    for (const name of this.thirdPartyBundles()) {
      if (!this.isValidPackageName(name)) {
        problems.push(name + '：非法包名');
        continue;
      }
      const dir = this.home + '/profiles/web/node_modules/' + name;
      if (!fs.accessSync(dir)) { problems.push(name + '：profile 里没有这个包目录'); continue; }
      const manifest = this.readJson(dir + '/package.json');
      if (!manifest) { problems.push(name + '：package.json 缺失或无法解析'); continue; }
      const patches = (manifest as Record<string, Object>)['dsh'];
      const bundle = patches ? (patches as Record<string, Object>)['bundle'] : undefined;
      const list: Object | undefined = bundle ? (bundle as Record<string, Object>)['patch'] : undefined;
      if (list !== undefined) {
        if (!Array.isArray(list)) {
          problems.push(name + '：dsh.bundle.patch 必须是数组');
        } else {
          for (const patch of list as Object[]) {
            const normalized = typeof patch === 'string' ? patch.replace(/^\.\//, '') : '';
            if (!this.isSafeRelativePath(normalized)) {
              problems.push(name + '：非法 patch 路径 ' + String(patch));
              continue;
            }
            if (!fs.accessSync(dir + '/' + normalized)) { problems.push(name + '：缺少 patch 文件 ' + String(patch)); }
          }
        }
      }
      this.inspectNative(dir, name, problems);
    }
    return problems;
  }

  private inspectNative(dir: string, name: string, problems: string[]): void {
    try {
      const dirStat = fs.lstatSync(dir);
      if (dirStat.isSymbolicLink() || !dirStat.isDirectory()) {
        // 目录符号链接仅跳过递归，避免循环或越界逃逸。
        return;
      }
      for (const entry of fs.listFileSync(dir)) {
        const path = dir + '/' + entry;
        const stat = fs.lstatSync(path);
        if (stat.isSymbolicLink()) {
          // 仅对 .node 文件路径严格拒绝符号链接；目录符号链接跳过递归，非 .node 普通文件符号链接（如 node_modules/.bin/*）不报错。
          if (entry.endsWith('.node')) {
            problems.push(name + '：' + entry + ' 是符号链接，拒绝加载');
          }
          continue;
        }
        if (stat.isDirectory()) {
          if (entry !== '.git') { this.inspectNative(path, name, problems); }
          continue;
        }
        if (!entry.endsWith('.node')) { continue; }
        if (!stat.isFile()) {
          problems.push(name + '：' + entry + ' 不是普通文件，拒绝加载');
          continue;
        }
        const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
        const head = new Uint8Array(20);
        let bytesRead = 0;
        try {
          bytesRead = fs.readSync(file.fd, head.buffer);
        } finally {
          fs.closeSync(file);
        }
        if (bytesRead < 20) {
          problems.push(name + '：' + entry + ' 文件头过短，不是有效的 ELF64 文件');
          continue;
        }
        if (head[0] !== 0x7f || head[1] !== 0x45 || head[2] !== 0x4c || head[3] !== 0x46) {
          problems.push(name + '：' + entry + ' 不是 ELF 文件');
          continue;
        }
        // EI_CLASS(4) = 2 (ELF64), EI_DATA(5) = 1 (小端序)
        if (head[4] !== 2 || head[5] !== 1) {
          problems.push(name + '：' + entry + ' 不是小端序 ELF64 文件');
          continue;
        }
        // e_machine 在偏移 18，小端 0xB7 = AArch64
        const machine = head[18] | (head[19] << 8);
        if (machine !== 0xb7) { problems.push(name + '：' + entry + ' 不是 arm64（e_machine=' + machine.toString(16) + '）'); }
      }
    } catch (error) {
      problems.push(name + '：原生模块体检失败（' + (error as Error).message + '）');
    }
  }

  /** profile 备份，保留最近 3 份。用于升级或大改动前留退路。 */
  backup(): void {
    try {
      const root = this.home + '/backups';
      this.ensureDir(root);
      const stamp = new Date().toISOString().replace(/[:.]/g, '-');
      this.copyTree(this.profile, root + '/web-' + stamp);
      const names = fs.listFileSync(root).filter((name: string) => name.indexOf('web-') === 0).sort();
      while (names.length > 3) {
        const oldest = names.shift() as string;
        this.removeTree(root + '/' + oldest);
      }
    } catch (error) { /* 备份失败不阻塞启动 */ }
  }

  private ensureDir(path: string): void {
    if (!fs.accessSync(path)) { fs.mkdirSync(path, true); }
  }

  private copyTree(from: string, to: string): void {
    this.ensureDir(to);
    for (const name of fs.listFileSync(from)) {
      const src = from + '/' + name;
      const dst = to + '/' + name;
      if (fs.lstatSync(src).isDirectory()) { this.copyTree(src, dst); continue; }
      fs.copyFileSync(src, dst);
    }
  }

  private removeTree(path: string): void {
    if (!fs.accessSync(path)) { return; }
    if (!fs.lstatSync(path).isDirectory()) { fs.unlinkSync(path); return; }
    for (const name of fs.listFileSync(path)) { this.removeTree(path + '/' + name); }
    fs.rmdirSync(path);
  }
}

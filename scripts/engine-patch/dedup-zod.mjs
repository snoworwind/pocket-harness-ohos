#!/usr/bin/env node
// 将随包引擎中 @deepseek-ai/*/node_modules/zod 的完全相同副本合并为共享目录 + 相对符号链接。
//
//   node scripts/engine-patch/dedup-zod.mjs <engine-root-dir>
//
// 仅合并字节完全一致的嵌套 zod 副本，绝不触碰根目录 node_modules/zod（例如 4.6.7），
// 也不改变任意依赖的模块解析入口。在 Linux/WSL 打包树中使用相对符号链接，由
// archive_extract.cpp 的 SafeSymlinkTarget 在设备端落盘为 .IEC_SYMLINK。
import { createHash } from 'node:crypto';
import { cpSync, lstatSync, mkdirSync, readdirSync, readFileSync, readlinkSync, rmSync, symlinkSync } from 'node:fs';
import { dirname, join, posix, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

function walkFiles(rootDir, rel = '', out = []) {
  const dir = rel ? join(rootDir, rel) : rootDir;
  const entries = readdirSync(dir, { withFileTypes: true }).sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  for (const entry of entries) {
    const nextRel = rel ? `${rel}/${entry.name}` : entry.name;
    const full = join(dir, entry.name);
    if (entry.isSymbolicLink()) {
      throw new Error(`dedup-zod: unexpected symlink inside nested zod: ${full}`);
    }
    if (entry.isDirectory()) {
      walkFiles(rootDir, nextRel, out);
    } else if (entry.isFile()) {
      const digest = createHash('sha256').update(readFileSync(full)).digest('hex');
      out.push(`${nextRel}\0${digest}`);
    } else {
      throw new Error(`dedup-zod: unexpected entry type: ${full}`);
    }
  }
  return out;
}

export function dedupNestedZod(engineRoot) {
  const scopeDir = join(engineRoot, 'node_modules', '@deepseek-ai');
  const sharedBase = join(engineRoot, 'shared');
  const groups = new Map();

  for (const entry of readdirSync(scopeDir, { withFileTypes: true })) {
    if (!entry.isDirectory()) continue;
    const zodDir = join(scopeDir, entry.name, 'node_modules', 'zod');
    let st;
    try {
      st = lstatSync(zodDir);
    } catch {
      continue;
    }
    if (st.isSymbolicLink()) continue;
    if (!st.isDirectory()) continue;

    const pkgJsonPath = join(zodDir, 'package.json');
    const pkg = JSON.parse(readFileSync(pkgJsonPath, 'utf8'));
    if (typeof pkg.version !== 'string' || !pkg.version) {
      throw new Error(`dedup-zod: missing version in ${pkgJsonPath}`);
    }
    const treeHash = createHash('sha256').update(walkFiles(zodDir).join('\n')).digest('hex');
    const key = `${pkg.version}:${treeHash}`;
    let list = groups.get(key);
    if (!list) {
      list = { version: pkg.version, dirs: [] };
      groups.set(key, list);
    }
    list.dirs.push(zodDir);
  }

  let linkedCount = 0;
  for (const { version, dirs } of groups.values()) {
    if (dirs.length < 2) continue;
    const sharedDir = join(sharedBase, `zod-${version}`);
    let sharedExists = false;
    try {
      sharedExists = lstatSync(sharedDir).isDirectory();
    } catch {
      sharedExists = false;
    }
    if (!sharedExists) {
      mkdirSync(sharedBase, { recursive: true });
      cpSync(dirs[0], sharedDir, { recursive: true });
    }
    for (const dir of dirs) {
      const parentPosix = dirname(dir).replace(/\\/g, '/');
      const sharedPosix = sharedDir.replace(/\\/g, '/');
      const relTarget = posix.relative(parentPosix, sharedPosix);
      rmSync(dir, { recursive: true, force: true });
      symlinkSync(relTarget, dir, 'dir');
      linkedCount++;
    }
  }
  return { linkedCount, groupCount: groups.size };
}

if (process.argv[1] !== undefined && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const target = process.argv[2];
  if (!target) {
    console.error('usage: node scripts/engine-patch/dedup-zod.mjs <engine-root-dir>');
    process.exit(2);
  }
  const res = dedupNestedZod(resolve(target));
  console.log(`dedup-zod: linked ${res.linkedCount} nested zod copies across ${res.groupCount} group(s)`);
}

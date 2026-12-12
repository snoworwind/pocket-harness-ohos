#!/usr/bin/env node
// 校验 scripts/engine-ship-files.txt 与引擎依赖树是否一致。
//
// 清单是静态快照：依赖树升级（例如 dsh rc.5 把 pi-ai 从 1.5.2 换到 1.7.0）后，
// 如果不重新生成清单，新文件不会进归档。打包本身不会报错，问题只在设备上加载
// 到那个包时炸成 ERR_MODULE_NOT_FOUND。
//
// 判定规则：**只检查清单里已经出现的包**。整包缺席是「不随包分发」的决定
// （可选依赖里的其它平台二进制），不是缺文件；已出现的包内部少文件才是漏包。
// 跳过规则必须与 ship-from-dump.mjs 保持一致。
//
// 用法：node check-ship-list.mjs <node_modules> <ship-list>
import { readFileSync, readdirSync, statSync, existsSync } from 'node:fs';
import { join } from 'node:path';

const [nodeModules, listPath] = process.argv.slice(2);
if (!nodeModules || !listPath) {
  console.error('usage: check-ship-list.mjs <node_modules> <ship-list>');
  process.exit(2);
}

const SKIP_FILE = /\.(d\.ts|d\.mts|d\.cts|map|ts|cts|mts|md|pdb)$/;
const SKIP_DIR = /(^|\/)prebuilds(\/|$)/;
const SKIP_BINARY = /\.(node|so|so(?:\.\d+)+|dylib|dll|exe|a)$/;

const listed = readFileSync(listPath, 'utf8').split('\n').map(line => line.replace(/\r$/, '')).filter(Boolean);
const byPackage = new Map();
for (const entry of listed) {
  const parts = entry.split('/');
  const name = parts[0].startsWith('@') ? parts.slice(0, 2).join('/') : parts[0];
  if (!byPackage.has(name)) byPackage.set(name, new Set());
  byPackage.get(name).add(entry);
}

function walk(dir, pkg, prefix, out) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const path = join(dir, entry.name);
    const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
    if (entry.isDirectory()) {
      if (SKIP_DIR.test(rel)) continue;
      walk(path, pkg, rel, out);
      continue;
    }
    if (entry.name !== 'package.json') {
      const officeSkill = pkg === '@deepseek-ai/dsh-skill-office'
        && rel.startsWith('assets/') && entry.name === 'SKILL.md';
      if (!officeSkill && SKIP_FILE.test(entry.name)) continue;
      if (SKIP_BINARY.test(entry.name)) continue;
      try { if (!statSync(path).isFile()) continue; } catch { continue; }
    }
    out.add(`${pkg}/${rel}`);
  }
  return out;
}

const missing = [];
const extra = [];
for (const [name, entries] of [...byPackage].sort()) {
  const dir = join(nodeModules, name);
  if (!existsSync(dir)) {
    // 整包不在树里：交给 tar 报错（清单里有但打不到）。
    extra.push(`${name}/ (package directory missing)`);
    continue;
  }
  const present = walk(dir, name, '', new Set());
  for (const file of present) if (!entries.has(file)) missing.push(file);
  for (const file of entries) if (!present.has(file)) extra.push(file);
}

console.log(`ship list check: ${byPackage.size} packages, ${listed.length} files, ${missing.length} missing, ${extra.length} stale`);
if (missing.length > 0) {
  for (const line of missing.slice(0, 40)) console.error(`  未列入清单：${line}`);
  if (missing.length > 40) console.error(`  ... 另外 ${missing.length - 40} 个`);
}
if (extra.length > 0) {
  for (const line of extra.slice(0, 20)) console.error(`  清单里有但树里没有：${line}`);
  if (extra.length > 20) console.error(`  ... 另外 ${extra.length - 20} 个`);
}
if (missing.length > 0 || extra.length > 0) {
  console.error('引擎文件清单与依赖树不一致：重新生成 scripts/engine-ship-files.txt（见 scripts/engine-prune/README.md）后重打包。');
  process.exit(1);
}

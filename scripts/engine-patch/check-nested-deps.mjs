#!/usr/bin/env node
// 检查随包引擎 @deepseek-ai/*/node_modules/ 下是否存在嵌套依赖副本并报告版本。
//
//   node scripts/engine-patch/check-nested-deps.mjs <engine-root-dir>
//
// 只读报告，不修改文件也不生成符号链接。用于在 DSH 升级后及时发现重新出现的
// 嵌套重复依赖（例如历史上曾出现的 67 份嵌套 zod）。
import { lstatSync, readdirSync, readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

function readVersion(pkgDir) {
  try {
    const pkg = JSON.parse(readFileSync(join(pkgDir, 'package.json'), 'utf8'));
    return typeof pkg.version === 'string' && pkg.version ? pkg.version : 'unknown';
  } catch {
    return 'unknown';
  }
}

export function scanNestedDeps(engineRoot) {
  const scopeDir = join(engineRoot, 'node_modules', '@deepseek-ai');
  const byPkg = new Map();

  let scopeEntries = [];
  try {
    scopeEntries = readdirSync(scopeDir, { withFileTypes: true });
  } catch {
    return { totalCopies: 0, packages: [] };
  }

  for (const owner of scopeEntries) {
    if (!owner.isDirectory()) continue;
    const nestedNm = join(scopeDir, owner.name, 'node_modules');
    let nmEntries;
    try {
      nmEntries = readdirSync(nestedNm, { withFileTypes: true });
    } catch {
      continue;
    }

    for (const entry of nmEntries) {
      if (entry.name.startsWith('.')) continue;
      if (entry.name.startsWith('@') && entry.isDirectory()) {
        const subDir = join(nestedNm, entry.name);
        for (const sub of readdirSync(subDir, { withFileTypes: true })) {
          const pkgDir = join(subDir, sub.name);
          let st;
          try {
            st = lstatSync(pkgDir);
          } catch {
            continue;
          }
          if (!st.isDirectory() && !st.isSymbolicLink()) continue;
          const pkgName = `${entry.name}/${sub.name}`;
          const version = readVersion(pkgDir);
          record(byPkg, pkgName, version, `@deepseek-ai/${owner.name}`);
        }
        continue;
      }

      const pkgDir = join(nestedNm, entry.name);
      let st;
      try {
        st = lstatSync(pkgDir);
      } catch {
        continue;
      }
      if (!st.isDirectory() && !st.isSymbolicLink()) continue;
      const version = readVersion(pkgDir);
      record(byPkg, entry.name, version, `@deepseek-ai/${owner.name}`);
    }
  }

  const packages = [...byPkg.entries()]
    .map(([name, versions]) => ({
      name,
      versions: [...versions.entries()]
        .map(([version, owners]) => ({ version, count: owners.length, owners: owners.sort() }))
        .sort((a, b) => (a.version < b.version ? -1 : a.version > b.version ? 1 : 0)),
      total: [...versions.values()].reduce((sum, list) => sum + list.length, 0),
    }))
    .sort((a, b) => b.total - a.total || (a.name < b.name ? -1 : 1));

  const totalCopies = packages.reduce((sum, p) => sum + p.total, 0);
  return { totalCopies, packages };
}

function record(byPkg, pkgName, version, owner) {
  let versions = byPkg.get(pkgName);
  if (!versions) {
    versions = new Map();
    byPkg.set(pkgName, versions);
  }
  let owners = versions.get(version);
  if (!owners) {
    owners = [];
    versions.set(version, owners);
  }
  owners.push(owner);
}

if (process.argv[1] !== undefined && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const target = process.argv[2];
  if (!target) {
    console.error('usage: node scripts/engine-patch/check-nested-deps.mjs <engine-root-dir>');
    process.exit(2);
  }
  const res = scanNestedDeps(resolve(target));
  if (res.totalCopies === 0) {
    console.log('check-nested-deps: 0 nested copies under @deepseek-ai/*');
  } else {
    const details = res.packages
      .map((p) => `${p.name}(${p.versions.map((v) => `${v.version}x${v.count}`).join(', ')})`)
      .join('; ');
    console.log(`check-nested-deps: ${res.totalCopies} nested copy(s) across ${res.packages.length} package(s): ${details}`);
  }
}

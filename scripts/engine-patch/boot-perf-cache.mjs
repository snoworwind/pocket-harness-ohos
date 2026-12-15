#!/usr/bin/env node
// 为随包引擎的 @deepseek-ai/dsh-app-boot 与 @deepseek-ai/dsh-client-modules
// 增加只读安装树缓存与路径规范化记忆化，减少冷启动时的重复 realpathSync / stat / package.json 读取。
//
//   node scripts/engine-patch/boot-perf-cache.mjs <engine-root-dir>
import { readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const BOOT_MARKER = '/* pocket-harness-ohos: dsh-app-boot perf cache v1 */';
const CLIENT_MARKER = '/* pocket-harness-ohos: dsh-client-modules nearestPackage cache v1 */';

const BOOT_EPILOGUE = `
${BOOT_MARKER}
const __phOrigCanonicalPath = canonicalPath;
const __phOrigCollectInstallationScopePackages = collectInstallationScopePackages;
const __phCanonicalCache = new Map();
let __phImmutablePrefix = null;

function __phSetImmutablePrefix(installAnchor) {
  if (__phImmutablePrefix !== null) return;
  try {
    const marker = sep + "node_modules" + sep;
    const idx = installAnchor.lastIndexOf(marker);
    if (idx >= 0) {
      const root = installAnchor.slice(0, idx + marker.length);
      __phImmutablePrefix = __phOrigCanonicalPath(root.slice(0, -1)) + sep;
    }
  } catch {}
}

canonicalPath = function canonicalPathCached(path) {
  if (__phImmutablePrefix !== null && typeof path === "string" && path.startsWith(__phImmutablePrefix)) {
    const hit = __phCanonicalCache.get(path);
    if (hit !== undefined) return hit;
    const resolved = __phOrigCanonicalPath(path);
    __phCanonicalCache.set(path, resolved);
    return resolved;
  }
  return __phOrigCanonicalPath(path);
};

collectInstallationScopePackages = function collectInstallationScopePackagesCached(installAnchor, skippedBundles) {
  __phSetImmutablePrefix(installAnchor);
  const skippedKey = Array.from(skippedBundles ?? []).sort().join(",");
  const runtimeKey = (typeof process !== "undefined" && process.env && process.env.IEC_SYSROOT) ? process.env.IEC_SYSROOT : "";
  let cachePath = null;
  let appVersion = "";
  try {
    appVersion = JSON.parse(readFileSync(installAnchor, "utf8")).version ?? "";
    const marker = sep + "node_modules" + sep;
    const idx = installAnchor.lastIndexOf(marker);
    if (idx > 0) cachePath = join(installAnchor.slice(0, idx), ".dsh-install-scope-cache.json");
  } catch {}
  if (cachePath !== null) {
    try {
      const cached = JSON.parse(readFileSync(cachePath, "utf8"));
      if (cached && cached.v === 2 && cached.installAnchor === installAnchor &&
          cached.appVersion === appVersion && cached.skipped === skippedKey &&
          cached.runtimeKey === runtimeKey &&
          Array.isArray(cached.packageNames) && Array.isArray(cached.packageDirs) &&
          Array.isArray(cached.declarers) && Array.isArray(cached.versions)) {
        return {
          packageNames: new Set(cached.packageNames),
          packageDirs: new Map(cached.packageDirs),
          declarers: new Map(cached.declarers),
          versions: new Map(cached.versions)
        };
      }
    } catch {}
  }
  const result = __phOrigCollectInstallationScopePackages(installAnchor, skippedBundles);
  if (cachePath !== null) {
    const tmpPath = cachePath + "." + String(process.pid) + "." + Math.random().toString(36).slice(2) + ".tmp";
    try {
      writeFileSync(tmpPath, JSON.stringify({
        v: 2,
        installAnchor,
        appVersion,
        runtimeKey,
        skipped: skippedKey,
        packageNames: Array.from(result.packageNames),
        packageDirs: Array.from(result.packageDirs.entries()),
        declarers: Array.from(result.declarers.entries()),
        versions: Array.from(result.versions.entries())
      }));
      renameSync(tmpPath, cachePath);
    } catch {
      try { unlinkSync(tmpPath); } catch {}
    }
  }
  return result;
};
`;

const CLIENT_EPILOGUE = `
${CLIENT_MARKER}
const __phOrigNearestPackage = ClientModuleRegistry.prototype.nearestPackage;
const __phNearestPkgCache = new Map();
ClientModuleRegistry.prototype.nearestPackage = function nearestPackageCached(moduleUrl, expectedPackageName) {
  if (typeof moduleUrl === "string" && moduleUrl.startsWith("file:")) {
    let dirKey;
    try {
      dirKey = dirname(fileURLToPath(moduleUrl)) + "\\0" + (expectedPackageName ?? "");
    } catch {
      dirKey = null;
    }
    if (dirKey !== null && !dirKey.includes("/profiles/") && !dirKey.includes("\\\\profiles\\\\")) {
      if (__phNearestPkgCache.has(dirKey)) return __phNearestPkgCache.get(dirKey);
      const res = __phOrigNearestPackage.call(this, moduleUrl, expectedPackageName);
      __phNearestPkgCache.set(dirKey, res);
      return res;
    }
  }
  return __phOrigNearestPackage.call(this, moduleUrl, expectedPackageName);
};
`;

export function applyBootPerfPatch(source) {
  if (source.includes(BOOT_MARKER)) return { source, changed: false };
  for (const fn of ['canonicalPath', 'collectInstallationScopePackages']) {
    if (!new RegExp(`\\bfunction\\s+${fn}\\s*\\(`).test(source)) {
      throw new Error(`boot-perf-cache: ${fn}() not found in dsh-app-boot`);
    }
  }
  if (!/\bexport\s*\{/.test(source)) {
    throw new Error('boot-perf-cache: export block not found in dsh-app-boot');
  }
  if (!/\bwriteFileSync\b/.test(source) || !/\breadFileSync\b/.test(source)) {
    throw new Error('boot-perf-cache: fs imports not found in dsh-app-boot');
  }
  return { source: `${source.replace(/\s*$/, '')}\n${BOOT_EPILOGUE}`, changed: true };
}

export function applyClientModulesPerfPatch(source) {
  if (source.includes(CLIENT_MARKER)) return { source, changed: false };
  if (!/\b(?:var|let|const|class)\s+ClientModuleRegistry\b/.test(source) || !/\bnearestPackage\s*\(/.test(source)) {
    throw new Error('boot-perf-cache: ClientModuleRegistry.nearestPackage not found in dsh-client-modules');
  }
  return { source: `${source.replace(/\s*$/, '')}\n${CLIENT_EPILOGUE}`, changed: true };
}

export function patchEngineBootPerf(engineRoot) {
  const bootFile = join(engineRoot, 'node_modules', '@deepseek-ai', 'dsh-app-boot', 'lib', 'index.js');
  const clientFile = join(engineRoot, 'node_modules', '@deepseek-ai', 'dsh-client-modules', 'lib', 'index.js');

  const bootRes = applyBootPerfPatch(readFileSync(bootFile, 'utf8'));
  if (bootRes.changed) writeFileSync(bootFile, bootRes.source);

  const clientRes = applyClientModulesPerfPatch(readFileSync(clientFile, 'utf8'));
  if (clientRes.changed) writeFileSync(clientFile, clientRes.source);

  return { bootChanged: bootRes.changed, clientChanged: clientRes.changed };
}

if (process.argv[1] !== undefined && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const target = process.argv[2];
  if (!target) {
    console.error('usage: node scripts/engine-patch/boot-perf-cache.mjs <engine-root-dir>');
    process.exit(2);
  }
  const res = patchEngineBootPerf(resolve(target));
  console.log(`boot-perf-cache: dsh-app-boot=${res.bootChanged ? 'patched' : 'unchanged'}, dsh-client-modules=${res.clientChanged ? 'patched' : 'unchanged'}`);
}

#!/usr/bin/env node
// 为 @deepseek-ai/dsh-ptc-runtime-node 保留鸿蒙 IEC 运行时环境变量，
// 避免 PTC / workflow 子 Node 进程因缺少 IEC_* 套接字或 IEC_NODE_JITLESS 而启动失败。
//
//   node scripts/engine-patch/ptc-ohos.mjs <dsh-ptc-runtime-node/lib/index.js>
import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const MARKER = '"IEC_NODE_JITLESS"';
const ANCHOR_RE = /const\s+STARTUP_ENVIRONMENT_NAMES\s*=\s*new\s+Set\(\[\s*"PATH"\s*,\s*"PATHEXT"\s*,\s*"SYSTEMROOT"\s*,\s*"WINDIR"\s*,\s*"TEMP"\s*,\s*"TMP"\s*\]\);/g;
const REPLACEMENT = `const STARTUP_ENVIRONMENT_NAMES = new Set([
\t"PATH",
\t"PATHEXT",
\t"SYSTEMROOT",
\t"WINDIR",
\t"TEMP",
\t"TMP",
\t"TMPDIR",
\t"IEC_SYSROOT",
\t"IEC_EXEC_SOCK",
\t"IEC_FS_SOCK",
\t"IEC_NODE_JITLESS"
]);`;

export function patchPtcRuntime(filePath) {
  const source = readFileSync(filePath, 'utf8');
  if (source.includes(MARKER)) return 'already-patched';
  const matches = source.match(ANCHOR_RE);
  if (!matches || matches.length !== 1) {
    throw new Error(`dsh-ptc-runtime-node STARTUP_ENVIRONMENT_NAMES changed in ${filePath}`);
  }
  const updated = source.replace(ANCHOR_RE, () => REPLACEMENT);
  writeFileSync(filePath, updated, 'utf8');
  return 'patched';
}

if (process.argv[1] !== undefined && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const target = process.argv[2];
  if (!target) {
    console.error('usage: node scripts/engine-patch/ptc-ohos.mjs <dsh-ptc-runtime-node/lib/index.js>');
    process.exit(2);
  }
  const status = patchPtcRuntime(resolve(target));
  console.log(`ptc-ohos: ${status} (${target})`);
}

#!/usr/bin/env node
// 给随包引擎的 @deepseek-ai/dsh-attachment-local 追加纯 JS 图片降级实现。
//
//   node scripts/engine-patch/attachment-pure-js.mjs <node_modules/.../lib/index.js>
//
// 背景见 attachment-pure-js.epilogue.js 和 issue #1：鸿蒙上没有 sharp 原生模块，
// 也没有可用的 WASM，图片附件的入场校验/规范化/请求投影都会直接失败。
//
// RC.1 的请求投影由上游控制取消、尺寸重试和硬上限，只替换 sharp 编码调用。
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const PATCH_MARKER = '/* pocket-harness-ohos: attachment pure-JS fallback v2 */';
const REQUEST_ENCODER = 'await encodeFirstWithinLimit(encodingLadder(pipeline(attachment, dimensions), hasAlpha), target.imageTargetBytes)';
const REPLACED_FUNCTIONS = ['probeImage', 'detectImage', 'normalizeImage', 'createRequestImage', 'ensureDurableDirectory'];

/**
 * Append the fallback epilogue to one attachment-local module source.
 * @param {string} source - unpatched `lib/index.js` contents.
 * @returns {{ source: string, changed: boolean }} patched source and whether it was modified.
 */
export function applyAttachmentPatch(source) {
  if (source.includes(PATCH_MARKER)) return { source, changed: false };
  for (const name of REPLACED_FUNCTIONS) {
    if (!new RegExp(`\\bfunction\\s+${name}\\s*\\(`).test(source)) {
      throw new Error(
        `attachment patch: ${name}() not found; @deepseek-ai/dsh-attachment-local changed and the fallback needs review`
      );
    }
  }
  if (!/\bexport\s*\{/.test(source)) {
    throw new Error('attachment patch: no export block found; not an ES module we recognize');
  }
  if (source.split(REQUEST_ENCODER).length !== 2 || !source.includes('candidate.data.byteLength <= target.maxImageBytes')) {
    throw new Error('attachment patch: request image encoder or byte limits changed');
  }
  source = source.replace(REQUEST_ENCODER, 'await __phEncodeRequest(attachment, dimensions, hasAlpha, target)');
  const epilogue = readFileSync(join(here, 'attachment-pure-js.epilogue.js'), 'utf8');
  if (!epilogue.includes(PATCH_MARKER)) {
    throw new Error('attachment patch: epilogue is missing its marker');
  }
  return { source: `${source.replace(/\s*$/, '')}\n\n${epilogue}`, changed: true };
}

if (process.argv[1] !== undefined && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const target = process.argv[2];
  if (target === undefined) {
    console.error('usage: node scripts/engine-patch/attachment-pure-js.mjs <path-to-dsh-attachment-local/lib/index.js>');
    process.exit(2);
  }
  const file = resolve(target);
  const result = applyAttachmentPatch(readFileSync(file, 'utf8'));
  if (!result.changed) {
    console.log(`attachment patch: already applied (${file})`);
  } else {
    writeFileSync(file, result.source);
    console.log(`attachment patch: applied (${file})`);
  }
}

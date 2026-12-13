// Shared file filtering rules for ship-from-dump.mjs and check-ship-list.mjs.
export const SKIP_FILE = /\.(d\.ts|d\.mts|d\.cts|map|ts|cts|mts|md|pdb)$/;
export const SKIP_DIR = /(^|\/)prebuilds(\/|$)/;
export const SKIP_BINARY = /\.(node|so|so(?:\.\d+)+|dylib|dll|exe|a)$/;

// Runtime-loaded markdown: skills, assets, references, and plugin detail docs (docs/DETAIL*.md).
const KEEP_RUNTIME_MD = /^(?:skills|assets|references)\/.*\.md$|^docs\/DETAIL(?:\.[^/]+)?\.md$/;

/**
 * Return true when a package file should be excluded from the shipped engine archive.
 * @param {string} pkg - package name (e.g. '@deepseek-ai/dsh-skill-office')
 * @param {string} relPath - '/'-separated path relative to the package root
 * @param {string} name - file basename
 * @returns {boolean}
 */
export function shouldSkipFile(pkg, relPath, name) {
  if (name === 'package.json') return false;
  if (pkg.startsWith('@deepseek-ai/') && KEEP_RUNTIME_MD.test(relPath)) return false;
  if (SKIP_FILE.test(name)) return true;
  return SKIP_BINARY.test(name);
}

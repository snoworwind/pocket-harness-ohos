#!/usr/bin/env node
// 发布资产隐私与完整性审计脚本。
//
// 用法：
//   node scripts/audit-release-assets.mjs --staged
//   node scripts/audit-release-assets.mjs --hap entry/build/default/outputs/default/entry-default-unsigned.hap
//   node scripts/audit-release-assets.mjs --native-zip pocket-harness-native-arm64-v8a.zip
//   node scripts/audit-release-assets.mjs --staged --hap <hap> --deny-user <name>
//
// 检查项：
//   1. 禁止随包分发的文件名（证书/私钥/本地签名配置/.env 等）；
//   2. 私钥与常见访问令牌特征；
//   3. 构建机个人路径与用户名（同时覆盖 UTF-8/ASCII 与 UTF-16LE 宽字符编码）；
//   4. 运行时 TAR 归档的所有者元数据（要求 uid=0, gid=0, uname="", gname=""）；
//   5. official-engine.sha256 与 ENGINE-MANIFEST.sha256 逐文件完整性。
import { createHash } from 'node:crypto';
import {
  closeSync,
  existsSync,
  openSync,
  readdirSync,
  readFileSync,
  readSync,
  statSync,
} from 'node:fs';
import { userInfo } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { gunzipSync, inflateRawSync } from 'node:zlib';

const DEFAULT_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');

// libfoo.so, libfoo.so.13, libfoo.so.1.16.1 (multi-part SOVERSION)
function isSharedLibraryName(name) {
  return /\.so(?:\.\d+(?:\.\d+)*)?$/i.test(name);
}

const ALLOWLISTED_USERS = new Set([
  'builder',
  'runner',
  'user',
  'users',
  'example',
  'test',
  'nobody',
  'root',
  'shared',
  'default',
  'public',
  'admin',
  'guest',
  'system',
  'service',
  'build',
]);

const FORBIDDEN_FILE_PATTERNS = [
  /\.p12$/i,
  /\.p7b$/i,
  /\.cer$/i,
  /\.jks$/i,
  /\.keystore$/i,
  /(?:^|\/)signing\.local\.profile\.json5$/i,
  /(?:^|\/)build-profile\.json5$/i,
  /(?:^|\/)extra-ca\.pem$/i,
  /(?:^|\/)\.env(?:\.[^/]+)?$/i,
  /(?:^|\/)id_(?:rsa|dsa|ecdsa|ed25519)$/i,
];

const SECRET_PATTERNS = [
  // Require actual PEM body characters after the header so format constants in
  // OpenSSL/Dropbear/Node/LibreOffice binaries do not trigger false positives.
  { name: 'private-key', regex: /-----BEGIN (?:RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY-----[\r\n]+[A-Za-z0-9+/=\r\n]{24,}/ },
  { name: 'github-token', regex: /\b(?:ghp_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{22,}|gho_[A-Za-z0-9]{36})\b/ },
  { name: 'aws-access-key', regex: /\bAKIA[0-9A-Z]{16}\b/ },
];

// Known upstream non-build-host strings baked into third-party sources/assets
// (e.g. bat's upstream syntaxes.bin asset paths, CPython ntpath docstring examples).
const UPSTREAM_PATH_ALLOWLIST = [
  /\/\/home\/zydre\/repos\/bat\/assets\//,
  /Users[\\/]Barney\b/,
];

const TAR_ARCHIVE_NAMES = new Set([
  'official-engine.tar.gz',
  'npm.tar.gz',
  'python-stdlib.tar',
  'vim-runtime.tar.gz',
  'wasm-cc.tar.zst',
  'wasm-bridge.tar.zst',
]);

const RUNTIME_CONFIG_SCAN_EXTS = new Set([
  '.xcd',
  '.xcu',
  '.rc',
  '.ini',
  '.cfg',
  '.conf',
  '.json',
  '.yml',
  '.yaml',
  '.xml',
]);

const RUNTIME_CONFIG_SCAN_BASENAMES = new Set([
  'versionrc',
  'bootstraprc',
  'fundamentalrc',
  'sofficerc',
  'unorc',
  'lounorc',
  'main.xcd',
]);

export function isAllowlistedUser(name) {
  if (!name) return true;
  const lower = name.toLowerCase();
  if (ALLOWLISTED_USERS.has(lower)) return true;
  if (/^builder\d+$/.test(lower)) return true;
  return false;
}

export function detectHostUsernames(extraUsers = []) {
  const result = new Set();
  const candidates = [...extraUsers];
  try {
    candidates.push(userInfo().username);
  } catch {
    // Ignore environments without passwd entry.
  }
  for (const key of ['USER', 'USERNAME', 'LOGNAME']) {
    if (process.env[key]) candidates.push(process.env[key]);
  }
  for (const raw of candidates) {
    if (!raw || typeof raw !== 'string') continue;
    const trimmed = raw.trim();
    if (trimmed.length >= 3 && !isAllowlistedUser(trimmed)) {
      result.add(trimmed);
    }
  }
  return [...result];
}

export function checkForbiddenFilename(entryPath) {
  const normalized = entryPath.replace(/\\/g, '/');
  for (const pattern of FORBIDDEN_FILE_PATTERNS) {
    if (pattern.test(normalized)) {
      return `forbidden filename: ${normalized}`;
    }
  }
  return null;
}

function utf16leBuffer(str) {
  return Buffer.from(str, 'utf16le');
}

function scanUtf16LeUserPaths(buf) {
  const hits = [];
  const markers = [
    { prefix: '/home/', sep: '/' },
    { prefix: '/Users/', sep: '/' },
    { prefix: '\\Users\\', sep: '\\' },
    { prefix: '/Users\\', sep: '\\' },
  ];
  for (const { prefix, sep } of markers) {
    const needle = utf16leBuffer(prefix);
    let offset = 0;
    while (offset < buf.length) {
      const idx = buf.indexOf(needle, offset);
      if (idx === -1) break;
      const start = idx + needle.length;
      const end = Math.min(buf.length, start + 128);
      const slice = buf.subarray(start, end).toString('utf16le');
      const m = slice.match(/^([A-Za-z0-9._-]{2,64})([\\/]|$)/);
      if (m && !isAllowlistedUser(m[1])) {
        hits.push(`${prefix}${m[1]}${m[2] || sep} (UTF-16LE)`);
        if (hits.length >= 5) return hits;
      }
      offset = idx + 2;
    }
  }
  return hits;
}

export function auditBuffer(buf, label, options = {}) {
  const findings = [];
  const denyUsers = options.denyUsers ?? [];
  const checkSecrets = options.checkSecrets !== false;
  const checkUtf16 = options.checkUtf16 !== false;
  const checkBareDenyUsers = options.checkBareDenyUsers !== false;
  const checkGenericHomePaths = options.checkGenericHomePaths !== false;

  const latin1 = buf.toString('latin1');

  if (checkSecrets) {
    for (const { name, regex } of SECRET_PATTERNS) {
      if (regex.test(latin1)) {
        findings.push(`${label}: matched secret pattern (${name})`);
      }
    }
  }

  // ASCII/UTF-8 personal home paths: /home/<user>/, /Users/<user>/, C:\Users\<user>\, /mnt/c/Users/<user>/
  if (checkGenericHomePaths) {
    const posixHomeRe = /\/(home|Users)\/([A-Za-z0-9._-]{2,64})(?:\/|\\)/g;
    let match;
    let pathHitCount = 0;
    while ((match = posixHomeRe.exec(latin1)) !== null) {
      const rootDir = match[1];
      const user = match[2];
      const context = latin1.slice(Math.max(0, match.index - 4), Math.min(latin1.length, match.index + 80));
      if (!isAllowlistedUser(user) && !UPSTREAM_PATH_ALLOWLIST.some((re) => re.test(context))) {
        findings.push(`${label}: personal home path leak (/${rootDir}/${user}/)`);
        if (++pathHitCount >= 5) break;
      }
    }

    const winHomeRe = /(?:[A-Za-z]:[\\/]+Users[\\/]+|\/mnt\/[a-z]\/Users\/)([A-Za-z0-9._-]{2,64})(?:[\\/]|"|'|\s|\0|$)/g;
    let winHitCount = 0;
    while ((match = winHomeRe.exec(latin1)) !== null) {
      const user = match[1];
      const context = latin1.slice(Math.max(0, match.index - 4), Math.min(latin1.length, match.index + 80));
      if (!isAllowlistedUser(user) && !UPSTREAM_PATH_ALLOWLIST.some((re) => re.test(context))) {
        findings.push(`${label}: Windows user path leak (Users/${user})`);
        if (++winHitCount >= 5) break;
      }
    }
  }

  if (checkUtf16) {
    for (const hit of scanUtf16LeUserPaths(buf)) {
      findings.push(`${label}: personal path leak ${hit}`);
    }
  }

  if (checkBareDenyUsers) {
    for (const user of denyUsers) {
      if (user.length < 4 && !options.explicitDenyUsers?.includes(user)) continue;
      if (buf.includes(Buffer.from(user, 'utf8'))) {
        findings.push(`${label}: contains build-host username "${user}" (UTF-8/ASCII)`);
      }
      if (checkUtf16 && buf.includes(utf16leBuffer(user))) {
        findings.push(`${label}: contains build-host username "${user}" (UTF-16LE)`);
      }
    }
  }

  return findings;
}

function readTarString(buf, start, length) {
  let end = start + length;
  for (let i = start; i < end; i++) {
    if (buf[i] === 0) {
      end = i;
      break;
    }
  }
  return buf.subarray(start, end).toString('utf8');
}

function readTarNumber(buf, start, length) {
  // Handle GNU base-256 binary encoding (high bit set).
  if ((buf[start] & 0x80) !== 0) {
    let val = 0;
    for (let i = start + 1; i < start + length; i++) {
      val = val * 256 + buf[i];
    }
    return val;
  }
  const str = readTarString(buf, start, length).trim();
  if (!str) return 0;
  return parseInt(str, 8) || 0;
}

function parsePaxRecords(buf) {
  const records = {};
  let pos = 0;
  while (pos < buf.length) {
    const spaceIdx = buf.indexOf(0x20, pos);
    if (spaceIdx === -1) break;
    const len = parseInt(buf.subarray(pos, spaceIdx).toString('ascii'), 10);
    if (!Number.isFinite(len) || len <= 0 || pos + len > buf.length) break;
    const body = buf.subarray(spaceIdx + 1, pos + len - 1).toString('utf8');
    const eq = body.indexOf('=');
    if (eq > 0) {
      records[body.slice(0, eq)] = body.slice(eq + 1);
    }
    pos += len;
  }
  return records;
}

export function decompressArchiveBuffer(buf, label) {
  if (buf.length >= 2 && buf[0] === 0x1f && buf[1] === 0x8b) {
    return gunzipSync(buf);
  }
  if (buf.length >= 4 && buf[0] === 0x28 && buf[1] === 0xb5 && buf[2] === 0x2f && buf[3] === 0xfd) {
    const res = spawnSync('zstd', ['-dc'], {
      input: buf,
      maxBuffer: 1024 * 1024 * 1024,
    });
    if (res.error) {
      throw new Error(`${label}: cannot decompress zstd archive (${res.error.message}); install zstd or run on Linux/WSL`);
    }
    if (res.status !== 0) {
      throw new Error(`${label}: zstd -dc failed (exit ${res.status}): ${res.stderr?.toString('utf8') || ''}`);
    }
    return res.stdout;
  }
  return buf;
}

export function auditTarBuffer(rawOrCompressedBuf, label, options = {}) {
  const findings = [];
  const tarBuf = decompressArchiveBuffer(rawOrCompressedBuf, label);

  let offset = 0;
  let globalPax = {};
  let nextPax = null;
  let nextLongName = null;
  let memberCount = 0;
  let ownerViolations = 0;
  const archiveBase = basename(label.includes('!') ? label.split('!').pop() : label);
  const pythonLib = 'python/lib/python3.12';
  let hasPythonLink = false;
  let hasDynloadDir = false;

  const verifyManifest = options.verifyEngineManifest !== false;
  let manifestText = null;
  const fileHashes = new Map();

  while (offset + 512 <= tarBuf.length) {
    const header = tarBuf.subarray(offset, offset + 512);
    // Two zero blocks mark end-of-archive.
    let allZero = true;
    for (let i = 0; i < 512; i++) {
      if (header[i] !== 0) {
        allZero = false;
        break;
      }
    }
    if (allZero) break;

    const typeFlag = String.fromCharCode(header[156] || 0x30);
    const size = readTarNumber(header, 124, 12);
    const dataStart = offset + 512;
    const dataEnd = dataStart + size;
    const nextOffset = dataStart + Math.ceil(size / 512) * 512;

    if (typeFlag === 'x') {
      nextPax = parsePaxRecords(tarBuf.subarray(dataStart, dataEnd));
      offset = nextOffset;
      continue;
    }
    if (typeFlag === 'g') {
      globalPax = { ...globalPax, ...parsePaxRecords(tarBuf.subarray(dataStart, dataEnd)) };
      offset = nextOffset;
      continue;
    }
    if (typeFlag === 'L') {
      nextLongName = tarBuf.subarray(dataStart, dataEnd).toString('utf8').replace(/\0+$/, '');
      offset = nextOffset;
      continue;
    }
    if (typeFlag === 'K') {
      offset = nextOffset;
      continue;
    }

    const pax = { ...globalPax, ...(nextPax || {}) };
    nextPax = null;

    const rawName = readTarString(header, 0, 100);
    const prefix = readTarString(header, 345, 155);
    const memberName = nextLongName || pax.path || (prefix ? `${prefix}/${rawName}` : rawName);
    nextLongName = null;

    const uid = pax.uid !== undefined ? Number(pax.uid) : readTarNumber(header, 108, 8);
    const gid = pax.gid !== undefined ? Number(pax.gid) : readTarNumber(header, 116, 8);
    const uname = pax.uname !== undefined ? pax.uname : readTarString(header, 265, 32);
    const gname = pax.gname !== undefined ? pax.gname : readTarString(header, 297, 32);

    memberCount++;

    if (uid !== 0 || gid !== 0 || uname !== '' || gname !== '') {
      ownerViolations++;
      if (ownerViolations <= 5) {
        findings.push(
          `${label}:${memberName}: non-normalized TAR owner (uid=${uid}, gid=${gid}, uname="${uname}", gname="${gname}")`
        );
      }
    }

    const forbidden = checkForbiddenFilename(memberName);
    if (forbidden) {
      findings.push(`${label}: ${forbidden}`);
    }
    const cleanMember = memberName.replace(/\\/g, '/');
    if (cleanMember.startsWith('/') || cleanMember.split('/').includes('..')) {
      findings.push(`${label}:${memberName}: unsafe TAR path traversal`);
    }
    if (typeFlag === '2') {
      const linkTarget = (pax.linkpath || readTarString(header, 157, 100)).replace(/\\/g, '/');
      if (linkTarget.startsWith('/')) {
        findings.push(`${label}:${memberName}: unsafe absolute TAR symlink target "${linkTarget}"`);
      } else {
        let depth = cleanMember.replace(/^\.\//, '').split('/').filter(Boolean).length - 1;
        for (const seg of linkTarget.split('/')) {
          if (!seg || seg === '.') continue;
          if (seg === '..') depth -= 1;
          else depth += 1;
          if (depth < 0) {
            findings.push(`${label}:${memberName}: escaping TAR symlink target "${linkTarget}"`);
            break;
          }
        }
      }
    }

    // Isolated CPython ignores PYTHONHOME and needs both landmarks in the final TAR.
    if (archiveBase === 'python-stdlib.tar') {
      const name = cleanMember.replace(/^\.\//, '').replace(/\/$/, '');
      if (name === 'lib/python3.12') {
        hasPythonLink = typeFlag === '2' && (pax.linkpath || readTarString(header, 157, 100)) === `../${pythonLib}`;
      } else if (name === `${pythonLib}/lib-dynload`) {
        hasDynloadDir = typeFlag === '5';
      } else if (name.startsWith(`${pythonLib}/lib-dynload/`)) {
        findings.push(`${label}:${memberName}: lib-dynload must be empty; Python extensions are built in`);
      }
    }
    const isRegularFile = typeFlag === '0' || typeFlag === '\0';
    if (isRegularFile && dataEnd <= tarBuf.length) {
      const content = tarBuf.subarray(dataStart, dataEnd);
      const base = basename(memberName);
      const lower = memberName.toLowerCase();

      if (verifyManifest && (memberName === './ENGINE-MANIFEST.sha256' || memberName === 'ENGINE-MANIFEST.sha256')) {
        manifestText = content.toString('utf8');
      } else if (verifyManifest && archiveBase === 'official-engine.tar.gz') {
        const normalizedKey = memberName.startsWith('./') ? memberName : `./${memberName.replace(/^\/+/, '')}`;
        fileHashes.set(normalizedKey, createHash('sha256').update(content).digest('hex'));
      }

      const isBinaryMember = isSharedLibraryName(lower) || lower.endsWith('.node') ||
        (archiveBase === 'wasm-cc.tar.zst' && /\.(wasm|a|o)$/.test(lower));
      const isScriptMember = lower.endsWith('.js') || lower.endsWith('.mjs') || lower.endsWith('.cjs') ||
        lower.endsWith('.py') || lower.endsWith('.sh') || lower.endsWith('.ets') ||
        /^bin\/wasm-(?:cc|c\+\+|component)$/.test(cleanMember.replace(/^\.\//, ''));
      const isConfigMember =
        RUNTIME_CONFIG_SCAN_BASENAMES.has(base.toLowerCase()) ||
        (lower.includes('libreoffice/') && [...RUNTIME_CONFIG_SCAN_EXTS].some((ext) => lower.endsWith(ext)));

      if (isBinaryMember || isConfigMember || isScriptMember) {
        findings.push(
          ...auditBuffer(content, `${label}:${memberName}`, {
            ...options,
            checkUtf16: isBinaryMember,
            checkBareDenyUsers: isBinaryMember || isConfigMember,
            checkGenericHomePaths: isBinaryMember || isConfigMember,
          })
        );
      }
    }

    offset = nextOffset;
  }

  if (ownerViolations > 5) {
    findings.push(`${label}: ... and ${ownerViolations - 5} more TAR entries with non-normalized ownership`);
  }

  if (archiveBase === 'python-stdlib.tar') {
    if (!hasPythonLink) findings.push(`${label}: missing lib/python3.12 -> ../${pythonLib} compatibility link`);
    if (!hasDynloadDir) findings.push(`${label}: missing ${pythonLib}/lib-dynload directory for isolated Python exec_prefix`);
  }
  if (verifyManifest && archiveBase === 'official-engine.tar.gz' && manifestText === null) {
    findings.push(`${label}: missing required ENGINE-MANIFEST.sha256`);
  }
  if (verifyManifest && manifestText !== null) {
    const lines = manifestText.split(/\r?\n/).filter((line) => line.trim().length > 0);
    const listedKeys = new Set();
    let mismatches = 0;
    for (const line of lines) {
      const m = line.match(/^([0-9a-f]{64})  (.+)$/);
      if (!m) continue;
      const [, expected, relPath] = m;
      const normalizedKey = relPath.startsWith('./') ? relPath : `./${relPath.replace(/^\/+/, '')}`;
      listedKeys.add(normalizedKey);
      const actual = fileHashes.get(normalizedKey);
      if (actual !== expected) {
        mismatches++;
        if (mismatches <= 5) {
          findings.push(
            `${label}: ENGINE-MANIFEST.sha256 mismatch for ${relPath} (expected ${expected.slice(0, 12)}, got ${actual ? actual.slice(0, 12) : 'MISSING'})`
          );
        }
      }
    }
    let extras = 0;
    for (const key of fileHashes.keys()) {
      if (!listedKeys.has(key)) {
        extras++;
        if (extras <= 5) {
          findings.push(`${label}: unmanifested file in archive not listed in ENGINE-MANIFEST.sha256: ${key}`);
        }
      }
    }
    if (mismatches > 5) {
      findings.push(`${label}: ... and ${mismatches - 5} more ENGINE-MANIFEST.sha256 mismatches`);
    }
    if (extras > 5) {
      findings.push(`${label}: ... and ${extras - 5} more unmanifested files in archive`);
    }
  }

  return { memberCount, findings };
}

function readZipCentralDirectory(fd, fileSize) {
  const tailSize = Math.min(fileSize, 65557);
  const tail = Buffer.alloc(tailSize);
  readSync(fd, tail, 0, tailSize, fileSize - tailSize);

  let eocdPos = -1;
  for (let i = tailSize - 22; i >= 0; i--) {
    if (tail.readUInt32LE(i) === 0x06054b50) {
      eocdPos = i;
      break;
    }
  }
  if (eocdPos === -1) {
    throw new Error('Invalid ZIP archive: EOCD signature not found');
  }

  const totalEntries = tail.readUInt16LE(eocdPos + 10);
  const cdSize = tail.readUInt32LE(eocdPos + 12);
  const cdOffset = tail.readUInt32LE(eocdPos + 16);
  if (totalEntries === 0xffff || cdSize === 0xffffffff || cdOffset === 0xffffffff) {
    throw new Error('ZIP64 archive is not supported by release asset auditor');
  }

  const cdBuf = Buffer.alloc(cdSize);
  readSync(fd, cdBuf, 0, cdSize, cdOffset);

  const entries = [];
  let pos = 0;
  while (pos + 46 <= cdBuf.length && entries.length < totalEntries) {
    if (cdBuf.readUInt32LE(pos) !== 0x02014b50) break;
    const method = cdBuf.readUInt16LE(pos + 10);
    const compressedSize = cdBuf.readUInt32LE(pos + 20);
    const uncompressedSize = cdBuf.readUInt32LE(pos + 24);
    const nameLen = cdBuf.readUInt16LE(pos + 28);
    const extraLen = cdBuf.readUInt16LE(pos + 30);
    const commentLen = cdBuf.readUInt16LE(pos + 32);
    const localHeaderOffset = cdBuf.readUInt32LE(pos + 42);
    const name = cdBuf.subarray(pos + 46, pos + 46 + nameLen).toString('utf8');
    entries.push({ name, method, compressedSize, uncompressedSize, localHeaderOffset });
    pos += 46 + nameLen + extraLen + commentLen;
  }
  return entries;
}

function extractZipEntry(fd, entry) {
  const localHeader = Buffer.alloc(30);
  readSync(fd, localHeader, 0, 30, entry.localHeaderOffset);
  if (localHeader.readUInt32LE(0) !== 0x04034b50) {
    throw new Error(`Invalid ZIP local header for ${entry.name}`);
  }
  const nameLen = localHeader.readUInt16LE(26);
  const extraLen = localHeader.readUInt16LE(28);
  const dataOffset = entry.localHeaderOffset + 30 + nameLen + extraLen;
  const raw = Buffer.alloc(entry.compressedSize);
  readSync(fd, raw, 0, entry.compressedSize, dataOffset);

  if (entry.method === 0) return raw;
  if (entry.method === 8) return inflateRawSync(raw);
  throw new Error(`Unsupported ZIP compression method ${entry.method} for ${entry.name}`);
}

export function auditZipFile(zipPath, options = {}) {
  const findings = [];
  const label = options.label || basename(zipPath);
  const requireFlat = options.requireFlat === true;
  const stat = statSync(zipPath);
  const fd = openSync(zipPath, 'r');

  try {
    const entries = readZipCentralDirectory(fd, stat.size);
    let scannedCount = 0;

    for (const entry of entries) {
      if (entry.name.endsWith('/')) continue;
      if (requireFlat && entry.name.includes('/')) {
        findings.push(`${label}: expected flat archive structure, found nested path "${entry.name}"`);
      }

      const forbidden = checkForbiddenFilename(entry.name);
      if (forbidden) {
        findings.push(`${label}: ${forbidden}`);
      }

      const base = basename(entry.name);
      const lower = entry.name.toLowerCase();

      if (TAR_ARCHIVE_NAMES.has(base)) {
        scannedCount++;
        const buf = extractZipEntry(fd, entry);
        const tarRes = auditTarBuffer(buf, `${label}!${entry.name}`, options);
        findings.push(...tarRes.findings);
      } else if (
        isSharedLibraryName(lower) ||
        lower.endsWith('.node') ||
        lower.endsWith('.json') ||
        lower.endsWith('.json5') ||
        lower.endsWith('.yml') ||
        lower.endsWith('.yaml')
      ) {
        scannedCount++;
        const buf = extractZipEntry(fd, entry);
        const isBin = isSharedLibraryName(lower) || lower.endsWith('.node');
        findings.push(
          ...auditBuffer(buf, `${label}!${entry.name}`, {
            ...options,
            checkUtf16: isBin,
          })
        );
      }
    }

    if (!scannedCount) findings.push(`${label}: no auditable entries found`);
    return { entryCount: entries.length, scannedCount, findings };
  } finally {
    closeSync(fd);
  }
}

export function auditStagedAssets(projectRoot = DEFAULT_ROOT, options = {}) {
  const findings = [];
  let scannedFiles = 0;

  const libsRoot = join(projectRoot, 'entry', 'libs');
  if (existsSync(libsRoot)) {
    for (const abi of readdirSync(libsRoot)) {
      const abiDir = join(libsRoot, abi);
      if (!statSync(abiDir).isDirectory()) continue;
      for (const name of readdirSync(abiDir)) {
        const full = join(abiDir, name);
        if (!statSync(full).isFile()) continue;
        const rel = `entry/libs/${abi}/${name}`;
        const forbidden = checkForbiddenFilename(rel);
        if (forbidden) findings.push(forbidden);
        if (isSharedLibraryName(name)) {
          scannedFiles++;
          const buf = readFileSync(full);
          findings.push(...auditBuffer(buf, rel, { ...options, checkUtf16: true }));
        }
      }
    }
  }

  const toolsRoot = join(projectRoot, 'entry', 'src', 'main', 'resources', 'rawfile', 'tools');
  if (existsSync(toolsRoot)) {
    const engineTarPath = join(toolsRoot, 'official-engine.tar.gz');
    const engineShaPath = join(toolsRoot, 'official-engine.sha256');
    if (existsSync(engineTarPath)) {
      if (!existsSync(engineShaPath)) {
        findings.push('entry/src/main/resources/rawfile/tools/official-engine.sha256 is missing');
      } else {
        const expectedLine = readFileSync(engineShaPath, 'utf8').trim();
        const expected = expectedLine.split(/\s+/)[0];
        const actual = createHash('sha256').update(readFileSync(engineTarPath)).digest('hex');
        if (expected !== actual) {
          findings.push(
            `entry/src/main/resources/rawfile/tools/official-engine.sha256 mismatch (expected ${expected?.slice(0, 12)}, got ${actual.slice(0, 12)})`
          );
        }
      }
    }

    for (const name of readdirSync(toolsRoot)) {
      const full = join(toolsRoot, name);
      if (!statSync(full).isFile()) continue;
      const rel = `entry/src/main/resources/rawfile/tools/${name}`;
      const forbidden = checkForbiddenFilename(rel);
      if (forbidden) findings.push(forbidden);

      if (TAR_ARCHIVE_NAMES.has(name)) {
        scannedFiles++;
        const buf = readFileSync(full);
        const tarRes = auditTarBuffer(buf, rel, options);
        findings.push(...tarRes.findings);
      }
    }
  }

  if (!scannedFiles) findings.push('No staged artifacts found; prepare native libraries and runtime archives before auditing');
  return { scannedFiles, findings };
}

function parseCliArgs(argv) {
  const args = {
    staged: false,
    hap: null,
    nativeZip: null,
    root: DEFAULT_ROOT,
    denyUsers: [],
    noHostUser: false,
    skipEngineManifest: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--staged') args.staged = true;
    else if (arg === '--hap' && argv[i + 1]) args.hap = resolve(argv[++i]);
    else if (arg === '--native-zip' && argv[i + 1]) args.nativeZip = resolve(argv[++i]);
    else if (arg === '--root' && argv[i + 1]) args.root = resolve(argv[++i]);
    else if (arg === '--deny-user' && argv[i + 1]) args.denyUsers.push(argv[++i]);
    else if (arg === '--no-host-user') args.noHostUser = true;
    else if (arg === '--skip-engine-manifest') args.skipEngineManifest = true;
    else if (arg === '--help' || arg === '-h') {
      console.log(
        'Usage: node scripts/audit-release-assets.mjs [--staged] [--hap <path>] [--native-zip <path>] [--deny-user <name>] [--root <dir>]'
      );
      process.exit(0);
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }
  if (!args.staged && !args.hap && !args.nativeZip) {
    args.staged = true;
  }
  return args;
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  try {
    const cli = parseCliArgs(process.argv.slice(2));
    const denyUsers = cli.noHostUser
      ? cli.denyUsers.filter((u) => !isAllowlistedUser(u))
      : detectHostUsernames(cli.denyUsers);
    const opts = {
      denyUsers,
      explicitDenyUsers: cli.denyUsers,
      verifyEngineManifest: !cli.skipEngineManifest,
    };

    const allFindings = [];
    if (cli.staged) {
      const res = auditStagedAssets(cli.root, opts);
      console.log(`audit-release-assets: staged (${res.scannedFiles} artifacts checked, ${res.findings.length} issues)`);
      allFindings.push(...res.findings);
    }
    if (cli.hap) {
      if (!existsSync(cli.hap)) throw new Error(`HAP not found: ${cli.hap}`);
      const res = auditZipFile(cli.hap, { ...opts, label: basename(cli.hap) });
      console.log(`audit-release-assets: hap ${basename(cli.hap)} (${res.scannedCount}/${res.entryCount} entries checked, ${res.findings.length} issues)`);
      allFindings.push(...res.findings);
    }
    if (cli.nativeZip) {
      if (!existsSync(cli.nativeZip)) throw new Error(`Native ZIP not found: ${cli.nativeZip}`);
      const res = auditZipFile(cli.nativeZip, { ...opts, label: basename(cli.nativeZip), requireFlat: true });
      console.log(`audit-release-assets: native-zip ${basename(cli.nativeZip)} (${res.scannedCount}/${res.entryCount} entries checked, ${res.findings.length} issues)`);
      allFindings.push(...res.findings);
    }

    if (allFindings.length > 0) {
      console.error(`audit-release-assets: FAILED with ${allFindings.length} issue(s):`);
      for (const f of allFindings) {
        console.error(`  - ${f}`);
      }
      process.exit(1);
    }
    console.log('audit-release-assets: PASS');
  } catch (err) {
    console.error(`audit-release-assets: ${err.message}`);
    process.exit(1);
  }
}

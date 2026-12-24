const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const zlib = require('node:zlib');
const { spawnSync } = require('node:child_process');
const { pathToFileURL } = require('node:url');

const ROOT = path.resolve(__dirname, '..');

async function loadAuditModule() {
  return import(pathToFileURL(path.join(ROOT, 'scripts', 'audit-release-assets.mjs')).href);
}

function buildTarEntry(name, contentBuf, opts = {}) {
  const header = Buffer.alloc(512, 0);
  const uid = opts.uid ?? 0;
  const gid = opts.gid ?? 0;
  const uname = opts.uname ?? '';
  const gname = opts.gname ?? '';
  const mode = opts.mode ?? 0o644;
  const mtime = opts.mtime ?? 0;

  header.write(name, 0, Math.min(name.length, 100), 'utf8');
  header.write(mode.toString(8).padStart(7, '0') + '\0', 100, 8, 'ascii');
  header.write(uid.toString(8).padStart(7, '0') + '\0', 108, 8, 'ascii');
  header.write(gid.toString(8).padStart(7, '0') + '\0', 116, 8, 'ascii');
  header.write(contentBuf.length.toString(8).padStart(11, '0') + '\0', 124, 12, 'ascii');
  header.write(mtime.toString(8).padStart(11, '0') + '\0', 136, 12, 'ascii');
  header.fill(0x20, 148, 156);
  header.write(opts.type ?? '0', 156, 1, 'ascii');
  if (opts.link) header.write(opts.link, 157, 100, 'utf8');
  header.write('ustar\0', 257, 6, 'ascii');
  header.write('00', 263, 2, 'ascii');
  header.write(uname, 265, Math.min(uname.length, 32), 'utf8');
  header.write(gname, 297, Math.min(gname.length, 32), 'utf8');

  let checksum = 0;
  for (let i = 0; i < 512; i++) checksum += header[i];
  header.write(checksum.toString(8).padStart(6, '0') + '\0 ', 148, 8, 'ascii');

  const padLen = (512 - (contentBuf.length % 512)) % 512;
  return Buffer.concat([header, contentBuf, Buffer.alloc(padLen, 0)]);
}

function buildTarArchive(entries) {
  return Buffer.concat([...entries, Buffer.alloc(1024, 0)]);
}

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) {
    c ^= buf[i];
    for (let k = 0; k < 8; k++) {
      c = (c >>> 1) ^ (0xedb88320 & -(c & 1));
    }
  }
  return (c ^ 0xffffffff) >>> 0;
}

function buildZipBuffer(entries) {
  const localParts = [];
  const centralParts = [];
  let offset = 0;

  for (const { name, data } of entries) {
    const nameBuf = Buffer.from(name, 'utf8');
    const crc = crc32(data);
    const compressed = zlib.deflateRawSync(data);

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0, 6);
    local.writeUInt16LE(8, 8);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(compressed.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(nameBuf.length, 26);
    local.writeUInt16LE(0, 28);

    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0, 8);
    central.writeUInt16LE(8, 10);
    central.writeUInt32LE(crc, 16);
    central.writeUInt32LE(compressed.length, 20);
    central.writeUInt32LE(data.length, 24);
    central.writeUInt16LE(nameBuf.length, 28);
    central.writeUInt32LE(offset, 42);

    localParts.push(local, nameBuf, compressed);
    centralParts.push(central, nameBuf);
    offset += local.length + nameBuf.length + compressed.length;
  }

  const centralBuf = Buffer.concat(centralParts);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(centralBuf.length, 12);
  eocd.writeUInt32LE(offset, 16);

  return Buffer.concat([...localParts, centralBuf, eocd]);
}

test('auditBuffer detects ASCII and UTF-16LE personal paths and secrets while allowing neutral /build paths', async () => {
  const { auditBuffer } = await loadAuditModule();

  const clean = Buffer.from('/build/libreoffice/core/sw/source/file.cxx\0/home/builder00/ok\0', 'utf8');
  assert.deepEqual(auditBuffer(clean, 'libclean.so', { denyUsers: ['alice'] }), []);

  const asciiLeak = Buffer.from('ELF.../home/alice/lo-ohos/src/core/foo.cxx\0', 'utf8');
  const asciiFindings = auditBuffer(asciiLeak, 'libleak.so', { denyUsers: ['alice'] });
  assert.ok(asciiFindings.some((f) => f.includes('/home/alice')), `expected /home/alice finding, got: ${asciiFindings}`);

  const utf16Leak = Buffer.concat([
    Buffer.from('ELF\0', 'ascii'),
    Buffer.from('/home/alice/lo-ohos/src/core/ucpfile.cxx', 'utf16le'),
  ]);
  const utf16Findings = auditBuffer(utf16Leak, 'libucpfile1.so', { denyUsers: [] });
  assert.ok(utf16Findings.some((f) => f.includes('UTF-16LE')), `expected UTF-16LE finding, got: ${utf16Findings}`);

  const pemHeader = '-----BEGIN ' + 'OPENSSH PRIVATE KEY-----';
  const pemFooter = '-----END ' + 'OPENSSH PRIVATE KEY-----';
  const secretBuf = Buffer.from(pemHeader + '\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAAB\n', 'utf8');
  const secretFindings = auditBuffer(secretBuf, 'key.json', { denyUsers: [] });
  assert.ok(secretFindings.some((f) => f.includes('private-key')));

  // Bare PEM header constants inside crypto binaries should not false-positive.
  const pemConstBuf = Buffer.from(pemHeader + '\0' + pemFooter + '\0', 'utf8');
  assert.deepEqual(auditBuffer(pemConstBuf, 'libopenssh.so', { denyUsers: [] }), []);
});

test('auditTarBuffer enforces normalized TAR ownership and ENGINE-MANIFEST.sha256', async () => {
  const { auditTarBuffer } = await loadAuditModule();

  const dirtyTar = buildTarArchive([
    buildTarEntry('./libreoffice/program/versionrc', Buffer.from('BuildVersion=1.0\n'), {
      uid: 1000,
      gid: 1000,
      uname: 'alice',
      gname: 'alice',
    }),
  ]);
  const dirtyRes = auditTarBuffer(zlib.gzipSync(dirtyTar), 'official-engine.tar.gz', { denyUsers: [] });
  assert.ok(dirtyRes.findings.some((f) => f.includes('non-normalized TAR owner')));

  const fileData = Buffer.from('BuildVersion=27.2\n', 'utf8');
  const digest = crypto.createHash('sha256').update(fileData).digest('hex');
  const manifest = Buffer.from(`${digest}  ./libreoffice/program/versionrc\n`, 'utf8');
  const cleanTar = buildTarArchive([
    buildTarEntry('./libreoffice/program/versionrc', fileData),
    buildTarEntry('./ENGINE-MANIFEST.sha256', manifest),
  ]);
  const cleanRes = auditTarBuffer(zlib.gzipSync(cleanTar), 'official-engine.tar.gz', { denyUsers: [] });
  assert.deepEqual(cleanRes.findings, []);

  const badManifest = Buffer.from(`${'0'.repeat(64)}  ./libreoffice/program/versionrc\n`, 'utf8');
  const badTar = buildTarArchive([
    buildTarEntry('./libreoffice/program/versionrc', fileData),
    buildTarEntry('./ENGINE-MANIFEST.sha256', badManifest),
  ]);
  const badRes = auditTarBuffer(badTar, 'official-engine.tar.gz', { denyUsers: [] });
  assert.ok(badRes.findings.some((f) => f.includes('ENGINE-MANIFEST.sha256 mismatch')));
});

test('isolated Python needs a stdlib link and an empty lib-dynload directory even in a packaged HAP', async () => {
  const { auditTarBuffer } = await loadAuditModule();
  const audit = (...entries) => auditTarBuffer(buildTarArchive(entries),
    'test.hap!resources/rawfile/tools/python-stdlib.tar', { denyUsers: [] }).findings;
  const dir = 'python/lib/python3.12/lib-dynload';
  const empty = Buffer.alloc(0);
  const link = buildTarEntry('lib/python3.12', empty, { type: '2', link: '../python/lib/python3.12' });
  const landmark = buildTarEntry(`${dir}/`, empty, { type: '5', mode: 0o755 });
  assert.deepEqual(audit(link, landmark), []);
  assert.match(audit(link).join('\n'), /missing .*lib-dynload directory/);
  assert.match(audit(link, buildTarEntry(dir, empty)).join('\n'), /missing .*lib-dynload directory/);
  assert.match(audit(landmark).join('\n'), /compatibility link/);
  assert.match(audit(link, landmark, buildTarEntry(`${dir}/demo.so`, empty)).join('\n'), /must be empty/);
});

test('release audit rejects a source-only checkout and empty release archives', async () => {
  const { auditStagedAssets, auditZipFile } = await loadAuditModule();
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-audit-empty-'));
  try {
    assert.match(auditStagedAssets(tmpDir).findings.join('\n'), /No staged artifacts/);
    const empty = path.join(tmpDir, 'empty.zip');
    fs.writeFileSync(empty, buildZipBuffer([]));
    assert.match(auditZipFile(empty).findings.join('\n'), /no auditable entries/);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('auditZipFile checks forbidden files, flat structure, and embedded binaries', async () => {
  const { auditZipFile } = await loadAuditModule();
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-audit-zip-'));
  try {
    const badZipPath = path.join(tmpDir, 'native.zip');
    fs.writeFileSync(
      badZipPath,
      buildZipBuffer([
        { name: 'nested/libfoo.so', data: Buffer.from('/Users/bob/src/foo.c', 'utf16le') },
        { name: 'release.p12', data: Buffer.from('dummy') },
      ])
    );
    const res = auditZipFile(badZipPath, { requireFlat: true, denyUsers: [] });
    assert.ok(res.findings.some((f) => f.includes('expected flat archive structure')));
    assert.ok(res.findings.some((f) => f.includes('forbidden filename')));
    assert.ok(res.findings.some((f) => f.includes('UTF-16LE')));
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('auditZipFile audits shared libraries with multi-part SOVERSION suffixes', async () => {
  const { auditZipFile } = await loadAuditModule();
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-audit-zip-sovers-'));
  try {
    const zipPath = path.join(tmpDir, 'native.zip');
    fs.writeFileSync(
      zipPath,
      buildZipBuffer([
        { name: 'libfontconfig-lo.so.1.16.1', data: Buffer.from('/Users/bob/src/fontconfig.c', 'utf16le') },
        { name: 'libclean.so.7', data: Buffer.from('clean') },
      ])
    );
    const res = auditZipFile(zipPath, { requireFlat: true, denyUsers: [] });
    assert.equal(res.entryCount, 2);
    assert.equal(res.scannedCount, 2);
    assert.ok(res.findings.some((f) => f.includes('libfontconfig-lo.so.1.16.1') && f.includes('UTF-16LE')));
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('normalize-tar.py strips non-zero uid/gid and uname/gname when Python is available', async (t) => {
  const pyCmd = ['python3', 'python'].find((cmd) => {
    const r = spawnSync(cmd, ['--version'], { stdio: 'ignore' });
    return r.status === 0;
  });
  if (!pyCmd) {
    t.skip('python not available in test environment');
    return;
  }

  const { auditTarBuffer } = await loadAuditModule();
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-norm-tar-'));
  try {
    const srcTar = path.join(tmpDir, 'in.tar');
    const dstTar = path.join(tmpDir, 'out.tar');
    const raw = buildTarArchive([
      buildTarEntry('runtime/defaults.vim', Buffer.from('" clean\n'), {
        uid: 1000,
        gid: 1000,
        uname: 'developer',
        gname: 'developer',
      }),
    ]);
    fs.writeFileSync(srcTar, raw);
    assert.ok(auditTarBuffer(raw, 'vim-runtime.tar.gz', { denyUsers: [] }).findings.length > 0);

    const run = spawnSync(pyCmd, [path.join(ROOT, 'scripts', 'normalize-tar.py'), srcTar, dstTar], {
      encoding: 'utf8',
    });
    assert.equal(run.status, 0, run.stderr);
    const normalized = fs.readFileSync(dstTar);
    assert.deepEqual(auditTarBuffer(normalized, 'vim-runtime.tar.gz', { denyUsers: [] }).findings, []);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('build scripts enforce compiler path-prefix mapping, normalized TARs, neutral LO_WORK, and release audit gates', () => {
  const read = (rel) => fs.readFileSync(path.join(ROOT, rel), 'utf8');

  // 1. Compiler path-prefix mapping
  for (const rel of [
    'native/iec/CMakeLists.txt',
    'native/iec/platform/ohos/har/src/main/cpp/CMakeLists.txt',
    'native/iec/scripts/lib/common.sh',
    'native/iec/scripts/lib/ohos-toolchain.sh',
    'scripts/configure-libreoffice-ohos.sh',
    'scripts/build-libreoffice-ohos-helper.sh',
    'native/libreoffice/prepare-toolchain.sh',
    'scripts/pty/build-node-pty.sh',
    'native/toolchain/build-addons.sh',
  ]) {
    assert.match(read(rel), /-ffile-prefix-map/, `${rel} should configure -ffile-prefix-map`);
  }
  for (const rel of ['scripts/rg/build-ripgrep.sh', 'native/iec/scripts/optional/build_bat.sh']) {
    assert.match(read(rel), /--remap-path-prefix=/, `${rel} should configure Rust --remap-path-prefix`);
  }
  for (const rel of ['native/iec/scripts/optional/build_gh.sh', 'native/iec/scripts/optional/build_gitlfs.sh']) {
    const content = read(rel);
    assert.match(content, /-trimpath/, `${rel} should pass -trimpath`);
    assert.match(content, /iec_prefix_map_flags/, `${rel} should pass iec_prefix_map_flags in CGO_CFLAGS`);
  }

  // 2. Normalized TAR packaging
  for (const rel of [
    'scripts/pack-native.sh',
    'native/iec/scripts/optional/build_node.sh',
    'native/iec/scripts/optional/build_python.sh',
    'native/iec/scripts/optional/build_vim.sh',
  ]) {
    const content = read(rel);
    assert.match(content, /--owner=0/, `${rel} should pass --owner=0 to tar`);
    assert.match(content, /--group=0/, `${rel} should pass --group=0 to tar`);
    assert.match(content, /--numeric-owner/, `${rel} should pass --numeric-owner to tar`);
  }
  assert.match(read('scripts/pack-native.sh'), /normalize-tar\.py/, 'pack-native.sh repack_zstd should normalize tar headers');

  // 3. Neutral LibreOffice build root
  for (const rel of [
    'native/libreoffice/env.example.sh',
    'native/libreoffice/build.sh',
    'native/libreoffice/fetch-sources.sh',
    'native/libreoffice/fetch-fonts.sh',
    'native/libreoffice/prepare-toolchain.sh',
    'docs/LIBREOFFICE-OHOS-BUILD.md',
  ]) {
    assert.match(read(rel), /\/build\/libreoffice/, `${rel} should default to /build/libreoffice`);
  }

  // 4. Release asset privacy audit integration
  assert.match(read('scripts/build.mjs'), /audit-release-assets\.mjs/, 'build.mjs should invoke audit-release-assets.mjs');
  assert.match(read('scripts/pack-native.sh'), /audit-release-assets\.mjs/, 'pack-native.sh should invoke audit-release-assets.mjs');
});

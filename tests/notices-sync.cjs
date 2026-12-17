'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const rawNoticesDir = path.join(root, 'entry/src/main/resources/rawfile/notices');

test('THIRD_PARTY_NOTICES.md is byte-for-byte identical between repo root and rawfile/notices', () => {
  const rootFile = path.join(root, 'THIRD_PARTY_NOTICES.md');
  const rawFile = path.join(rawNoticesDir, 'THIRD_PARTY_NOTICES.md');

  assert.ok(fs.existsSync(rootFile), 'root THIRD_PARTY_NOTICES.md must exist');
  assert.ok(fs.existsSync(rawFile), 'rawfile/notices/THIRD_PARTY_NOTICES.md must exist');

  const rootBytes = fs.readFileSync(rootFile);
  const rawBytes = fs.readFileSync(rawFile);
  assert.equal(
    Buffer.compare(rootBytes, rawBytes),
    0,
    'entry/src/main/resources/rawfile/notices/THIRD_PARTY_NOTICES.md is out of sync with root THIRD_PARTY_NOTICES.md'
  );
});

test('all LICENSES/* files are synced byte-for-byte into rawfile/notices/LICENSES/', () => {
  const srcLicensesDir = path.join(root, 'LICENSES');
  const dstLicensesDir = path.join(rawNoticesDir, 'LICENSES');

  assert.ok(fs.existsSync(srcLicensesDir), 'root LICENSES/ directory must exist');
  assert.ok(fs.existsSync(dstLicensesDir), 'rawfile/notices/LICENSES/ directory must exist');

  const srcFiles = fs
    .readdirSync(srcLicensesDir)
    .filter((name) => fs.statSync(path.join(srcLicensesDir, name)).isFile())
    .sort();
  const dstFiles = fs
    .readdirSync(dstLicensesDir)
    .filter((name) => fs.statSync(path.join(dstLicensesDir, name)).isFile())
    .sort();

  assert.deepEqual(
    dstFiles,
    srcFiles,
    'rawfile/notices/LICENSES/ file list must match root LICENSES/'
  );

  for (const name of srcFiles) {
    const srcBytes = fs.readFileSync(path.join(srcLicensesDir, name));
    const dstBytes = fs.readFileSync(path.join(dstLicensesDir, name));
    assert.equal(
      Buffer.compare(srcBytes, dstBytes),
      0,
      `rawfile/notices/LICENSES/${name} differs from LICENSES/${name}`
    );
  }
});

test('LICENSE, BETTERSH-LICENSE, and GUNCAT-LICENSE are synced byte-for-byte into rawfile/notices/', () => {
  const pairs = [
    ['LICENSE', 'LICENSE'],
    ['native/BETTERSH-LICENSE', 'BETTERSH-LICENSE'],
    ['native/GUNCAT-LICENSE', 'GUNCAT-LICENSE'],
  ];

  for (const [srcRel, dstName] of pairs) {
    const srcPath = path.join(root, srcRel);
    const dstPath = path.join(rawNoticesDir, dstName);
    assert.ok(fs.existsSync(srcPath), `${srcRel} must exist`);
    assert.ok(fs.existsSync(dstPath), `rawfile/notices/${dstName} must exist`);
    assert.equal(
      Buffer.compare(fs.readFileSync(srcPath), fs.readFileSync(dstPath)),
      0,
      `rawfile/notices/${dstName} differs from ${srcRel}`
    );
  }
});

test('NativeRuntime.ets fallbackLicenses stays in sync with rawfile/notices/LICENSES/*.txt', () => {
  const dstLicensesDir = path.join(rawNoticesDir, 'LICENSES');
  const expected = fs
    .readdirSync(dstLicensesDir)
    .filter((name) => name.endsWith('.txt') && fs.statSync(path.join(dstLicensesDir, name)).isFile())
    .sort();

  const runtimeSource = fs.readFileSync(
    path.join(root, 'entry/src/main/ets/platform/NativeRuntime.ets'),
    'utf8'
  );
  const match = runtimeSource.match(/const\s+fallbackLicenses\s*:\s*string\[\]\s*=\s*\[([\s\S]*?)\];/);
  assert.ok(match, 'fallbackLicenses declaration must exist in NativeRuntime.ets');

  const entries = [...match[1].matchAll(/'([^']+)'/g)].map((m) => m[1]);
  assert.equal(
    new Set(entries).size,
    entries.length,
    'fallbackLicenses must not contain duplicate entries'
  );
  assert.deepEqual(
    entries.slice().sort(),
    expected,
    'NativeRuntime.ets fallbackLicenses is out of sync with rawfile/notices/LICENSES/*.txt'
  );
});

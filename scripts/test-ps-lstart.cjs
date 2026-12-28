'use strict';

// node scripts/test-ps-lstart.cjs /path/to/toybox (or omit the path on device).
const { execFileSync } = require('node:child_process');
const assert = require('node:assert/strict');
const toybox = process.argv[2];
function ps(format) {
  const args = ['-o', format, '-p', String(process.pid)];
  return execFileSync(toybox || 'ps', toybox ? ['ps', ...args] : args, {
    encoding: 'utf8', env: { ...process.env, LC_ALL: 'C' },
  }).trim();
}

const started = Date.now() - process.uptime() * 1000;
const stamp = ps('lstart=');
assert.match(stamp, /^[A-Z][a-z]{2} [A-Z][a-z]{2} [ \d]\d \d\d:\d\d:\d\d \d{4}$/);
// Kernel uptime and the start tick count are independently rounded to seconds.
assert.ok(Math.abs(Date.parse(stamp) - started) < 3000, stamp);
assert.match(ps('etime='), /^00:0\d$/);
assert.match(ps('LSTART'), /^LSTART\s*\n/);
assert.match(ps('stime='), /^\d\d:\d\d(?::\d\d)?$/);
assert.equal(ps('pid='), String(process.pid));
console.log('ps lstart, stime and pid OK');

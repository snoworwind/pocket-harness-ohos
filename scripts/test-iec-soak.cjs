'use strict';
// 应用终端：node scripts/test-iec-soak.cjs 600 8（秒、并发数）。
// Linux/WSL：node scripts/test-iec-soak.cjs 3 8 仅校验探针，未经过 IEC；两者都不测试 PTY。
const { execFile } = require('node:child_process');
const { performance } = require('node:perf_hooks');
const { join } = require('node:path');

const seconds = Number(process.argv[2] ?? 10);
const concurrency = Number(process.argv[3] ?? 8);
if (process.argv.length > 4 || !Number.isInteger(seconds) || seconds < 1 || seconds > 86400 ||
    !Number.isInteger(concurrency) || concurrency < 1 || concurrency > 32) {
  console.error('Usage: node scripts/test-iec-soak.cjs [seconds:1-86400] [concurrency:1-32]');
  process.exit(2);
}

const root = process.env.IEC_SYSROOT;
const bash = root ? join(root, 'bin/bash') : '/bin/bash';
const program = [
  'printf "%s\\n" "$1" | (IFS= read -r msg && printf "%s\\n" "$msg")',
  '[[ "${PIPESTATUS[*]}" == "0 0" ]] || exit 90',
  '(exit 23) &',
  'wait "$!"; [[ $? == 23 ]] || exit 91',
  'printf "%s\\n" "$1" >&2',
  'exit "$2"',
].join('\n');

function probe(id) {
  const marker = `中文 管道 ${id}`;
  const expected = [0, 3, 7, 0, 11, 0][id % 6];
  const args = ['--noprofile', '--norc', '-c', program, 'probe', marker, String(expected)];
  return new Promise((resolve, reject) => {
    execFile(bash, args, { timeout: 15000, killSignal: 'SIGKILL', maxBuffer: 4096 }, (err, stdout, stderr) => {
      const code = err ? err.code : 0;
      if (code !== expected || err?.killed || err?.signal ||
          stdout !== `${marker}\n` || stderr !== `${marker}\n`) {
        reject(new Error(JSON.stringify({ id, expected, code, signal: err?.signal, killed: err?.killed, stdout, stderr })));
      } else {
        resolve();
      }
    });
  });
}

const started = performance.now();
let launched = 0, passed = 0, failed = 0, maxMs = 0;
function report(status) {
  console.log(JSON.stringify({ status, target: root ? 'IEC_SYSROOT/bin/bash' : 'host-only', seconds, concurrency,
    elapsedMs: Math.round(performance.now() - started), launched, passed, failed, maxMs: Math.round(maxMs) }));
}

async function worker() {
  do {
    const before = performance.now();
    try {
      await probe(launched++);
      passed++;
    } catch (err) {
      failed++;
      console.error(err.message);
    }
    maxMs = Math.max(maxMs, performance.now() - before);
  } while (!failed && performance.now() - started < seconds * 1000);
}

report('start');
const progress = setInterval(() => report('running'), 30000);
Promise.all(Array.from({ length: concurrency }, worker)).then(() => {
  clearInterval(progress);
  report(failed ? 'fail' : 'pass');
  if (failed) process.exitCode = 1;
});

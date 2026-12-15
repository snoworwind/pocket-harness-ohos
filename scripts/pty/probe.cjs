'use strict';
// Run in the application shell, from the same cwd on both builds:
// node scripts/pty/probe.cjs [--matrix] [--high-fd]
// Keep the native addon out of the supervisor, even on pre-fix builds.
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const root = process.env.IEC_SYSROOT;
const high = process.argv.includes('--high-fd');
const log = data => console.log(JSON.stringify(data));

if (!root && !process.env.PTY_PROBE_MODULE) {
  console.error('Run in the IEC shell (IEC_SYSROOT required).');
  process.exitCode = 2;
} else if (process.argv[2] !== '--worker') {
  const node = root ? path.join(root, 'bin/node') : process.execPath;
  const matrix = process.argv.includes('--matrix');
  for (const interactive of matrix ? [false, true] : [false]) {
    for (const resize of matrix ? [false, true] : [true]) {
      for (const text of matrix ? ['hello', '中文42'] : ['中文测试']) {
        const args = [__filename, '--worker', text];
        if (high) args.push('--high-fd');
        if (interactive) args.push('--interactive');
        if (resize) args.push('--resize');
        const result = spawnSync(node, args, { timeout: 30000, killSignal: 'SIGKILL', stdio: 'inherit' });
        log({ interactive, resize, text, nodeExit: result.status, nodeSignal: result.signal, error: result.error?.code });
        if (result.status !== 0 || result.error || result.signal) process.exitCode = 1;
      }
    }
  }
} else {
  const bash = root ? path.join(root, 'bin/bash') : (process.env.PTY_PROBE_BASH || '/bin/bash');
  const text = process.argv[3];
  const interactive = process.argv.includes('--interactive');
  const resize = process.argv.includes('--resize');
  const script = 'printf "PTY_READY\\n"; IFS= read -r text && printf "PTY_REPLY:%s\\n" "$text"; exit $?';
  const args = ['--noprofile', '--norc', ...(interactive ? ['-i'] : ['-c', script])];
  log({ version: process.version, runtime: root && path.basename(root), cwd: process.cwd(),
    bash, args, high, stdinTTY: !!process.stdin.isTTY, inheritedPts: !!process.env.IEC_TTY_PTS,
    preload: !!process.env.NODE_OPTIONS?.includes('runtime-preload.cjs') });
  let term;
  function fail(error) {
    log({ message: error.message, errno: error.errno, syscall: error.syscall, code: error.code });
    try { term?.kill(); } catch {}
    process.exit(1);
  }
  try {
    const pty = require(root ? path.join(root, 'engine/node_modules/node-pty') : process.env.PTY_PROBE_MODULE);
    if (high) while (fs.openSync('/dev/null', 'r') < 256) {} // worker owns all these fds
    term = pty.spawn(bash, args, { cwd: process.cwd(), env: { ...process.env, HISTFILE: '/dev/null' }, cols: 80, rows: 24 });
    let output = '', ready = false, sent = false, send;
    const timer = setTimeout(() => fail(new Error('PTY timed out')), 15000);
    term.onData(data => {
      output = (output + data).slice(-4096);
      // Match an entire line, never the echoed command or the user's input.
      if (!ready && /(?:^|\n)PTY_READY\r?\n/.test(output)) {
        ready = true;
        if (resize) try { term.resize(101, 31); } catch (err) { fail(err); }
        send = setTimeout(() => {
          try { sent = true; term.write(text + '\r'); } catch (err) { fail(err); }
        }, 300);
      }
    });
    term.onExit(({ exitCode, signal }) => {
      clearTimeout(timer);
      clearTimeout(send);
      const reply = output.split(/\r?\n/).includes('PTY_REPLY:' + text);
      log({ ready, sent, reply, exitCode, signal });
      if (!sent || !reply || exitCode !== 0 || signal) { console.error(output); process.exitCode = 1; }
    });
    if (interactive) term.write(script + '\r');
  } catch (err) { fail(err); }
}

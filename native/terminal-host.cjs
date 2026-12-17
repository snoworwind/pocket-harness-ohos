// 终端拥有独立 PTY 与独立 Shell；Agent 引擎仍通过官方 SDK 协议运行。
const path = require('node:path');
const pty = require('node-pty');
const readline = require('node:readline');

const MAX_COLS = 1024;
const MAX_ROWS = 1024;
const shellPath = process.env.SHELL || '/bin/sh';
const shellBase = path.basename(shellPath).toLowerCase();
const shellArgs = (shellBase === 'bash' || shellBase === 'bash.exe')
  ? ['--noprofile', '--norc', '-i']
  : ['-i'];

const shell = pty.spawn(shellPath, shellArgs, {
  name: 'xterm-256color', cols: 80, rows: 24, cwd: process.argv[2] || process.cwd(), env: process.env,
});

let killTimer = null;
function killShell(signal) {
  const pid = shell && Number.isInteger(shell.pid) && shell.pid > 0 ? shell.pid : 0;
  if (pid > 0 && process.platform !== 'win32') {
    try {
      process.kill(-pid, signal);
      return;
    } catch (_) {
      // 进程组发信号失败时回退到直接通知 PTY 进程
    }
  }
  try { shell.kill(signal); } catch (_) {}
}

function shutdown() {
  killShell('SIGTERM');
  if (!killTimer) {
    killTimer = setTimeout(() => {
      killShell('SIGKILL');
      process.exit(0);
    }, 2000);
    if (typeof killTimer.unref === 'function') killTimer.unref();
  }
}

const send = (frame, cb) => {
  if (process.stdout.writableEnded || process.stdout.destroyed) {
    if (cb) cb();
    return;
  }
  process.stdout.write(JSON.stringify(frame) + '\n', cb);
};

process.stdout.on('error', err => {
  if (err && err.code === 'EPIPE') shutdown();
});
process.stdin.on('error', err => {
  if (err && err.code === 'EPIPE') shutdown();
});

shell.onData(data => send({ type: 'data', data }));
shell.onExit(event => {
  if (killTimer) {
    clearTimeout(killTimer);
    killTimer = null;
  }
  const exitCode = typeof event.exitCode === 'number' ? event.exitCode : 0;
  send({ type: 'exit', code: event.exitCode, signal: event.signal }, () => {
    process.exit(exitCode);
  });
});

const input = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
input.on('line', line => {
  try {
    const frame = JSON.parse(line);
    if (frame.type === 'input' && typeof frame.data === 'string') {
      shell.write(frame.data);
    } else if (
      frame.type === 'resize' &&
      Number.isInteger(frame.cols) && Number.isInteger(frame.rows) &&
      frame.cols >= 2 && frame.cols <= MAX_COLS &&
      frame.rows >= 1 && frame.rows <= MAX_ROWS
    ) {
      shell.resize(frame.cols, frame.rows);
    }
  } catch (error) {
    send({ type: 'error', data: error.message });
  }
});
input.on('close', shutdown);
process.on('SIGTERM', shutdown);
process.on('SIGINT', shutdown);

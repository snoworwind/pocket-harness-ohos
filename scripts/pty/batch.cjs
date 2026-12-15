'use strict';
// node scripts/pty/batch.cjs — one write across the read → Readline boundary.
const root = process.env.IEC_SYSROOT;
const pty = require(root ? root + '/engine/node_modules/node-pty' : process.env.PTY_PROBE_MODULE || 'node-pty');
const bash = root ? root + '/bin/bash' : process.env.PTY_PROBE_BASH || '/bin/bash';
const term = pty.spawn(bash, ['--noprofile', '--norc', '-i'], {
  env: { ...process.env, PS1: 'P> ', HISTFILE: '/dev/null', TERM: 'dumb', PROMPT_COMMAND: '' }
});
let output = '', sent = false, done = false;
const timer = setTimeout(() => { process.exitCode = 1; term.kill('SIGKILL'); }, 8000);
term.onData(chunk => {
  output += chunk;
  const lines = output.split(/\r?\n/);
  if (!sent && lines.includes('READY')) {
    sent = true;
    term.write('hello\recho $((6*7))\r');
  } else if (!done && lines.includes('42')) {
    done = true;
    term.write('echo $((7*7)); exit\r');
  }
});
term.onExit(({ exitCode, signal }) => {
  clearTimeout(timer);
  const results = output.split(/\r?\n/).filter(s => ['READY', 'A:hello', '42', '49'].includes(s));
  console.log({ results, exitCode, signal });
  if (!done || exitCode !== 0 || signal || results.join(',') !== 'READY,A:hello,42,49') {
    console.error(JSON.stringify(output));
    process.exitCode = 1;
  }
});
term.write('echo READY; IFS= read -r x && echo "A:$x"\r');

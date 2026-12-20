// Exercise the real Node timeout path through the host IEC preload shim.
const { execFile } = require('node:child_process');
const { strict: assert } = require('node:assert');
const fs = require('node:fs');
const { setTimeout: sleep } = require('node:timers/promises');

async function run(dir, name, signal) {
  const source = `import os,time
print(os.getpid(), flush=True)
end=time.monotonic()+2
while time.monotonic()<end:
 if os.path.exists("${name}.gate"):
  open("${name}.after","x").close()
  break
 time.sleep(.002)
open("${name}", "x").close()`;
  const result = await new Promise(resolve => {
    const child = execFile('python3', ['-c', source], {
      cwd: dir, timeout: signal ? 900 : 5000, killSignal: signal || 'SIGTERM'
    }, (err, stdout) => {
      if (signal) fs.writeFileSync(dir + '/' + name + '.gate', 'ok');
      resolve({ err, pid: Number(stdout), standin: child.pid });
    });
  });
  assert.ok(result.pid > 1 && result.pid !== result.standin, 'expected an IEC worker');
  if (!signal) {
    assert.ifError(result.err);
    return;
  }
  assert.equal(result.err?.signal, signal);
  assert.equal(result.err?.killed, true);
  assert.ok(!fs.existsSync(`/proc/${result.pid}`), `${name}: worker survived`);
}

(async () => {
  const dir = fs.mkdtempSync('/var/tmp/iec-timeout-');
  try {
    const tasks = [run(dir, 'control')];
    for (const signal of ['SIGTERM', 'SIGKILL']) {
      for (let n = 0; n < 5; n++) tasks.push(run(dir, signal + n, signal));
    }
    await Promise.all(tasks);
    await sleep(1000);
    assert.deepEqual(fs.readdirSync(dir).filter(n => !n.endsWith('.gate')), ['control']);
    console.log('Node execFile: TERM 5/5, KILL 5/5, control OK');
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
})().catch(error => { console.error(error); process.exitCode = 1; });

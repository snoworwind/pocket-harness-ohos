"""Exercise host Popen -> IEC stand-in -> QEMU -> Alpine using real signals."""
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

sdk = Path(sys.argv[1]).resolve()
linux = str(Path(os.environ["IEC_SYSROOT"]) / "bin/linux")
busybox = str(sdk / "bin/busybox")
base = [linux, "--root", str(sdk)]


def start(cmd, **kwargs):
    # A vfork parent cannot return until the stand-in exits. posix_spawn
    # bypasses the host preload shim. Exercise fork + exec as on the device.
    return subprocess.Popen(base + cmd, preexec_fn=os.getpid, **kwargs)


def stopped(pid):
    try:
        return Path(f"/proc/{pid}/stat").read_text().split(") ")[1][0] == "Z"
    except FileNotFoundError:
        return True


with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    for i, delay in enumerate([0] * 8 + [.25] * 4 + [.0001, .00025, .0005, .001, .002, .005, .02] * 5):
        cmd = (f"echo started > {i}.start; if test -f {i}.gate; then echo bad > {i}.after; fi; "
               f"{busybox} sleep 1 && echo bad > {i}.late")
        child = start([busybox, "sh", "-c", cmd], cwd=work)
        time.sleep(delay)
        child.terminate()
        status = child.wait(timeout=5)
        (root / f"{i}.gate").touch()
        assert status in (-signal.SIGTERM, 143), (i, status)
    assert all((root / f"{i}.start").exists() for i in range(8, 12))
    for i in range(5):
        cmd = (f"echo $$ > {i}.pid; while ! test -f {i}.kill; do :; done; "
               f"echo bad > {i}.after")
        child = start([busybox, "sh", "-c", cmd], cwd=work)
        pidfile = root / f"{i}.pid"
        limit = time.monotonic() + 5
        while not (pidfile.exists() and pidfile.stat().st_size):
            if time.monotonic() > limit:
                child.kill()
                child.wait(timeout=5)
                raise AssertionError("worker did not start")
            time.sleep(.005)
        worker = int(pidfile.read_text())
        assert worker != child.pid and not stopped(worker)
        child.kill()
        status = child.wait(timeout=5)
        (root / f"{i}.kill").touch()
        assert status == -signal.SIGKILL and stopped(worker), (i, status, worker)
    time.sleep(1.25)
    assert not list(root.glob("*.after")) and not list(root.glob("*.late")), list(root.iterdir())
    print("PASS 47 early TERM, 5 live KILL, no post-wait or late writes")


def live_workers():
    # The stand-in and compiler may have different cwd and environments.
    # Only inspect workers owned by this test's dedicated IEC server.
    pids = set()
    for entry in Path("/proc").glob("[0-9]*"):
        try:
            state, parent = (entry / "stat").read_text().rsplit(") ", 1)[1].split()[:2]
            if parent == sys.argv[2] and state != "Z":
                pids.add(int(entry.name))
        except FileNotFoundError:
            pass
    return pids


with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    (root / "x.go").write_text('package main\nimport "fmt"\nfunc main(){fmt.Println(42)}\n')
    env = dict(HOME=work, GOCACHE=str(root / "cache"), GOROOT=str(sdk / "usr/lib/go"),
               PATH=f"{sdk}/usr/bin:{sdk}/bin", TMPDIR=work, GOMAXPROCS="2",
               GOTELEMETRY="off", CGO_ENABLED="0", GOPROXY="off",
               IEC_JOB="53", IEC_SYSROOT=os.environ["IEC_SYSROOT"])
    initial = live_workers()
    child = start([str(sdk / "usr/bin/go"), "build", "-p", "1", "-o", "hello", "x.go"],
                  cwd=work, env=env)
    deadline = time.monotonic() + 40
    while time.monotonic() < deadline:
        workers = live_workers() - initial
        if len(workers) >= 2 and list(root.glob("cache/*/*-d")):
            break
        time.sleep(.05)
    else:
        child.kill()
        child.wait(timeout=5)
        raise AssertionError("no concurrent Go driver and compiler observed")
    child.kill()
    assert child.wait(timeout=5) == -signal.SIGKILL
    time.sleep(1)
    assert all(stopped(pid) for pid in workers)
    assert not live_workers() - initial and not (root / "hello").exists()
    print("PASS Go cold build cancellation with active compiler")

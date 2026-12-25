"""Run with libiec_preload against the host IEC server, in an isolated container."""
import os
from pathlib import Path
import select
import signal
import socket
import subprocess
import tempfile
import time


def listening(path):
    # The preceding host test may have left stale socket files.
    with socket.socket(socket.AF_UNIX) as client:
        try:
            client.connect(path)
            return True
        except (FileNotFoundError, ConnectionRefusedError):
            return False


def launch(script, tty):
    pid, fd = os.forkpty() if tty else (os.fork(), None)
    if not pid:
        if not tty:
            os.setpgid(0, 0)
        os.environ["PS1"] = "prompt-$?% "
        args = ["-i"] if script is None else ["-c", script]
        os.execv("/bin/bash", ["bash", "--norc", *args])
    if fd is not None:
        os.set_inheritable(fd, False)
    return pid, fd


def wait_for(test, timeout=2):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if test():
            return
        time.sleep(.01)
    raise AssertionError("timeout waiting for " + str(test))


def read_until(fd, marker):
    output = bytearray()

    def ready():
        if select.select([fd], [], [], .05)[0]:
            output.extend(os.read(fd, 4096))
        return marker in output

    wait_for(ready)
    return bytes(output)


def interrupt(script, expected):
    pid, fd = launch(script, True)
    read_until(fd, b"READY")
    os.write(fd, b"\x03")
    try:
        wait_for(lambda: os.waitid(os.P_PID, pid, os.WEXITED | os.WNOHANG | os.WNOWAIT), 1)
    except AssertionError:
        os.write(fd, b"line\n")
    status = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
    os.close(fd)
    print("PTY", script, status, flush=True)
    assert status in expected


def wait_for_sleep(fd, duration):
    # Different durations distinguish these workers from other concurrent tests.
    # An early shell prompt (e.g. exec failed with 126) must never count as Ctrl-C.
    expected = b"/bin/sleep\0" + duration.encode() + b"\0"
    output = bytearray()

    def running():
        if select.select([fd], [], [], 0)[0]:
            output.extend(os.read(fd, 4096))
            assert b"prompt-" not in output, bytes(output)
        for args in Path("/proc").glob("[0-9]*/cmdline"):
            try:
                if args.read_bytes() == expected and args.with_name("cwd").readlink() == Path.cwd():
                    return True
            except (FileNotFoundError, ProcessLookupError, PermissionError):
                continue
        return False

    wait_for(running, 1.5)
    return bytes(output)


def close_shell(pid, fd):
    os.write(fd, b"exit\n")
    status = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
    assert status == 0, f"interactive shell exited with {status}"
    os.close(fd)


def interrupt_commands(cases):
    pid, fd = launch(None, True)
    read_until(fd, b"prompt-0% ")
    for command, duration in cases:
        os.write(fd, (command + "\n").encode())
        output = wait_for_sleep(fd, duration)
        os.write(fd, b"\x03")
        result = output + read_until(fd, b"% ")
        print(command, result, flush=True)
        assert b"prompt-130% " in result, result
        # Unlike the shell builtin, this exercises a new exec RPC with the
        # same terminal descriptors after the interrupted job has gone.
        os.write(fd, b"/bin/true\n")
        resumed = read_until(fd, b"% ")
        assert b"prompt-0% " in resumed, (command, resumed)
    close_shell(pid, fd)


def interactive():
    peer, peer_fd = launch("echo READY; read answer; test \"$answer\" = ok", True)
    read_until(peer_fd, b"READY")
    Path("script").write_text("/bin/sleep 2.02 && echo bad > late\n")
    Path("Makefile").write_text(
        "two:\n\t/bin/sleep 2.04\n\techo bad > late\n"
        "one:\n\t/bin/sleep 2.05 && echo bad > late\n")
    pid, fd = launch(None, True)
    read_until(fd, b"prompt-0% ")
    os.write(fd, b"read line\n")
    time.sleep(.15)
    os.write(fd, b"\x04")
    read_until(fd, b"prompt-1% ")
    os.write(fd, b"read line && test \"$line\" = ok\n")
    time.sleep(.15)
    os.write(fd, b"ok\n")
    read_until(fd, b"prompt-0% ")
    print("PTY read EOF and subsequent input OK", flush=True)
    os.write(fd, b"/bin/sleep 5\n")
    time.sleep(.2)
    os.write(fd, b"\x1a")
    assert b"Stopped" in read_until(fd, b"% ")
    os.write(fd, b"bg\n")
    read_until(fd, b"% ")
    time.sleep(.15)
    os.write(fd, b"jobs\n")
    assert b"Running" in read_until(fd, b"% ")
    os.write(fd, b"fg\n")
    time.sleep(.15)
    os.write(fd, b"\x03")
    read_until(fd, b"prompt-130% ")
    print("PTY stop, bg, fg, interrupt OK", flush=True)
    os.write(fd, b"/bin/true\n")
    read_until(fd, b"prompt-0% ")
    close_shell(pid, fd)
    interrupt_commands([("/bin/sleep 2.01", "2.01"), ("/bin/bash script", "2.02")])
    interrupt_commands([("/bin/sleep 2.03 | /bin/cat", "2.03")])
    interrupt_commands([("make two", "2.04"), ("make one", "2.05")])
    os.write(peer_fd, b"ok\n")
    assert os.waitpid(peer, 0)[1] == 0
    os.close(peer_fd)


def worker_exited(pid):
    try:
        return Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1][0] == "Z"
    except (FileNotFoundError, ProcessLookupError):
        # A worker may disappear either before open() or during the procfs read.
        return True


def forced_cancel():
    # vfork would suspend the caller until the intercepted exec's stand-in exits.
    # A harmless preexec callback forces fork even on Python versions using
    # posix_spawn (which bypasses LD_PRELOAD) or ignoring _USE_VFORK.
    fork_options = dict(preexec_fn=os.getpid)
    # Shell-style numeric codes can also be intentional exits. Test both
    # outcomes across the host IEC bridge before exercising parent cancellation.
    for sig in (signal.SIGKILL, signal.SIGTERM):
        for action, expected in ((f"os._exit({128 + sig})", 128 + sig),
                                 (f"os.kill(os.getpid(), {int(sig)})", -sig)):
            with subprocess.Popen(["python3", "-c", f"import os; print(os.getpid(), flush=True); {action}"],
                                  stdout=subprocess.PIPE, **fork_options) as proc:
                assert int(proc.stdout.readline()) != proc.pid
                status = proc.wait(timeout=4)
                assert status == expected, (action, expected, status)
    print("cancel exit vs signal: 137/-9 and 143/-15 OK", flush=True)
    for i in range(5):
        gate = Path(f"kill{i}.gate")
        pidfile = Path(f"kill{i}.pid")
        proc = subprocess.Popen(["python3", "-c", f"""
import os, time
from pathlib import Path
Path('{pidfile}').write_text(str(os.getpid()))
end = time.monotonic() + 3
while time.monotonic() < end:
    if Path('{gate}').exists():
        Path('after').touch()
        break
    time.sleep(.002)
"""], **fork_options)
        wait_for(lambda: pidfile.exists() and pidfile.stat().st_size)
        worker = int(pidfile.read_text())
        assert worker != proc.pid
        proc.kill()
        assert proc.wait(timeout=4) == -signal.SIGKILL
        gate.touch()
        assert not Path(f"/proc/{worker}").exists()
    print("cancel Python kill after readiness 5/5 OK", flush=True)
    # Kill an exec stand-in, including the window before it polls OP_WAIT.
    for i in range(12):
        gate = Path(f"early{i}.gate")
        task = subprocess.Popen(["/bin/bash", "-c",
            f"echo started > early{i}.start; if test -f {gate}; then echo bad > after; fi; "
            "/bin/sleep 1 && echo bad > late"], **fork_options)
        time.sleep(0 if i < 8 else .25)
        task.terminate()
        assert task.wait(timeout=4) in (-signal.SIGTERM, 143)
        gate.touch()
    # Model subprocess.run(timeout=...) around a build driver and its compiler.
    # A separate session must not allow the grandchild to keep writing.
    try:
        subprocess.run(["/bin/bash", "-c", "python3 worker.py orphan; echo bad > outer"],
                       timeout=1, **fork_options)
    except subprocess.TimeoutExpired:
        assert Path("ready").exists(), "timeout before the compiler started"
        os.unlink("ready")
        compiler = int(Path("worker").read_text())
        assert worker_exited(compiler), "compiler still running"
        print("cancel subprocess timeout OK", flush=True)
    else:
        raise AssertionError("expected build timeout")
    for mode in ("kill", "ignore", "nested", "session", "orphan"):
        script = "python3 worker.py nested; echo bad > late" if mode == "nested" else (
            "exec python3 worker.py " + mode)
        pid, _ = launch(script, False)
        wait_for(lambda: Path("ready").exists())
        os.unlink("ready")
        worker = int(Path("worker").read_text())
        if mode != "kill":
            os.kill(pid, signal.SIGTERM)
        if mode in ("kill", "ignore"):
            if mode == "ignore":
                time.sleep(.15)
            os.kill(pid, signal.SIGKILL)
        status = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
        assert status == (-signal.SIGKILL if mode in ("kill", "ignore") else -signal.SIGTERM), (mode, status)

        wait_for(lambda: worker_exited(worker))
        print("cancel", mode, "OK", flush=True)


def cancel(inner):
    pid, _ = launch("echo $$ >> pids; " + inner, False)
    wait_for(lambda: os.path.exists("ready"))
    os.unlink("ready")
    os.kill(pid, signal.SIGTERM)
    status = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
    print("TERM", inner, status, flush=True)
    assert status == -signal.SIGTERM
    running = [Path("/proc") / p for p in Path("pids").read_text().splitlines()]
    wait_for(lambda: all(not path.exists() for path in running), 1)
    os.unlink("pids")


wait_for(lambda: listening("/tmp/exec_service.sock") and listening("/tmp/tty_service.sock"))
with tempfile.TemporaryDirectory(dir="/var/tmp") as work:
    os.chdir(work)
    # Record the actual leaf, not the PID of its stand-in reported by $!.
    Path("leaf.py").write_text(
        "import os, time\n"
        "with open('pids', 'a') as f: print(os.getpid(), file=f)\n"
        "open('ready', 'w').close()\n"
        "time.sleep(2)\n")
    other, _ = launch("/bin/sleep 2 && echo ok > other", False)
    Path("worker.py").write_text("""
import os, signal, sys, time
from pathlib import Path
mode = sys.argv[1]
if mode in ("session", "orphan"):
    child = os.fork()
    if child:
        os.waitpid(child, 0)
        # The server signals the detached child and its parent separately.
        # A quick reap must not turn the parent into a normal exit before TERM.
        time.sleep(2)
        Path("late").touch()
        sys.exit(1)
    os.setsid()
if mode in ("ignore", "orphan", "nested"):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
Path("worker").write_text(str(os.getpid()))
Path("ready").touch()
time.sleep(2)
Path("late").touch()
""")
    forced_cancel()
    # A normal parent exit is not cancellation. A detached child may finish.
    detached = subprocess.Popen(["/bin/bash", "-c", "(/bin/sleep .3 && echo ok > detached) &"],
                                preexec_fn=os.getpid)
    assert detached.wait(timeout=3) == 0
    wait_for(lambda: Path("detached").exists())
    cancel("python3 leaf.py && echo bad > late")
    cancel("/bin/bash -c 'echo $$ >> pids; python3 leaf.py && echo bad > late'; echo bad > outer")
    cancel("/bin/bash -c 'echo $$ >> pids; python3 leaf.py & wait; echo bad > late'; echo bad > outer")
    for start in ("true", "/bin/true", "/bin/bash -c 'exit 0'"):
        interrupt(start + "; trap 'exit 42' INT; echo READY; read line; exit 7", [42])
    interactive()
    time.sleep(2.1)
    assert os.waitpid(other, 0)[1] == 0 and os.path.exists("other")
    assert not any(Path(name).exists() for name in ("late", "outer", "after"))

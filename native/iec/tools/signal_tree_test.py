"""Run with libiec_preload against the host IEC server, in an isolated container."""
import os
from pathlib import Path
import select
import signal
import socket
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


def interactive():
    peer, peer_fd = launch("echo READY; read answer; test \"$answer\" = ok", True)
    read_until(peer_fd, b"READY")
    Path("script").write_text("/bin/sleep 2 && echo bad > late\n")
    Path("Makefile").write_text(
        "two:\n\t/bin/sleep 2\n\techo bad > late\n"
        "one:\n\t/bin/sleep 2 && echo bad > late\n")
    pid, fd = launch(None, True)
    read_until(fd, b"prompt-0% ")
    for command in ("/bin/sleep 2", "/bin/bash script", "/bin/sleep 2 | /bin/cat",
                    "make two", "make one"):
        os.write(fd, (command + "\n").encode())
        time.sleep(.25)
        os.write(fd, b"\x03")
        result = read_until(fd, b"% ")
        print(command, result, flush=True)
        assert b"prompt-" in result and b"prompt-0% " not in result
        os.write(fd, b"true\n")
        read_until(fd, b"prompt-0% ")
    os.write(fd, b"exit\n")
    assert os.waitpid(pid, 0)[1] == 0
    os.close(fd)
    os.write(peer_fd, b"ok\n")
    assert os.waitpid(peer, 0)[1] == 0
    os.close(peer_fd)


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
    cancel("python3 leaf.py && echo bad > late")
    cancel("/bin/bash -c 'echo $$ >> pids; python3 leaf.py && echo bad > late'; echo bad > outer")
    cancel("/bin/bash -c 'echo $$ >> pids; python3 leaf.py & wait; echo bad > late'; echo bad > outer")
    for start in ("true", "/bin/true", "/bin/bash -c 'exit 0'"):
        interrupt(start + "; trap 'exit 42' INT; echo READY; read line; exit 7", [42])
    interactive()
    time.sleep(2.1)
    assert os.waitpid(other, 0)[1] == 0 and os.path.exists("other")
    assert not os.path.exists("late") and not os.path.exists("outer")

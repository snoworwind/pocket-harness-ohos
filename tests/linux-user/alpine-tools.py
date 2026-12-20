"""Run in the disconnected QEMU build container with an Alpine ARM64 SDK."""
import concurrent.futures
import io
import os
from pathlib import Path
import signal
import subprocess
import sys
import tarfile
import tempfile
import time

sdk = Path(sys.argv[1]).resolve()
host = Path("/tmp/host-lib")
env = dict(IEC_SYSROOT=str(host), IEC_JOB="51", HOME="", LANG="C",
           PATH=f"{sdk}/usr/bin:{sdk}/bin", TMPDIR="",
           GOMAXPROCS="2", GOPROXY="off", CGO_ENABLED="0", GOTELEMETRY="off",
           GOROOT=str(sdk / "usr/lib/go"), TERM="xterm")


def run(program, *args, data=b"", expected=None, status=0, timeout=30):
    image = sdk / program if not program.startswith("./") else Path(program).absolute()
    cmd = [host / "load", "--clean-env", "--root", sdk, image, *args]
    with subprocess.Popen(cmd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, start_new_session=True) as proc:
        try:
            out, err = proc.communicate(data, timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.communicate()
            raise
    if proc.returncode != status or expected is not None and expected != out:
        raise AssertionError((program, proc.returncode, out[-160:], err[-320:]))
    return out


def parallel():
    def one(i):
        run("bin/busybox", "sh", "-c", 'echo "$1" | cat; exit "$2"', "sh",
            str(i), str(i % 7), status=i % 7, expected=f"{i}\n".encode())
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        list(pool.map(one, range(64)))


def archives():
    payload = bytes(range(256)) * 4096
    for tool in ("bin/gzip", "usr/bin/xz", "usr/bin/zstd"):
        packed = run(tool, "-c", data=payload)
        run(tool, "-dc", data=packed, expected=payload)
    Path("文件 a").write_bytes(payload)
    run("bin/tar", "cf", "files.tar", "文件 a")
    run("bin/tar", "xOf", "files.tar", "文件 a", expected=payload)


def c_build():
    Path("hello.c").write_text('#include <stdio.h>\nint main(){puts("42");}\n')
    Path("Makefile").write_text("all: first second\nfirst second:\n\t$(CC) hello.c -o $@\n")
    run("usr/bin/make", "-j2", f"CC={sdk}/usr/bin/gcc --sysroot={sdk}",
        f"SHELL={sdk}/bin/sh", timeout=100)
    for name in ("first", "second"):
        run("./" + name, expected=b"42\n")
    Path("hello.cpp").write_text('#include <iostream>\nint main(){std::cout << 42;}\n')
    run("usr/bin/g++", f"--sysroot={sdk}", "hello.cpp", "-o", "cpphello", timeout=120)
    run("./cpphello", expected=b"42")


def files():
    run("bin/bash", "-ec", """
mkdir '中文 dir'
cd '中文 dir'
printf 'b\\na\\nb\\n' >input
ln -s input link
test "$(readlink link)" = input
test "$(cat link)" = "$(cat input)"
mv link moved
test -L moved
cat moved | sort | uniq | tr -d '\\n'
rm moved
test -f input
""", expected=b"ab")
    run("usr/bin/jq", "-c", ".items | map(. * 2)", data=b'{"items":[12,21]}',
        expected=b"[24,42]\n")


def process_io():
    run("usr/bin/python3", "-c", """
import os, signal, subprocess, sys
data = bytes(range(256))*2048
assert subprocess.check_output(['cat'], input=data) == data
assert subprocess.run(['sh','-c','exit 73']).returncode == 73
p = subprocess.Popen(['sleep','30'])
p.terminate()
assert p.wait(timeout=4) in (-signal.SIGTERM, 143)
try:
    subprocess.run(['does-not-exist-iec'])
except FileNotFoundError:
    pass
else:
    raise AssertionError('missing executable')
print('ok')
""", expected=b"ok\n")


def loopback():
    run("usr/bin/python3", "-c", """
import socket, threading, selectors
with socket.socket() as server:
    server.bind(('127.0.0.1',0))
    server.listen()
    def echo():
        with server.accept()[0] as c:
            c.sendall(c.recv(2))
    t=threading.Thread(target=echo)
    t.start()
    with socket.create_connection(server.getsockname(),timeout=5) as client:
        client.sendall(b'42')
        with selectors.DefaultSelector() as events:
            events.register(client, selectors.EVENT_READ)
            assert events.select(5)
        print(client.recv(2).decode())
    t.join()
""", expected=b"42\n")


def git():
    run("usr/bin/git", "init", "-q", "project")
    Path("project/a").write_text("42")
    run("usr/bin/git", "-C", "project", "add", "a")
    run("usr/bin/git", "-C", "project", "-c", "user.name=Test", "-c",
        "user.email=test@example.invalid", "commit", "-qm", "local")
    run("usr/bin/git", "-C", "project", "show", "HEAD:a", expected=b"42")


def npm():
    with tarfile.open("answer.tgz", "w:gz") as archive:
        for name, data in [("package.json", b'{"name":"answer","version":"1.0.0"}'),
                           ("index.js", b"module.exports=42")]:
            entry = tarfile.TarInfo("package/" + name)
            entry.size = len(data)
            archive.addfile(entry, io.BytesIO(data))
    run("usr/bin/node", "--jitless", sdk / "usr/lib/node_modules/npm/bin/npm-cli.js",
        "install", "--offline", "--ignore-scripts", "--no-bin-links", "--no-audit",
        "--no-fund", "./answer.tgz", timeout=180)
    run("usr/bin/node", "--jitless", "-p", "require('answer')", expected=b"42\n")


def go():
    Path("gohello.go").write_text('package main\nfunc main(){if 6*7!=42 {panic("bad")}}\n')
    run("usr/bin/go", "build", "-p", "1", "-o", "gohello", "gohello.go", timeout=900)
    run("./gohello")


cases = {
    "shell": lambda: run("bin/bash", "-c", 'set -o pipefail; printf "a\\nb\\n" | grep b | wc -l',
                         expected=b"1\n"),
    "parallel": parallel, "files": files, "process-io": process_io, "loopback": loopback,
    "archives": archives,
    "sqlite": lambda: run("usr/bin/sqlite3", "db", "pragma journal_mode=wal; create table t(x);"
                          "insert into t values(42); select * from t; pragma integrity_check;",
                          expected=b"wal\n42\nok\n"),
    "python": lambda: run("usr/bin/python3", "-c", """
import concurrent.futures, hashlib, mmap, socket, subprocess, sqlite3, zlib
with concurrent.futures.ThreadPoolExecutor(4) as t:
    assert sum(t.map(int, ['1']*42)) == 42
with mmap.mmap(-1, 4096) as m:
    m[:2]=b'42'
    assert zlib.decompress(zlib.compress(m[:]))[:2]==b'42'
a,b=socket.socketpair()
a.sendall(b'42')
assert b.recv(2)==b'42'
print(subprocess.check_output(['sh','-c','echo 42']).decode().strip())
""", expected=b"42\n"),
    "node": lambda: run("usr/bin/node", "--jitless", "-e",
                        "require('node:child_process').execFile('sh',['-c','echo 42'],"
                        "(err,out)=>{if(err) throw err;process.stdout.write(out)})", expected=b"42\n"),
    "git": git, "c-build": c_build, "npm": npm, "go": go,
}

failed = []
for name in sys.argv[2:] or cases:
    start = time.monotonic()
    with tempfile.TemporaryDirectory() as work:
        os.chdir(work)
        env.update(HOME=work, TMPDIR=work)
        Path("libqemu-aarch64.so").symlink_to(host / "libqemu-aarch64.so")
        try:
            cases[name]()
            print("PASS", name, round(time.monotonic() - start, 2), flush=True)
        except (OSError, AssertionError, subprocess.TimeoutExpired) as exc:
            failed.append(name)
            print("FAIL", name, str(exc)[:550], flush=True)
        finally:
            os.chdir(host)
sys.exit(bool(failed))

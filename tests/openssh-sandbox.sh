#!/usr/bin/env bash
# Run as root in a disposable Linux Docker container with openssh-server,
# cc and the patched Linux clients. Optional second directory: unpatched
# clients from the same release, to prove the fault injection is effective.
set -euo pipefail
[[ -f /.dockerenv && $EUID == 0 ]] || { echo 'Run in a fresh Docker container' >&2; exit 1; }
bin=$(realpath "${1:?expected directory containing ssh and ssh-keygen}")
# sshd checks ownership and modes of each parent of AuthorizedKeysFile.
work=$(mktemp -d /root/ssh-ohos.XXXXXXXX)
cleanup() {
    if (( $? != 0 )); then tail -n 10 "$work"/*.log 2>/dev/null || :; fi
    if [[ -S ${sock:-} ]]; then ssh_test -O exit "$host" 2>/dev/null || :; fi
    if [[ -n ${SSH_AGENT_PID:-} ]]; then "$bin/ssh-agent" -k >/dev/null || :; fi
    if [[ -n ${master:-} ]]; then kill "$master" 2>/dev/null || :; wait "$master" || :; fi
    if [[ -n ${server:-} ]]; then kill "$server" 2>/dev/null || :; wait "$server" || :; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
unset SSH_AUTH_SOCK SSH_AGENT_PID
umask 022
# Keep a permissive inherited mask, deny hard links, and optionally simulate
# chmod failing or reporting success despite a mode that is still too open.
cc -x c -fPIC -shared -pthread -o "$work/ohos.so" - <<'C'
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>
mode_t umask(mode_t mode) { return 022; }
int link(const char *a, const char *b) { errno = EACCES; return -1; }
int fchmod(int fd, mode_t mode) {
    if (getenv("TEST_DENY_CHMOD")) { errno = EPERM; return -1; }
    return syscall(SYS_fchmod, fd, getenv("TEST_FAKE_CHMOD") ? 0644 : mode);
}

/* IEC leaves safe placeholders at host fd numbers. Mimic an inherited
 * runtime callback reusing those numbers after ssh forks. A separate
 * inherited pipe must still be discarded, even though it is CLOEXEC. */
static int slots[3], extra[2], failure;
enum role { LOG, LISTENER, TRANSPORT, NROLES };
static int target[NROLES], spare[NROLES];
static struct stat original;
static void child(void) {
    struct stat st;
    int sv[2];
    if (failure == 1) _exit(86);
    if (failure == 2) kill(getpid(), SIGKILL);
    if (!fstat(extra[0], &st) && st.st_dev == original.st_dev &&
        st.st_ino == original.st_ino) _exit(87);
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, sv)) _exit(88);
    /* Without -E the first slot can become the transport. With -E,
     * the first and third can become the log and listener instead. */
    if (dup2(sv[0], slots[0]) == -1 || dup2(sv[0], slots[2]) == -1) _exit(89);
    close(sv[0]);
    /* Also clobber active fds outside the inherited placeholder set.
     * Use a different kernel object, even for the log; writes to the
     * damaged log must not be needed to diagnose a failed recovery. */
    if (failure == 3) close(target[LISTENER]);
    if ((failure == 4 || failure == 6) && dup2(sv[1], target[TRANSPORT]) == -1)
        _exit(93);
    if ((failure == 5 || failure == 6) && dup2(sv[1], target[LOG]) == -1)
        _exit(94);
    if (failure == 6) close(target[LISTENER]);
    if (failure == 7 || failure == 8) {
        int role = failure == 7 ? LOG : LISTENER;
        if (dup2(sv[1], target[role]) == -1 ||
            dup2(sv[1], spare[role]) == -1) _exit(95);
    }
    close(sv[1]);
}
static void find_targets(void) {
    if (failure < 3) return;
    for (int fd = 3; fd < 1100; fd++) {
        struct stat st;
        int listening, role;
        socklen_t len = sizeof(listening);
        if (fstat(fd, &st)) continue;
        if (S_ISREG(st.st_mode) && (fcntl(fd, F_GETFL) & O_APPEND))
            role = LOG;
        else if (!getsockopt(fd, SOL_SOCKET, SO_ACCEPTCONN, &listening, &len)) {
            struct sockaddr_storage addr;
            len = sizeof(addr);
            if (getsockname(fd, (struct sockaddr *)&addr, &len)) continue;
            if (listening && addr.ss_family == AF_UNIX) role = LISTENER;
            else if (!listening && addr.ss_family == AF_INET) role = TRANSPORT;
            else continue;
        } else continue;
        if (!target[role]) target[role] = fd;
        else spare[role] = fd;
    }
    if (!target[LISTENER] || !target[TRANSPORT] ||
        ((failure == 5 || failure == 6 || failure == 7) && !target[LOG]))
        _exit(92);
    if ((failure == 7 && !spare[LOG]) || (failure == 8 && !spare[LISTENER]))
        _exit(96);
}
__attribute__((constructor)) static void setup(void) {
    if (!getenv("TEST_IEC_FORK")) return;
    if (getenv("TEST_FAILURE")) failure = atoi(getenv("TEST_FAILURE"));
    for (int i = 0; i < 3; ++i) {
        slots[i] = open("/dev/null", O_RDWR | O_CLOEXEC);
        if (slots[i] < 3) _exit(90);
    }
    if (pipe2(extra, O_CLOEXEC) || fstat(extra[0], &original) ||
        pthread_atfork(find_targets, NULL, child)) _exit(91);
}
C
sandbox() { LD_PRELOAD="$work/ohos.so" "$@"; }
key=$work/id_ed25519
sandbox "$bin/ssh-keygen" -q -t ed25519 -N '' -f "$key"
[[ $(stat -c %a "$key") == 600 ]]
"$bin/ssh-keygen" -y -f "$key" >/dev/null
cp "$key" "$work/original"
for mode in TEST_DENY_CHMOD TEST_FAKE_CHMOD; do
    if sandbox env "$mode=1" "$bin/ssh-keygen" -p -P '' -N test-only -f "$key" >"$work/change.log" 2>&1; then
        echo "unexpected private key write with $mode" >&2; exit 1
    fi
    cmp "$key" "$work/original"
    ! compgen -G "$key.??????" >/dev/null || exit 1
done
sandbox "$bin/ssh-keygen" -p -P '' -N test-only -f "$key" >/dev/null
[[ $(stat -c %a "$key") == 600 ]]
sandbox "$bin/ssh-keygen" -p -P test-only -N '' -f "$key" >/dev/null
echo "Private key creation, rewrite and permission failures passed"

mkdir -p /run/sshd
"$bin/ssh-keygen" -q -t ed25519 -N '' -f "$work/host"
port=22345
cat > "$work/sshd_config" <<EOF
ListenAddress 127.0.0.1
Port $port
HostKey $work/host
PidFile $work/sshd.pid
AuthorizedKeysFile $key.pub
PermitRootLogin prohibit-password
UsePAM yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
AllowUsers root
DisableForwarding yes
EOF
/usr/sbin/sshd -D -e -f "$work/sshd_config" 2>"$work/server.log" &
server=$!
for i in {1..100}; do [[ -s $work/sshd.pid ]] && break; sleep .05; done
[[ -s $work/sshd.pid ]] || { cat "$work/server.log"; exit 1; }
printf '[127.0.0.1]:%s %s\n' "$port" "$(cat "$work/host.pub")" > "$work/known_hosts"
sock=$work/control
opts=(-F /dev/null -oBatchMode=yes -oIdentitiesOnly=yes -i "$key" -p "$port"
      -oStrictHostKeyChecking=yes -oUserKnownHostsFile="$work/known_hosts" -S "$sock")
host=root@127.0.0.1
if [[ -n ${2:-} ]]; then
    sandbox "$2/ssh-keygen" -q -t ed25519 -N '' -f "$work/before"
    [[ $(stat -c %a "$work/before") == 644 ]]
    if sandbox "$2/ssh" "${opts[@]}" -M "$host" true 2>"$work/before.log"; then exit 1; fi
    grep -q 'link mux listener.*Permission denied' "$work/before.log"
    echo "Both failures reproduced on baseline"
fi

# Keep the client in the foreground process group when stdin is a PTY.
ssh_test() { timeout --foreground -k 2 6 env LD_PRELOAD="$work/ohos.so" "$bin/ssh" "${opts[@]}" "$@"; }
# Even a matching key on disk must not hide a failed KnownHostsCommand.
ssh_test -oKnownHostsCommand=/bin/true "$host" true
for command in /bin/false "$work/nonexistent"; do
    rc=0
    ssh_test -oKnownHostsCommand="$command" "$host" true 2>"$work/known.log" || rc=$?
    [[ $rc == 255 ]]
    grep -q 'KnownHostsCommand failed' "$work/known.log"
done
echo "KnownHostsCommand success and fatal failures passed"

# A pre-existing regular file must survive auto-mode's stale-socket check.
printf keep > "$sock"
ssh_test -oControlMaster=auto "$host" true 2>"$work/collision.log"
[[ -f $sock && $(cat "$sock") == keep ]]
rm "$sock"
LD_PRELOAD="$work/ohos.so" "$bin/ssh" "${opts[@]}" -MN "$host" 2>"$work/master.log" &
master=$!
for i in {1..100}; do [[ -S $sock ]] && break; sleep .05; done
[[ -S $sock ]] || { cat "$work/master.log"; exit 1; }
ssh_test -O check "$host"
# Force direct reconnections to fail. Two commands must share the same TCP tuple.
reuse() { ssh_test -oProxyCommand=false -oIdentityAgent=none -T -n "$host" 'echo "$SSH_CONNECTION"'; }
check_background() {
    local first
    ssh_test -O check "$host"
    first=$(reuse)
    [[ -n $first && $(reuse) == "$first" ]]
    ssh_test -O exit "$host"
    for i in {1..100}; do [[ ! -e $sock ]] && break; sleep .02; done
    [[ ! -e $sock ]]
}
first=$(reuse)
[[ -n $first && $(reuse) == "$first" ]]
inode=$(stat -c %i "$sock")
ssh_test -M "$host" true 2>"$work/collision.log"
[[ $(stat -c %i "$sock") == "$inode" && $(reuse) == "$first" ]]
ssh_test -O exit "$host"
# A foreground -N master has no remote command exit status (255).
wait "$master" || [[ $? == 255 ]]
master=
[[ ! -e $sock ]]
! compgen -G "$sock.*" >/dev/null || exit 1
echo "ControlMaster reuse, collision and cleanup passed"

# Exercise both the original -MNf report and the agent + -E retest.
opts+=(-oUpdateHostKeys=no -oForwardAgent=no -oPreferredAuthentications=publickey
       -oConnectTimeout=8 -oServerAliveInterval=10 -oServerAliveCountMax=2)
eval "$("$bin/ssh-agent" -s)" >/dev/null
"$bin/ssh-add" -t 120 "$key"
for log in stderr file; do
    for persist in no 45s; do
        label=$log-$persist
        extra=(-oControlPersist="$persist")
        if [[ $log == file ]]; then
            extra+=(-vvv -E "$work/$label.log")
        else
            extra+=(-oIdentityAgent=none)
        fi
        TEST_IEC_FORK=1 ssh_test -MNf "${extra[@]}" "$host" </dev/null >/dev/null
        [[ $(ssh_test -oProxyCommand=false "$host" 'id -un') == root ]]
        [[ $(ssh_test -vvv -E "$work/client.log" -oProxyCommand=false -T -n "$host" \
            'printf "mux-probe-ok\n"') == mux-probe-ok ]]
        check_background
        if [[ $log == file ]]; then
            grep -q 'Offering public key: .* agent' "$work/$label.log"
            grep -q 'child pid .* ready:' "$work/$label.log"
            grep -q 'Entering interactive session' "$work/$label.log"
            grep -q 'mux_master_process_new_session: got fds' "$work/$label.log"
        fi
        echo "ControlMaster -MNf $label passed"
    done
done

# A successful startup must mean the original connection actually works.
for failure in 3 4 5 6; do
    log=$work/recover-$failure.log
    persist=45s
    if [[ $failure == 5 ]]; then persist=no; fi
    TEST_IEC_FORK=1 TEST_FAILURE=$failure ssh_test -MNf -vvv -E "$log" \
        -oControlPersist="$persist" "$host" </dev/null >/dev/null
    check_background
    grep -q 'Entering interactive session' "$log"
done
grep -Eq 'listener fd [0-9]+ changed during fork: parent fstat=0 .*child fstat=-1 errno=9 .*restored' "$work/recover-3.log"
grep -Eq 'transport-in/out fd [0-9]+ changed during fork: .*child fstat=0 errno=0 .*restored' "$work/recover-4.log"
grep -Eq 'log fd [0-9]+ changed during fork: .*child fstat=0 errno=0 .*restored' "$work/recover-5.log"
[[ $(grep -c 'changed during fork: .*restored' "$work/recover-6.log") == 3 ]]
echo "Closed listener, replaced transport and log recovered; repeated reuse passed"

# No -E or debug mode: the transport may now occupy the first free fd.
# Also cover systems where high-numbered duplicates are unavailable.
(ulimit -Sn 256; TEST_IEC_FORK=1 TEST_FAILURE=4 ssh_test -MNf -oControlPersist=45s "$host")
check_background

for failure in 1 2 7 8; do
    rc=0
    TEST_IEC_FORK=1 TEST_FAILURE=$failure ssh_test -MNf -vvv \
        -E "$work/failure-$failure.log" "$host" || rc=$?
    [[ $rc == 255 && ! -e $sock ]]
done
grep -q 'exited with status 86' "$work/failure-1.log"
grep -q 'killed by signal 9' "$work/failure-2.log"
grep -Eq 'log fd [0-9]+ changed during fork: .*child fstat=0 .*restore_errno=[1-9]' "$work/failure-7.log"
grep -Eq 'listener fd [0-9]+ changed during fork: .*child fstat=0 .*restore_errno=[1-9]' "$work/failure-8.log"
echo "Early exit, signal and double loss reported by parent; failed listener removed"

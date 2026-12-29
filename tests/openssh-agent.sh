#!/usr/bin/env bash
# Offline smoke test for the shipped clients. Use only a disposable identity
# and our own agent, even when the invoking terminal already has one.
set -euo pipefail
umask 077
unset SSH_AUTH_SOCK SSH_AGENT_PID
work=$(mktemp -d "${TMPDIR:-/tmp}/ph-ssh.XXXXXXXX")
cleanup() {
    if [[ -n ${SSH_AGENT_PID:-} ]]; then ssh-agent -k >/dev/null || :; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
export HOME="$work"
mkdir -m 700 "$HOME/.ssh"
printf 'Host smoke\n  HostName 127.0.0.1\n  User iec-smoke\n' > "$HOME/.ssh/config"
ssh -V
ssh -G -T -F "$HOME/.ssh/config" smoke > "$work/effective"
grep -qx 'user iec-smoke' "$work/effective"

# -G validates command-line input and expands the control path offline.
reject_config() {
    local rc=0
    ssh -G -T -F /dev/null "$@" > /dev/null 2>&1 || rc=$?
    [[ $rc == 255 ]] || { echo "unexpected ssh -G status $rc for $*" >&2; exit 1; }
}
reject_config 'smoke*'
reject_config 'user?@smoke'
reject_config -J 'first;hop,last' smoke
reject_config -o 'ProxyJump=first,user;name@middle,last' smoke
control_path() {
    ssh -G -T -F /dev/null -S '/%C/%j' -J "$1" smoke | sed -n 's/^controlpath //p'
}
first=$(control_path 'user@first:2222,last')
second=$(control_path 'user@second:2222,last')
[[ $first == /*/user@first:2222,last && $second == /*/user@second:2222,last ]]
[[ ${first%/*} != "${second%/*}" ]]
echo "OpenSSH command-line validation and ProxyJump control paths passed"

key=$HOME/.ssh/id_ed25519
(umask 022; ssh-keygen -q -t ed25519 -N 'temporary-test-only' -C smoke -f "$key")
[[ $(stat -c %a "$key") == 600 ]] || { echo "unsafe private key mode" >&2; exit 1; }
printf '#!%s\necho temporary-test-only\n' "${IEC_SYSROOT:-}/bin/sh" > "$work/askpass"
chmod 700 "$work/askpass"
agent=$(ssh-agent -s -a "$work/agent.sock" -t 60)
eval "$agent"
[[ $SSH_AUTH_SOCK == "$work/agent.sock" && -S $SSH_AUTH_SOCK ]]
SSH_ASKPASS_REQUIRE=force SSH_ASKPASS="$work/askpass" ssh-add "$key"
ssh-add -T "$key.pub"
ssh-add -L > "$work/loaded"
cmp "$key.pub" "$work/loaded"
ssh-add -d "$key.pub"
status=0
ssh-add -l >/dev/null || status=$?
[[ $status == 1 ]] # Empty agent, distinct from a connection error (2).
echo "OpenSSH agent smoke test passed"

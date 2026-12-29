#!/usr/bin/env bash
# Run on device or against a host build of the patched ripgrep.
set -euo pipefail
rg=${1:-rg}
unset RIPGREP_CONFIG_PATH
report=$("$rg" --pcre2-version)
long=$("$rg" --version)
pattern='^PCRE2 ([0-9]+\.[0-9]+) is available \(JIT is (un)?available\)$'
if [[ ! $report =~ $pattern ]]; then
    echo "Unexpected --pcre2-version output: $report" >&2
    exit 1
fi
version=${BASH_REMATCH[1]}
if ! grep -Fxq -- "$report" <<< "$long"; then
    printf 'Version flags disagree:\n%s\n%s\n' "$report" "$long" >&2
    exit 1
fi
# The engine itself evaluates VERSION, independently of the Rust bindings.
match=$(printf 'YES\nNO\n' | "$rg" --color never -P "^(?(VERSION=$version)YES|NO)$")
if [[ $match != YES ]]; then
    echo "The matching engine disagrees with $report" >&2
    exit 1
fi
echo "$report"

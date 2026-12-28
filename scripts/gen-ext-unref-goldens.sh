#!/bin/bash
# Regenerate tests/fixtures/ext_unref/*.relocs, the #649 goldens: for every leg
# in tests/fixtures/ext_unref/legs.txt, the relocation list (each relocation
# resolved to its symbol's name, section, value and binding by
# tests/helpers/reloc_tuples.py) of the object the given compiler builds.
#
# Usage: scripts/gen-ext-unref-goldens.sh KRC
#
# KRC is a compiler path, never assumed: build it from the commit the goldens
# should describe (the branch's base when they are first made) and name that
# commit in the commit message. The rows compare against the CURRENT compiler
# too, so a golden that only differs from today's output is reported as stale,
# not as the bug.
set -u
KRC=${1:?usage: $0 KRC}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
D="$ROOT/tests/fixtures/ext_unref"
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
rc=0
while read -r name fix flags; do
    case "$name" in ''|'#'*) continue ;; esac
    case "$fix" in examples/*) src="$ROOT/$fix" ;; *) src="$D/$fix" ;; esac
    # shellcheck disable=SC2086
    if ! "$KRC" $flags "$src" -o "$T/$name.o" > "$T/err" 2>&1; then
        echo "$name: $KRC refused it: $(head -1 "$T/err")" >&2; rc=1; continue
    fi
    python3 -B -I "$ROOT/tests/helpers/reloc_tuples.py" relocs "$T/$name.o" > "$D/$name.relocs" || rc=1
    echo "$name: $(wc -l < "$D/$name.relocs") relocations"
done < "$D/legs.txt"
exit $rc

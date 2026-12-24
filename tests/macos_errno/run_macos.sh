#!/bin/bash
# run_macos.sh BINS ARCH -- the #164 and #618 rows, on real macOS (cross-platform.yml, test-macos-x64 and
# test-macos-arm). BINS is the unpacked test-bins artifact; ARCH is x86_64 or arm64.
#
# The bug: a failed Darwin syscall returns a POSITIVE errno with the carry set, and the builtins
# handed it on unchanged, so a failed file_open looked like a valid fd. krc itself then took a
# missing std/io.kr for fd 2, closed its own stderr and exited 1 in silence.
#
# Each row prints PASS or FAIL with what it saw: exit status, bytes on stdout, bytes on stderr.
# Exit 1 on any FAIL, or if a row did not run.
set -u
BINS=$(cd "$1" && pwd); ARCH=$2
P=$BINS/macos-errno
case $ARCH in
    x86_64) KRC=$BINS/krc-macos-x64;   KR=$BINS/kr-macos-x64;   BREW=/usr/local/share/kernrift;    WANT=43 ;;
    arm64)  KRC=$BINS/krc-macos-arm64; KR=$BINS/kr-macos-arm64; BREW=/opt/homebrew/share/kernrift; WANT=47 ;;
    *) echo "run_macos.sh: unknown arch '$ARCH'" >&2; exit 2 ;;
esac
chmod +x "$KRC" "$KR" "$P"/*-"$ARCH"-* || exit 2
D=$(mktemp -d); MADE_BREW=0
cleanup() { [ $MADE_BREW = 0 ] || rm -rf "$BREW"; rm -rf "$D"; }
trap cleanup EXIT
N=0; BAD=0

# go CMD...: run it with a 60 s limit (macOS has no timeout(1)); sets RC, and $D/out, $D/err
go() {
    perl -e 'alarm 60; exec @ARGV or exit 127' "$@" < /dev/null > "$D/out" 2> "$D/err"; RC=$?
    SAW="rc=$RC stdout=$(wc -c < "$D/out" | tr -d ' ') stderr=$(wc -c < "$D/err" | tr -d ' ')"
}
row() { # row NAME OK(0 = pass)
    N=$((N + 1))
    if [ "$2" = 0 ]; then echo "PASS: $1 ($SAW)"; else
        BAD=$((BAD + 1)); echo "FAIL: $1 ($SAW)"; head -c 400 "$D/err" | sed 's/^/    stderr: /'; fi
}
is() { [ "$RC" = "$1" ]; echo $?; }

# --- 1. what a failing builtin returns (calls.kr, lasterr.kr: 42 = -errno, 10 = +errno)
for be in ir legacy; do
    for c in o:file_open_missing r:file_read_badfd w:write_badfd W:file_write_badfd s:file_size_badfd \
             R:syscall_raw_close_badfd l:alloc_failure_still_zero x:exec_process_errno \
             X:exec_process_argv_errno t:time_ns; do
        go "$P/calls-$ARCH-$be" "${c%%:*}"; row "mac_${c#*:}_$be" "$(is 42)"
    done
    # set_executable has no specified result, so look at the file
    : > "$D/plain"; chmod 644 "$D/plain"
    go "$P/calls-$ARCH-$be" c "$D/plain"
    if [ "$RC" = 42 ] && [ -x "$D/plain" ]; then ok=0; else ok=1; fi
    SAW="$SAW executable=$([ -x "$D/plain" ] && echo yes || echo no)"; row "mac_set_executable_$be" $ok
done
go "$P/lasterr-$ARCH-ir"; row mac_sys_last_errno "$(is 42)"

# --- 2. the --debug traps exit 1 (traps.kr: 42 = the trap did not end the process).
# x86_64 IR has no divide trap: the CPU raises #DE by itself.
for be in ir legacy; do
    list=b:bounds
    [ $ARCH-$be = x86_64-ir ] || list="$list d:udiv m:umod D:sdiv M:smod"
    for c in $list; do go "$P/traps-$ARCH-$be" "${c%%:*}"; row "mac_debug_trap_${c#*:}_$be" "$(is 1)"; done
    # #456: a bounds check that passes makes no syscall: stdout is exactly the program's own "xy"
    go "$P/inbounds-$ARCH-$be"
    [ "$RC" = 42 ] && [ "$(cat "$D/out")" = xy ]; row "mac_debug_inbounds_no_syscall_$be" $?
done

# --- 2b. #618: time_ns passes gettimeofday's third argument (gtod.kr: 42 correct, 11 implausible
# time, 12 the sentinel that arg 3 pointed at was overwritten, 13 the raw call failed).
# s: arg 3 = a sentinel's address -- before the fix XNU copied mach_absolute_time into it (12).
# z: arg 3 = 0xb (what iDroid faulted on; real XNU only returned EFAULT). r: gettimeofday by
# syscall_raw with arg 3 = 0, to tell the kernel's own behaviour from the compiler's.
for be in ir legacy; do
    for c in s:sentinel z:small_arg3 r:raw; do
        go "$P/gtod-$ARCH-$be" "${c%%:*}"; SAW="$SAW $(tr '\n' ' ' < "$D/out" | cut -c1-200)"
        row "mac_time_ns_${c#*:}_$be" "$(is 42)"
    done
done

# --- 3. krc itself
# A std left over on the runner would make these rows pass for the wrong reason.
for d in /usr/local/share/kernrift /usr/share/kernrift /opt/homebrew/share/kernrift; do
    if [ -e "$d" ]; then echo "FAIL: $d exists on this runner; the krc rows need it absent"; exit 1; fi
done
mkdir "$D/nohome" "$D/home" "$D/w"; cd "$D/w" || exit 2
# The source of the Homebrew formula's `test do` block (packaging/homebrew/kernrift.rb).
printf 'import "std/io.kr"\nfn main() -> uint64 {\n    return 0\n}\n' > t.kr
printf 'import "std/nosuch164.kr"\nfn main() {\n    exit(0)\n}\n' > missing.kr
printf 'import "std/io.kr"\nfn main() {\n    exit(no_such_function_164())\n}\n' > later.kr
compiles() { # t.kr compiled, silently on stderr, and the fat binary runs under kr
    [ "$RC" = 0 ] && [ ! -s "$D/err" ] && [ -s t.krbo ] || { echo 1; return; }
    perl -e 'alarm 60; exec @ARGV' "$KR" t.krbo < /dev/null > /dev/null 2>&1; echo $?
}
refuses() { # rc 1, no output file, the import named and the candidates listed
    if [ "$RC" = 1 ] && [ ! -e t.krbo ] && grep -q 'cannot open import' "$D/err" \
        && grep -q 'tried:' "$D/err"; then echo 0; else echo 1; fi
}

# The failure users saw: std in Homebrew's prefix, `krc t.kr -o t.krbo` in an otherwise empty dir.
mkdir -p "$(dirname "$BREW")" && mkdir "$BREW" && MADE_BREW=1 && cp -R "$P/std" "$BREW/std" || {
    echo "FAIL: cannot install std in $BREW"; exit 1; }
go env HOME="$D/nohome" "$KRC" t.kr -o t.krbo; row mac_krc_brew_layout "$(compiles)"
rm -rf "$BREW" t.krbo; MADE_BREW=0

# install.sh's layout: std under $HOME/.local/share/kernrift and nowhere else.
mkdir -p "$D/home/.local/share/kernrift" && cp -R "$P/std" "$D/home/.local/share/kernrift/std"
go env HOME="$D/home" "$KRC" t.kr -o t.krbo; row mac_krc_home_lookup "$(compiles)"; rm -f t.krbo
go env HOME="$D/nohome" "$KRC" t.kr -o t.krbo; row mac_krc_home_elsewhere_refused "$(refuses)"; rm -f t.krbo
go env HOME="$D/home" "$KRC" missing.kr -o t.krbo; row mac_krc_missing_import_reports "$(refuses)"; rm -f t.krbo
# stderr must still be open after std/io.kr was looked for beside the source and not found.
go env HOME="$D/home" "$KRC" later.kr -o t.krbo
[ "$RC" = 1 ] && grep -q no_such_function_164 "$D/err"; row mac_krc_stderr_survives_probe $?; rm -f t.krbo
go env HOME="$D/home" "$KRC" /nonexistent/164.kr -o t.krbo
[ "$RC" = 1 ] && grep -q '/nonexistent/164.kr' "$D/err"; row mac_krc_cannot_open_input $?

echo "=== #164 on macOS $ARCH: $N rows (want $WANT), $BAD failed ==="
[ $BAD = 0 ] && [ $N = $WANT ]

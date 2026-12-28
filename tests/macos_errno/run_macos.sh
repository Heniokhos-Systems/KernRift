#!/bin/bash
# run_macos.sh BINS ARCH [darwin_nums] -- the #164, #618, #619, #620, #636, #650 and #637 rows, on real macOS
# (cross-platform.yml, test-macos-x64 and test-macos-arm). BINS is the unpacked test-bins artifact;
# ARCH is x86_64, arm64, or x86_64-rosetta: the x86_64 binaries run under `arch -x86_64` on an
# arm64 Mac (Rosetta; the krc std-layout rows of section 3 are not run there: they need the Intel
# Homebrew prefix, and the Intel job runs them). With a third argument only that section runs
# (the suite runs `darwin_nums` on Linux against stub binaries to check this script's judge).
#
# The bug: a failed Darwin syscall returns a POSITIVE errno with the carry set, and the builtins
# handed it on unchanged, so a failed file_open looked like a valid fd. krc itself then took a
# missing std/io.kr for fd 2, closed its own stderr and exited 1 in silence.
#
# Each row prints PASS or FAIL with what it saw: exit status, bytes on stdout, bytes on stderr.
# Exit 1 on any FAIL, or if a row did not run.
set -u
BINS=$(cd "$1" && pwd); ARCH=$2; ONLY=${3:-}
P=$BINS/macos-errno
RUNP=; A=$ARCH
case $ARCH in
    x86_64) KRC=$BINS/krc-macos-x64;   KR=$BINS/kr-macos-x64;   BREW=/usr/local/share/kernrift;    WANT=55 ;;
    arm64)  KRC=$BINS/krc-macos-arm64; KR=$BINS/kr-macos-arm64; BREW=/opt/homebrew/share/kernrift; WANT=59 ;;
    x86_64-rosetta)
            KRC=$BINS/krc-macos-x64;   KR=$BINS/kr-macos-x64;   BREW=;  WANT=49; RUNP="arch -x86_64"; A=x86_64 ;;
    *) echo "run_macos.sh: unknown arch '$ARCH'" >&2; exit 2 ;;
esac
case $ONLY in
    '') chmod +x "$KRC" "$KR" "$P"/*-"$A"-* || exit 2 ;;
    darwin_nums) WANT=2; chmod +x "$P"/darwin_nums-"$A"-* || exit 2 ;;
    *) echo "run_macos.sh: unknown section '$ONLY'" >&2; exit 2 ;;
esac
D=$(mktemp -d); MADE_BREW=0
cleanup() { [ $MADE_BREW = 0 ] || rm -rf "$BREW"; rm -rf "$D"; }
trap cleanup EXIT
N=0; BAD=0

# go CMD...: run it with a 60 s limit (macOS has no timeout(1)); sets RC, and $D/out, $D/err.
# Under Rosetta the command runs as `arch -x86_64 CMD...`.
go() {
    perl -e 'alarm 60; exec @ARGV or exit 127' $RUNP "$@" < /dev/null > "$D/out" 2> "$D/err"; RC=$?
    SAW="rc=$RC stdout=$(wc -c < "$D/out" | tr -d ' ') stderr=$(wc -c < "$D/err" | tr -d ' ')"
}
row() { # row NAME OK(0 = pass)
    N=$((N + 1))
    if [ "$2" = 0 ]; then echo "PASS: $1 ($SAW)"; else
        BAD=$((BAD + 1)); echo "FAIL: $1 ($SAW)"; head -c 400 "$D/err" | sed 's/^/    stderr: /'; fi
}
is() { [ "$RC" = "$1" ]; echo $?; }

# --- 0. #620 L3: the Darwin numbers (darwin_nums.kr: 42 = every line ok, 1 = a line FAIL). The
# probe's lines are printed in full: a passing run's output is the transcript that
# tests/data/darwin_sysnums.txt's pinned-by column points at (tests/data/darwin_probe/).
for be in ir legacy; do
    go "$P/darwin_nums-$A-$be"
    echo "--- darwin_nums $ARCH $be (rc=$RC):"; sed 's/^/    /' "$D/out"
    row "mac_darwin_nums_$be" "$(is 42)"
done
if [ "$ONLY" = darwin_nums ]; then
    echo "=== darwin_nums on macOS $ARCH: $N rows (want $WANT), $BAD failed ==="
    [ $BAD = 0 ] && [ $N = $WANT ]; exit
fi

# --- 0b. #619: std/time.kr on macOS. Before the fix time_now() passed Linux's clock_gettime, 228
# (arm64: fgetattrlist, which fails, so time_now() was 0 and time_basic.kr exited 2; x86_64: no class
# bit, SIGSYS, rc 140 -- CI run 51700717778, "Bad system call: 12"), and the sleeps passed Linux's
# nanosleep, 35 (fchflags: the sleep returned at once). time_basic.kr: OK and exit 0 (time_now is
# time_ns, the sleeps last at least what was asked). w_sleep.kr: a 200 ms sleep, timed by the wall
# clock and by time_ns (42 correct, 21 / 22 short by the wall clock / time_ns, 23 2 s or more,
# 13 a raw gettimeofday failed).
for be in ir legacy; do
    go "$P/time_basic-$A-$be"; row "mac_time_basic_$be" "$(is 0)"
    go "$P/w_sleep-$A-$be"; SAW="$SAW $(tr '\n' ' ' < "$D/out" | cut -c1-120)"
    row "mac_w_sleep_$be" "$(is 42)"
done

# --- 0c. three programs the Linux suite can only build for macOS.
# device_narrow_width (#636, tests/diff/corpus): no mapping at its fixed device address is possible
# under __PAGEZERO, so the mac slices print the skip line and exit 0 before touching the device.
# The tutorial pager (#650, examples/tutorial-btree): with Darwin's open/ftruncate/mmap/msync/close
# numbers it writes a 64 KiB db (argv[1]) that survives msync + reopen (exit 1 open, 2 msync, 3
# reopen, 4 magic, 5 value, 6 page 1). read_line with stdin a pipe (#637/#644/#645/#655,
# tests/fixtures/io_read_line_eof.kr): the first byte picks the case; one row for every case.
# MAC_RL_CASES is the suite's IO637_CASES, Linux input and want (row
# macos_probes_build_and_runner_parses checks the two lists agree).
MAC_DNW_OK='device access not supported on macOS (__PAGEZERO covers the fixed address)'
MAC_PAGER_OK='pager: pages 0 and 1 survived msync + reopen at 8 KiB stride'
MAC_RL_CASES=(
    'Aab|len=2 hex=6162;'
    'A|len=0 hex=;'
    'Bx\n7|len=1 hex=78;int=7;'
    'C12\r\nab\r\n|int=12;len=2 hex=6162;'
    'Aa\rb\n|len=3 hex=610d62;'
    'Aab\r|len=2 hex=6162;'
    'D7\r\n8\n|int=7;int=8;'
    'Eabcd\r\n|len=2 hex=6162;len=2 hex=6364;'
    'Fab\r\n|len=3 hex=61620d;len=0 hex=;'
    'G|null;'
)
for be in ir legacy; do
    go "$P/device_narrow_width-$A-$be"
    [ "$RC" = 0 ] && [ "$(cat "$D/out")" = "$MAC_DNW_OK" ]; row "mac_device_narrow_width_message_$be" $?
    rm -f "$D/t.db"; go "$P/pager-$A-$be" "$D/t.db"
    SZ=$(wc -c < "$D/t.db" 2> /dev/null | tr -d ' '); SAW="$SAW db=${SZ:-absent}"
    [ "$RC" = 0 ] && [ "$(cat "$D/out")" = "$MAC_PAGER_OK" ] && [ "${SZ:-0}" = 65536 ]; row "mac_tutorial_pager_$be" $?
    rl=""; n=0
    for c in "${MAC_RL_CASES[@]}"; do
        inp=${c%%|*}; want=${c#*|}; n=$((n + 1))
        printf "$inp" | perl -e 'alarm 60; exec @ARGV or exit 127' $RUNP "$P/io_read_line_eof-$A-$be" > "$D/out" 2> "$D/err"; RC=$?
        got=$(tr '\n' ';' < "$D/out")
        [ "$RC" = 0 ] && [ "$got" = "$want" ] || rl="$rl [$inp] got '$got' rc=$RC;"
    done
    SAW="$n cases, stdin a pipe${rl:+:$rl}"; [ -z "$rl" ]; row "mac_read_line_pipe_$be" $?
done

# --- 1. what a failing builtin returns (calls.kr, lasterr.kr: 42 = -errno, 10 = +errno)
for be in ir legacy; do
    for c in o:file_open_missing r:file_read_badfd w:write_badfd W:file_write_badfd s:file_size_badfd \
             R:syscall_raw_close_badfd l:alloc_failure_still_zero x:exec_process_errno \
             X:exec_process_argv_errno t:time_ns; do
        go "$P/calls-$A-$be" "${c%%:*}"; row "mac_${c#*:}_$be" "$(is 42)"
    done
    # set_executable has no specified result, so look at the file
    : > "$D/plain"; chmod 644 "$D/plain"
    go "$P/calls-$A-$be" c "$D/plain"
    if [ "$RC" = 42 ] && [ -x "$D/plain" ]; then ok=0; else ok=1; fi
    SAW="$SAW executable=$([ -x "$D/plain" ] && echo yes || echo no)"; row "mac_set_executable_$be" $ok
done
go "$P/lasterr-$A-ir"; row mac_sys_last_errno "$(is 42)"

# --- 2. the --debug traps exit 1 (traps.kr: 42 = the trap did not end the process).
# x86_64 IR has no divide trap: the CPU raises #DE by itself.
for be in ir legacy; do
    list=b:bounds
    [ $A-$be = x86_64-ir ] || list="$list d:udiv m:umod D:sdiv M:smod"
    for c in $list; do go "$P/traps-$A-$be" "${c%%:*}"; row "mac_debug_trap_${c#*:}_$be" "$(is 1)"; done
    # #456: a bounds check that passes makes no syscall: stdout is exactly the program's own "xy"
    go "$P/inbounds-$A-$be"
    [ "$RC" = 42 ] && [ "$(cat "$D/out")" = xy ]; row "mac_debug_inbounds_no_syscall_$be" $?
done

# --- 2b. #618 / #621: time_ns (gtod.kr: 42 correct, 11 implausible time -- 0 or going backwards,
# 12 the sentinel that arg 3 pointed at was overwritten, 13 a raw gettimeofday failed, 14 the 200 ms
# select() slept under 150 ms of wall time, 15 the monotonic delta is 10% or more off the wall delta).
# s: arg 3 = a sentinel's address -- before #618 XNU copied mach_absolute_time into it (12).
# z: arg 3 = 0xb (what iDroid faulted on; real XNU only returned EFAULT). r: gettimeofday by
# syscall_raw with arg 3 = 0, to tell the kernel's own behaviour from the compiler's.
for be in ir legacy; do
    for c in s:sentinel z:small_arg3 r:raw; do
        go "$P/gtod-$A-$be" "${c%%:*}"; SAW="$SAW $(tr '\n' ' ' < "$D/out" | cut -c1-200)"
        row "mac_time_ns_${c#*:}_$be" "$(is 42)"
    done
done

# --- 3. krc itself (not under Rosetta: see the top)
if [ -z "$BREW" ]; then
    echo "=== #164 on macOS $ARCH: $N rows (want $WANT), $BAD failed (section 3 is not run under Rosetta) ==="
    [ $BAD = 0 ] && [ $N = $WANT ]; exit
fi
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

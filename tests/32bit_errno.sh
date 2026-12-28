#!/usr/bin/env bash
# A failed syscall on a 32-bit target is a 64-bit -errno (#451), and a negative number next to it
# keeps its sign when it is widened (#461). x86, arm32 and riscv32; PE32 where wine is installed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/helpers/test_tmp.sh"
. "$ROOT/tests/helpers/qemu_bin.sh"
. "$ROOT/tests/helpers/xtensa_boot.sh"
KRC="${1:?usage: $0 <path-to-krc>}"
KRC="$(realpath "$KRC")"
FX="$ROOT/tests/fixtures/errno32"
WINE_RUN="$ROOT/tests/helpers/wine/wine"   # no display, no GPU
TMP="$(mktemp -d "$(kr_test_root "$ROOT")/kr_32bit_errno.XXXXXX")"
export TMPDIR="$TMP"   # child mktemp / tempfile stay in the run's scratch dir (#534)
. "$ROOT/tests/helpers/wine/prefix.sh"
trap 'kr_wine_prefix_stop "$TMP/wpfx"; rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
SKIP=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }
skip() { echo "  [SKIP] $1"; SKIP=$((SKIP + 1)); }

QEMU_ARM="$(qemu_bin arm || true)"
QEMU_RV32="$(qemu_bin riscv32 || true)"
QEMU_I386=""
if [ "$(uname -m)" != x86_64 ]; then QEMU_I386="$(qemu_bin i386 || true)"; fi
if [ -z "$QEMU_ARM" ] || [ -z "$QEMU_RV32" ]; then echo "error: qemu-arm and qemu-riscv32 are needed" >&2; exit 1; fi
emu() { case "$1" in x86) echo "$QEMU_I386" ;; arm32) echo "$QEMU_ARM" ;; riscv32) echo "$QEMU_RV32" ;; esac; }
# The PE32 rows' Wine prefix, made once here under its own limit, so that a row's
# limit need not fit a wineboot (#534). The helper's prefix root is this run's
# scratch dir; the suite's start log, when there is one, is not this script's.
# The EXIT trap stops the prefix's wineserver before the rm, which would race
# its registry save on exit and leave *.reg files behind.
export KR_WINE_PREFIX_ROOT="$TMP"; unset KR_WINE_START_LOG
WINE_INIT=""   # why the prefix could not be made: the Wine rows fail with it
if command -v wine > /dev/null 2>&1; then
    WINEDEBUG=-all WINEPREFIX="$TMP/wpfx" timeout 300 "$WINE_RUN" wineboot -i > "$TMP/wineboot.log" 2>&1 \
        || WINE_INIT="the Wine prefix was not made: wineboot -i rc $? ($(tail -n 1 "$TMP/wineboot.log"))"
fi

# run_one ARCH SOURCE FLAGS...: sets RC (or "build") and OUT (one line)
run_one() {
    local a=$1 src=$2; shift 2
    local os=--target=linux
    case " $* " in *" --target="* | *" --freestanding "*) os="" ;; esac
    rm -f "$TMP/prog"
    # shellcheck disable=SC2086
    if ! "$KRC" --arch="$a" $os "$@" "$src" -o "$TMP/prog" > /dev/null 2> "$TMP/err"; then
        RC=build; OUT="$(grep 'error:' "$TMP/err" | head -n 1 || true)"; return
    fi
    chmod +x "$TMP/prog"
    RC=0
    (cd "$TMP" && timeout 60 $(emu "$a") ./prog) > "$TMP/out" 2> /dev/null || RC=$?
    OUT="$(tr '\n' ' ' < "$TMP/out" | { head -c 300; cat > /dev/null; })"
}

# row NAME SOURCE WANT_RC WANT_OUT ARCHES [FLAGS]: WANT_OUT "-" is not compared
row() {
    local name=$1 src=$2 wrc=$3 wout=$4 arches=$5 a why=""; shift 5
    for a in $arches; do
        run_one "$a" "$src" "$@"
        if [ "$RC" != "$wrc" ] || { [ "$wout" != - ] && [ "$OUT" != "$wout" ]; }; then why="$why [$a: rc $RC: $OUT]"; fi
    done
    if [ -z "$why" ]; then ok "$name"; else fail "$name:$why"; fi
}
ALL="x86 arm32 riscv32"

row "E1_results (each builtin fails once)" "$FX/results.kr" 42 - "$ALL"

# mmap2 is 192 on x86 and arm32, 222 on riscv32.
E2_BAD=""
for A in $ALL; do
    NR=192; if [ "$A" = riscv32 ]; then NR=222; fi
    sed "s/NR_MMAP/$NR/" "$FX/high_mmap.kr" > "$TMP/high_mmap.kr"
    sed -i "s#\"\.\./\.\./\.\./std/#\"$ROOT/std/#" "$TMP/high_mmap.kr"
    run_one "$A" "$TMP/high_mmap.kr"
    [ "$RC" = 42 ] || E2_BAD="$E2_BAD [$A: rc $RC: $OUT]"
done
if [ -z "$E2_BAD" ]; then ok "E2_high_mmap (an address above 0x80000000 is not an error; EEXIST is)"; else fail "E2_high_mmap:$E2_BAD"; fi

row "E3_consumers" "$FX/consumers.kr" 42 - "$ALL"
row "E3o_results_O0" "$FX/results.kr" 42 - "$ALL" --O0
row "E3o_consumers_O0" "$FX/consumers.kr" 42 - "$ALL" --O0

# E4. riscv32 uses _llseek, so file_size has 64 bits of its own.
E4_BAD=""
for N in 4294965248 5000000000; do
    truncate -s "$N" "$TMP/sparse.dat"
    sed -e "s#PATH#sparse.dat#" -e "s/WANT/$N/" "$FX/sparse_size.kr" > "$TMP/sparse.kr"
    run_one riscv32 "$TMP/sparse.kr"
    [ "$RC" = 42 ] || E4_BAD="$E4_BAD [$N: rc $RC]"
done
if [ -z "$E4_BAD" ]; then ok "E4_riscv32_file_size (sparse files past 2 and 4 GiB)"; else fail "E4_riscv32_file_size:$E4_BAD"; fi

# E5, E6. Win32: INVALID_HANDLE_VALUE and INVALID_FILE_SIZE are the only failures, as -1.
cat > "$TMP/pe.kr" << 'EOF'
import "std/io.kr"
fn main() -> uint32 {
    uint64 f = file_open("no_such_file.dat", 0)
    if f != 0 - 1 || is_errno(f) != 1 { return 1 }
    uint64 s = file_size(0x7777)
    if s != 0 - 1 || is_errno(s) != 1 { return 2 }
    uint64 b = file_open("sparse.dat", 0)
    if b > 0xFFFF { return 3 }
    uint64 n = file_size(b)
    if n != 4294965248 || (n >> 32) != 0 { return 4 }
    return 42
}
EOF
sed -i "s#\"std/#\"$ROOT/std/#" "$TMP/pe.kr"
if ! "$KRC" --arch=x86 --target=windows "$TMP/pe.kr" -o "$TMP/pe.exe" > /dev/null 2> "$TMP/err"; then
    fail "E5_pe32 (build: $(head -n 1 "$TMP/err"))"
elif [ -n "$WINE_INIT" ]; then
    fail "E5_pe32 ($WINE_INIT)"
elif command -v wine > /dev/null 2>&1; then
    truncate -s 4294965248 "$TMP/sparse.dat"
    RC=0
    (cd "$TMP" && WINEDEBUG=-all WINEPREFIX="$TMP/wpfx" timeout 60 "$WINE_RUN" ./pe.exe) > /dev/null 2>&1 || RC=$?
    if [ "$RC" = 42 ]; then ok "E5_pe32 (failed file_open and file_size are -1; a size above 2 GiB is not)"; else fail "E5_pe32 (rc $RC)"; fi
else
    skip "E5_pe32 (builds; wine not installed)"
fi
rm -f "$TMP/sparse.dat"

# E7. krc itself, running on a 32-bit host: std imports resolve, output equals the 64-bit krc's.
printf 'import "%s/std/io.kr"\nimport "%s/std/sys.kr"\nfn main() -> uint32 { println_str("hi") return 42 }\n' "$ROOT" "$ROOT" > "$TMP/imp.kr"
printf 'import "%s/no_such_module.kr"\nfn main() { exit(0) }\n' "$TMP" > "$TMP/noimp.kr"
if [ ! -f "$ROOT/build/krc.kr" ]; then make -C "$ROOT" build/krc.kr > /dev/null; fi
for A in x86 arm32; do
    WHY=""
    if ! "$KRC" --arch="$A" --target=linux "$ROOT/build/krc.kr" -o "$TMP/krc_$A" > /dev/null 2> "$TMP/err"; then WHY="krc does not build: $(grep error: "$TMP/err" | head -n 1 || true)"
    else
        chmod +x "$TMP/krc_$A"
        for T in x86_64 arm64 riscv32; do
            rm -f "$TMP/o32" "$TMP/o64"
            "$KRC" --arch="$T" "$TMP/imp.kr" -o "$TMP/o64" > /dev/null 2>&1 || WHY="$WHY [$T: 64-bit build failed]"
            timeout 120 $(emu "$A") "$TMP/krc_$A" --arch="$T" "$TMP/imp.kr" -o "$TMP/o32" > "$TMP/err" 2>&1 || true
            cmp -s "$TMP/o32" "$TMP/o64" || WHY="$WHY [$T: $(grep error "$TMP/err" | head -n 1 || true)]"
        done
        timeout 60 $(emu "$A") "$TMP/krc_$A" --arch=x86_64 "$TMP/noimp.kr" -o "$TMP/o32" > "$TMP/err" 2>&1 || true
        grep -q "error: cannot open import: .*no_such_module.kr" "$TMP/err" || WHY="$WHY [missing import: $(head -n 1 "$TMP/err")]"
        if command -v python3 > /dev/null; then
            # shellcheck disable=SC2046
            python3 "$ROOT/tests/check_options.py" "$TMP/krc_$A" "$TMP" $(emu "$A") > "$TMP/err" 2>&1 || WHY="$WHY [options: $(head -n 3 "$TMP/err" | tr '\n' ' ')]"
            # shellcheck disable=SC2046
            python3 "$ROOT/tests/apk/check_backup.py" "$TMP/krc_$A" "$TMP" --like "$KRC" $(emu "$A") > "$TMP/err" 2>&1 || WHY="$WHY [backup rules: $(head -n 3 "$TMP/err" | tr '\n' ' ')]"
        fi
    fi
    if [ -z "$WHY" ]; then ok "E7_krc_on_$A"; else fail "E7_krc_on_$A:$WHY"; fi
done

# E8. exec_process has no lowering here; nothing must be written.
printf 'fn main() { exit(exec_process("/bin/true")) }\n' > "$TMP/exec.kr"
E8_BAD=""
for A in $ALL; do
    run_one "$A" "$TMP/exec.kr"
    if [ "$RC" != build ] || [ -e "$TMP/prog" ]; then E8_BAD="$E8_BAD [$A: rc $RC]"; fi
done
if [ -z "$E8_BAD" ]; then ok "E8_exec_process_refused"; else fail "E8_exec_process_refused:$E8_BAD"; fi

# E9. Programs this work must not touch, by md5. These are the bytes of the compiler BEFORE #451.
# To re-pin: only in a commit that is meant to move them, from that commit's own build, after the
# mover list has been checked against the parent.
printf 'fn main() -> uint32 { println_str("hello") println(7) return 42 }\n' > "$TMP/hello.kr"
printf 'fn main() { exit(3) }\n' > "$TMP/fsexit.kr"
sed 's/DONE/s = code/' "$FX/bare.kr" > "$TMP/barext.kr"
E9_BAD=""
pin() {   # want, label, flags..., source last
    local want=$1 label=$2 got; shift 2
    rm -f "$TMP/pin"
    "$KRC" "$@" -o "$TMP/pin" > /dev/null 2>&1 || true
    got="$(md5sum < "$TMP/pin" 2> /dev/null | cut -c 1-32 || true)"
    [ "$got" = "$want" ] || E9_BAD="$E9_BAD [$label: $got]"
}
pin eb858ac20c22280b969f0ce750179350 x86 --arch=x86 --target=linux "$TMP/hello.kr"
pin 0c62fd84ca6d7fe80b08cc618a84f608 arm32 --arch=arm32 --target=linux "$TMP/hello.kr"
pin 252176f2064bd304e694cf4970cae1dc riscv32 --arch=riscv32 --target=linux "$TMP/hello.kr"
pin bd1e6e4185355c6cbc72dceea0c3bf3f "riscv32 freestanding exit" --arch=riscv32 --freestanding "$TMP/fsexit.kr"
pin c2f010f42db0106f669c37b530b727d1 "xtensa negative literals" --arch=xtensa --freestanding "$TMP/barext.kr"
if [ -z "$E9_BAD" ]; then ok "E9_untouched_outputs"; else fail "E9_untouched_outputs:$E9_BAD"; fi

row "E10_negative_literals" "$FX/neg_literals.kr" 42 "0 " "$ALL"
row "E10o_negative_literals_O0" "$FX/neg_literals.kr" 42 "0 " "x86 arm32" --O0
row "E13_32bit_variables" "$FX/narrow.kr" 255 - "$ALL"
row "E14_inlined" "$FX/inlined.kr" 0 "20 " "$ALL"
row "E15_std_wrappers" "$FX/std_errno.kr" 42 - "$ALL"
row "E16_call_ptr" "$FX/call_ptr.kr" 6 - "$ALL"
row "E18_wide_forms" "$FX/wide_forms.kr" 42 "" "$ALL"
row "E18o_wide_forms_O0" "$FX/wide_forms.kr" 42 "" "x86 arm32" --O0
row "E18n_wide_forms_no_coalesce" "$FX/wide_forms.kr" 42 "" "$ALL" --no-coalesce

# E17. A file-backed mmap2 of page 1: descriptor and offset are arguments 5 and 6 (#463).
{ head -c 4096 /dev/zero | tr '\0' A; head -c 4096 /dev/zero | tr '\0' B; } > "$TMP/pages.dat"
E17_BAD=""
for A in $ALL; do
    NR=192; if [ "$A" = riscv32 ]; then NR=222; fi
    for FL in "" --O0; do
        sed -e "s/ = NR_MMAP/ = $NR/" -e "s/, PG_OFF)/, 1)/" -e "s#\"\.\./\.\./\.\./std/#\"$ROOT/std/#" "$FX/mmap_file.kr" > "$TMP/mmap_file.kr"
        # shellcheck disable=SC2086
        run_one "$A" "$TMP/mmap_file.kr" $FL
        [ "$RC" = 42 ] || E17_BAD="$E17_BAD [$A $FL: rc $RC]"
    done
done
if [ -z "$E17_BAD" ]; then ok "E17_six_syscall_arguments"; else fail "E17_six_syscall_arguments:$E17_BAD"; fi

# E24, E25. syscall_raw may be a clone: nothing may be kept on the stack across it.
E24_BAD=""
for A in $ALL; do
    case "$A" in
        x86)     NRS="s/NR_EXIT/1/; s/NR_CLONE/120/; s/NR_MMAP/192/; s/GAP)/64)/" ;;
        arm32)   NRS="s/NR_EXIT/1/; s/NR_CLONE/120/; s/NR_MMAP/192/; s/ - GAP)/)/" ;;
        riscv32) NRS="s/NR_EXIT/93/; s/NR_CLONE/220/; s/NR_MMAP/222/; s/ - GAP)/)/" ;;
    esac
    sed "$NRS" "$FX/clone.kr" > "$TMP/clone.kr"
    run_one "$A" "$TMP/clone.kr"
    [ "$RC" = 42 ] || E24_BAD="$E24_BAD [$A: rc $RC]"
done
if [ -z "$E24_BAD" ]; then ok "E24_clone (the child has the parent's registers)"; else fail "E24_clone:$E24_BAD"; fi
row "E25_naked_syscall_arm32" "$FX/naked_syscall.kr" 42 "" arm32

# E19. Without an OS: exit through a raw Linux syscall, so qemu-user or the host can run it.
DONE_X86='s/DONE/asm { "0xB8 0x01 0x00 0x00 0x00"; "0xCD 0x80" } in(code -> ebx) clobbers(eax)/'
DONE_ARM32='s/DONE/asm { "0xE3A07001"; "0xEF000000" } in(code -> r0)/'
bare_row() {
    local a fl bad=""
    sed "$DONE_X86" "$2" > "$TMP/bare_x86.kr"
    sed "$DONE_ARM32" "$2" > "$TMP/bare_arm32.kr"
    for a in x86 arm32; do for fl in --target=none --freestanding; do
        run_one "$a" "$TMP/bare_$a.kr" "$fl"
        [ "$RC" = 42 ] || bad="$bad [$a $fl: rc $RC]"
    done; done
    if [ -z "$bad" ]; then ok "$1"; else fail "$1:$bad"; fi
}
bare_row "E19_bare_metal" "$FX/bare.kr"

# E20, E21. The value of && and || is the right operand, all 64 bits of it.
row "E20_and_or_64bit" "$FX/logic64.kr" 42 - "$ALL"
row "E20o_and_or_64bit_O0" "$FX/logic64.kr" 42 - "$ALL" --O0
row "E20n_and_or_64bit_no_coalesce" "$FX/logic64.kr" 42 - "$ALL" --no-coalesce
xt_row() {
    if ! command -v qemu-system-xtensa > /dev/null 2>&1; then skip "$1 (qemu-system-xtensa not installed)"; return; fi
    RC=build
    if "$KRC" --arch=xtensa --freestanding "$2" -o "$TMP/xt.elf" > /dev/null 2>&1; then
        RC=0; xt_boot 20 "$TMP/xt.elf" > /dev/null 2>&1 || RC=$?
    fi
    if [ "$RC" = 42 ]; then ok "$1"; else fail "$1 (rc $RC)"; fi
}
xt_row "E20x_and_or_64bit_xtensa" "$FX/logic64.kr"
row "E20s_and_or_signed" "$FX/logic_signed.kr" 42 "" "$ALL"
xt_row "E20sx_and_or_signed_xtensa" "$FX/logic_signed.kr"
bare_row "E20b_and_or_64bit_bare_metal" "$FX/bare_logic.kr"
row "E21_and_or_float_errno_negative" "$FX/logic_wide.kr" 42 - "$ALL"

# E22. A type alias resolved by size: one word for an alias of uint64, an integer for one of f64.
row "E22_wide_alias" "$FX/alias.kr" 42 "5:7 5:7 5:7 5:7 0:9 5:8 10:15 5:7 0:7 0:0 5:7 0:0 5:7 1 16 11111 " "$ALL"

# E22l. The alias on one line, the name it declares on the next; and an alias used as a name.
row "E22l_alias_on_its_own_line" "$FX/alias_lines.kr" 42 "156555 15551555551 023 615738 " "$ALL"
row "E22n_type_or_name" "$FX/alias_names.kr" 42 "36766 1666646 626 " "$ALL"
row "E22s_alias_after_a_statement" "$FX/alias_statements.kr" 42 "765537 5558 5529 61055 " "$ALL"
row "E22f_alias_in_the_first_declaration" "$FX/alias_first.kr" 42 "" "$ALL"
row "E22h_alias_in_the_first_declaration_f32" "$FX/alias_first_f32.kr" 42 "" "$ALL"
row "E22o_loop_variable_or_struct_named_like_an_alias" "$FX/alias_for.kr" 42 "1 2 3 1 2 3 1 2 3 1 1 1 2 2 2 12 0 5 " "$ALL"

# E22t. Telling a type from a name takes time in proportion to the length of the function: 24000
# declarations with an alias against the plain type. The error at the end stops after the parser.
long_fn() {   # TYPE FILE
    awk -v t="$1" 'BEGIN { print "type Big = uint64\ntype W = uint32\nfn main() {"
        for (i = 0; i < 12000; i++) print "W k"
        for (i = 0; i < 12000; i++) print t " b\nW j"
        print ")" }' > "$2"
}
parse_ms() {
    local s e
    s=$(date +%s%N); timeout 60 "$KRC" --arch=x86 --target=linux "$1" -o "$TMP/prog" > /dev/null 2> "$TMP/err" || true
    e=$(date +%s%N); echo $(((e - s) / 1000000))
}
long_fn uint64 "$TMP/long_plain.kr"; long_fn Big "$TMP/long_alias.kr"
MS_P=$(parse_ms "$TMP/long_plain.kr"); MS_A=$(parse_ms "$TMP/long_alias.kr")
if ! grep -q "unexpected ')'" "$TMP/err"; then fail "E22t_alias_time (no parse error: $(head -n 1 "$TMP/err"))"
elif [ "$MS_A" -le $((MS_P * 2 + 500)) ]; then ok "E22t_alias_time"
else fail "E22t_alias_time ($MS_A ms, plain type $MS_P ms)"; fi

# E22g. A type parameter with the name of an alias is not the alias. `00` and `50`: a generic takes
# one word, called or inlined (#670; the inlined copy used to pass a 64-bit argument on whole).
row "E22g_type_parameter_hides_alias" "$FX/alias_generic.kr" 42 "11 42 4294967280 4294967280 111 00 1155 50 " "$ALL"

# E23. `n - 1` with n = 0 is the number `0 - 1` is, however it gets to 64 bits.
row "E23_subtraction_below_zero" "$FX/sub_wide.kr" 42 "42 0 " "$ALL"
row "E23o_subtraction_below_zero_O0" "$FX/sub_wide.kr" 42 "42 0 " "$ALL" --O0
row "E23n_subtraction_no_coalesce" "$FX/sub_wide.kr" 42 "42 0 " "$ALL" --no-coalesce

# E26. A printed uint64 or int64 has all its digits.
P64="21474836481 -5 -9223372036854775808 18446744073709551615 9223372036854775807 21474836481"
P64="$P64  21474836481|-5|-7|4294967294|18446744073709551615 21474836481 -5 4294967294 21474836481 0 7158278827 -576460752303423488 -3 0 "
row "E26_print_64bit" "$FX/print64.kr" 42 "$P64" "$ALL"
row "E26o_print_64bit_O0" "$FX/print64.kr" 42 "$P64" "$ALL" --O0
row "E26n_print_64bit_no_coalesce" "$FX/print64.kr" 42 "$P64" "$ALL" --no-coalesce
if ! "$KRC" --arch=x86 --target=windows "$FX/print64.kr" -o "$TMP/p64.exe" > /dev/null 2> "$TMP/err"; then
    fail "E26w_print_64bit_pe32 (build: $(head -n 1 "$TMP/err"))"
elif [ -n "$WINE_INIT" ]; then
    fail "E26w_print_64bit_pe32 ($WINE_INIT)"
elif command -v wine > /dev/null 2>&1; then
    RC=0
    (cd "$TMP" && WINEDEBUG=-all WINEPREFIX="$TMP/wpfx" timeout 60 "$WINE_RUN" ./p64.exe) > "$TMP/out" 2> /dev/null || RC=$?
    OUT="$(tr -d '\r' < "$TMP/out" | tr '\n' ' ')"
    if [ "$RC" = 42 ] && [ "$OUT" = "$P64" ]; then ok "E26w_print_64bit_pe32"; else fail "E26w_print_64bit_pe32 (rc $RC: $OUT)"; fi
else
    skip "E26w_print_64bit_pe32 (builds; wine not installed)"
fi

# E26b. Without an operating system, through the program's own `write` and `alloc`.
E26_BAD=""
bare_print() {   # ARCH BODY-OF-done: builds $TMP/bp
    sed "s/DONE/$2/" "$FX/print64_bare.kr" > "$TMP/bp.kr"; rm -f "$TMP/bp"; RC=build
    if "$KRC" --arch="$1" --target=none "$TMP/bp.kr" -o "$TMP/bp" > /dev/null 2>&1; then chmod +x "$TMP/bp"; RC=0; fi
}
bare_print x86 "${DONE_X86:7:-1}"
if [ "$RC" = 0 ]; then timeout 20 $QEMU_I386 "$TMP/bp" > /dev/null 2>&1 || RC=$?; fi
[ "$RC" = 42 ] || E26_BAD="$E26_BAD [x86: rc $RC]"
bare_print arm32 "${DONE_ARM32:7:-1}"
if [ "$RC" = 0 ]; then timeout 20 "$QEMU_ARM" "$TMP/bp" > /dev/null 2>&1 || RC=$?; fi
[ "$RC" = 42 ] || E26_BAD="$E26_BAD [arm32: rc $RC]"
sed -i 's/fn write(uint64 fd/fn write(uint32 fd/' "$TMP/bp.kr"; RC=build     # the pair after it starts at an even slot
if "$KRC" --arch=arm32 --target=none "$TMP/bp.kr" -o "$TMP/bp" > /dev/null 2>&1; then RC=0; timeout 20 "$QEMU_ARM" "$TMP/bp" > /dev/null 2>&1 || RC=$?; fi
[ "$RC" = 42 ] || E26_BAD="$E26_BAD [arm32, uint32 fd: rc $RC]"
if command -v qemu-system-riscv32 > /dev/null 2>&1; then    # the board's test device ends qemu
    bare_print riscv32 'unsafe { *(0x100000 as uint32) = (code << 16) | 0x3333 }'
    if [ "$RC" = 0 ]; then timeout 20 qemu-system-riscv32 -machine virt -nographic -bios "$TMP/bp" > /dev/null 2>&1 || RC=$?; fi
    [ "$RC" = 42 ] || E26_BAD="$E26_BAD [riscv32: rc $RC]"
else skip "E26b_print_64bit_bare_metal on riscv32 (qemu-system-riscv32 not installed)"; fi
if command -v qemu-system-xtensa > /dev/null 2>&1; then
    bare_print xtensa 'exit(code)'
    if [ "$RC" = 0 ]; then xt_boot 20 "$TMP/bp" > /dev/null 2>&1 || RC=$?; fi
    [ "$RC" = 42 ] || E26_BAD="$E26_BAD [xtensa: rc $RC]"
else skip "E26b_print_64bit_bare_metal on xtensa (qemu-system-xtensa not installed)"; fi
if [ -z "$E26_BAD" ]; then ok "E26b_print_64bit_bare_metal"; else fail "E26b_print_64bit_bare_metal:$E26_BAD"; fi

# E28. A branch over more than 4 KiB of code, which riscv32 has no single instruction for.
FARSUM="rc 42 23f378df851e4b1f"   # what the 64-bit targets print
far() {   # ARCH FLAGS...: the checksum of what the program prints
    local a=$1; shift
    rm -f "$TMP/prog"
    "$KRC" --arch="$a" --target=linux "$@" "$FX/far_branches.kr" -o "$TMP/prog" > /dev/null 2>&1 || { echo build; return; }
    chmod +x "$TMP/prog"; RC=0
    timeout 60 $(emu "$a") "$TMP/prog" > "$TMP/out" 2> /dev/null || RC=$?
    echo "rc $RC $(sha256sum < "$TMP/out" | cut -c1-16)"
}
E28_BAD=""
for A in $ALL; do for F in "" --O0 --no-coalesce; do
    GOT="$(far "$A" $F)"
    [ "$GOT" = "$FARSUM" ] || E28_BAD="$E28_BAD [$A $F: $GOT]"
    [ "$A" = riscv32 ] || continue
    # `beq reg, x0, +8` before `jal x0` is how such a branch looks.
    GOT="$(python3 -I -c 'import re, sys; print(len(re.findall(rb"(?s)\x63[\x04\x84][\x00-\x0f]\x00[\x6f\xef].", open(sys.argv[1], "rb").read())))' "$TMP/prog")"
    [ "$GOT" -ge 2 ] || E28_BAD="$E28_BAD [$A $F: only $GOT long branches]"
done; done
if [ -z "$E28_BAD" ]; then ok "E28_far_branches"; else fail "E28_far_branches:$E28_BAD"; fi

# E29. The sign of a printed int64 takes no basic blocks of its own, so 600 in one function fit.
{ echo 'fn main() {'; echo '    int64 a = 0 - 5000000000'; for _ in $(seq 600); do echo '    println(a)'; done; echo '    exit(42)'; echo '}'; } > "$TMP/signed600.kr"
run_one x86 "$TMP/signed600.kr"
if [ "$RC" = 42 ] && [ "$(sort -u "$TMP/out")" = -5000000000 ] && [ "$(wc -l < "$TMP/out")" = 600 ]; then ok "E29_many_signed_prints"; else fail "E29_many_signed_prints (rc $RC: $(head -c 100 <<< "$OUT"))"; fi

# E27. The message names the architecture that was asked for.
E27_BAD=""
for A in x86 arm32; do
    rm -f "$TMP/prog"; RC=0
    "$KRC" --arch="$A" --target=android "$TMP/hello.kr" -o "$TMP/prog" > /dev/null 2> "$TMP/err" || RC=$?
    if [ "$RC" = 0 ] || [ -e "$TMP/prog" ] || ! grep -q "android.*for $A;" "$TMP/err"; then E27_BAD="$E27_BAD [$A: rc $RC: $(grep -m1 error "$TMP/err" || true)]"; fi
done
if [ -z "$E27_BAD" ]; then ok "E27_android_message"; else fail "E27_android_message:$E27_BAD"; fi

echo "=== Summary: $PASS passed, $FAIL failed, $SKIP skipped ==="
[ "$FAIL" -eq 0 ]

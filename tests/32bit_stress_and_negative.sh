#!/usr/bin/env bash
set -euo pipefail

# KernRift 32-bit Stress & Negative ("Must-Fail") Test Suite
# Tests hard compile-error rejections across all 4 32-bit arches (arm32, x86, riscv32, xtensa)
# plus IEEE-754 NaN, integer boundary, bitfield, match/for, and mutual-recursion stress tests.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/helpers/test_tmp.sh"
. "$ROOT/tests/helpers/qemu_bin.sh"
KRC="${1:?usage: $0 <path-to-krc>}"
QEMU_I386="$(qemu_bin i386 || true)"
QEMU_ARM="$(qemu_bin arm || true)"
QEMU_RV32="$(qemu_bin riscv32 || true)"
TMP="$(mktemp -d "$(kr_test_root "$ROOT")/kr_32bit_neg_stress.XXXXXX")"
export TMPDIR="$TMP"   # child mktemp / tempfile stay in the run's scratch dir (#534)
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

# Assert that compiling $src with $flags FAILS with non-zero exit code and stderr matching $want_err
must_fail() {
    local name="$1"
    local flags="$2"
    local src="$3"
    local want_err="$4"
    local outbin="$TMP/$name.out"
    rm -f "$outbin"

    set +e
    # shellcheck disable=SC2086
    "$KRC" $flags "$src" -o "$outbin" >/dev/null 2>"$TMP/$name.err"
    local rc=$?
    set -e

    if [ "$rc" -eq 0 ]; then
        fail "MUST_FAIL $name (unexpectedly succeeded!)"
        return
    fi
    if [ -f "$outbin" ]; then
        fail "MUST_FAIL $name (failed rc=$rc but still wrote output file)"
        return
    fi
    if ! grep -qiE "$want_err" "$TMP/$name.err"; then
        fail "MUST_FAIL $name (rc=$rc, stderr did not match '$want_err': $(tr '\n' ' ' < "$TMP/$name.err"))"
        return
    fi
    ok "MUST_FAIL $name (rejected as expected)"
}

echo "=== KernRift 32-bit Negative (Must-Fail) & Stress Suite (krc=$KRC) ==="

# ---- 1. Negative ("Must-Fail") matrix across all 4 32-bit architectures ----
cat > "$TMP/neg_u64.kr"    << 'EOF'
fn main() -> u32 { u64 x = 1; return 0 }
EOF
cat > "$TMP/neg_i64.kr"    << 'EOF'
fn main() -> u32 { i64 x = 1; return 0 }
EOF
cat > "$TMP/neg_f64.kr"    << 'EOF'
fn main() -> u32 { f64 x = 1.0f; return 0 }
EOF
cat > "$TMP/neg_f16.kr"    << 'EOF'
fn main() -> u32 { f16 x = 1.0f; return 0 }
EOF
cat > "$TMP/neg_flit.kr"   << 'EOF'
fn main() -> u32 { f32 x = 1.5; return 0 }
EOF
cat > "$TMP/neg_biglit.kr" << 'EOF'
fn main() -> u32 { u32 x = 0x100000000; return x }
EOF
cat > "$TMP/neg_fs_alloc.kr" << 'EOF'
fn main() -> u32 { u32 p = alloc(16); return p }
EOF
cat > "$TMP/neg_fs_write.kr" << 'EOF'
fn main() -> u32 { write(1, "hi", 2); return 0 }
EOF
cat > "$TMP/neg_undef_ext.kr" << 'EOF'
extern fn no_such_symbol(u32 x) -> u32
fn main() -> u32 { return no_such_symbol(1) }
EOF
cat > "$TMP/ok_min.kr" << 'EOF'
fn main() -> u32 { return 42 }
EOF

for ARCH in arm32 x86 riscv32 xtensa; do
    EXTRA=""
    if [ "$ARCH" = "xtensa" ]; then EXTRA="--freestanding"; fi
    if [ "$ARCH" = "xtensa" ]; then
        must_fail "${ARCH}_reject_f64"  "--arch=$ARCH $EXTRA" "$TMP/neg_f64.kr"  "f16/f64 not supported"
        must_fail "${ARCH}_reject_flit" "--arch=$ARCH $EXTRA" "$TMP/neg_flit.kr" "f16/f64 not supported"
    fi
    must_fail "${ARCH}_reject_f16"    "--arch=$ARCH $EXTRA" "$TMP/neg_f16.kr"    "f16 not supported|f16/f64 not supported"
    must_fail "${ARCH}_reject_fs_alloc" "--arch=$ARCH --freestanding" "$TMP/neg_fs_alloc.kr" "unimplemented|not yet implemented|not supported|freestanding"
    must_fail "${ARCH}_reject_fs_write" "--arch=$ARCH --freestanding" "$TMP/neg_fs_write.kr" "unimplemented|not yet implemented|not supported|freestanding"
done

# Unsupported target / emit combinations & unresolved externs
must_fail "arm32_reject_pe"         "--arch=arm32 --emit=pe"        "$TMP/ok_min.kr"        "not|unsupported|cannot"
must_fail "arm32_reject_macos"      "--arch=arm32 --target=macos"   "$TMP/ok_min.kr"        "not|unsupported|cannot"
must_fail "riscv32_reject_so"       "--arch=riscv32 --emit=so"      "$TMP/ok_min.kr"        "supports|not|unsupported"
must_fail "xtensa_reject_hosted"    "--arch=xtensa"                 "$TMP/ok_min.kr"        "not yet implemented|freestanding"
must_fail "arm32_reject_undef_ext"  "--arch=arm32 --target=linux"   "$TMP/neg_undef_ext.kr" "undefined|unresolved|extern"
must_fail "x86_reject_undef_ext"    "--arch=x86 --target=linux"     "$TMP/neg_undef_ext.kr" "undefined|unresolved|extern"

# There is no i386 COFF writer (#459): refused, and no file. The ELF object and the PE32 still build.
must_fail "x86_reject_windows_obj"   "--arch=x86 --target=windows --emit=obj" "$TMP/ok_min.kr" "no COFF writer for --arch=x86 --target=windows"
must_fail "x86_reject_windows_c"     "--arch=x86 --target=windows -c"         "$TMP/ok_min.kr" "no COFF writer for --arch=x86 --target=windows"
if [ -e "$TMP/x86_reject_windows_obj.out" ]; then fail "x86_windows_obj_leaves_no_file"; else ok "x86_windows_obj_leaves_no_file"; fi
magic_is() { [ "$(od -An -tx1 -N "$((${#2} / 2))" "$1" 2> /dev/null | tr -d ' ')" = "$2" ]; }
NEAR_BAD=""
"$KRC" --arch=x86 --emit=obj "$TMP/ok_min.kr" -o "$TMP/near.o" > /dev/null 2>&1 && magic_is "$TMP/near.o" 7f454c46 || NEAR_BAD="$NEAR_BAD [--emit=obj]"
"$KRC" --arch=x86 --target=windows "$TMP/ok_min.kr" -o "$TMP/near.exe" > /dev/null 2>&1 && magic_is "$TMP/near.exe" 4d5a || NEAR_BAD="$NEAR_BAD [--target=windows]"
"$KRC" --arch=x86_64 --target=windows --emit=obj "$TMP/ok_min.kr" -o "$TMP/near.obj" > /dev/null 2>&1 && magic_is "$TMP/near.obj" 6486 || NEAR_BAD="$NEAR_BAD [x86_64 COFF]"
if [ -z "$NEAR_BAD" ]; then ok "x86_windows_obj_neighbours_build"; else fail "x86_windows_obj_neighbours_build:$NEAR_BAD"; fi

# The message that refuses a target pair lists what each architecture builds for; it must agree with
# what is refused, pair by pair (#452).
"$KRC" --arch=arm32 --target=macos "$TMP/ok_min.kr" -o "$TMP/pair.out" > /dev/null 2> "$TMP/pair.err" || true
PAIRS="$(sed -n 's/.*not a supported target pair: \(.*\) (--emit.*/\1/p' "$TMP/pair.err" | tr -d '.' | tr ';' '\n')"
PAIR_BAD=""
for ARCH in x86_64 arm64 arm32 x86 riscv32 xtensa; do
    LINE="$(echo "$PAIRS" | grep -E "(^| )$ARCH( |$).* for " || true)"; WORDS="${LINE##* for }"
    for OS in linux macos windows android none; do
        SAID=no; case " ${WORDS//,/} " in *" $OS "*) SAID=yes ;; esac
        BUILDS=yes
        "$KRC" --arch="$ARCH" --target="$OS" "$TMP/ok_min.kr" -o "$TMP/pair.out" > /dev/null 2> "$TMP/pair.err" || true
        if grep -q "not a supported target pair" "$TMP/pair.err"; then BUILDS=no; fi
        [ "$SAID" = "$BUILDS" ] || PAIR_BAD="$PAIR_BAD [$ARCH/$OS: message $SAID, compiler $BUILDS]"
    done
done
if [ -z "$PAIR_BAD" ]; then ok "target_pair_message_matches"; else fail "target_pair_message_matches:$PAIR_BAD"; fi

# ---- 2. Hard positive edge-case / stress tests on arm32, x86, and riscv32 ----

# 2A. IEEE-754 f32 NaN, -0.0, negative truncation toward zero
cat > "$TMP/stress_nan_f32.kr" << 'EOF'
fn make_nan() -> f32 {
    f32 z = 0.0f
    return z / z
}

fn main() -> u32 {
    f32 nan = make_nan()
    // IEEE-754: NaN != NaN is TRUE; every other comparison with NaN is FALSE
    if !(nan != nan)   { return 1 }
    if nan == nan      { return 2 }
    if nan < 1.0f      { return 3 }
    if nan <= 1.0f     { return 4 }
    if nan > 1.0f      { return 5 }
    if nan >= 1.0f     { return 6 }
    if 1.0f < nan      { return 7 }
    if 1.0f <= nan     { return 8 }
    if 1.0f > nan      { return 9 }
    if 1.0f >= nan     { return 10 }

    // Negative zero and negative numbers
    f32 nz = 0.0f - 0.0f
    if !(nz == 0.0f)   { return 11 }
    f32 n1 = 0.0f - 10.5f
    f32 n2 = 0.0f - 2.5f
    if !(n1 < n2)      { return 12 }
    if !(n2 > n1)      { return 13 }
    if !(n1 <= n1)     { return 14 }

    // Truncation toward zero on negative floats
    f32 nf = 0.0f - 7.9f
    i32 ti = f32_to_int(nf)
    if ti != (0 - 7)   { return 15 }

    return 42
}
EOF

# 2B. 32-bit integer boundaries, signed vs unsigned shifts, bitfield ops, match, mutual recursion, 12-arg call
cat > "$TMP/stress_int_ctrl.kr" << 'EOF'
fn is_even(u32 n) -> u32 {
    if n == 0 { return 1 }
    return is_odd(n - 1)
}
fn is_odd(u32 n) -> u32 {
    if n == 0 { return 0 }
    return is_even(n - 1)
}

fn sum12(u32 a, u32 b, u32 c, u32 d, u32 e, u32 f, u32 g, u32 h, u32 i, u32 j, u32 k, u32 l) -> u32 {
    return a + b + c + d + e + f + g + h + i + j + k + l
}

fn main() -> u32 {
    // Unsigned vs signed shift at MSB
    u32 msb = 0x80000000
    if (msb >> 31) != 1 { return 1 }
    if (msb >> 0) != 0x80000000 { return 2 }
    i32 neg = 0 - 16
    if (neg >> 2) != (0 - 4) { return 3 }

    // Bitfield intrinsics
    u32 x = 0
    x = bit_set(x, 3)
    x = bit_set(x, 7)
    if bit_get(x, 3) != 1 || bit_get(x, 7) != 1 || bit_get(x, 4) != 0 { return 4 }
    x = bit_clear(x, 3)
    if x != 128 { return 5 }
    u32 packed = bit_insert(0x12345678, 8, 8, 0xAB)
    if bit_range(packed, 8, 8) != 0xAB { return 6 }
    if packed != 0x1234AB78 { return 7 }

    // Mutual recursion
    if is_even(24) != 1 || is_odd(24) != 0 || is_odd(25) != 1 { return 8 }

    // 12-argument overflow call
    if sum12(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12) != 78 { return 9 }

    // Loop with break + continue + match
    u32 acc = 0
    u32 idx = 0
    while idx < 20 {
        idx = idx + 1
        if (idx & 1) == 0 { continue }
        if idx > 11 { break }
        match idx {
            1 => { acc = acc + 1 }
            3 => { acc = acc + 3 }
            _ => { acc = acc + idx }
        }
    }
    // 1 + 3 + 5 + 7 + 9 + 11 = 36
    if acc != 36 { return 10 }

    return acc + 6
}
EOF

run_stress() {
    local arch="$1"
    local emu="$2"
    local name="$3"
    local src="$4"
    local bin="$TMP/${arch}_${name}"
    if ! "$KRC" --arch="$arch" --target=linux "$src" -o "$bin" >/dev/null 2>"$TMP/${arch}_${name}.err"; then
        fail "${arch}_${name} (compile failed: $(cat "$TMP/${arch}_${name}.err"))"
        return
    fi
    chmod +x "$bin"
    set +e
    if [ "$emu" = "native" ]; then
        "$bin"
    else
        "$emu" "$bin"
    fi
    local rc=$?
    set -e
    if [ "$rc" -ne 42 ]; then
        fail "${arch}_${name} [$emu] (rc=$rc, want=42)"
        return
    fi
    ok "${arch}_${name} [$emu] (rc=42)"
}

# Probe whether this host can execute 32-bit IA-32 binaries natively; fall back to qemu-i386 otherwise.
CAN_NATIVE_X86=0
if [ "$(uname -m)" = "x86_64" ] || [ "$(uname -m)" = "i686" ] || [ "$(uname -m)" = "i386" ]; then
    if "$KRC" --arch=x86 --target=linux "$TMP/ok_min.kr" -o "$TMP/_probe_x86" >/dev/null 2>&1; then
        chmod +x "$TMP/_probe_x86"
        set +e; "$TMP/_probe_x86" >/dev/null 2>&1; [ $? -eq 42 ] && CAN_NATIVE_X86=1; set -e
    fi
fi

run_stress arm32   "${QEMU_ARM:-qemu-arm}"         "stress_nan_f32"  "$TMP/stress_nan_f32.kr"
if [ "$CAN_NATIVE_X86" -eq 1 ]; then
    run_stress x86 native                          "stress_nan_f32"  "$TMP/stress_nan_f32.kr"
fi
run_stress x86     "${QEMU_I386:-qemu-i386}"       "stress_nan_f32"  "$TMP/stress_nan_f32.kr"
run_stress riscv32 "${QEMU_RV32:-qemu-riscv32}"    "stress_nan_f32"  "$TMP/stress_nan_f32.kr"

run_stress arm32   "${QEMU_ARM:-qemu-arm}"         "stress_int_ctrl" "$TMP/stress_int_ctrl.kr"
if [ "$CAN_NATIVE_X86" -eq 1 ]; then
    run_stress x86 native                          "stress_int_ctrl" "$TMP/stress_int_ctrl.kr"
fi
run_stress x86     "${QEMU_I386:-qemu-i386}"       "stress_int_ctrl" "$TMP/stress_int_ctrl.kr"
run_stress riscv32 "${QEMU_RV32:-qemu-riscv32}"    "stress_int_ctrl" "$TMP/stress_int_ctrl.kr"

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]

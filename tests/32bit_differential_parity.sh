#!/usr/bin/env bash
set -euo pipefail

# KernRift 32-bit Differential & Parity Test Suite
# Compiles identical programs for x86_64 (oracle), arm32, x86 (native + qemu-i386), and riscv32
# across the default, --O0, and --no-coalesce, asserting byte-identical stdout & exit codes.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/helpers/test_tmp.sh"
. "$ROOT/tests/helpers/qemu_bin.sh"
KRC="${1:?usage: $0 <path-to-krc>}"
QEMU_X64="$(qemu_bin x86_64 || true)"
QEMU_I386="$(qemu_bin i386 || true)"
QEMU_ARM="$(qemu_bin arm || true)"
QEMU_RV32="$(qemu_bin riscv32 || true)"
TMP="$(mktemp -d "$(kr_test_root "$ROOT")/kr_32bit_diff.XXXXXX")"
export TMPDIR="$TMP"   # child mktemp / tempfile stay in the run's scratch dir (#534)
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

# 1. 2-tuple and 3-tuple multi-return functions
cat > "$TMP/diff_01_multiret.kr" << 'EOF'
fn divmod(u32 a, u32 b) -> u32 {
    return (a / b, a % b)
}

fn triple(u32 x) -> u32 {
    return (x + 1, x * 2, x * 3)
}

fn main() -> u32 {
    (u32 q, u32 r) = divmod(47, 5)
    (u32 a, u32 b, u32 c) = triple(q)
    println(q)
    println(r)
    println(a + b + c)
    if q != 9 || r != 2 || a != 10 || b != 18 || c != 27 { return 1 }
    return 42
}
EOF

# 2. File I/O builtins: file_open, file_write, file_read, file_size, file_close
cat > "$TMP/diff_02_fileio.kr" << EOF
fn main() -> u32 {
    u32 path = "$TMP/kr_diff_io_test.dat"
    u32 fd = file_open(path, 1)
    if fd > 0xFFFF0000 { return 1 }
    u32 w = file_write(fd, "KernRift-32bit-IO!", 18)
    file_close(fd)
    if w != 18 { return 2 }

    u32 fd2 = file_open(path, 0)
    if fd2 > 0xFFFF0000 { return 3 }
    u32 sz = file_size(fd2)
    u8[32] buf
    u32 n = file_read(fd2, buf, 32)
    file_close(fd2)
    if sz != 18 { return 4 }
    if n != 18 { return 5 }
    unsafe { *((buf + 18) as u8) = 0 }
    if str_eq(buf, "KernRift-32bit-IO!") != 1 { return 6 }
    println_str(buf)
    println(sz)
    return 42
}
EOF

# 3. Slices, enums, for..in, 16 KiB static BSS, function-pointer table
cat > "$TMP/diff_03_slices_bss_fntab.kr" << 'EOF'
enum Op { Add = 1, Sub = 2, Mul = 3 }
static u8[16384] g_bss

fn op_add(u32 a, u32 b) -> u32 { return a + b }
fn op_sub(u32 a, u32 b) -> u32 { return a - b }
fn op_mul(u32 a, u32 b) -> u32 { return a * b }

fn sum_slice([u8] data) -> u32 {
    u32 s = 0
    for i in 0..data.len {
        u8 b = 0
        unsafe { *((data + i) as u8) -> b }
        s = s + b
    }
    return s
}

fn main() -> u32 {
    // Verify BSS starts zeroed and survives writes at tail
    u32 z = 0
    unsafe { *((g_bss + 16380) as u32) -> z }
    if z != 0 { return 1 }
    for i in 0..8 {
        unsafe { *((g_bss + 16000 + i) as u8) = i + 1 }
    }
    u32 sl = sum_slice(g_bss + 16000, 8) // 1..8 = 36
    if sl != 36 { return 2 }

    u32[4] ftab
    unsafe { *((ftab + 0) as u32) = fn_addr("op_add") }
    unsafe { *((ftab + 4) as u32) = fn_addr("op_sub") }
    unsafe { *((ftab + 8) as u32) = fn_addr("op_mul") }

    u32 f0 = 0; u32 f1 = 0; u32 f2 = 0
    unsafe { *((ftab + 0) as u32) -> f0 }
    unsafe { *((ftab + 4) as u32) -> f1 }
    unsafe { *((ftab + 8) as u32) -> f2 }

    u32 r0 = call_ptr(f0, 10, 5) // 15
    u32 r1 = call_ptr(f1, 10, 5) // 5
    u32 r2 = call_ptr(f2, 3, 2)  // 6
    println(sl)
    println(r0 + r1 + r2)
    if r0 + r1 + r2 != 26 { return 3 }
    return sl + r2 // 36 + 6 = 42
}
EOF

# 4. Real algorithms: IEEE CRC-32 + signed insertion sort + f32 3D vector norm
cat > "$TMP/diff_04_algo_crc_sort_vec.kr" << 'EOF'
fn crc32_buf(u32 buf, u32 len) -> u32 {
    u32 crc = 0xFFFFFFFF
    u32 i = 0
    while i < len {
        u8 b = 0
        unsafe { *((buf + i) as u8) -> b }
        crc = crc ^ b
        u32 bit = 0
        while bit < 8 {
            if (crc & 1) != 0 {
                crc = (crc >> 1) ^ 0xEDB88320
            } else {
                crc = crc >> 1
            }
            bit = bit + 1
        }
        i = i + 1
    }
    return crc ^ 0xFFFFFFFF
}

fn isort(u32 arr, u32 n) {
    u32 i = 1
    while i < n {
        i32 key = 0
        unsafe { *((arr + i * 4) as i32) -> key }
        i32 j = i - 1
        while j >= 0 {
            i32 cur = 0
            unsafe { *((arr + j * 4) as i32) -> cur }
            if cur <= key { break }
            unsafe { *((arr + (j + 1) * 4) as i32) = cur }
            j = j - 1
        }
        unsafe { *((arr + (j + 1) * 4) as i32) = key }
        i = i + 1
    }
}

fn main() -> u32 {
    // 1. CRC-32 of "123456789" must be 0xCBF43926 (3421780262)
    u32 c = crc32_buf("123456789", 9)
    println(c)
    if c != 0xCBF43926 { return 1 }

    // 2. Signed insertion sort of 16 integers (positive & negative)
    i32[16] a
    u32 k = 0
    while k < 16 {
        i32 v = (k * 7 + 3) % 16 - 8
        unsafe { *((a + k * 4) as i32) = v }
        k = k + 1
    }
    isort(a, 16)
    k = 0
    while k < 15 {
        i32 x = 0; i32 y = 0
        unsafe { *((a + k * 4) as i32) -> x }
        unsafe { *((a + (k + 1) * 4) as i32) -> y }
        if x > y { return 2 }
        k = k + 1
    }
    i32 amin = 0; i32 amax = 0
    unsafe { *((a + 0) as i32) -> amin }
    unsafe { *((a + 60) as i32) -> amax }
    println(amax - amin) // 7 - (-8) = 15

    // 3. f32 3D vector norm: sqrt(3^2 + 4^2 + 12^2) = sqrt(169) = 13.0
    f32 vx = 3.0f; f32 vy = 4.0f; f32 vz = 12.0f
    f32 norm = sqrt_f32(vx * vx + vy * vy + vz * vz)
    u32 ni = f32_to_int(norm)
    println(ni)
    if ni != 13 { return 3 }

    return (amax - amin) + ni + 14 // 15 + 13 + 14 = 42
}
EOF

# 5. LIFO defer + f-strings + struct-by-value return
cat > "$TMP/diff_05_defer_fstr_sret.kr" << 'EOF'
static u32 g_d = 0
struct Vec2 { u32 x; u32 y }

fn make_vec(u32 a, u32 b) -> Vec2 {
    Vec2 v = Vec2 { a, b }
    return v
}

fn with_defer() -> u32 {
    defer { g_d = g_d + 20 }
    defer { g_d = g_d + 10 }
    g_d = 12
    return g_d
}

fn main() -> u32 {
    u32 r = with_defer()
    Vec2 v = make_vec(15, 27)
    println(f"r={r} d={g_d} v={v.x + v.y}")
    if r != 12 || g_d != 42 || v.x + v.y != 42 { return 1 }
    return 42
}
EOF

# 6. 10-arg overflow + 16-var spill + f32 IEEE-754 edges + heap stress + time_ns
cat > "$TMP/diff_06_mega_edges.kr" << 'EOF'
static u32[1] g_atom

fn sum10(u32 a0, u32 a1, u32 a2, u32 a3, u32 a4, u32 a5, u32 a6, u32 a7, u32 a8, u32 a9) -> u32 {
    return a0*1 + a1*2 + a2*3 + a3*4 + a4*5 + a5*6 + a6*7 + a7*8 + a8*9 + a9*10
}

fn spill16(u32 b) -> u32 {
    u32 v0=b+1;  u32 v1=b+2;  u32 v2=b+3;  u32 v3=b+4
    u32 v4=b+5;  u32 v5=b+6;  u32 v6=b+7;  u32 v7=b+8
    u32 v8=b+9;  u32 v9=b+10; u32 v10=b+11; u32 v11=b+12
    u32 v12=b+13; u32 v13=b+14; u32 v14=b+15; u32 v15=b+16
    u32 m = sum10(v0, v1, v2, v3, v4, v5, v6, v7, v8, v9)
    return v0+v1+v2+v3+v4+v5+v6+v7+v8+v9+v10+v11+v12+v13+v14+v15 + m
}

fn main() -> u32 {
    if sum10(1,2,3,4,5,6,7,8,9,10) != 385 { return 1 }
    if spill16(0) != 521 { return 2 }
    f32 z = 0.0f
    f32 pinf = 1.0f / z
    f32 ninf = (0.0f - 1.0f) / z
    f32 nan  = z / z
    if !(pinf > 1000000.0f) || !(ninf < (0.0f - 1000000.0f)) || pinf == ninf { return 3 }
    if !((0.0f - z) == z) || !(sqrt_f32(0.0f) == 0.0f) { return 4 }
    if nan == nan || !(nan != nan) || nan < 1.0f || nan > 1.0f { return 5 }
    if f32_to_int(0.0f - 7.9f) != (0 - 7) { return 6 }
    u32 i = 0
    while i < 64 {
        u32 p = alloc(4096)
        if p == 0 { return 7 }
        unsafe { *((p + 0) as u32) = i ^ 0xA5A55A5A }
        u32 v = 0
        unsafe { *((p + 0) as u32) -> v }
        dealloc(p)
        if v != (i ^ 0xA5A55A5A) { return 8 }
        i = i + 1
    }
    atomic_store(g_atom, 50)
    if atomic_add(g_atom, 10) != 50 || atomic_cas(g_atom, 60, 99) != 1 { return 9 }
    if time_ns() == 0 { return 10 }
    println(spill16(0))
    return 42
}
EOF

# 7. 64-bit integers (u64/i64) legalized on 32-bit targets (add/sub/mul/div/mod/shifts/cmp/statics/structs/fib64)
cat > "$TMP/diff_07_int64.kr" << 'EOF'
static u64 g_init64 = 0x1122334455667788
static u64 g_mut64 = 0

struct Pair64 { u64 a; i64 b }

fn add_mul64(u64 x, u64 y, u32 k) -> u64 { return (x + y) * k }

fn fib64(u32 n) -> u64 {
    u64 a = 0; u64 b = 1; u32 i = 0
    while i < n { u64 t = a + b; a = b; b = t; i = i + 1 }
    return a
}

fn check_arith64() -> u32 {
    u64 a = 0xFFFFFFFF
    u64 b = a + 1
    if b != 0x100000000 || (b - 1) != 0xFFFFFFFF { return 1 }
    if b { } else { return 2 }
    u64 x = 0x1122334455667788
    if (~x) != 0xEEDDCCBBAA998877 { return 3 }
    u64 p = 1000000000
    if (p * p) != 1000000000000000000 { return 4 }
    u64 one = 1
    if (one << 48) != 0x1000000000000 || (x >> 32) != 0x11223344 { return 5 }
    i64 neg = 0 - 0x100000000
    if (neg >> 1) != (0 - (one << 31)) || (neg >> 33) != (0 - one) { return 6 }
    return 0
}

fn check_div_mem64() -> u32 {
    u64 big = 1000000000000000
    u64 dv  = 123456789
    if (big / dv) != 8100000 || (big % dv) != 9100000 { return 7 }
    i64 sbig = 0 - 1000000000000
    i64 sdv  = 7
    u64 one = 1
    if (sbig / sdv) != (0 - 142857142857) || (sbig % sdv) != (0 - one) { return 8 }
    if !(sbig < 0) || (sbig > 0) { return 9 }
    if g_init64 != 0x1122334455667788 { return 10 }
    g_mut64 = 0xCAFEBABE12345678
    if g_mut64 != 0xCAFEBABE12345678 { return 11 }
    Pair64 pr = Pair64 { 0xAABBCCDDEEFF0011, 0 - 999999999999 }
    if pr.a != 0xAABBCCDDEEFF0011 || pr.b != (0 - 999999999999) { return 12 }
    return 0
}

fn main() -> u32 {
    u32 e1 = check_arith64()
    if e1 != 0 { return e1 }
    u32 e2 = check_div_mem64()
    if e2 != 0 { return e2 }
    if add_mul64(0x100000000, 0x200000000, 3) != 0x900000000 { return 13 }
    u64 f50 = fib64(50)
    if f50 != 12586269025 { return 14 }
    println(f50 >> 32)
    println(f50 & 0xFFFFFFFF)
    return 42
}
EOF

# 8. call_ptr_f64: an f64 comes back in the r0:r1 / edx:eax / a0:a1 pair; the
#    lowering read only the low register (0.0 for half(9.0) on all three). The
#    bare result in arithmetic, a compare, as an argument (direct and through
#    call_ptr_f64), returned, in a 20-call loop. u32 integer parameters: a
#    small literal takes one call_ptr slot on 32-bit (#671).
cat > "$TMP/diff_08_call_ptr_f64.kr" << 'EOF'
fn c0() -> f64 { return 7.5 }
fn half(f64 x) -> f64 { return x * 0.5 }
fn mixf(u32 n, f64 a) -> f64 { return int_to_f64(n) + a }
fn twice(f64 x) -> f64 { return x + x }
fn via(u32 p) -> f64 { return call_ptr_f64(p, 9.0) }
fn main() -> u32 {
    u32 ph = fn_addr("half")
    f64 v = call_ptr_f64(ph, 9.0)
    println(f64_to_int(v * 10.0))
    println(f64_to_int(call_ptr_f64(ph, 9.0) * 100.0))
    if call_ptr_f64(ph, 9.0) > 4.25 { println(1) } else { println(0) }
    println(f64_to_int(twice(call_ptr_f64(ph, 9.0))))
    println(f64_to_int(call_ptr_f64(ph, call_ptr_f64(ph, 18.0)) * 10.0))
    println(f64_to_int(via(ph) * 10.0))
    println(f64_to_int(call_ptr_f64(fn_addr("mixf"), 10, 1.5) * 10.0))
    println(f64_to_int(call_ptr_f64(fn_addr("c0")) * 10.0))
    f64 acc = 0.0
    u32 i = 0
    while i < 20 {
        acc = acc + call_ptr_f64(ph, 3.0)
        i = i + 1
    }
    println(f64_to_int(acc))
    if v != half(9.0) || acc != 30.0 { return 1 }
    return 42
}
EOF

echo "=== KernRift 32-bit Differential & Opt-Matrix Suite (krc=$KRC) ==="

# Probe native x86_64 and IA-32 execution; fall back to qemu on non-x86 hosts.
ORACLE_EMU=""
if [ "$(uname -m)" != "x86_64" ]; then
    ORACLE_EMU="${QEMU_X64:-qemu-x86_64}"
fi
X86_EMU="${QEMU_I386:-qemu-i386}"
if [ "$(uname -m)" = "x86_64" ] || [ "$(uname -m)" = "i686" ] || [ "$(uname -m)" = "i386" ]; then
    printf 'fn main() -> u32 { return 7 }\n' > "$TMP/_probe_x86.kr"
    if "$KRC" --arch=x86 --target=linux "$TMP/_probe_x86.kr" -o "$TMP/_probe_x86" >/dev/null 2>&1; then
        chmod +x "$TMP/_probe_x86"
        set +e; "$TMP/_probe_x86" >/dev/null 2>&1; [ $? -eq 7 ] && X86_EMU="native"; set -e
    fi
fi

for TEST in diff_01_multiret diff_02_fileio diff_03_slices_bss_fntab diff_04_algo_crc_sort_vec diff_05_defer_fstr_sret diff_06_mega_edges diff_07_int64 diff_08_call_ptr_f64; do
    SRC="$TMP/$TEST.kr"
    # Build x86_64 reference oracle
    if ! "$KRC" --arch=x86_64 --target=linux "$SRC" -o "$TMP/${TEST}_oracle" >/dev/null 2>"$TMP/${TEST}_oracle.err"; then
        fail "$TEST [x86_64 oracle compile failed: $(cat "$TMP/${TEST}_oracle.err")]"
        continue
    fi
    chmod +x "$TMP/${TEST}_oracle"
    set +e
    if [ -n "$ORACLE_EMU" ]; then
        ORACLE_OUT="$("$ORACLE_EMU" "$TMP/${TEST}_oracle" 2>&1)"
    else
        ORACLE_OUT="$("$TMP/${TEST}_oracle" 2>&1)"
    fi
    ORACLE_RC=$?
    set -e
    if [ "$ORACLE_RC" -ne 42 ]; then
        fail "$TEST [x86_64 oracle rc=$ORACLE_RC, want=42]"
        continue
    fi

    for OPT_NAME in O1 O0 nocoal; do
        OPT_FLAG=""
        if [ "$OPT_NAME" = "O0" ]; then OPT_FLAG="--O0"; fi
        if [ "$OPT_NAME" = "nocoal" ]; then OPT_FLAG="--no-coalesce"; fi

        for ARCH in arm32 x86 riscv32; do
            EMU="${QEMU_ARM:-qemu-arm}"
            if [ "$ARCH" = "x86" ]; then EMU="$X86_EMU"; fi
            if [ "$ARCH" = "riscv32" ]; then EMU="${QEMU_RV32:-qemu-riscv32}"; fi

            BIN="$TMP/${TEST}_${ARCH}_${OPT_NAME}"
            # shellcheck disable=SC2086
            if ! "$KRC" --arch="$ARCH" --target=linux $OPT_FLAG "$SRC" -o "$BIN" >/dev/null 2>"$BIN.err"; then
                fail "$TEST [$ARCH $OPT_NAME] (compile failed: $(tr '\n' ' ' < "$BIN.err"))"
                continue
            fi
            chmod +x "$BIN"
            set +e
            if [ "$EMU" = "native" ]; then
                GOT_OUT="$("$BIN" 2>&1)"
            else
                GOT_OUT="$("$EMU" "$BIN" 2>&1)"
            fi
            GOT_RC=$?
            set -e
            if [ "$GOT_RC" -ne "$ORACLE_RC" ] || [ "$GOT_OUT" != "$ORACLE_OUT" ]; then
                fail "$TEST [$ARCH $OPT_NAME] (rc=$GOT_RC want=$ORACLE_RC, out='$(echo "$GOT_OUT" | tr '\n' ' ')' want='$(echo "$ORACLE_OUT" | tr '\n' ' ')')"
                continue
            fi
            ok "$TEST [$ARCH $OPT_NAME == x86_64 oracle, rc=42]"
        done
    done
done

# 6. --emit=asm disassembler verification on arm32 and x86
if "$KRC" --arch=arm32 --emit=asm "$TMP/diff_01_multiret.kr" -o "$TMP/arm32.s" >/dev/null 2>"$TMP/arm32_asm.err" && \
   grep -q "Architecture: ARM32" "$TMP/arm32.s" && grep -q "divmod:" "$TMP/arm32.s" && grep -q "bx lr" "$TMP/arm32.s"; then
    ok "emit_asm [arm32] (labeled A32 disassembly)"
else
    fail "emit_asm [arm32] ($(cat "$TMP/arm32_asm.err"))"
fi

if "$KRC" --arch=x86 --emit=asm "$TMP/diff_01_multiret.kr" -o "$TMP/x86.s" >/dev/null 2>"$TMP/x86_asm.err" && \
   grep -q "Architecture: x86" "$TMP/x86.s" && grep -q "divmod:" "$TMP/x86.s" && grep -q "ret" "$TMP/x86.s"; then
    ok "emit_asm [x86] (labeled IA-32 disassembly)"
else
    fail "emit_asm [x86] ($(cat "$TMP/x86_asm.err"))"
fi

# 7. Bidirectional C <-> KernRift struct-by-value ABI (#307 ILP32, AAPCS32 softfp, i386 SysV)
if command -v clang >/dev/null 2>&1 && command -v ld.lld >/dev/null 2>&1; then
    cat > "$TMP/c32_kr.kr" << 'EOF'
struct S3   { u8 a; u8 b; u8 c }
struct S4   { u32 a }
struct S8   { u32 a; u32 b }
struct S12  { u32 a; u32 b; u32 c }
struct S20  { u32 a; u32 b; u32 c; u32 d; u32 e }
struct S8A8 { u64 a }
struct F2   { f32 x; f32 y }
struct Outer { S4 a; S8 b }
@packed struct Mix5 { u8 a; u32 b }

extern fn c_sum_s3(S3 x) -> u32
extern fn c_sum_s4(S4 x) -> u32
extern fn c_sum_s8(u32 k, S8 x) -> u32
extern fn c_sum_s12(u32 k, S12 x) -> u32
extern fn c_sum_s20(u32 k, S20 x) -> u32
extern fn c_take_a8(u32 k, S8A8 x) -> u32
extern fn c_take_u64(u32 k, u64 x) -> u32
extern fn c_split_s8(u32 a0, u32 a1, u32 a2, u32 a3, u32 a4, u32 a5, u32 a6, S8 s) -> u32
extern fn c_a8_at3(u32 a0, u32 a1, u32 a2, S8A8 s) -> u32
extern fn c_split_s12(u32 a0, u32 a1, S12 s) -> u32
extern fn c_sum_f2(F2 p) -> u32
extern fn c_sum_outer(Outer o) -> u32
extern fn c_sum_mix5(Mix5 m) -> u32
extern fn c_mk_s3(u8 a, u8 b, u8 c) -> S3
extern fn c_mk_s4(u32 a) -> S4
extern fn c_mk_s8(u32 a, u32 b) -> S8
extern fn c_mk_s12(u32 a, u32 b, u32 c) -> S12
extern fn c_mk_s20(u32 a, u32 b, u32 c, u32 d, u32 e) -> S20

@export fn kr_sum_s3(S3 x) -> u32 { return x.a + x.b * 2 + x.c * 3 }
@export fn kr_sum_s4(S4 x) -> u32 { return x.a + 7 }
@export fn kr_sum_s8(u32 k, S8 x) -> u32 { return k + x.a * 10 + x.b }
@export fn kr_sum_s12(u32 k, S12 x) -> u32 { return k + x.a + x.b * 2 + x.c * 3 }
@export fn kr_sum_s20(u32 k, S20 x) -> u32 { return k + x.a + x.b + x.c + x.d + x.e }
@export fn kr_take_a8(u32 k, S8A8 x) -> u32 { return k + (x.a & 0xFFFFFFFF) + (x.a >> 32) }
@export fn kr_take_u64(u32 k, u64 x) -> u32 { return k + (x & 0xFFFFFFFF) + (x >> 32) }
@export fn kr_split_s8(u32 a0, u32 a1, u32 a2, u32 a3, u32 a4, u32 a5, u32 a6, S8 s) -> u32 { return a0 + a6 + s.a + s.b }
@export fn kr_a8_at3(u32 a0, u32 a1, u32 a2, S8A8 s) -> u32 { return a0 + a2 + (s.a & 0xFFFFFFFF) + (s.a >> 32) }
@export fn kr_split_s12(u32 a0, u32 a1, S12 s) -> u32 { return a0 + a1 + s.a + s.b + s.c }
@export fn kr_sum_f2(F2 p) -> u32 { return f32_to_int(p.x + p.y) }
@export fn kr_sum_outer(Outer o) -> u32 { return o.a.a + o.b.a + o.b.b }
@export fn kr_sum_mix5(Mix5 m) -> u32 { return m.a + m.b }
@export fn kr_mk_s3(u8 a, u8 b, u8 c) -> S3 { return S3 { a, b, c } }
@export fn kr_mk_s4(u32 a) -> S4 { return S4 { a } }
@export fn kr_mk_s8(u32 a, u32 b) -> S8 { return S8 { a, b } }
@export fn kr_mk_s12(u32 a, u32 b, u32 c) -> S12 { return S12 { a, b, c } }
@export fn kr_mk_s20(u32 a, u32 b, u32 c, u32 d, u32 e) -> S20 { return S20 { a, b, c, d, e } }

@export fn kr_run_checks() -> u32 {
    if c_sum_s3(S3 { 3, 5, 7 }) != 34 { return 1 }
    if c_sum_s4(S4 { 100 }) != 107 { return 2 }
    if c_sum_s8(4, S8 { 11, 22 }) != 136 { return 3 }
    if c_sum_s12(1, S12 { 10, 20, 30 }) != 141 { return 4 }
    if c_sum_s20(2, S20 { 1, 2, 3, 4, 5 }) != 17 { return 5 }
    if c_take_a8(10, S8A8 { 0x0000000500000009 }) != 24 { return 6 }
    if c_take_u64(10, 0x0000000500000009) != 24 { return 12 }
    if c_split_s8(1, 2, 3, 4, 5, 6, 7, S8 { 100, 200 }) != 308 { return 13 }
    if c_a8_at3(1, 2, 3, S8A8 { 0x000000040000000A }) != 18 { return 14 }
    if c_split_s12(1, 2, S12 { 10, 20, 30 }) != 63 { return 15 }
    if c_sum_f2(F2 { 12.5f, 29.5f }) != 42 { return 16 }
    Outer o_v = Outer { S4 { 10 }, S8 { 12, 20 } }
    if c_sum_outer(o_v) != 42 { return 17 }
    if c_sum_mix5(Mix5 { 5, 37 }) != 42 { return 18 }

    // Indirect call_ptr with by-value structs (value semantics + multi-word) & u64 scalar
    S8 p8 = S8 { 1, 2 }
    u32 fp_s8 = fn_addr("kr_sum_s8")
    if call_ptr(fp_s8, 4, p8) != 16 { return 19 }
    u32 fp_s12 = fn_addr("kr_sum_s12")
    if call_ptr(fp_s12, 1, S12 { 10, 20, 30 }) != 141 { return 20 }
    u64 v64 = 0x0000000500000009
    u32 fp_u64 = fn_addr("kr_take_u64")
    if call_ptr(fp_u64, 10, v64) != 24 { return 21 }
    S3 r3 = c_mk_s3(9, 8, 7)
    if r3.a != 9 || r3.b != 8 || r3.c != 7 { return 7 }
    S4 r4 = c_mk_s4(0x12345678)
    if r4.a != 0x12345678 { return 8 }
    S8 r8 = c_mk_s8(111, 222)
    if r8.a != 111 || r8.b != 222 { return 9 }
    S12 r12 = c_mk_s12(10, 20, 30)
    if r12.a != 10 || r12.b != 20 || r12.c != 30 { return 10 }
    S20 r20 = c_mk_s20(5, 6, 7, 8, 9)
    if r20.a != 5 || r20.b != 6 || r20.c != 7 || r20.d != 8 || r20.e != 9 { return 11 }
    return 0
}
EOF
    cat > "$TMP/c32_c.c" << 'EOF'
typedef unsigned char u8; typedef unsigned int u32; typedef unsigned long long u64;
typedef struct { u8 a, b, c; } S3;
typedef struct { u32 a; } S4;
typedef struct { u32 a, b; } S8;
typedef struct { u32 a, b, c; } S12;
typedef struct { u32 a, b, c, d, e; } S20;
typedef struct { u64 a; } S8A8;
typedef struct { float x, y; } F2;
typedef struct { S4 a; S8 b; } Outer;
typedef struct __attribute__((packed)) { u8 a; u32 b; } Mix5;
u32 kr_sum_s3(S3); u32 kr_sum_s4(S4); u32 kr_sum_s8(u32, S8);
u32 kr_sum_s12(u32, S12); u32 kr_sum_s20(u32, S20); u32 kr_take_a8(u32, S8A8);
u32 kr_take_u64(u32, u64); u32 kr_split_s8(u32,u32,u32,u32,u32,u32,u32,S8);
u32 kr_a8_at3(u32,u32,u32,S8A8); u32 kr_split_s12(u32,u32,S12);
u32 kr_sum_f2(F2); u32 kr_sum_outer(Outer); u32 kr_sum_mix5(Mix5);
S3 kr_mk_s3(u8, u8, u8); S4 kr_mk_s4(u32); S8 kr_mk_s8(u32, u32);
S12 kr_mk_s12(u32, u32, u32); S20 kr_mk_s20(u32, u32, u32, u32, u32);
u32 kr_run_checks(void);
u32 c_sum_s3(S3 x) { return (u32)x.a + (u32)x.b*2u + (u32)x.c*3u; }
u32 c_sum_s4(S4 x) { return x.a + 7u; }
u32 c_sum_s8(u32 k, S8 x) { return k + x.a*10u + x.b; }
u32 c_sum_s12(u32 k, S12 x) { return k + x.a + x.b*2u + x.c*3u; }
u32 c_sum_s20(u32 k, S20 x) { return k + x.a + x.b + x.c + x.d + x.e; }
u32 c_take_a8(u32 k, S8A8 x) { return k + (u32)(x.a & 0xFFFFFFFFULL) + (u32)(x.a >> 32); }
u32 c_take_u64(u32 k, u64 x) { return k + (u32)(x & 0xFFFFFFFFULL) + (u32)(x >> 32); }
u32 c_split_s8(u32 a0,u32 a1,u32 a2,u32 a3,u32 a4,u32 a5,u32 a6,S8 s) { return a0+a6+s.a+s.b; }
u32 c_a8_at3(u32 a0,u32 a1,u32 a2,S8A8 s) { return a0+a2+(u32)(s.a&0xFFFFFFFFULL)+(u32)(s.a>>32); }
u32 c_split_s12(u32 a0,u32 a1,S12 s) { return a0+a1+s.a+s.b+s.c; }
u32 c_sum_f2(F2 p) { return (u32)(int)(p.x + p.y); }
u32 c_sum_outer(Outer o) { return o.a.a + o.b.a + o.b.b; }
u32 c_sum_mix5(Mix5 m) { return (u32)m.a + m.b; }
S3  c_mk_s3(u8 a, u8 b, u8 c) { S3 r = { a, b, c }; return r; }
S4  c_mk_s4(u32 a) { S4 r = { a }; return r; }
S8  c_mk_s8(u32 a, u32 b) { S8 r = { a, b }; return r; }
S12 c_mk_s12(u32 a, u32 b, u32 c) { S12 r = { a, b, c }; return r; }
S20 c_mk_s20(u32 a, u32 b, u32 c, u32 d, u32 e) { S20 r = { a, b, c, d, e }; return r; }
static void sys_exit(u32 code) {
#if defined(__riscv)
    register u32 a0 __asm__("a0") = code; register u32 a7 __asm__("a7") = 94;
    __asm__ volatile("ecall" :: "r"(a0), "r"(a7));
#elif defined(__arm__)
    register u32 r0 __asm__("r0") = code; register u32 r7 __asm__("r7") = 248;
    __asm__ volatile("svc #0" :: "r"(r0), "r"(r7));
#elif defined(__i386__)
    __asm__ volatile("int $0x80" :: "a"(252), "b"(code));
#endif
    for (;;) {}
}
void _start(void) {
    u32 rc = kr_run_checks(); if (rc != 0) sys_exit(rc);
    if (kr_sum_s3((S3){3,5,7}) != 34) sys_exit(21);
    if (kr_sum_s4((S4){100}) != 107) sys_exit(22);
    if (kr_sum_s8(4, (S8){11,22}) != 136) sys_exit(23);
    if (kr_sum_s12(1, (S12){10,20,30}) != 141) sys_exit(24);
    if (kr_sum_s20(2, (S20){1,2,3,4,5}) != 17) sys_exit(25);
    if (kr_take_a8(10, (S8A8){0x0000000500000009ULL}) != 24) sys_exit(26);
    if (kr_take_u64(10, 0x0000000500000009ULL) != 24) sys_exit(32);
    if (kr_split_s8(1,2,3,4,5,6,7,(S8){100,200}) != 308) sys_exit(33);
    if (kr_a8_at3(1,2,3,(S8A8){0x000000040000000AULL}) != 18) sys_exit(34);
    if (kr_split_s12(1,2,(S12){10,20,30}) != 63) sys_exit(35);
    if (kr_sum_f2((F2){12.5f, 29.5f}) != 42) sys_exit(36);
    if (kr_sum_outer((Outer){{10}, {12, 20}}) != 42) sys_exit(37);
    if (kr_sum_mix5((Mix5){5, 37}) != 42) sys_exit(38);
    struct { S3 v; u8 guard; } g3; g3.guard = 0xA5; g3.v = kr_mk_s3(11, 22, 33);
    if (g3.v.a != 11 || g3.v.b != 22 || g3.v.c != 33 || g3.guard != 0xA5) sys_exit(27);
    if (kr_mk_s4(0xDEADBEEF).a != 0xDEADBEEF) sys_exit(28);
    S8 r8 = kr_mk_s8(777, 888); if (r8.a != 777 || r8.b != 888) sys_exit(29);
    S12 r12 = kr_mk_s12(3, 4, 5); if (r12.a != 3 || r12.b != 4 || r12.c != 5) sys_exit(30);
    S20 r20 = kr_mk_s20(10, 20, 30, 40, 50);
    if (r20.a != 10 || r20.b != 20 || r20.c != 30 || r20.d != 40 || r20.e != 50) sys_exit(31);
    sys_exit(42);
}
EOF
    for SPEC in \
        "riscv32:--target=riscv32-unknown-linux-gnu -march=rv32imafc -mabi=ilp32:${QEMU_RV32:-qemu-riscv32}" \
        "arm32:--target=armv7a-linux-gnueabi -mfloat-abi=softfp:${QEMU_ARM:-qemu-arm}" \
        "x86:--target=i686-linux-gnu -m32 -mstackrealign:${X86_EMU}"; do
        A="${SPEC%%:*}"; REST="${SPEC#*:}"; CFLAGS="${REST%%:*}"; RUNNER="${REST#*:}"
        if "$KRC" --arch="$A" -c "$TMP/c32_kr.kr" -o "$TMP/kr_${A}.o" >/dev/null 2>"$TMP/abi_${A}.err" && \
           clang -ffreestanding -O1 $CFLAGS -c "$TMP/c32_c.c" -o "$TMP/c_${A}.o" 2>>"$TMP/abi_${A}.err" && \
           ld.lld -static -e _start "$TMP/c_${A}.o" "$TMP/kr_${A}.o" -o "$TMP/bin_${A}" 2>>"$TMP/abi_${A}.err"; then
            set +e
            if [ "$RUNNER" = "native" ]; then timeout 5 "$TMP/bin_${A}"; else timeout 5 "$RUNNER" "$TMP/bin_${A}"; fi
            ARC=$?
            set -e
            if [ "$ARC" -eq 42 ]; then
                ok "c_struct_abi [$A: S3+guard/S4/S8/S12/S20/S8A8 KR<->C, rc=42]"
            else
                fail "c_struct_abi [$A] (rc=$ARC, want=42)"
            fi
        else
            fail "c_struct_abi [$A] (build/link failed: $(cat "$TMP/abi_${A}.err"))"
        fi
    done
fi

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]

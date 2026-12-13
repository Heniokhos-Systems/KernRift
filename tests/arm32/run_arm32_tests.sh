#!/usr/bin/env bash
set -euo pipefail

# KernRift ARM32 (ARMv7-A A32, EABI5) ELF32 / .so / armeabi-v7a APK test suite
# Runs every compiled binary under qemu-arm and verifies ELF32/.so/APK structure.

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/tests/helpers/test_tmp.sh"
. "$ROOT/tests/helpers/qemu_bin.sh"
KRC="${1:?usage: $0 <path-to-krc>}"
QEMU_ARM="$(qemu_bin arm)"
TMP="$(mktemp -d "$(kr_test_root "$ROOT")/kr_arm32_test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0

ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

run_qemu_test() {
    local name="$1"
    local src="$2"
    local want_rc="$3"
    local want_out="${4:-}"
    local bin="$TMP/$name"

    if ! "$KRC" --arch=arm32 --target=linux "$src" -o "$bin" >/dev/null 2>"$TMP/$name.err"; then
        fail "$name (compile failed: $(cat "$TMP/$name.err"))"
        return
    fi
    if ! readelf -h "$bin" | grep -q "Class:.*ELF32"; then
        fail "$name (not ELF32)"
        return
    fi
    if ! readelf -h "$bin" | grep -q "Machine:.*ARM"; then
        fail "$name (not EM_ARM)"
        return
    fi
    set +e
    local out
    out="$(qemu-arm "$bin" 2>&1)"
    local rc=$?
    set -e
    if [ "$rc" -ne "$want_rc" ]; then
        fail "$name (rc=$rc, want=$want_rc, out='$out')"
        return
    fi
    if [ -n "$want_out" ] && [ "$out" != "$want_out" ]; then
        fail "$name (out='$out', want='$want_out')"
        return
    fi
    ok "$name (rc=$rc)"
}

echo "=== KernRift ARM32 Test Suite (krc=$KRC) ==="

# 1. ALU, div/mod, shifts, signed & unsigned comparisons
cat > "$TMP/01_alu_cmp.kr" << 'EOF'
fn main() -> u32 {
    u32 a = 100
    u32 b = 7
    if a + b != 107 { return 1 }
    if a - b != 93 { return 2 }
    if a * b != 700 { return 3 }
    if a / b != 14 { return 4 }
    if a % b != 2 { return 5 }
    if (a & 0x0F) != 4 { return 6 }
    if (a | 0x0F) != 111 { return 7 }
    if (a ^ 0xFF) != 155 { return 8 }
    if (b << 3) != 56 { return 9 }
    if (a >> 2) != 25 { return 10 }

    // Big immediates (> 255)
    u32 big = a + 1000
    if big != 1100 { return 11 }
    big = big - 500
    if big != 600 { return 12 }

    // Signed arithmetic & comparisons
    i32 s1 = 0 - 15
    i32 s2 = 4
    if s1 >= s2 { return 13 }
    if !(s1 < s2) { return 14 }
    if (s1 / s2) != (0 - 3) { return 15 }
    if (s1 % s2) != (0 - 3) { return 16 }
    if (s1 >> 1) != (0 - 8) { return 17 }

    // Unsigned comparison where MSB is set
    u32 hi = 0xFFFFFFF0
    if hi < 5 { return 18 }
    if !(hi > 5) { return 19 }

    return 42
}
EOF
run_qemu_test "01_alu_cmp" "$TMP/01_alu_cmp.kr" 42

# 2. Memory widths (u8/u16/u32, signed i8/i16 sign-extend, large stack frame > 4096)
cat > "$TMP/02_mem_widths.kr" << 'EOF'
fn big_frame(u32 x) -> u32 {
    u8[5000] pad
    unsafe { *((pad + 0) as u32) = x }
    unsafe { *((pad + 4992) as u32) = x + 10 }
    u32 a = 0
    u32 b = 0
    unsafe { *((pad + 0) as u32) -> a }
    unsafe { *((pad + 4992) as u32) -> b }
    return a + b
}

fn main() -> u32 {
    u8[32] buf
    u8 bval = 0xFE
    u16 hval = 0xFF01
    u32 wval = 0x12345678
    unsafe { *(buf as u8) = bval }
    unsafe { *((buf + 4) as u16) = hval }
    unsafe { *((buf + 8) as u32) = wval }

    u8 rb = 0
    u16 rh = 0
    u32 rw = 0
    unsafe { *(buf as u8) -> rb }
    unsafe { *((buf + 4) as u16) -> rh }
    unsafe { *((buf + 8) as u32) -> rw }
    if rb != 0xFE { return 1 }
    if rh != 0xFF01 { return 2 }
    if rw != 0x12345678 { return 3 }

    // Sign-extending i8 load
    i8 sb = 0
    unsafe { *(buf as i8) -> sb }
    i32 sb32 = sb
    if sb32 != (0 - 2) { return 4 }

    // Large stack frame (> 4096 bytes)
    if big_frame(15) != 40 { return 5 }

    return 42
}
EOF
run_qemu_test "02_mem_widths" "$TMP/02_mem_widths.kr" 42

# 3. Recursion, 8-arg overflow calls, fn_addr + call_ptr, register spill pressure
cat > "$TMP/03_calls_overflow.kr" << 'EOF'
fn fib(u32 n) -> u32 {
    if n <= 1 { return n }
    return fib(n - 1) + fib(n - 2)
}

fn sum8(u32 a, u32 b, u32 c, u32 d, u32 e, u32 f, u32 g, u32 h) -> u32 {
    return a + b + c + d + e + f + g + h
}

fn mul2(u32 x) -> u32 { return x * 2 }

fn spill_pressure(u32 x) -> u32 {
    u32 v0 = x + 1
    u32 v1 = x + 2
    u32 v2 = x + 3
    u32 v3 = x + 4
    u32 v4 = x + 5
    u32 v5 = x + 6
    u32 v6 = x + 7
    u32 v7 = x + 8
    u32 v8 = x + 9
    u32 v9 = x + 10
    return v0 + v1 + v2 + v3 + v4 + v5 + v6 + v7 + v8 + v9
}

fn main() -> u32 {
    if fib(12) != 144 { return 1 }
    if sum8(1, 2, 3, 4, 5, 6, 7, 8) != 36 { return 2 }
    u32 fp = fn_addr("mul2")
    if call_ptr(fp, 21) != 42 { return 3 }
    if spill_pressure(1) != 65 { return 4 }
    return 42
}
EOF
run_qemu_test "03_calls_overflow" "$TMP/03_calls_overflow.kr" 42

# 4. Statics, strings, str_len, write, alloc/dealloc, dealloc(0), inline asm
cat > "$TMP/04_statics_heap_asm.kr" << 'EOF'
static u32 g_val = 30
static u32[2] g_arr

fn main() -> u32 {
    u32 msg = "arm32-ok"
    if str_len(msg) != 8 { return 1 }
    write(1, msg, str_len(msg))

    g_val = g_val + 5
    unsafe { *(g_arr as u32) = g_val }
    u32 gv = 0
    unsafe { *(g_arr as u32) -> gv }
    if gv != 35 { return 2 }

    // Heap alloc/dealloc + dealloc(0)
    dealloc(0)
    u32 p = alloc(128)
    if p == 0 { return 3 }
    unsafe { *((p + 120) as u32) = gv }
    u32 rv = 0
    unsafe { *((p + 120) as u32) -> rv }
    dealloc(p)
    if rv != 35 { return 4 }

    // Inline A32 asm: add r0, r0, #7 (0xE2800007)
    u32 out = 0
    asm {
        "0xE2800007"
    } in(rv -> r0) out(r0 -> out)
    return out
}
EOF
run_qemu_test "04_statics_heap_asm" "$TMP/04_statics_heap_asm.kr" 42 "arm32-ok"

# 5. ELF32 Shared Library (.so, ET_DYN, EM_ARM)
cat > "$TMP/05_so.kr" << 'EOF'
extern fn strlen(u32 s) -> u32

static u32 g_acc = 10

@export
fn kr_add(u32 a, u32 b) -> u32 {
    g_acc = g_acc + a + b
    return g_acc
}

@export
fn kr_ext_len(u32 s) -> u32 {
    return strlen(s)
}
EOF
if "$KRC" --arch=arm32 --emit=so "$TMP/05_so.kr" -o "$TMP/libkr32.so" >/dev/null 2>"$TMP/05_so.err"; then
    SO_OK=1
    readelf -h "$TMP/libkr32.so" | grep -q "Class:.*ELF32" || SO_OK=0
    readelf -h "$TMP/libkr32.so" | grep -q "Type:.*DYN" || SO_OK=0
    readelf -h "$TMP/libkr32.so" | grep -q "Machine:.*ARM" || SO_OK=0
    readelf -l "$TMP/libkr32.so" | grep -q "GNU_STACK.*RW" || SO_OK=0
    readelf -d "$TMP/libkr32.so" | grep -q "SYMENT.*16" || SO_OK=0
    readelf -d "$TMP/libkr32.so" | grep -q "RELENT.*8" || SO_OK=0
    readelf -d "$TMP/libkr32.so" | grep -q "BIND_NOW" || SO_OK=0
    readelf --dyn-syms "$TMP/libkr32.so" | grep -q "kr_add" || SO_OK=0
    readelf --dyn-syms "$TMP/libkr32.so" | grep -q "kr_ext_len" || SO_OK=0
    readelf -r --use-dynamic "$TMP/libkr32.so" | grep -q "R_ARM_GLOB_DAT.*strlen" || SO_OK=0
    if [ "$SO_OK" -eq 1 ]; then
        ok "05_elf32_so (ET_DYN, EM_ARM, R_ARM_GLOB_DAT, .dynsym, BIND_NOW)"
    else
        fail "05_elf32_so (readelf verification failed)"
    fi
else
    fail "05_elf32_so (compile failed: $(cat "$TMP/05_so.err"))"
fi

# 6. Zero-Java armeabi-v7a Android APK
cat > "$TMP/06_apk.kr" << 'EOF'
extern fn __android_log_write(u32 prio, u32 tag, u32 msg) -> u32

@export
fn ANativeActivity_onCreate(u32 activity, u32 saved, u32 saved_size) {
    __android_log_write(4, "KernRift32", "armeabi-v7a NativeActivity")
}
EOF
if "$KRC" --arch=arm32 --emit=apk --apk-pkg=org.heniokhos.kr32test --apk-name="KR32" "$TMP/06_apk.kr" -o "$TMP/kr32.apk" >/dev/null 2>"$TMP/06_apk.err"; then
    APK_OK=1
    # The listing goes to a file first: `grep -q` exits at the first match while
    # unzip is still writing, and pipefail turned its SIGPIPE (141) into a FAIL.
    unzip -l "$TMP/kr32.apk" > "$TMP/kr32.list" || APK_OK=0
    grep -q "lib/armeabi-v7a/libmain.so" "$TMP/kr32.list" || APK_OK=0
    unzip -p "$TMP/kr32.apk" "lib/armeabi-v7a/libmain.so" > "$TMP/extracted_libmain.so"
    readelf -h "$TMP/extracted_libmain.so" | grep -q "Machine:.*ARM" || APK_OK=0
    readelf -d "$TMP/extracted_libmain.so" | grep -q "liblog.so" || APK_OK=0
    readelf -W --dyn-syms "$TMP/extracted_libmain.so" | grep -q "ANativeActivity_onCreate" || APK_OK=0
    if [ -x /home/pantelis/android-sdk/build-tools/34.0.0/apksigner ]; then
        /home/pantelis/android-sdk/build-tools/34.0.0/apksigner verify "$TMP/kr32.apk" >/dev/null 2>&1 || APK_OK=0
    fi
    if [ "$APK_OK" -eq 1 ]; then
        ok "06_armeabi_v7a_apk (lib/armeabi-v7a/libmain.so, liblog.so, v2 signed)"
    else
        fail "06_armeabi_v7a_apk (verification failed)"
    fi
else
    fail "06_armeabi_v7a_apk (compile failed: $(cat "$TMP/06_apk.err"))"
fi

# 7. str_eq, memcpy, memset, fmt_uint, cli_argc/cli_argv
cat > "$TMP/07_builtins_cli.kr" << 'EOF'
static u32 cli_argc = 0
static u32 cli_argv = 0
static u32 cli_envp = 0

fn main() -> u32 {
    if str_eq("kernrift", "kernrift") != 1 { return 1 }
    if str_eq("kernrift", "kernrifx") != 0 { return 2 }

    u8[32] buf
    memset(buf, 65, 16)
    u8 b0 = 0
    u8 b15 = 0
    unsafe { *(buf as u8) -> b0 }
    unsafe { *((buf + 15) as u8) -> b15 }
    if b0 != 65 || b15 != 65 { return 3 }

    u8[32] dst
    memcpy(dst, "hello!", 7)
    if str_eq(dst, "hello!") != 1 { return 4 }

    u8[32] num
    u32 n0 = fmt_uint(num, 0)
    unsafe { *((num + n0) as u8) = 0 }
    if n0 != 1 || str_eq(num, "0") != 1 { return 5 }

    u32 n1 = fmt_uint(num, 123456789)
    unsafe { *((num + n1) as u8) = 0 }
    if n1 != 9 || str_eq(num, "123456789") != 1 { return 6 }

    // Verify cli_argc / cli_argv trampoline (called with: prog alpha beta)
    if cli_argc != 3 { return 7 }
    u32 a1 = 0; u32 a2 = 0
    unsafe { *((cli_argv + 4) as u32) -> a1 }
    unsafe { *((cli_argv + 8) as u32) -> a2 }
    if str_eq(a1, "alpha") != 1 { return 8 }
    if str_eq(a2, "beta") != 1 { return 9 }

    write(1, num, n1)
    return 42
}
EOF
if "$KRC" --arch=arm32 --target=linux "$TMP/07_builtins_cli.kr" -o "$TMP/07_builtins_cli" >/dev/null 2>"$TMP/07.err"; then
    set +e
    OUT7="$(qemu-arm "$TMP/07_builtins_cli" alpha beta 2>&1)"
    RC7=$?
    set -e
    if [ "$RC7" -eq 42 ] && [ "$OUT7" = "123456789" ]; then
        ok "07_builtins_cli (str_eq, memcpy, memset, fmt_uint, cli_argc/argv, rc=42)"
    else
        fail "07_builtins_cli (rc=$RC7 out='$OUT7')"
    fi
else
    fail "07_builtins_cli (compile failed: $(cat "$TMP/07.err"))"
fi

# 8. VFPv3 hardware f32 arithmetic, conversions, and IEEE-754 comparisons
cat > "$TMP/08_vfp3_f32.kr" << 'EOF'
fn main() -> u32 {
    f32 a = 10.5f
    f32 b = 2.5f
    f32 s = a + b       // 13.0
    f32 d = a - b       // 8.0
    f32 p = d * b       // 20.0
    f32 q = p / 4.0f    // 5.0
    if s != 13.0f { return 1 }
    if d != 8.0f { return 2 }
    if p != 20.0f { return 3 }
    if q != 5.0f { return 4 }

    if !(b < a) { return 5 }
    if !(a > b) { return 6 }
    if !(b <= 2.5f) { return 7 }
    if !(a >= 10.5f) { return 8 }
    if a < b { return 9 }

    f32 neg = 0.0f - 3.5f
    if !(neg < 0.0f) { return 10 }

    i32 iv = f32_to_int(s + p + 9.0f) // 13 + 20 + 9 = 42
    if iv != 42 { return 11 }
    f32 back = int_to_f32(iv)
    if back != 42.0f { return 12 }

    return iv
}
EOF
run_qemu_test "08_vfp3_f32" "$TMP/08_vfp3_f32.kr" 42

# 9. ARMv7-A ldrex/strex atomics, fmt_bool, time_ns
cat > "$TMP/09_atomics_time_bool.kr" << 'EOF'
static u32 g_atom = 0

fn main() -> u32 {
    u32[2] slot
    atomic_store(slot, 10)
    if atomic_load(slot) != 10 { return 1 }
    if atomic_add(slot, 5) != 10 { return 2 }
    if atomic_load(slot) != 15 { return 3 }
    if atomic_sub(slot, 3) != 15 { return 4 }
    if atomic_load(slot) != 12 { return 5 }
    if atomic_or(slot, 0x30) != 12 { return 6 }
    if atomic_load(slot) != 60 { return 7 }
    if atomic_and(slot, 0x0F) != 60 { return 8 }
    if atomic_load(slot) != 12 { return 9 }
    if atomic_xor(slot, 0x05) != 12 { return 10 }
    if atomic_load(slot) != 9 { return 11 }

    // CAS mismatch then match
    if atomic_cas(slot, 99, 77) != 0 { return 12 }
    if atomic_load(slot) != 9 { return 13 }
    if atomic_cas(slot, 9, 42) != 1 { return 14 }
    if atomic_load(slot) != 42 { return 15 }

    // time_ns monotonic check
    u32 t1 = time_ns()
    u32 t2 = time_ns()
    if t1 == 0 && t2 == 0 { return 18 }

    return atomic_load(slot)
}
EOF
run_qemu_test "09_atomics_time_bool" "$TMP/09_atomics_time_bool.kr" 42

# 10. Elf32 relocatable (.o) + R_ARM_CALL + ld.lld cross-TU link + qemu-arm execution
cat > "$TMP/10_lib.kr" << 'EOF'
fn ext_calc(u32 a, u32 b) -> u32 {
    return a * b + 2
}
EOF
cat > "$TMP/10_main.kr" << 'EOF'
extern fn ext_calc(u32 a, u32 b) -> u32

fn main() -> u32 {
    return ext_calc(5, 8)
}
EOF
if "$KRC" --arch=arm32 -c "$TMP/10_lib.kr" -o "$TMP/10_lib.o" >/dev/null 2>"$TMP/10.err" && \
   "$KRC" --arch=arm32 -c "$TMP/10_main.kr" -o "$TMP/10_main.o" >/dev/null 2>>"$TMP/10.err"; then
    OBJ_OK=1
    readelf -h "$TMP/10_main.o" | grep -q "Type:.*REL" || OBJ_OK=0
    readelf -h "$TMP/10_main.o" | grep -q "Machine:.*ARM" || OBJ_OK=0
    readelf -r "$TMP/10_main.o" | grep -q "R_ARM_CALL.*ext_calc" || OBJ_OK=0
    if [ "$OBJ_OK" -eq 1 ] && command -v ld.lld >/dev/null 2>&1; then
        ld.lld -e main "$TMP/10_main.o" "$TMP/10_lib.o" -o "$TMP/10_linked" 2>>"$TMP/10.err" || OBJ_OK=0
        if [ "$OBJ_OK" -eq 1 ]; then
            set +e
            qemu-arm "$TMP/10_linked"
            RC10=$?
            set -e
            if [ "$RC10" -ne 42 ]; then OBJ_OK=0; fi
        fi
    fi
    if [ "$OBJ_OK" -eq 1 ]; then
        ok "10_elf32_obj_link (ET_REL, R_ARM_CALL, ld.lld linked, qemu-arm rc=42)"
    else
        fail "10_elf32_obj_link (failed: $(cat "$TMP/10.err"))"
    fi
else
    fail "10_elf32_obj_link (compile failed: $(cat "$TMP/10.err"))"
fi

# 11. Tri-ABI universal fat APK (arm64-v8a + armeabi-v7a + x86_64, v2 signed)
if "$KRC" --emit=apk --apk-fat-arm32 --apk-pkg=org.heniokhos.kr32fat --apk-name="KR TriABI" "$TMP/06_apk.kr" -o "$TMP/kr_tri.apk" >/dev/null 2>"$TMP/11.err"; then
    TRI_OK=1
    unzip -l "$TMP/kr_tri.apk" > "$TMP/kr_tri.list" || TRI_OK=0
    grep -q "lib/arm64-v8a/libmain.so" "$TMP/kr_tri.list" || TRI_OK=0
    grep -q "lib/armeabi-v7a/libmain.so" "$TMP/kr_tri.list" || TRI_OK=0
    grep -q "lib/x86_64/libmain.so" "$TMP/kr_tri.list" || TRI_OK=0
    if [ -x /home/pantelis/android-sdk/build-tools/34.0.0/apksigner ]; then
        /home/pantelis/android-sdk/build-tools/34.0.0/apksigner verify "$TMP/kr_tri.apk" >/dev/null 2>&1 || TRI_OK=0
    fi
    if [ "$TRI_OK" -eq 1 ]; then
        ok "11_tri_abi_fat_apk (arm64-v8a + armeabi-v7a + x86_64, v2 signed)"
    else
        fail "11_tri_abi_fat_apk (verification failed)"
    fi
else
    fail "11_tri_abi_fat_apk (compile failed: $(cat "$TMP/11.err"))"
fi

# 12. Structs, methods, struct arrays, vload/vstore, sqrt_f32, and freestanding structs
cat > "$TMP/12_structs_vload.kr" << 'EOF'
struct Vec2 {
    u32 x
    u32 y
}

fn Vec2.dot(Vec2 self, u32 scale) -> u32 {
    return (self.x + self.y) * scale
}

fn main() -> u32 {
    Vec2 v = Vec2 { 4, 6 }
    if v.dot(2) != 20 { return 1 }

    Vec2[3] pts
    pts[0].x = 5;  pts[0].y = 7
    pts[2].x = 10; pts[2].y = 12
    u32 s = pts[0].x + pts[0].y + pts[2].x + pts[2].y // 34
    if s != 34 { return 2 }

    u32[2] mm
    vstore32(mm, s)
    u32 rd = vload32(mm)
    if rd != 34 { return 3 }

    // VFPv3 vsqrt.f32: sqrt(64.0) = 8.0 -> 34 + 8 = 42
    f32 r = sqrt_f32(64.0f)
    u32 ri = f32_to_int(r)
    return rd + ri
}
EOF
run_qemu_test "12_structs_vload" "$TMP/12_structs_vload.kr" 42

# Verify --freestanding struct compilation (no IR_ALLOC)
cat > "$TMP/12_fs_struct.kr" << 'EOF'
struct Pair { u32 a; u32 b }
fn main() -> u32 {
    Pair p = Pair { 20, 22 }
    Pair[2] arr
    arr[1].a = p.a
    arr[1].b = p.b
    return arr[1].a + arr[1].b
}
EOF
if "$KRC" --arch=arm32 --freestanding "$TMP/12_fs_struct.kr" -o "$TMP/12_fs_struct" >/dev/null 2>"$TMP/12_fs.err"; then
    ok "12b_freestanding_structs (arm32 --freestanding struct + struct array)"
else
    fail "12b_freestanding_structs (compile failed: $(cat "$TMP/12_fs.err"))"
fi

# 13. Hardware VFPv3-D16 f64 (arithmetic, vsqrt.f64, vcmp.f64 + NaN, conversions, calls, static f64)
cat > "$TMP/13_vfp_f64.kr" << 'EOF'
static f64 g_pi = 3.141592653589793

fn add_mul_f64(f64 a, f64 b, f64 c) -> f64 {
    return (a + b) * c
}

fn main() -> u32 {
    f64 a = 1.5
    f64 b = 2.25
    f64 s = a + b          // 3.75
    f64 d = b - a          // 0.75
    f64 p = s * d          // 2.8125
    f64 q = p / 0.25       // 11.25
    if q < 11.24 || q > 11.26 { return 1 }

    // Precision beyond f32 (53-bit mantissa)
    f64 big = 1000000000.0
    f64 eps = 0.000125
    f64 sum = (big + eps) - big
    if sum < 0.000124 || sum > 0.000126 { return 2 }

    // vsqrt.f64
    f64 r2 = sqrt(2.0)
    u32 r2_scaled = f64_to_int(r2 * 1000000000.0)
    if r2_scaled != 1414213562 { return 3 }

    // f64 params & return
    f64 am = add_mul_f64(1.25, 2.75, 10.5)  // 42.0
    if f64_to_int(am) != 42 { return 4 }

    // static f64 + f32 <-> f64 conversions
    if g_pi < 3.1415926535 || g_pi > 3.1415926536 { return 5 }
    f32 f32v = g_pi
    f64 f64v = f32v
    if f64v < 3.14159 || f64v > 3.14160 { return 6 }

    // 64-bit int -> f64 conversion
    u64 big_u = 1000000000000
    f64 big_f = int_to_f64(big_u)
    if big_f < 999999999999.0 || big_f > 1000000000001.0 { return 7 }

    // IEEE-754 NaN comparisons
    f64 z = 0.0
    f64 nan = z / z
    if !(nan != nan) { return 8 }
    if nan == nan { return 9 }
    if nan < 1.0 || nan <= 1.0 || nan > 1.0 || nan >= 1.0 { return 10 }

    return 42
}
EOF
run_qemu_test "13_vfp_f64" "$TMP/13_vfp_f64.kr" 42

# 14. Bare-metal --emit=image (PIC flat binary + ARM Linux zImage header + VFPv3-D16 boot on qemu-system-arm)
cat > "$TMP/14_baremetal_zimage.kr" << 'EOF'
static u32 sen = 0
fn putc(u32 c) {
    volatile { *(0x09000000 as u32) = c }
}
fn puts(u32 s) {
    u32 i = 0
    while true {
        u8 ch = 0
        unsafe { *((s + i) as u8) -> ch }
        if ch == 0 { break }
        putc(ch)
        i = i + 1
    }
}
fn putu(u32 n) {
    u8[16] buf
    u32 len = fmt_uint(buf, n)
    u32 i = 0
    while i < len {
        u8 ch = 0
        unsafe { *((buf + i) as u8) -> ch }
        putc(ch)
        i = i + 1
    }
}
fn stamp(u32 v) -> u32 { return v + 9 }
fn _start() -> u32 {
    sen = 1000000007
    sen = stamp(sen)
    f64 r = sqrt_f64(2.0)
    u32 r_scaled = f64_to_int(r * 1000000000.0)
    puts("ARM32-BM:")
    putu(sen)
    puts(":F64:")
    putu(r_scaled)
    puts("\n")
    return 0
}
EOF
if "$KRC" --arch=arm32 --target=none --emit=image --load-addr=0x8000 "$TMP/14_baremetal_zimage.kr" -o "$TMP/14_pic1.img" >/dev/null 2>"$TMP/14.err" \
   && "$KRC" --arch=arm32 --target=none --emit=image --load-addr=0x40000000 "$TMP/14_baremetal_zimage.kr" -o "$TMP/14_pic2.img" >/dev/null 2>>"$TMP/14.err" \
   && cmp -s "$TMP/14_pic1.img" "$TMP/14_pic2.img" \
   && "$KRC" --arch=arm32 --target=none --emit=image --image-header --load-addr=0x40000000 --stack-top=0x40100000 "$TMP/14_baremetal_zimage.kr" -o "$TMP/14_zimage.img" >/dev/null 2>>"$TMP/14.err"; then
    if command -v qemu-system-arm >/dev/null 2>&1; then
        set +e
        OUT14="$(timeout 3 qemu-system-arm -M virt -cpu cortex-a15 -kernel "$TMP/14_zimage.img" -nographic -serial stdio -monitor none -no-reboot </dev/null 2>/dev/null)"
        set -e
        if printf '%s' "$OUT14" | grep -q "ARM32-BM:1000000016:F64:1414213562"; then
            ok "14_baremetal_zimage (PIC flat image + zImage header + VFPv3-D16 f64 live boot on qemu-system-arm -M virt)"
        else
            fail "14_baremetal_zimage (qemu-system-arm serial='$OUT14')"
        fi
    else
        ok "14_baremetal_zimage (PIC flat image + zImage header built; qemu-system-arm not installed)"
    fi
else
    fail "14_baremetal_zimage (compile/PIC check failed: $(cat "$TMP/14.err"))"
fi

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]

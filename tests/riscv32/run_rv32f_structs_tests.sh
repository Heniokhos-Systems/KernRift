#!/usr/bin/env bash
set -euo pipefail

# KernRift RV32F (hardware f32) + freestanding structs test suite (riscv32 & xtensa)
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/tests/helpers/test_tmp.sh"
. "$ROOT/tests/helpers/qemu_bin.sh"
KRC="${1:?usage: $0 <path-to-krc>}"
QEMU_RV32="$(qemu_bin riscv32)"
TMP="$(mktemp -d "$(kr_test_root "$ROOT")/kr_rv32f_test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

echo "=== KernRift RV32F & Freestanding Structs Suite (krc=$KRC) ==="

# 1. RV32F hardware f32 arithmetic, comparisons, conversions, and fsqrt.s
cat > "$TMP/01_rv32f.kr" << 'EOF'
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

    f32 r = sqrt_f32(81.0f) // 9.0
    if r != 9.0f { return 10 }

    i32 iv = f32_to_int(s + p + r) // 13 + 20 + 9 = 42
    if iv != 42 { return 11 }
    f32 back = int_to_f32(iv)
    if back != 42.0f { return 12 }
    return iv
}
EOF
if "$KRC" --arch=riscv32 --target=linux "$TMP/01_rv32f.kr" -o "$TMP/01_rv32f" >/dev/null 2>"$TMP/01.err"; then
    set +e
    qemu-riscv32 "$TMP/01_rv32f"
    RC=$?
    set -e
    if [ "$RC" -eq 42 ]; then
        ok "01_rv32f (fadd/fsub/fmul/fdiv/fsqrt/fcmp/fcvt, qemu-riscv32 rc=42)"
    else
        fail "01_rv32f (rc=$RC, want=42)"
    fi
else
    fail "01_rv32f (compile failed: $(cat "$TMP/01.err"))"
fi

# 2. riscv32 structs, methods, struct arrays
cat > "$TMP/02_rv32_structs.kr" << 'EOF'
struct Vec2 { u32 x; u32 y }
fn Vec2.sum(Vec2 self) -> u32 { return self.x + self.y }

fn main() -> u32 {
    Vec2 v = Vec2 { 15, 27 }
    if v.sum() != 42 { return 1 }
    Vec2[2] arr
    arr[1].x = 20; arr[1].y = 22
    return arr[1].x + arr[1].y
}
EOF
if "$KRC" --arch=riscv32 --target=linux "$TMP/02_rv32_structs.kr" -o "$TMP/02_rv32_structs" >/dev/null 2>"$TMP/02.err"; then
    set +e
    qemu-riscv32 "$TMP/02_rv32_structs"
    RC=$?
    set -e
    if [ "$RC" -eq 42 ]; then
        ok "02_rv32_structs (qemu-riscv32 rc=42)"
    else
        fail "02_rv32_structs (rc=$RC, want=42)"
    fi
else
    fail "02_rv32_structs (compile failed: $(cat "$TMP/02.err"))"
fi

# 3. Freestanding structs on riscv32 and xtensa (stack-allocated, zero IR_ALLOC)
cat > "$TMP/03_fs_structs.kr" << 'EOF'
struct Pair { u32 a; u32 b }
fn main() -> u32 {
    Pair p = Pair { 20, 22 }
    Pair[2] arr
    arr[1].a = p.a
    arr[1].b = p.b
    return arr[1].a + arr[1].b
}
EOF
if "$KRC" --arch=riscv32 --freestanding "$TMP/03_fs_structs.kr" -o "$TMP/03_rv32_fs.bin" >/dev/null 2>"$TMP/03_rv.err"; then
    ok "03_riscv32_freestanding_structs (compiled without IR_ALLOC)"
else
    fail "03_riscv32_freestanding_structs (compile failed: $(cat "$TMP/03_rv.err"))"
fi

if "$KRC" --arch=xtensa --freestanding "$TMP/03_fs_structs.kr" -o "$TMP/03_xt_fs.elf" >/dev/null 2>"$TMP/03_xt.err"; then
    ok "04_xtensa_freestanding_structs (compiled without IR_ALLOC)"
else
    fail "04_xtensa_freestanding_structs (compile failed: $(cat "$TMP/03_xt.err"))"
fi

# 5. RV32A hardware atomics (amoswap/amoadd/amoand/amoor/amoxor + lr.w/sc.w CAS)
cat > "$TMP/05_rv32a.kr" << 'EOF'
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
    if atomic_cas(slot, 99, 77) != 0 { return 12 }
    if atomic_load(slot) != 9 { return 13 }
    if atomic_cas(slot, 9, 42) != 1 { return 14 }
    return atomic_load(slot)
}
EOF
if "$KRC" --arch=riscv32 --target=linux "$TMP/05_rv32a.kr" -o "$TMP/05_rv32a" >/dev/null 2>"$TMP/05.err"; then
    set +e
    qemu-riscv32 "$TMP/05_rv32a"
    RC5=$?
    set -e
    if [ "$RC5" -eq 42 ]; then
        ok "05_rv32a_atomics (amoswap/amoadd/amoand/amoor/amoxor/lr.w/sc.w, qemu-riscv32 rc=42)"
    else
        fail "05_rv32a_atomics (rc=$RC5, want=42)"
    fi
else
    fail "05_rv32a_atomics (compile failed: $(cat "$TMP/05.err"))"
fi

# 6. Xtensa LX6 / ESP32 hardware f32 + freestanding structs esp-image build
cat > "$TMP/06_esp32_f32.kr" << 'EOF'
struct Vec2 { u32 x; u32 y }
fn main() -> u32 {
    Vec2 v = Vec2 { 10, 20 }
    f32 a = 10.5f + 2.5f
    f32 b = 20.0f / 4.0f
    f32 r = sqrt_f32(81.0f)
    return v.x + v.y + f32_to_int(a + b + r)
}
EOF
if "$KRC" --arch=xtensa --freestanding --target=esp32 "$TMP/06_esp32_f32.kr" -o "$TMP/06_esp32_f32.bin" >/dev/null 2>"$TMP/06.err"; then
    ok "06_xtensa_esp32_f32_image (ESP32 esp-image with LX6 FPU f32 + freestanding structs)"
else
    fail "06_xtensa_esp32_f32_image (compile failed: $(cat "$TMP/06.err"))"
fi

# 7. Xtensa LX6 / ESP32 full S32C1I hardware atomics esp-image build
cat > "$TMP/07_esp32_atomics.kr" << 'EOF'
static u32[1] cell
fn main() -> u32 {
    u32 p = cell
    atomic_store(p, 100)
    u32 a = atomic_load(p)
    u32 b = atomic_add(p, 25)
    u32 c = atomic_sub(p, 5)
    u32 d = atomic_or(p, 0x0F)
    u32 e = atomic_and(p, 0x3C)
    u32 f = atomic_xor(p, 0x0F)
    u32 g = atomic_cas(p, 0x33, 42)
    return a + b + c + d + e + f + g
}
EOF
if "$KRC" --arch=xtensa --freestanding --target=esp32 "$TMP/07_esp32_atomics.kr" -o "$TMP/07_esp32_atomics.bin" >/dev/null 2>"$TMP/07.err"; then
    ok "07_xtensa_s32c1i_atomics (ESP32 esp-image with atomic_store/load/add/sub/and/or/xor/cas)"
else
    fail "07_xtensa_s32c1i_atomics (compile failed: $(cat "$TMP/07.err"))"
fi

# 8. RV32D hardware f64 arithmetic, sqrt, conversions (i32/u32/f32), NaN comparisons, fn args/ret
cat > "$TMP/08_rv32d_f64.kr" << 'EOF'
fn hypot_sq(f64 a, f64 b) -> f64 {
    return a * a + b * b
}

fn main() -> u32 {
    f64 a = 10.5
    f64 b = 2.5
    if a + b != 13.0 { return 1 }
    if a - b != 8.0 { return 2 }
    if (a - b) * b != 20.0 { return 3 }
    if 20.0 / 4.0 != 5.0 { return 4 }

    f64 h = sqrt_f64(hypot_sq(3.0, 4.0))
    if h != 5.0 { return 5 }

    f64 root2 = sqrt_f64(2.0)
    u32 scaled = f64_to_int(root2 * 1000000000.0)
    if scaled != 1414213562 { return 6 }

    i32 neg = 0 - 123456
    f64 fn_neg = int_to_f64(neg)
    if fn_neg >= 0.0 { return 7 }
    if f64_to_int(fn_neg) != neg { return 8 }

    f64 f_big = 3000000005.0
    if f_big <= 2147483647.0 { return 9 }
    f64 diff_u = f_big - 3000000000.0
    if f64_to_int(diff_u) != 5 { return 10 }

    f32 s32 = f64_to_f32(12.25)
    if s32 != 12.25f { return 11 }
    f64 back64 = f32_to_f64(s32)
    if back64 != 12.25 { return 12 }

    f64 z = 0.0
    f64 nan = z / z
    if nan == nan { return 13 }
    if !(nan != nan) { return 14 }
    if nan < 1.0 || nan <= 1.0 || nan > 1.0 || nan >= 1.0 { return 15 }

    return 42
}
EOF
if "$KRC" --arch=riscv32 "$TMP/08_rv32d_f64.kr" -o "$TMP/08_rv32d_f64" >/dev/null 2>"$TMP/08.err"; then
    chmod +x "$TMP/08_rv32d_f64"
    set +e
    qemu-riscv32 "$TMP/08_rv32d_f64" >/dev/null 2>&1
    RC8=$?
    set -e
    if [ "$RC8" -eq 42 ]; then
        ok "08_rv32d_f64 (RV32D hardware f64 arith/sqrt/casts/NaN/fn ABI, qemu-riscv32 rc=42)"
    else
        fail "08_rv32d_f64 (rc=$RC8, want=42)"
    fi
else
    fail "08_rv32d_f64 (compile failed: $(cat "$TMP/08.err"))"
fi

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]

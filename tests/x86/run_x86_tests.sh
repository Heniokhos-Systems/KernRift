#!/usr/bin/env bash
set -euo pipefail

# KernRift 32-bit x86 (IA-32 / i686 + SSE2) ELF32 & .o test suite
# Runs every compiled binary BOTH natively (Linux IA32 emulation) and under qemu-i386.

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WINE_RUN="$ROOT/tests/helpers/wine/wine"   # no display, no GPU
. "$ROOT/tests/helpers/test_tmp.sh"
. "$ROOT/tests/helpers/pipe_has.sh"
. "$ROOT/tests/helpers/qemu_bin.sh"
KRC="${1:?usage: $0 <path-to-krc>}"
QEMU_I386="$(qemu_bin i386 || true)"
TMP="$(mktemp -d "$(kr_test_root "$ROOT")/kr_x86_test.XXXXXX")"
export TMPDIR="$TMP"   # child mktemp / tempfile stay in the run's scratch dir (#534)
. "$ROOT/tests/helpers/apk_test_key.sh"; kr_apk_test_key "$TMP/xdg"
. "$ROOT/tests/helpers/wine/prefix.sh"
trap 'kr_wine_prefix_stop "$TMP/wpfx"; rm -rf "$TMP"' EXIT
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

# Probe once whether this host kernel supports native 32-bit IA-32 execution.
CAN_NATIVE_X86=0
cat > "$TMP/_probe32.kr" << 'EOF'
fn main() -> u32 { return 7 }
EOF
if "$KRC" --arch=x86 --target=linux "$TMP/_probe32.kr" -o "$TMP/_probe32" >/dev/null 2>&1; then
    chmod +x "$TMP/_probe32"
    set +e
    "$TMP/_probe32" >/dev/null 2>&1
    [ $? -eq 7 ] && CAN_NATIVE_X86=1
    set -e
fi
if [ "$CAN_NATIVE_X86" -eq 0 ] && [ -z "$QEMU_I386" ]; then
    echo "error: neither native IA-32 execution nor qemu-i386 is available" >&2
    exit 1
fi

PASS=0
FAIL=0

ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

run_x86_test() {
    local name="$1"
    local src="$2"
    local want_rc="$3"
    local want_out="${4:-}"
    local bin="$TMP/$name"

    if ! "$KRC" --arch=x86 --target=linux "$src" -o "$bin" >/dev/null 2>"$TMP/$name.err"; then
        fail "$name (compile failed: $(cat "$TMP/$name.err"))"
        return
    fi
    if ! readelf -h "$bin" | pipe_has "Class:.*ELF32"; then
        fail "$name (not ELF32)"
        return
    fi
    if ! readelf -h "$bin" | pipe_has "Machine:.*Intel 80386"; then
        fail "$name (not EM_386)"
        return
    fi
    chmod +x "$bin"

    local ran=""
    # 1) Native execution on Linux IA32 emulation (if host supports it)
    if [ "$CAN_NATIVE_X86" -eq 1 ]; then
        set +e
        local out_nat
        out_nat="$("$bin" 2>&1)"
        local rc_nat=$?
        set -e
        if [ "$rc_nat" -ne "$want_rc" ]; then
            fail "$name [native] (rc=$rc_nat, want=$want_rc, out='$out_nat')"
            return
        fi
        if [ -n "$want_out" ] && [ "$out_nat" != "$want_out" ]; then
            fail "$name [native] (out='$out_nat', want='$want_out')"
            return
        fi
        ran="native"
    fi

    # 2) qemu-i386 execution
    if [ -n "$QEMU_I386" ]; then
        set +e
        local out_q
        out_q="$("$QEMU_I386" "$bin" 2>&1)"
        local rc_q=$?
        set -e
        if [ "$rc_q" -ne "$want_rc" ]; then
            fail "$name [qemu-i386] (rc=$rc_q, want=$want_rc, out='$out_q')"
            return
        fi
        if [ -n "$want_out" ] && [ "$out_q" != "$want_out" ]; then
            fail "$name [qemu-i386] (out='$out_q', want='$want_out')"
            return
        fi
        ran="${ran:+$ran + }qemu-i386"
    fi

    ok "$name ($ran rc=$want_rc)"
}

echo "=== KernRift x86 (IA-32 / i686 + SSE2) Test Suite (krc=$KRC) ==="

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
run_x86_test "01_alu_cmp" "$TMP/01_alu_cmp.kr" 42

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
run_x86_test "02_mem_widths" "$TMP/02_mem_widths.kr" 42

# 3. Recursion, 8-arg cdecl calls, fn_addr + call_ptr, register spill pressure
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
run_x86_test "03_calls_overflow" "$TMP/03_calls_overflow.kr" 42

# 4. Statics, strings, str_len, write, alloc/dealloc, dealloc(0), inline x86 asm
cat > "$TMP/04_statics_heap_asm.kr" << 'EOF'
static u32 g_val = 30
static u32[2] g_arr

fn main() -> u32 {
    u32 msg = "i386-ok!"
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

    // Inline IA-32 asm: add eax, 7 (0x83 0xC0 0x07)
    u32 out = 0
    asm {
        "0x83 0xC0 0x07"
    } in(rv -> eax) out(eax -> out)
    return out
}
EOF
run_x86_test "04_statics_heap_asm" "$TMP/04_statics_heap_asm.kr" 42 "i386-ok!"

# 5. str_eq, memcmp, memcpy, memset, fmt_uint, cli_argc/cli_argv
cat > "$TMP/05_builtins_cli.kr" << 'EOF'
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
if "$KRC" --arch=x86 --target=linux "$TMP/05_builtins_cli.kr" -o "$TMP/05_builtins_cli" >/dev/null 2>"$TMP/05.err"; then
    chmod +x "$TMP/05_builtins_cli"
    OK5=1; RAN5=""; ERR5=""
    if [ "$CAN_NATIVE_X86" -eq 1 ]; then
        set +e; OUT5N="$("$TMP/05_builtins_cli" alpha beta 2>&1)"; RC5N=$?; set -e
        if [ "$RC5N" -ne 42 ] || [ "$OUT5N" != "123456789" ]; then OK5=0; ERR5="nat: rc=$RC5N out='$OUT5N'"; fi
        RAN5="native"
    fi
    if [ -n "$QEMU_I386" ]; then
        set +e; OUT5Q="$("$QEMU_I386" "$TMP/05_builtins_cli" alpha beta 2>&1)"; RC5Q=$?; set -e
        if [ "$RC5Q" -ne 42 ] || [ "$OUT5Q" != "123456789" ]; then OK5=0; ERR5="${ERR5:+$ERR5, }qemu: rc=$RC5Q out='$OUT5Q'"; fi
        RAN5="${RAN5:+$RAN5 + }qemu-i386"
    fi
    if [ "$OK5" -eq 1 ]; then
        ok "05_builtins_cli ($RAN5, cli_argc/argv, rc=42)"
    else
        fail "05_builtins_cli ($ERR5)"
    fi
else
    fail "05_builtins_cli (compile failed: $(cat "$TMP/05.err"))"
fi

# 6. SSE2 hardware f32 arithmetic, conversions, and IEEE-754 comparisons
cat > "$TMP/06_sse2_f32.kr" << 'EOF'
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
run_x86_test "06_sse2_f32" "$TMP/06_sse2_f32.kr" 42

# 7. Hardware x86 lock atomics + time_ns
cat > "$TMP/07_atomics_time.kr" << 'EOF'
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
run_x86_test "07_atomics_time" "$TMP/07_atomics_time.kr" 42

# 8. Elf32 relocatable (.o) + R_386_PC32 + ld.lld cross-TU link + native & qemu-i386 execution
cat > "$TMP/08_lib.kr" << 'EOF'
fn ext_calc(u32 a, u32 b) -> u32 {
    return a * b + 2
}
EOF
cat > "$TMP/08_main.kr" << 'EOF'
extern fn ext_calc(u32 a, u32 b) -> u32

fn main() -> u32 {
    return ext_calc(5, 8)
}
EOF
if "$KRC" --arch=x86 -c "$TMP/08_lib.kr" -o "$TMP/08_lib.o" >/dev/null 2>"$TMP/08.err" && \
   "$KRC" --arch=x86 -c "$TMP/08_main.kr" -o "$TMP/08_main.o" >/dev/null 2>>"$TMP/08.err"; then
    OBJ_OK=1
    readelf -h "$TMP/08_main.o" | pipe_has "Type:.*REL" || OBJ_OK=0
    readelf -h "$TMP/08_main.o" | pipe_has "Machine:.*Intel 80386" || OBJ_OK=0
    readelf -r "$TMP/08_main.o" | pipe_has "R_386_PC32.*ext_calc" || OBJ_OK=0
    OBJ_DESC="ET_REL, R_386_PC32 (no ld.lld)"
    if [ "$OBJ_OK" -eq 1 ] && command -v ld.lld >/dev/null 2>&1; then
        ld.lld -m elf_i386 -e main "$TMP/08_main.o" "$TMP/08_lib.o" -o "$TMP/08_linked" 2>>"$TMP/08.err" || OBJ_OK=0
        if [ "$OBJ_OK" -eq 1 ]; then
            chmod +x "$TMP/08_linked"
            OBJ_RAN=""
            if [ "$CAN_NATIVE_X86" -eq 1 ]; then
                set +e; "$TMP/08_linked"; RC8N=$?; set -e
                if [ "$RC8N" -ne 42 ]; then OBJ_OK=0; fi
                OBJ_RAN="native"
            fi
            if [ -n "$QEMU_I386" ]; then
                set +e; "$QEMU_I386" "$TMP/08_linked"; RC8Q=$?; set -e
                if [ "$RC8Q" -ne 42 ]; then OBJ_OK=0; fi
                OBJ_RAN="${OBJ_RAN:+$OBJ_RAN + }qemu-i386"
            fi
            OBJ_DESC="ET_REL, R_386_PC32, ld.lld linked, $OBJ_RAN rc=42"
        fi
    fi
    if [ "$OBJ_OK" -eq 1 ]; then
        ok "08_elf32_obj_link ($OBJ_DESC)"
    else
        fail "08_elf32_obj_link (failed: $(cat "$TMP/08.err"))"
    fi
else
    fail "08_elf32_obj_link (compile failed: $(cat "$TMP/08.err"))"
fi

# 9. ELF32 Shared Library (.so, ET_DYN, EM_386, R_386_GLOB_DAT, PIC)
cat > "$TMP/09_so.kr" << 'EOF'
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
if "$KRC" --arch=x86 --emit=so "$TMP/09_so.kr" -o "$TMP/libkrx86.so" >/dev/null 2>"$TMP/09_so.err"; then
    SO_OK=1
    readelf -h "$TMP/libkrx86.so" | pipe_has "Class:.*ELF32" || SO_OK=0
    readelf -h "$TMP/libkrx86.so" | pipe_has "Type:.*DYN" || SO_OK=0
    readelf -h "$TMP/libkrx86.so" | pipe_has "Machine:.*Intel 80386" || SO_OK=0
    readelf -l "$TMP/libkrx86.so" | pipe_has "GNU_STACK.*RW" || SO_OK=0
    readelf -d "$TMP/libkrx86.so" | pipe_has "SYMENT.*16" || SO_OK=0
    readelf -d "$TMP/libkrx86.so" | pipe_has "RELENT.*8" || SO_OK=0
    readelf -d "$TMP/libkrx86.so" | pipe_has "BIND_NOW" || SO_OK=0
    readelf --dyn-syms "$TMP/libkrx86.so" | pipe_has "kr_add" || SO_OK=0
    readelf --dyn-syms "$TMP/libkrx86.so" | pipe_has "kr_ext_len" || SO_OK=0
    readelf -r --use-dynamic "$TMP/libkrx86.so" | pipe_has "R_386_GLOB_DAT.*strlen" || SO_OK=0
    DL_TAG="readelf"
    if [ "$SO_OK" -eq 1 ] && [ -e /lib32/libc.so.6 ] && command -v clang >/dev/null 2>&1 && command -v ld.lld >/dev/null 2>&1; then
        cat > "$TMP/09_dl_host.c" << EOFC
extern void *dlopen(const char *path, int flags);
extern void *dlsym(void *h, const char *sym);
extern int dlclose(void *h);
extern void _exit(int code);
void _start(void) {
    void *h = dlopen("$TMP/libkrx86.so", 2);
    if (!h) _exit(1);
    unsigned (*kr_add)(unsigned, unsigned) = (unsigned (*)(unsigned, unsigned))dlsym(h, "kr_add");
    unsigned (*kr_ext_len)(const char *) = (unsigned (*)(const char *))dlsym(h, "kr_ext_len");
    if (!kr_add || !kr_ext_len) _exit(2);
    unsigned a1 = kr_add(12, 20);
    unsigned a2 = kr_add(0, 8);
    unsigned l  = kr_ext_len("kernrift-i386");
    dlclose(h);
    _exit((a1 == 42 && a2 == 50 && l == 13) ? 42 : 3);
}
EOFC
        clang -m32 -fno-stack-protector -c "$TMP/09_dl_host.c" -o "$TMP/09_dl_host.o" 2>>"$TMP/09_so.err" || SO_OK=0
        ld.lld -m elf_i386 -dynamic-linker /lib/ld-linux.so.2 "$TMP/09_dl_host.o" /lib32/libc.so.6 -o "$TMP/09_dl_host" 2>>"$TMP/09_so.err" || SO_OK=0
        if [ "$SO_OK" -eq 1 ]; then
            set +e
            if [ "$CAN_NATIVE_X86" -eq 1 ]; then
                "$TMP/09_dl_host"
                DL_RC=$?
                DL_TAG="native dlopen() rc=42"
            else
                "$QEMU_I386" "$TMP/09_dl_host"
                DL_RC=$?
                DL_TAG="qemu-i386 dlopen() rc=42"
            fi
            set -e
            if [ "$DL_RC" -ne 42 ]; then SO_OK=0; fi
        fi
    fi
    if [ "$SO_OK" -eq 1 ]; then
        ok "09_elf32_so (ET_DYN, EM_386, R_386_GLOB_DAT, $DL_TAG)"
    else
        fail "09_elf32_so (verification failed: $(cat "$TMP/09_so.err"))"
    fi
else
    fail "09_elf32_so (compile failed: $(cat "$TMP/09_so.err"))"
fi

# 10. Zero-Java x86 Android APK (lib/x86/libmain.so, v2 signed)
cat > "$TMP/10_apk.kr" << 'EOF'
extern fn __android_log_write(u32 prio, u32 tag, u32 msg) -> u32

@export
fn ANativeActivity_onCreate(u32 activity, u32 saved, u32 saved_size) {
    __android_log_write(4, "KernRiftX86", "x86 NativeActivity")
}
EOF
if "$KRC" --arch=x86 --emit=apk --apk-pkg=org.heniokhos.krx86test --apk-label="KRX86" "$TMP/10_apk.kr" -o "$TMP/krx86.apk" >/dev/null 2>"$TMP/10_apk.err"; then
    APK_OK=1
    unzip -l "$TMP/krx86.apk" | pipe_has "lib/x86/libmain.so" || APK_OK=0
    unzip -p "$TMP/krx86.apk" "lib/x86/libmain.so" > "$TMP/extracted_x86_libmain.so"
    readelf -h "$TMP/extracted_x86_libmain.so" | pipe_has "Machine:.*Intel 80386" || APK_OK=0
    readelf -d "$TMP/extracted_x86_libmain.so" | pipe_has "liblog.so" || APK_OK=0
    readelf -W --dyn-syms "$TMP/extracted_x86_libmain.so" | pipe_has "ANativeActivity_onCreate" || APK_OK=0
    kr_apk_verify "$TMP/krx86.apk" || APK_OK=0
    if [ "$APK_OK" -eq 1 ]; then
        ok "10_x86_apk (lib/x86/libmain.so, liblog.so, $APK_SIG)"
    else
        fail "10_x86_apk (verification failed)"
    fi
else
    fail "10_x86_apk (compile failed: $(cat "$TMP/10_apk.err"))"
fi

# 11. Quad-ABI universal fat APK (arm64-v8a + armeabi-v7a + x86_64 + x86, v2 signed)
if "$KRC" --emit=apk --apk-fat-all --apk-pkg=org.heniokhos.krquad --apk-label="KR QuadABI" "$TMP/10_apk.kr" -o "$TMP/kr_quad.apk" >/dev/null 2>"$TMP/11_quad.err"; then
    QUAD_OK=1
    unzip -l "$TMP/kr_quad.apk" | pipe_has "lib/arm64-v8a/libmain.so" || QUAD_OK=0
    unzip -l "$TMP/kr_quad.apk" | pipe_has "lib/armeabi-v7a/libmain.so" || QUAD_OK=0
    unzip -l "$TMP/kr_quad.apk" | pipe_has "lib/x86_64/libmain.so" || QUAD_OK=0
    unzip -l "$TMP/kr_quad.apk" | pipe_has "lib/x86/libmain.so" || QUAD_OK=0
    kr_apk_verify "$TMP/kr_quad.apk" || QUAD_OK=0
    if [ "$QUAD_OK" -eq 1 ]; then
        ok "11_quad_abi_fat_apk (arm64-v8a + armeabi-v7a + x86_64 + x86, $APK_SIG)"
    else
        fail "11_quad_abi_fat_apk (verification failed)"
    fi
else
    fail "11_quad_abi_fat_apk (compile failed: $(cat "$TMP/11_quad.err"))"
fi

# 12. Win32 PE32 executable (--arch=x86 --emit=pe, IMAGE_FILE_MACHINE_I386, PE32 0x010B, KERNEL32.DLL)
cat > "$TMP/12_win32.kr" << 'EOF'
static u32 g_wval = 40

fn main() -> u32 {
    write(1, "win32-ok\n", 9)
    u32 p = alloc(64)
    if p != 0 { dealloc(p) }
    return g_wval + 2
}
EOF
if "$KRC" --arch=x86 --emit=pe "$TMP/12_win32.kr" -o "$TMP/12_win32.exe" >/dev/null 2>"$TMP/12_pe.err"; then
    PE_OK=1
    file "$TMP/12_win32.exe" | pipe_has "PE32 executable.*Intel.*386" || PE_OK=0
    if command -v llvm-objdump >/dev/null 2>&1; then
        llvm-objdump -p "$TMP/12_win32.exe" > "$TMP/12_pe.dump" 2>>"$TMP/12_pe.err" || PE_OK=0
        grep -q "DLL Name: KERNEL32.DLL" "$TMP/12_pe.dump" || PE_OK=0
        grep -q "ExitProcess" "$TMP/12_pe.dump" || PE_OK=0
        grep -q "GetStdHandle" "$TMP/12_pe.dump" || PE_OK=0
        grep -q "WriteFile" "$TMP/12_pe.dump" || PE_OK=0
        grep -q "VirtualAlloc" "$TMP/12_pe.dump" || PE_OK=0
        grep -q "VirtualFree" "$TMP/12_pe.dump" || PE_OK=0
    fi
    if [ "$PE_OK" -eq 1 ]; then
        ok "12_win32_pe32 (PE32 0x010B, i386, KERNEL32.DLL IAT verified)"
    else
        fail "12_win32_pe32 (PE32 verification failed: $(cat "$TMP/12_pe.err"))"
    fi
else
    fail "12_win32_pe32 (compile failed: $(cat "$TMP/12_pe.err"))"
fi

# 12b. The IAT directory covers every thunk and the null one that ends the table (#457)
u32_at() { od -An -v -tu4 -j "$2" -N 4 "$1" | tr -d ' '; }
IAT_WHY="no PE32 image"
if [ -s "$TMP/12_win32.exe" ]; then
    PE_F="$TMP/12_win32.exe"
    PE_OPT=$(($(u32_at "$PE_F" 60) + 24))
    IAT_RVA=$(u32_at "$PE_F" $((PE_OPT + 192)))
    IAT_SIZE=$(u32_at "$PE_F" $((PE_OPT + 196)))
    IAT_WHY="no section holds RVA $IAT_RVA"
    for S in 0 1 2 3; do
        SEC=$((PE_OPT + 224 + S * 40))
        SEC_RVA=$(u32_at "$PE_F" $((SEC + 12)))
        SEC_RAW=$(u32_at "$PE_F" $((SEC + 16)))
        if [ "$IAT_RVA" -ge "$SEC_RVA" ] && [ "$IAT_RVA" -lt $((SEC_RVA + SEC_RAW)) ]; then
            IAT_OFF=$(($(u32_at "$PE_F" $((SEC + 20))) + IAT_RVA - SEC_RVA))
            N=0
            while [ "$(u32_at "$PE_F" $((IAT_OFF + N * 4)))" != 0 ]; do N=$((N + 1)); done
            IAT_WHY="$N thunks, directory size $IAT_SIZE, want $(((N + 1) * 4))"
            [ "$N" -lt 12 ] || [ "$IAT_SIZE" != $(((N + 1) * 4)) ] || IAT_WHY=""
            break
        fi
    done
fi
if [ -z "$IAT_WHY" ]; then ok "12b_pe32_iat_directory_size"; else fail "12b_pe32_iat_directory_size ($IAT_WHY)"; fi

# 13. Structs, methods, struct arrays, vload/vstore, sqrt_f32, and freestanding structs
cat > "$TMP/13_structs_vload.kr" << 'EOF'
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

    // SSE2 sqrtss: sqrt(64.0) = 8.0 -> 34 + 8 = 42
    f32 r = sqrt_f32(64.0f)
    u32 ri = f32_to_int(r)
    return rd + ri
}
EOF
run_x86_test "13_structs_vload" "$TMP/13_structs_vload.kr" 42

cat > "$TMP/13_fs_struct.kr" << 'EOF'
struct Pair { u32 a; u32 b }
fn main() -> u32 {
    Pair p = Pair { 20, 22 }
    Pair[2] arr
    arr[1].a = p.a
    arr[1].b = p.b
    return arr[1].a + arr[1].b
}
EOF
if "$KRC" --arch=x86 --freestanding "$TMP/13_fs_struct.kr" -o "$TMP/13_fs_struct" >/dev/null 2>"$TMP/13_fs.err"; then
    ok "13b_freestanding_structs (x86 --freestanding struct + struct array)"
else
    fail "13b_freestanding_structs (compile failed: $(cat "$TMP/13_fs.err"))"
fi

# 14. Win32 PE32 full KERNEL32.DLL IAT (console + VirtualAlloc + CreateFileA/WriteFile/ReadFile/GetFileSize/CloseHandle)
cat > "$TMP/14_pe32_fileio.kr" << 'EOF'
fn main() -> u32 {
    u32 mem = alloc(4096)
    if mem == 0 { return 1 }
    unsafe { *((mem + 0) as u32) = 0xDEADBEEF }
    u32 v = 0
    unsafe { *((mem + 0) as u32) -> v }
    dealloc(mem)
    if v != 0xDEADBEEF { return 2 }

    u32 fd = file_open("kr_pe32_t14.dat", 1)
    if fd == 0xFFFFFFFF { return 3 }
    u32 w = file_write(fd, "PE32-IO-OK", 10)
    file_close(fd)
    if w != 10 { return 4 }

    u32 fd2 = file_open("kr_pe32_t14.dat", 0)
    if fd2 == 0xFFFFFFFF { return 5 }
    u32 sz = file_size(fd2)
    u8[32] buf
    u32 n = file_read(fd2, buf, 32)
    file_close(fd2)
    if sz != 10 || n != 10 { return 6 }
    unsafe { *((buf + 10) as u8) = 0 }
    if str_eq(buf, "PE32-IO-OK") != 1 { return 7 }
    println_str(buf)
    return 42
}
EOF
if "$KRC" --arch=x86 --emit=pe "$TMP/14_pe32_fileio.kr" -o "$TMP/14_pe32_fileio.exe" >/dev/null 2>"$TMP/14.err"; then
    if [ -n "$WINE_INIT" ]; then
        fail "14_pe32_fileio ($WINE_INIT)"
    elif command -v wine >/dev/null 2>&1; then
        set +e
        # The status is Wine's, read with no pipeline in between (#547): a `| tr` would make it tr's
        # unless pipefail happened to be on.
        ( cd "$TMP" && WINEDEBUG=-all WINEPREFIX="$TMP/wpfx" timeout 20 "$WINE_RUN" "$TMP/14_pe32_fileio.exe" ) > "$TMP/14.out" 2>/dev/null
        RC14=$?
        OUT14="$(tr -d '\r' < "$TMP/14.out")"
        set -e
        if [ "$RC14" -eq 42 ] && [ "$OUT14" = "PE32-IO-OK" ]; then
            ok "14_pe32_fileio (Win32 PE32 live under wine: VirtualAlloc + CreateFileA/ReadFile/WriteFile/GetFileSize, rc=42)"
        else
            fail "14_pe32_fileio (wine rc=$RC14 out='$OUT14')"
        fi
    else
        ok "14_pe32_fileio (Win32 PE32 compiled, but NOT RUN: wine is not installed)"
    fi
else
    fail "14_pe32_fileio (compile failed: $(cat "$TMP/14.err"))"
fi

# 15. SSE2 hardware f64 arithmetic, sqrt, conversions (i32/u32/f32), NaN comparisons, fn args/ret
cat > "$TMP/15_sse2_f64.kr" << 'EOF'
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

    // Signed negative i32 -> f64 -> i32
    i32 neg = 0 - 123456
    f64 fn_neg = int_to_f64(neg)
    if fn_neg >= 0.0 { return 7 }
    if f64_to_int(fn_neg) != neg { return 8 }

    // Unsigned u32 >= 0x80000000 -> f64 (tests exact hi16*65536 + lo16 UITOF path via literal)
    f64 f_big = 3000000005.0
    if f_big <= 2147483647.0 { return 9 }
    f64 diff_u = f_big - 3000000000.0
    if f64_to_int(diff_u) != 5 { return 10 }

    // f32 <-> f64 conversions
    f32 s32 = f64_to_f32(12.25)
    if s32 != 12.25f { return 11 }
    f64 back64 = f32_to_f64(s32)
    if back64 != 12.25 { return 12 }

    // IEEE-754 NaN comparisons
    f64 z = 0.0
    f64 nan = z / z
    if nan == nan { return 13 }
    if !(nan != nan) { return 14 }
    if nan < 1.0 || nan <= 1.0 || nan > 1.0 || nan >= 1.0 { return 15 }

    return 42
}
EOF
run_x86_test "15_sse2_f64" "$TMP/15_sse2_f64.kr" 42

# 16. Bare-metal --emit=image (PIC flat binary + Multiboot1 32-bit stub + SSE2 f64 boot on qemu-system-i386)
cat > "$TMP/16_baremetal_mb1.kr" << 'EOF'
static u32 sen = 0
fn outb(u32 port, u32 val) {
    asm { "out dx, al" } in(port -> edx, val -> eax)
}
fn putc(u32 c) { outb(0x3F8, c) }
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
    sen = 2000000007
    sen = stamp(sen)
    f64 r = sqrt_f64(2.0)
    u32 r_scaled = f64_to_int(r * 1000000000.0)
    puts("X86-BM:")
    putu(sen)
    puts(":F64:")
    putu(r_scaled)
    puts("\n")
    return 0
}
EOF
if "$KRC" --arch=x86 --target=none --emit=image --load-addr=0x100000 "$TMP/16_baremetal_mb1.kr" -o "$TMP/16_pic1.img" >/dev/null 2>"$TMP/16.err" \
   && "$KRC" --arch=x86 --target=none --emit=image --load-addr=0x200000 "$TMP/16_baremetal_mb1.kr" -o "$TMP/16_pic2.img" >/dev/null 2>>"$TMP/16.err" \
   && cmp -s "$TMP/16_pic1.img" "$TMP/16_pic2.img" \
   && "$KRC" --arch=x86 --target=none --emit=image --load-addr=0x100000 --stack-top=0x90000 "$TMP/16_baremetal_mb1.kr" -o "$TMP/16_mb1.img" >/dev/null 2>>"$TMP/16.err"; then
    if command -v qemu-system-i386 >/dev/null 2>&1; then
        set +e
        OUT16="$(timeout 3 qemu-system-i386 -kernel "$TMP/16_mb1.img" -nographic -serial stdio -monitor none -no-reboot </dev/null 2>/dev/null)"
        set -e
        if printf '%s' "$OUT16" | pipe_has "X86-BM:2000000016:F64:1414213562"; then
            ok "16_baremetal_mb1 (PIC flat image + Multiboot1 stub + SSE2 f64 live boot on qemu-system-i386)"
        else
            fail "16_baremetal_mb1 (qemu-system-i386 serial='$OUT16')"
        fi
    else
        ok "16_baremetal_mb1 (PIC flat image + Multiboot1 stub built; qemu-system-i386 not installed)"
    fi
else
    fail "16_baremetal_mb1 (compile/PIC check failed: $(cat "$TMP/16.err"))"
fi

# 17. Win32 PE32 CLI args (GetCommandLineA parser with quoted args)
cat > "$TMP/17_pe32_cli.kr" << 'EOF'
static u32 cli_argc = 0
static u32 cli_argv = 0
fn main() -> u32 {
    if cli_argc != 4 { return 1 }
    u32 a1 = 0; u32 a2 = 0; u32 a3 = 0
    unsafe { *((cli_argv + 4) as u32) -> a1 }
    unsafe { *((cli_argv + 8) as u32) -> a2 }
    unsafe { *((cli_argv + 12) as u32) -> a3 }
    if str_eq(a1, "alpha") != 1 { return 2 }
    if str_eq(a2, "hello world") != 1 { return 3 }
    if str_eq(a3, "omega") != 1 { return 4 }
    println_str(a2)
    return 42
}
EOF
if "$KRC" --arch=x86 --emit=pe "$TMP/17_pe32_cli.kr" -o "$TMP/17_pe32_cli.exe" >/dev/null 2>"$TMP/17.err"; then
    if [ -n "$WINE_INIT" ]; then
        fail "17_pe32_cli ($WINE_INIT)"
    elif command -v wine >/dev/null 2>&1; then
        set +e
        ( cd "$TMP" && WINEDEBUG=-all WINEPREFIX="$TMP/wpfx" timeout 20 "$WINE_RUN" "$TMP/17_pe32_cli.exe" alpha "hello world" omega ) > "$TMP/17.out" 2>/dev/null
        RC17=$?   # Wine's status, no pipeline (#547)
        OUT17="$(tr -d '\r' < "$TMP/17.out")"
        set -e
        if [ "$RC17" -eq 42 ] && [ "$OUT17" = "hello world" ]; then
            ok "17_pe32_cli (Win32 PE32 GetCommandLineA + quoted args live under wine, rc=42)"
        else
            fail "17_pe32_cli (wine rc=$RC17 out='$OUT17')"
        fi
    else
        ok "17_pe32_cli (Win32 PE32 CLI compiled, but NOT RUN: wine is not installed)"
    fi
else
    fail "17_pe32_cli (compile failed: $(cat "$TMP/17.err"))"
fi

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]

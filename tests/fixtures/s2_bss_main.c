/* S2 #401 obj_bss_links_and_runs: the C caller of s2_bssp.kr / s2_bssp32.kr's -c object, one file for every
   format the row links (freestanding Linux x86_64 / arm64 / riscv32, Windows with entry `start` and no CRT,
   hosted macOS). Every static is written by one KernRift function and read by another:
     - the zero statics read 0 before their first write, then read back what their writer stored;
     - the initialised ones read their value, then read back a new one (no value has a zero byte);
     - after every write, every static is read again (a reference that lands on another static's slot shows);
     - nz (64-bit) reads back with the bits of -0.0 before and after its writer;
     - gd, the probe's last zero static, is never written and stays zero;
     - canary, this object's own zero-fill data, linked AFTER the KernRift object, stays zero: a write past the
       KernRift zero section's end (a reference keeping its old, larger offset) lands in it. Its placement is
       checked, not assumed: it must start exactly at gd's end plus the alignment padding, or the row fails.
   Exit 0; a set bit names the failing check (1 a zero static not zero: before its first write, or gd after
   every write; 2 initial values or the re-read after every write; 4 zero statics written and read; 8 initialised
   ones; 16 sp; 32 nz; 64 the canary written, or not exactly where it must be: gd's end plus its alignment padding. Kept under
   128, which the row's status reader takes for a signal.) The KernRift object must come first on the link line. */
#if defined(__riscv) && __riscv_xlen == 32
typedef unsigned int W;
#define IV 0x11223344u
#define I2 0x21324354u
#define I3 0x31A2B3C4u
#define I4 0x41526374u
#define D_BYTES 32   /* the initialised part: iv, i2, i3, i4, one 8-byte slot each */
#define V(x) ((W)(x))
#else
typedef unsigned long long W;
#define IV 0x1122334455667788ull
#define I2 0x2132435465768798ull
#define I3 0x31A2B3C4D5E6F718ull
#define I4 0x41526374A5B6C7D8ull
#define D_BYTES 40   /* the initialised part: iv, i2, i3, i4, nz, one 8-byte slot each */
#define V(x) ((W)(x))
#endif
#if defined(_WIN32)
int _fltused = 1;   /* the double from r_nz: MSVC-style objects reference it, and there is no CRT. Non-zero,
                       so it is .data, not .bss: the canary must be this object's only zero-fill data */
#endif
extern W r_zs(void), r_za(void), r_iv(void), r_i2(void), r_i3(void), r_i4(void), r_sp(void), r_spc(void);
extern void w_zs(W), w_za(W), w_iv(W), w_i2(W), w_i3(W), w_i4(W), w_sp(void);
extern W r_gd(void), a_gd(void);   /* gd: the probe's last zero static, 16 words, never written */
W s2_ext(W v) { return v; }   /* the object's extern: r_iv returns s2_ext(iv) */
/* the canary's alignment is pinned, so its exact place after gd's end is known: the alignment padding.
   A zero-part reference that keeps its old offset sees gd D_BYTES later, past the canary's start, so D_BYTES
   must be at least the alignment for the placement check to tell the two apart. */
#define CANARY_ALIGN 32
_Static_assert(D_BYTES >= CANARY_ALIGN, "the initialised part must be at least the canary's alignment");
static volatile _Alignas(CANARY_ALIGN) unsigned char canary[512];
#if !(defined(__riscv) && __riscv_xlen == 32)
extern double r_nz(void);
extern void w_nz(void);
static int nz_ok(void) { union { double d; unsigned long long u; } x; x.d = r_nz(); return x.u == 0x8000000000000000ull; }
#endif
static int checks(void) {
    int bad = 0;
    if (r_zs() != 0 || r_za() != 0 || r_sp() != 0) bad |= 1;
    if (r_iv() != IV || r_i2() != I2 || r_i3() != I3 || r_i4() != I4) bad |= 2;
    w_zs(V(0x5A5B5C5D5E5F6061ull)); if (r_zs() != V(0x5A5B5C5D5E5F6061ull)) bad |= 4;
    w_za(V(0x7172737475767778ull)); if (r_za() != V(0x7172737475767778ull)) bad |= 4;
    w_iv(V(0x8182838485868788ull)); w_i2(V(0x9192939495969798ull)); w_i3(V(0xA1A2A3A4A5A6A7A8ull)); w_i4(V(0xB1B2B3B4B5B6B7B8ull));
    if (r_iv() != V(0x8182838485868788ull) || r_i2() != V(0x9192939495969798ull) || r_i3() != V(0xA1A2A3A4A5A6A7A8ull)
        || r_i4() != V(0xB1B2B3B4B5B6B7B8ull)) bad |= 8;
    w_sp(); if (r_sp() == 0 || r_spc() != 'b') bad |= 16;
#if !(defined(__riscv) && __riscv_xlen == 32)
    if (!nz_ok()) bad |= 32;
    w_nz(); if (!nz_ok()) bad |= 32;
#endif
    /* every static again, after all the writes */
    if (r_zs() != V(0x5A5B5C5D5E5F6061ull) || r_za() != V(0x7172737475767778ull) || r_iv() != V(0x8182838485868788ull)
        || r_i2() != V(0x9192939495969798ull) || r_i3() != V(0xA1A2A3A4A5A6A7A8ull) || r_i4() != V(0xB1B2B3B4B5B6B7B8ull)
        || r_spc() != 'b') bad |= 2;
    if (r_gd() != 0) bad |= 1;   /* gd, never written, is still zero after every other write */
    /* the canary's place: exactly gd's end (gd is the object's last zero static) plus the alignment padding.
       A linker that puts it anywhere else fails here instead of making the canary prove nothing; a gd address
       that kept its old offset is D_BYTES >= CANARY_ALIGN too high and lands past the canary's start. */
    unsigned long long gend = (unsigned long long)a_gd() + 16 * sizeof(W), cstart = (unsigned long long)(__UINTPTR_TYPE__)canary;
    unsigned long long pad = (0 - gend) & (CANARY_ALIGN - 1);
    if (cstart < gend || cstart - gend != pad) bad |= 64;
    for (int i = 0; i < 512; i++) if (canary[i]) { bad |= 64; break; }
    return bad;
}
#if defined(_WIN32)
int start(void) { return checks(); }
#elif defined(__APPLE__)
int main(void) { return checks(); }
#elif defined(__x86_64__)
static void sx(long c) { __asm__ volatile("mov $60, %%eax; syscall" :: "D"(c) : "rax"); for (;;); }
__attribute__((force_align_arg_pointer)) void _start(void) { sx(checks()); }
#elif defined(__aarch64__)
static void sx(long c) { register long x0 asm("x0") = c; register long x8 asm("x8") = 93; __asm__ volatile("svc #0" :: "r"(x0), "r"(x8)); for (;;); }
void _start(void) { sx(checks()); }
#elif defined(__riscv)
static void sx(long c) { register long a0 asm("a0") = c; register long a7 asm("a7") = 93; __asm__ volatile("ecall" :: "r"(a0), "r"(a7)); for (;;); }
void _start(void) { sx(checks()); }
#endif

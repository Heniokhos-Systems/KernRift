/* S2 #401 obj_bss_links_and_runs: the C caller of s2_bssp.kr / s2_bssp32.kr's -c object, one file for every
   format the row links (freestanding Linux x86_64 / arm64 / riscv32, Windows with entry `start` and no CRT,
   hosted macOS). The zero statics start at zero and keep their state across calls; the initialised one holds
   its value; the one assigned a string at run time reads it back. Exit 0; a set bit names the failing check. */
#if defined(__riscv) && __riscv_xlen == 32
typedef unsigned int W;
#define IV_LOW 0x44
#else
typedef unsigned long long W;
#define IV_LOW 0x88
#endif
extern W r_zs(void), r_za(void), r_iv(void), r_sp(void);
static int checks(void) {
    int bad = 0;
    if (r_zs() != 1) bad |= 1;
    if (r_zs() != 2) bad |= 2;
    if (r_za() != 2) bad |= 4;
    if (r_za() != 4) bad |= 8;
    if ((r_iv() & 0xFF) != IV_LOW) bad |= 16;
    if (r_sp() != 'b') bad |= 32;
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

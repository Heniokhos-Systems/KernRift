/* S2 #399 sign_flow_obj_reproducer: the C caller of s2_repro.kr's -c object (the report's reproducer). f4b's
   `>>` shifts a signed call result and g's an extern's signed result, so both shifts are arithmetic:
   f4b(1000) = (56 * -1000) >> 8 = -219, g(64) = -64 >> 4 = -4. g8 / g16 / g32 shift a C callee's int8 / int16 /
   int32 result, which the caller must sign-extend first: each of g8(64), g16(64), g32(64) is -4.
   Exit 0; a set bit names the failing check. */
typedef long long i64;
extern i64 f4b(i64), g(i64), g8(i64), g16(i64), g32(i64);
i64 ext_neg(i64 x) { return -x; }
signed char ext_n8(i64 x) { return (signed char)-x; }
short ext_n16(i64 x) { return (short)-x; }
int ext_n32(i64 x) { return (int)-x; }
static int checks(void) { int bad = 0; if (f4b(1000) != -219) bad |= 1; if (g(64) != -4) bad |= 2;
    if (g8(64) != -4) bad |= 4; if (g16(64) != -4) bad |= 8; if (g32(64) != -4) bad |= 16; return bad; }
#if defined(__x86_64__)
static void sx(long c) { __asm__ volatile("mov $60, %%eax; syscall" :: "D"(c) : "rax"); for (;;); }
__attribute__((force_align_arg_pointer)) void _start(void) { sx(checks()); }
#elif defined(__aarch64__)
static void sx(long c) { register long x0 asm("x0") = c; register long x8 asm("x8") = 93; __asm__ volatile("svc #0" :: "r"(x0), "r"(x8)); for (;;); }
void _start(void) { sx(checks()); }
#endif

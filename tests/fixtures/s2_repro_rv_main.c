/* S2 sign_flow_obj_reproducer, the riscv32 leg: the C caller of s2_repro_rv.kr's -c object, freestanding, run
   under qemu-riscv32. rext_n8 / rext_n16 return -64 in their declared width with garbage above it (0x12345 in
   the upper bits); the KernRift caller must sign-extend: r8(64) and r16(64) are -4. Exit 0; a set bit names the
   failing check. */
extern int r8(unsigned), r16(unsigned);
__attribute__((naked)) signed char rext_n8(unsigned x) { __asm__ volatile("li a0, 0x123450c0\n\tret"); }
__attribute__((naked)) short rext_n16(unsigned x) { __asm__ volatile("li a0, 0x1234ffc0\n\tret"); }
static int checks(void) { int bad = 0; if (r8(64) != -4) bad |= 1; if (r16(64) != -4) bad |= 2; return bad; }
void _start(void) { register long a0 __asm__("a0") = checks(); register long a7 __asm__("a7") = 93; __asm__ volatile("ecall" :: "r"(a0), "r"(a7)); for (;;); }

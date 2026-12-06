/* S2 sign_flow_obj_reproducer, the x86_64 IR leg: a dynamic executable (cc -O1 -rdynamic) linked with
   s2_repro_so.kr's --emit=so library. The callees return only the low 8 / 16 / 32 bits meaningfully (at -O1 the
   upper bits of rax are zero), so a caller that does not sign-extend sees 268435452, not -4.
   Exit 0; a set bit names the failing check. */
typedef long long i64;
extern i64 h8(i64), h16(i64), h32(i64);
signed char ext_n8(i64 x) { return (signed char)-x; }
short ext_n16(i64 x) { return (short)-x; }
int ext_n32(i64 x) { return (int)-x; }
int main(void) { int bad = 0; if (h8(64) != -4) bad |= 1; if (h16(64) != -4) bad |= 2; if (h32(64) != -4) bad |= 4; return bad; }

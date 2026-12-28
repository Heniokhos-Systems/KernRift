/* #670: the C caller of obj.kr's object. */
#include <stdio.h>
unsigned long t_shr(long n);
unsigned long t_lts(unsigned long b);
int main(void) { printf("%lu %lu\n", t_shr(-1), t_lts(~0UL)); return 0; }

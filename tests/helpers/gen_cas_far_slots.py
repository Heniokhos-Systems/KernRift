#!/usr/bin/env python3
"""Generate the F1 NEW-C fixture: atomic_cas whose operands live in FAR spill slots.

usage: gen_cas_far_slots.py N W K > far.kr

Spill slots are one per vreg id (src/ir.kr ir_spill_offset), so a long
statement chain (N lines) pushes every later vreg's slot past 32760 bytes --
the arm64 IR backend then addresses it through x11 (ir_a64_ldr_sp). W values
stay live across K atomic_cas calls whose expected/desired operands are drawn
from them, so some CAS gets expected AND desired from far slots. Before F1 the
arm64 lowering loaded expected into x11 and then addressed desired's slot
through x11, comparing against an address: the CAS reports failure. The
program exits with the number of CASes that reported failure (0 = correct),
or 200 if the live values were corrupted.
"""
import sys

def main():
    if len(sys.argv) != 4:
        sys.stderr.write(__doc__)
        sys.exit(2)
    n, w, k = (int(a) for a in sys.argv[1:])
    if k > w or n < 1 or w < 4 or k < 1:
        sys.stderr.write("gen_cas_far_slots.py: need N >= 1, W >= 4, 1 <= K <= W\n")
        sys.exit(2)
    out = ["static uint64[%d] cells" % k, "static uint64 g = 3", "fn f() -> uint64 {", "    uint64 s = g"]
    for i in range(n):
        out.append("    s = s * 3 + %d" % (i % 7 + 1))
    for i in range(w):
        out.append("    uint64 w%d = g + %d" % (i, i + 1))
    out.append("    uint64 bad = 0")
    for c in range(k):
        a = (c * 7) % w
        b = (c * 7 + 3) % w
        out.append("    if atomic_cas(cells + %d, w%d, w%d) != 1 { bad = bad + 1 }" % (c * 8, a, b))
    out.append("    uint64 t = s & 1")
    for i in range(w):
        out.append("    t = t + w%d" % i)
    out += ["    if t != %d + (s & 1) { return 200 }" % sum(range(4, w + 4)), "    return bad", "}"]
    out.append("fn main() {")
    for c in range(k):
        out.append("    store64(cells + %d, %d)" % (c * 8, ((c * 7) % w) + 4))
    out += ["    exit(f())", "}"]
    print("\n".join(out))

main()

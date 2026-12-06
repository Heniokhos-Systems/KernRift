#!/usr/bin/env python3
"""Generate KernRift sources of a chosen token or node count for the TC rows
(#338: the lexer token cap and the AST node cap).

Run with `python3 -I`. The source goes to stdout; nothing is written to disk.

Modes
  static T [--locate K]
      `static uint32 tcs = 1 + 1 + ... + 1` (n terms, a constant expression the
      compiler folds) plus a `main` that reads tcs. Exactly T tokens (T even,
      T >= 16): the lexer's count is 2n + 14, including its end-of-file token,
      and the AST stays at 5 nodes for any n. This is how a row reaches an exact
      token count, or crosses the token cap without the node cap. (It used a
      static ARRAY initialiser until #383 made those a compile error.)
      --locate K prints `LINE:COL` of the K-th token (0-based) to stderr: with
      K = the cap, that is where the lexer runs out of room.
  funcs F K
      F functions `tcf_<i>`, each `uint64 x = 0`, then K x `x = x + 1`, then
      `return x`; `main` adds every function's result and exits with
      `sum & 255` (so nothing is dead code). 114 tokens per function at K = 20,
      5 per statement. Keep F <= 1024: more functions than that hit the
      1024-entry compiler tables (#354) before any cap this generator is for.
      Keep K <= 30000: one function past ~65536 vregs stops with
      `seed live buffer overflow` (measured: 30000 builds, 40000 does not).
  nodes F K
      As funcs, but each statement is `x += 1`: 3 tokens and 5 AST nodes, so
      the node cap is crossed while the token count is still well inside its
      cap.
"""

import sys


def static_source(total, locate):
    if total < 16 or total % 2:
        sys.exit("gen_token_cap: static T needs an even T >= 16")
    n = (total - 14) // 2
    # Build line 1 token by token so --locate can report positions.
    toks = []  # (line, col) of each token, 1-based
    line1 = []
    col = 1

    def put(text, sep=""):
        nonlocal col
        toks.append((1, col))
        line1.append(text)
        col += len(text)
        if sep:
            line1.append(sep)
            col += len(sep)

    put("static", " ")
    put("uint32", " ")
    put("tcs", " ")
    put("=", " ")
    for i in range(n):
        if i:
            put("+", " ")
        put("1", " " if i != n - 1 else "")
    rest = [
        ("fn main() {", [(2, 1), (2, 4), (2, 8), (2, 9), (2, 11)]),
        ("    uint32 z = tcs", [(3, 5), (3, 12), (3, 14), (3, 16)]),
        ("}", [(4, 1)]),
    ]
    out = ["".join(line1)]
    for text, pos in rest:
        out.append(text)
        toks.extend(pos)
    toks.append((5, 1))  # end of file
    assert len(toks) == total, (len(toks), total)
    if locate is not None:
        if not 0 <= locate < total:
            sys.exit("gen_token_cap: --locate K is outside the source")
        sys.stderr.write("%d:%d\n" % toks[locate])
    return "\n".join(out) + "\n"


def funcs_source(nfn, k, stmt):
    if not 1 <= nfn <= 1024:
        sys.exit("gen_token_cap: F must be 1..1024 (#354's 1024-entry tables)")
    if not 1 <= k <= 30000:
        sys.exit("gen_token_cap: K must be 1..30000 (per-function vreg limit)")
    o = []
    body = ("    %s\n" % stmt) * k
    for i in range(nfn):
        o.append("fn tcf_%d() -> uint64 {\n    uint64 x = 0\n%s    return x\n}" % (i, body))
    o.append("fn main() {\n    uint64 s = 0")
    for i in range(nfn):
        o.append("    s = s + tcf_%d()" % i)
    o.append("    exit(s & 255)\n}")
    return "\n".join(o) + "\n"


def main(argv):
    if len(argv) < 2:
        sys.exit(__doc__)
    mode = argv[1]
    if mode == "static":
        locate = None
        if len(argv) == 5 and argv[3] == "--locate":
            locate = int(argv[4])
        elif len(argv) != 3:
            sys.exit("usage: gen_token_cap.py static T [--locate K]")
        sys.stdout.write(static_source(int(argv[2]), locate))
    elif mode in ("funcs", "nodes"):
        if len(argv) != 4:
            sys.exit("usage: gen_token_cap.py %s F K" % mode)
        stmt = "x = x + 1" if mode == "funcs" else "x += 1"
        sys.stdout.write(funcs_source(int(argv[2]), int(argv[3]), stmt))
    else:
        sys.exit("gen_token_cap: unknown mode %r" % mode)


if __name__ == "__main__":
    main(sys.argv)

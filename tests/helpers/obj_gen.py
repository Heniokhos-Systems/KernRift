#!/usr/bin/env python3
"""obj_gen.py SHAPE ARGS... -- print a source for the #697 / #709 / #710 rows.

  names N L      N functions named fNNNN_yyy... (L characters each), all
                 called from main. With L = 100 and N = 300 the symbol names
                 are 30 KB: more than the 8 KB / 16 KB the 32-bit .o writers
                 used to reserve.
  loops N L      the same, but each function runs a loop, so the inliner
                 keeps it and it reaches -g's .symtab.
  sections N     N functions, function i with @section(".text.sI"), all
                 called from main.
"""
import sys


def name(i, length):
    return ('f%04d_' % i) + 'y' * (length - 6)


def main():
    shape = sys.argv[1]
    out = []
    if shape in ('names', 'loops'):
        n, length = int(sys.argv[2]), int(sys.argv[3])
        for i in range(n):
            if shape == 'names':
                out.append('fn %s(uint64 x) -> uint64 { return x + %d }' % (name(i, length), i))
            else:
                out += ['fn %s(uint64 x) -> uint64 {' % name(i, length),
                        '    uint64 s = 0',
                        '    uint64 k = 0',
                        '    while k < x {',
                        '        s = s + k + %d' % i,
                        '        k = k + 1',
                        '    }',
                        '    return s',
                        '}']
        out += ['fn main() {', '    uint64 s = 0']
        out += ['    s = s + %s(%d)' % (name(i, length), i % 7) for i in range(n)]
        out += ['    exit(s & 1)', '}']
    elif shape == 'sections':
        n = int(sys.argv[2])
        for i in range(n):
            out += ['@section(".text.s%d")' % i,
                    'fn g%d(uint64 x) -> uint64 { return x + %d }' % (i, i)]
        out += ['fn main() {', '    uint64 s = 0']
        out += ['    s = s + g%d(%d)' % (i, i) for i in range(n)]
        out += ['    exit(s & 1)', '}']
    else:
        sys.exit('obj_gen.py: unknown shape %r' % shape)
    print('\n'.join(out))


main()

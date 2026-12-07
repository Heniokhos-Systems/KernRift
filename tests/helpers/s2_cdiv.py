#!/usr/bin/env python3
"""s2_cdiv.py warn KRC WORKDIR | doc ROOT KRC WORKDIR X86RUNNER A64RUNNER -- the C-divergence rows (#400).

warn: every divergent operator-pair class gives its exact warning -- the two operators in textual order and both
      groupings, every operand written a / b / c -- at the operator the expression's KernRift reading is rooted
      at, once, including a pair inside a parenthesised node, and for every divergent class pair in both
      textual orders (the matrix below); the explicitly parenthesised, compound-assignment and non-divergent
      forms (`p & q | s`, `p & q ^ s`, `p ^ q | s`) stay silent. The probe's operands are not named a, b or c, so quoting the real
      operands fails. The expected texts are written out below by hand, not derived from either precedence
      table.
doc:  LANGUAGE.md section 4 has the KernRift-vs-C trap table
          | C trap | values | KernRift reads | KernRift | C reads | C |
      (a '|' inside a cell written '\\|', as GitHub tables need) with at least the four traps of the design;
      for each row the trap and its 'KernRift reads' form, compiled by KRC for x86_64 and arm64 (each RUNNER a
      template with {} for the binary, '{}' alone runs it directly), print
      the KernRift value, and the trap and its 'C reads' form, compiled by the host C compiler, print the C value.
      A 'warning:' line in section 4 must be the compiler's own text for one of the table's traps.
Prints one FAIL line per problem, then `ok ...` or `FAIL <n> problems`; exit 0 only when clean."""
import os, re, resource, shlex, subprocess, sys

TAIL = ' -- add parentheses to say which you mean'
def lim(): resource.setrlimit(resource.RLIMIT_AS, (2000000 * 1024, 2000000 * 1024))
def text(x, y, kr, c):
    return "warning: '%s' and '%s' group differently in C: KernRift reads '%s' as '%s', C as '%s'%s" % (
        x, y, 'a %s b %s c' % (x, y), kr, c, TAIL)
probs = []

def warn(KRC, WD):
    # (expression, expected warning or None, KernRift root operator). The operands are NOT a, b and c: the
    # warning writes every operand as a / b / c (the pinned behaviour), so a compiler that quoted the real
    # operands (xv, yv, 8, ...) fails here.
    cases = [
        ('xv * yv >> 8', text('*', '>>', 'a * (b >> c)', '(a * b) >> c'), '*'),
        ('xv | yv & zv', text('|', '&', '(a | b) & c', 'a | (b & c)'), '&'),
        ('xv - 1 & zv', text('-', '&', 'a - (b & c)', '(a - b) & c'), '-'),
        ('xv & 1 == zv', text('&', '==', '(a & b) == c', 'a & (b == c)'), '=='),
        ('xv << yv + zv', text('<<', '+', '(a << b) + c', 'a << (b + c)'), '+'),
        ('xv + yv & zv', text('+', '&', 'a + (b & c)', '(a + b) & c'), '+'),
        # a divergent pair inside a parenthesised node still diverges: the parentheses group the whole, not
        # the pair (#400, missed by the S2 base)
        ('r + (xv | yv & zv)', text('|', '&', '(a | b) & c', 'a | (b & c)'), '&'),
        ('r + (xv * ((yv - zv & wv)))', text('-', '&', 'a - (b & c)', '(a - b) & c'), '-'),
        ('(xv * yv) >> 8', None, None),
        ('xv * (yv >> 8)', None, None),
        ('(xv | yv) & zv', None, None),
        ('r + ((xv | yv) & zv)', None, None),
        ('xv & yv | zv', None, None),
        ('xv * yv + zv', None, None),
    ]
    # The pair matrix (S4 review): every divergent class pair in both textual orders, written `p X q Y s`, with
    # KernRift's reading stated by hand -- 'L' = `(a X b) Y c`, 'R' = `a X (b Y c)` -- and C's the other one.
    # The location is the operator KernRift's reading is rooted at: Y for 'L', X for 'R'.
    matrix = [
        # shift vs * / %
        ('*', '>>', 'R'), ('>>', '*', 'L'), ('/', '<<', 'R'), ('<<', '/', 'L'), ('%', '>>', 'R'), ('>>', '%', 'L'),
        # & | ^ vs + - *
        ('+', '&', 'R'), ('&', '+', 'L'), ('-', '&', 'R'), ('&', '-', 'L'), ('*', '&', 'R'), ('&', '*', 'L'),
        ('+', '|', 'R'), ('|', '+', 'L'), ('-', '|', 'R'), ('|', '-', 'L'), ('*', '|', 'R'), ('|', '*', 'L'),
        ('+', '^', 'R'), ('^', '+', 'L'), ('-', '^', 'R'), ('^', '-', 'L'), ('*', '^', 'R'), ('^', '*', 'L'),
        # the bit operators among themselves: one level, left to right, where C has & > ^ > |
        ('|', '&', 'L'), ('^', '&', 'L'), ('|', '^', 'L'),
        # << vs & and +
        ('<<', '&', 'R'), ('&', '<<', 'L'), ('<<', '+', 'L'), ('+', '<<', 'R'),
        # & vs == and <
        ('&', '==', 'L'), ('==', '&', 'R'), ('&', '<', 'L'), ('<', '&', 'R'),
    ]
    for x, y, g in matrix:
        kr, c = ('a %s (b %s c)' % (x, y), '(a %s b) %s c' % (x, y)) if g == 'R' else ('(a %s b) %s c' % (x, y), 'a %s (b %s c)' % (x, y))
        cases.append(('p %s q %s s' % (x, y), text(x, y, kr, c), (x, y, g)))
    # silent: C groups these left to right as KernRift does
    cases += [('p & q | s', None, None), ('p & q ^ s', None, None), ('p ^ q | s', None, None)]
    src = ['fn main() {', '    uint64 xv = 3', '    uint64 yv = 1000', '    uint64 zv = 2', '    uint64 wv = 7',
           '    uint64 p = 6', '    uint64 q = 5', '    uint64 s = 3', '    uint64 r = 0']
    want = []
    for i, (e, w, root) in enumerate(cases):
        line = '    uint64 v%d = %s' % (i, e)
        if w and isinstance(root, tuple):
            x, y, g = root
            px = line.index(' %s ' % x, line.index('=') + 1)
            py = line.index(' %s ' % y, px + len(x) + 1)
            want.append('s2_cdiv.kr:%d:%d: %s' % (len(src) + 1, (px if g == 'R' else py) + 2, w))
        elif w:
            col = line.index(' %s ' % root, line.index('=') + 1) + 2
            want.append('s2_cdiv.kr:%d:%d: %s' % (len(src) + 1, col, w))
        src.append(line)
        src.append('    r = r + v%d' % i)
    src += ['    r += yv & zv', '    r &= xv + yv', '    r <<= xv + 0', '    exit(r)', '}']
    silent = sum(1 for c in cases if c[1] is None) + 3
    p = os.path.join(WD, 's2_cdiv.kr')
    open(p, 'w').write('\n'.join(src) + '\n')
    r = subprocess.run([KRC, '--arch=x86_64', 's2_cdiv.kr', '-o', 's2_cdiv'], cwd=WD, capture_output=True,
                       text=True, preexec_fn=lim, timeout=60)
    if r.returncode != 0: probs.append('the probe does not build: ' + next((l for l in r.stderr.splitlines() if 'error' in l), r.stderr[:200]))
    got = [l for l in r.stderr.splitlines() if ': warning: ' in l]
    for w in want:
        n = got.count(w)
        if n != 1: probs.append('want once, got %d times: %s' % (n, w))
    for g in got:
        if g not in want: probs.append('unexpected: ' + g)
    if not probs: print('ok warn: %d divergent pairs named, %d silent forms' % (len(want), silent))

def run_kr(KRC, arch, runner, WD, name, decls, expr):
    src = 'fn main() {\n%s    uint64 r = %s\n    println(r)\n}\n' % (''.join('    uint64 %s = %s\n' % d for d in decls), expr)
    open(os.path.join(WD, name + '.kr'), 'w').write(src)
    out = os.path.join(WD, name)
    r = subprocess.run([KRC, '--arch=' + arch, name + '.kr', '-o', name], cwd=WD, capture_output=True, text=True,
                       preexec_fn=lim, timeout=60)
    if r.returncode != 0 or not os.path.exists(out): return None, r.stderr
    cmd = [out] if runner == '{}' else shlex.split(runner.replace('{}', out))
    x = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
    return x.stdout.strip(), r.stderr

def run_c(WD, name, decls, expr):
    src = '#include <stdio.h>\nint main(void) {\n%s    printf("%%llu\\n", (unsigned long long)(%s));\n    return 0;\n}\n' % (
        ''.join('    unsigned long long %s = %sULL;\n' % d for d in decls), expr)
    open(os.path.join(WD, name + '.c'), 'w').write(src)
    out = os.path.join(WD, name)
    r = subprocess.run(['cc', '-w', '-O0', name + '.c', '-o', name], cwd=WD, capture_output=True, text=True, timeout=60)
    if r.returncode != 0: return None
    return subprocess.run([out], capture_output=True, text=True, timeout=30).stdout.strip()

def doc(ROOT, KRC, WD, X86, A64):
    md = open(os.path.join(ROOT, 'docs', 'LANGUAGE.md'), encoding='utf-8').read()
    m = re.search(r'^## 4\. .*?(?=^## )', md, re.M | re.S)
    if not m: probs.append('LANGUAGE.md has no section 4'); return
    sec = m.group(0)
    hdr = re.search(r'^\|\s*C trap\s*\|\s*values\s*\|\s*KernRift reads\s*\|\s*KernRift\s*\|\s*C reads\s*\|\s*C\s*\|\s*$', sec, re.M)
    rows = []
    if not hdr: probs.append('section 4 has no "| C trap | values | KernRift reads | KernRift | C reads | C |" table')
    else:
        for l in sec[hdr.end():].lstrip('\n').splitlines()[1:]:
            if not l.startswith('|'): break
            cells = [c.replace('\\|', '|').strip().strip('`').strip() for c in re.split(r'(?<!\\)\|', l.strip()[1:-1])]
            if len(cells) != 6: probs.append('table row has %d cells: %s' % (len(cells), l)); continue
            rows.append(cells)
    need = ['a * b >> 8', 'a | b & c', 'x + n - 1 & mask', 'x & 1 == 0']
    for t in need:
        if not any(r[0] == t for r in rows): probs.append('the table has no row for `%s`' % t)
    kr_warns = set()
    legs = [('x86_64', X86), ('arm64', A64)]
    for i, (trap, vals, krr, krv, cr, cv) in enumerate(rows):
        decls = re.findall(r'([A-Za-z_]\w*)\s*=\s*(\d+)', vals)
        if not decls: probs.append('`%s`: no values in "%s"' % (trap, vals)); continue
        for arch, runner in legs:
            for tag, e in (('trap', trap), ('reads', krr)):
                got, err = run_kr(KRC, arch, runner, WD, 'd%d_%s_%s' % (i, tag, arch), decls, e)
                if tag == 'trap' and arch == 'x86_64' and err is not None:
                    kr_warns |= {l[l.index('warning: '):] for l in err.splitlines() if ': warning: ' in l}
                if got != krv: probs.append('`%s` (%s, KernRift %s form `%s`): prints %s, the doc says %s' % (trap, arch, tag, e, got, krv))
        for tag, e in (('trap', trap), ('reads', cr)):
            got = run_c(WD, 'c%d_%s' % (i, tag), decls, e)
            if got != cv: probs.append('`%s` (C %s form `%s`): C prints %s, the doc says %s' % (trap, tag, e, got, cv))
    dw = [l.strip() for l in sec.splitlines() if 'differently in C' in l and 'warning: ' in l]
    if not dw: probs.append('section 4 does not show what the warning prints')
    for l in dw:
        w = l[l.index('warning: '):].rstrip('`').strip()
        if w not in kr_warns: probs.append('the doc shows "%s"; the compiler prints none such for the table\'s traps' % w)
    if not probs: print('ok doc: %d traps x %d arches, %d warning lines' % (len(rows), len(legs), len(dw)))

os.makedirs(sys.argv[3] if sys.argv[1] == 'warn' else sys.argv[4], exist_ok=True)
if sys.argv[1] == 'warn': warn(sys.argv[2], sys.argv[3])
else: doc(*sys.argv[2:7])
for p in probs: print('FAIL ' + p)
if probs: print('FAIL %d problems' % len(probs)); sys.exit(1)

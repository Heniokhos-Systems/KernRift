#!/usr/bin/env python3
"""s2_signflow.py SUITE ARCH KRC WORKDIR RUNNER [FAT] -- the S2 signedness rows (#399, the >> rule).

SUITE  every_form | narrow_loads | mixed | shift
ARCH   x86_64 | arm64 | riscv32 | xtensa
RUNNER a shell command template with {} for the binary ('{}' alone: run it directly). xtensa images are booted
       by the row through tests/helpers/xtensa_boot.sh, so its RUNNER is `bash -c '. xtensa_boot.sh; xt_boot 8 {}'`.
FAT    for SUITE shift on x86_64: also compile the probe as a fat binary and require each warning exactly once.

It writes the probe for SUITE and ARCH into WORKDIR, computes the expected output here (Python, from the
language rules -- never from either backend), builds it in every leg the arch has (x86_64/arm64: IR, --O0,
--legacy; riscv32: IR, --O0, --legacy; xtensa: --freestanding only), runs each leg and compares line by line.
SUITE shift also requires the '>>' warning, with its exact text, exactly once at each warned operator and nowhere
else. Prints one FAIL line per problem, then `ok <summary>` or `FAIL <n> problems`; exit 0 only when clean.

Forms (design §1.1): local, parameter, signed-returning call, method, ternary (then- and else-arm signed), match,
static scalar, static array element, local array element, struct field (local and static struct; xtensa: static
only, because local structs need IR_ALLOC, which xtensa does not lower, #408 -- methods are left out there for the
same reason), compound assignment on a static and an array element, a static array element written through a
narrow pointer, fields reached through a nested struct and through static and local struct array elements
(narrow_loads; no local struct array on xtensa), and (narrow_loads, all arches but xtensa) narrow fields at
misaligned offsets of a packed struct;
xtensa orders its fields widest first because a misaligned 16-bit store hangs there (#407). 64-bit arches use
int64 plus int8/16/32 narrow forms; riscv32 and xtensa use int32 plus int8/16 (int64 does not exist there)."""
import os, subprocess, sys, re, resource

SUITE, ARCH, KRC, WD, RUNNER = sys.argv[1:6]
FAT = len(sys.argv) > 6 and sys.argv[6] == 'FAT'
W64 = ARCH in ('x86_64', 'arm64')
T = 'int64' if W64 else 'int32'
U = 'uint64' if W64 else 'uint32'
BITS = 64 if W64 else 32
NARROW = ['int8', 'int16', 'int32'] if W64 else ['int8', 'int16']
VAL = {'int8': -100, 'int16': -1000, 'int32': -1000, 'int64': -1000}
XT = ARCH == 'xtensa'
SHIFT_W = "warning: '>>' shifts an unsigned value: the shift is logical even though the count is signed -- make the left operand signed if you meant an arithmetic shift"
os.makedirs(WD, exist_ok=True)

def tdiv(a, b): q = abs(a) // abs(b); return q if (a < 0) == (b < 0) else -q
def tmod(a, b): return a - tdiv(a, b) * b

PRE_HOSTED = 'fn pr(%s v) { println(v) }\n' % T
PRE_XT = '''device Uart at 0xfd050020 {
    thr at 0x00 : u32
    lsr at 0x14 : u8
}
fn putc(u8 c) {
    while (Uart.lsr & 0x20) == 0 { }
    Uart.thr = c
}
fn pu(u32 n) {
    if n >= 10 { pu(n / 10) }
    putc(48 + (n % 10))
}
fn pr(int32 v) {
    if v < 0 {
        putc(45)
        pu(0 - v)
    } else { pu(v) }
    putc(10)
}
'''

def build_probe():
    """-> (source text, expected output lines, warned (line, col) list)"""
    head, body, statics, exp, warned = [], [], [], [], []
    def emit(expr, val, ops=('>> 4', '/ 7', '% 7', '< 0', '>= 0')):
        for op in ops:
            if op[0] in '<>' and op != '>> 4':
                body.append('    if (%s) %s {\n        pr(1)\n    } else {\n        pr(0)\n    }' % (expr, op))
                exp.append(str(int(eval('%d %s' % (val, op)))))
            else:
                body.append('    pr((%s) %s)' % (expr, op))
                n = int(op.split()[1])
                exp.append(str({'>>': val >> n, '/': tdiv(val, n), '%': tmod(val, n)}[op.split()[0]]))
    # widest first: KernRift packs struct fields without alignment, and a misaligned 16-bit store traps on xtensa
    # (measured: int32 f, int8 f_int8, int16 f_int16 puts f_int16 at offset 5 and the image hangs; #407). The
    # misaligned forms are covered separately, below, by struct MP on every arch but xtensa.
    struct_fields = ['    %s f' % T] + ['    %s f_%s' % (t, t) for t in reversed(NARROW)]
    head.append('struct LS {\n%s\n}' % '\n'.join(struct_fields))
    # MP: packed, so every field after the first sits at an odd offset (b at 1, c at 5, d at 7 on 64-bit arches)
    MP = [('int8', 'a', -100), ('int32' if W64 else 'int16', 'b', -1000), ('int16', 'c', -1000), ('int8', 'd', -100)]
    if SUITE == 'narrow_loads' and not XT:
        head[-1] += '\nstruct MP {\n%s\n}' % '\n'.join('    %s %s' % (t, n) for t, n, _ in MP)   # before the statics
    if SUITE == 'narrow_loads':
        # fields reached through a nested struct and through struct array elements (S7 review): naturally aligned,
        # so xtensa takes them too; xtensa has no local struct array (IR_ALLOC, #408)
        head[-1] += '\nstruct NIN {\n    int16 h\n}\nstruct NOUT {\n    int32 a\n    NIN inn\n}\nstruct NSW {\n    int32 w\n}\nstruct NSH {\n    int16 h\n    int16 pad\n}'
    head.append('fn s(%s v) -> %s { return v }' % (T, T))
    if not XT: head.append('fn LS.get(LS self) -> %s { return self.f }' % T)
    statics.append('static %s g = 0' % T)
    statics.append('static %s[4] sa' % T)
    statics.append('static LS gs')
    for t in NARROW:
        statics.append('static %s sg_%s = 0' % (t, t))
        statics.append('static %s[4] sa_%s' % (t, t))
    body.append('    %s x = 0 - 1000' % T)
    body.append('    %s u = 5' % U)
    body.append('    %s k = 0' % U)
    body.append('    %s[4] la' % T)
    for t in NARROW: body.append('    %s[4] la_%s' % (t, t))
    if not XT: body.append('    LS ls')
    body += ['    g = x', '    sa[1] = x', '    la[1] = x', '    gs.f = x']
    if not XT: body.append('    ls.f = x')
    for t in NARROW:
        v = VAL[t]
        body += ['    sg_%s = 0 - %d' % (t, -v), '    sa_%s[1] = 0 - %d' % (t, -v), '    la_%s[1] = 0 - %d' % (t, -v), '    gs.f_%s = 0 - %d' % (t, -v)]
        if not XT: body.append('    ls.f_%s = 0 - %d' % (t, -v))
    if SUITE == 'every_form':
        forms = [('x', -1000), ('s(x)', -1000), ('56 * s(x)', -56000), ('0 - s(0 - x)', -1000),
                 ('match k { 0 => x  _ => x }', -1000), ('g', -1000), ('sa[1]', -1000), ('la[1]', -1000), ('gs.f', -1000)]
        if not XT: forms += [('ls.get()', -1000), ('(k != 0 ? x : x)', -1000), ('(k != 0 ? u : x)', -1000), ('ls.f', -1000)]
        for t in NARROW:
            v = VAL[t]
            forms += [('sg_%s' % t, v), ('sa_%s[1]' % t, v), ('la_%s[1]' % t, v), ('gs.f_%s' % t, v)]
            if not XT: forms.append(('ls.f_%s' % t, v))
        for e, v in forms: emit(e, v)
    elif SUITE == 'narrow_loads':
        for t in NARROW:
            v = VAL[t]
            for e in ('sg_%s' % t, 'sa_%s[1]' % t, 'la_%s[1]' % t, 'gs.f_%s' % t) + (() if XT else ('ls.f_%s' % t,)):
                body.append('    pr(%s)' % e); exp.append(str(v))
        # narrow fields at misaligned offsets (struct MP), in a static and a local struct
        if not XT:
            statics.append('static MP gm')
            body.append('    MP lm')
            for t, n, v in MP:
                body += ['    gm.%s = 0 - %d' % (n, -v), '    lm.%s = 0 - %d' % (n, -v)]
            for t, n, v in MP:
                for o in ('gm', 'lm'):
                    body.append('    pr(%s.%s)' % (o, n)); exp.append(str(v))
                    body.append('    pr(%s.%s >> 4)' % (o, n)); exp.append(str(v >> 4))
        # a field of a nested struct of a static (go.inn.h, int16), of a static struct array element (ga[1].w,
        # int32) and of a local struct array element (lsa[0].h, int16)
        statics += ['static NOUT go', 'static NSW[2] ga']
        nf = [('go.inn.h', -1000), ('ga[1].w', -1000)] + ([] if XT else [('lsa[0].h', -1000)])
        if not XT: body.append('    NSH[2] lsa')
        for e, v in nf: body.append('    %s = 0 - %d' % (e, -v))
        for e, v in nf:
            body.append('    pr(%s)' % e); exp.append(str(v))
            body.append('    pr(%s >> 4)' % e); exp.append(str(v >> 4))
        # compound assignment on a static, an array element and a field
        body += ['    g = x', '    g >>= 4', '    pr(g)']; exp.append(str(-1000 >> 4))
        body += ['    la[1] = x', '    la[1] /= 7', '    pr(la[1])']; exp.append(str(tdiv(-1000, 7)))
        body += ['    sa[1] = x', '    sa[1] %= 7', '    pr(sa[1])']; exp.append(str(tmod(-1000, 7)))
        body += ['    gs.f = x', '    gs.f >>= 4', '    pr(gs.f)']; exp.append(str(-1000 >> 4))
        # a static array element written through a narrow pointer, then read by name
        body += ['    %s np = sa_int16' % U, '    %s np2 = np + 4' % U, '    unsafe { *(np2 as int16) = 0 - 1234 }', '    pr(sa_int16[2])',
                 '    pr(sa_int16[2] >> 4)']
        exp += [str(-1234), str(-1234 >> 4)]
    elif SUITE == 'mixed':
        body += ['    g = x', '    %s seven = 7' % U, '    if seven < g {\n        pr(1)\n    } else {\n        pr(0)\n    }']; exp.append('0')
        body += ['    if g > seven {\n        pr(1)\n    } else {\n        pr(0)\n    }']; exp.append('0')
        body += ['    %s big = 1000' % U, '    %s q = big / s(0 - 7)' % T, '    pr(q)']; exp.append(str(tdiv(1000, -7)))
    elif SUITE == 'shift':
        mask = (1 << BITS) - 1
        w = (0 - 16) & mask; lr = lambda n: str(w >> n)
        W16 = '0 - 16' if W64 else '0xFFFFFFF0'      # riscv32 refuses the 64-bit constant 0 - 16 folds to
        body += ['    %s w = %s' % (U, W16), '    %s sh = 2' % T, '    %s c = 2' % U, '    la[1] = 2', '    gs.f = 2', '    %s sx = 0 - 16' % T]
        def sh_line(line_text, want, warn_tok):
            body.append(line_text); exp.append(want)
            if warn_tok: warned.append((len(body), line_text, warn_tok))
        sh_line('    pr(w >> sh)', lr(2), '>>')
        sh_line('    pr(w >> la[1])', lr(2), '>>')
        sh_line('    pr(w >> gs.f)', lr(2), '>>')
        sh_line('    pr(w >> s(2))', lr(2), '>>')
        sh_line('    pr(sx >> c)', str(-16 >> 2), None)
        sh_line('    pr(w >> c)', lr(2), None)
        body.append('    %s w2 = %s' % (U, W16))
        sh_line('    w2 >>= sh', None, '>>=')
        exp.pop()
        body.append('    pr(w2)'); exp.append(lr(2))
    pre = PRE_XT if XT else PRE_HOSTED
    tail = '    exit(33)\n}\n' if XT else '    exit(0)\n}\n'
    # xtensa: statics after the functions (its parser wants a function or device first)
    if XT:
        src = pre + '\n'.join(head) + '\n' + '\n'.join(statics) + '\nfn main() {\n' + '\n'.join(body) + '\n' + tail
    else:
        src = head[0] + '\n' + '\n'.join(statics) + '\n' + pre + '\n'.join(head[1:]) + '\nfn main() {\n' + '\n'.join(body) + '\n' + tail
    # warned (line, col): find each warned body line's 1-based line number and the operator column in src
    lines = src.split('\n'); locs = []
    start = lines.index('fn main() {') + 1
    for idx, text, tok in warned:
        ln = start + idx
        assert lines[ln - 1] == text, (lines[ln - 1], text)
        locs.append((ln, text.index(tok) + 1))
    return src, exp, locs

def lim(): resource.setrlimit(resource.RLIMIT_AS, (2000000 * 1024, 2000000 * 1024))

def main():
    src, exp, locs = build_probe()
    p = os.path.join(WD, 'sf_%s_%s.kr' % (SUITE, ARCH)); open(p, 'w').write(src)
    legs = {'x86_64': ['', '--O0', '--legacy'], 'arm64': ['', '--O0', '--legacy'], 'riscv32': ['', '--O0', '--legacy'],
            'xtensa': ['--freestanding']}[ARCH]
    probs = []
    for leg in legs:
        out = os.path.join(WD, 'sf_%s_%s%s.bin' % (SUITE, ARCH, leg.replace('-', '_')))
        if os.path.exists(out): os.remove(out)
        r = subprocess.run([KRC, '--arch=' + ARCH] + ([leg] if leg else []) + [p, '-o', out], capture_output=True, text=True, preexec_fn=lim, timeout=120)
        name = leg or 'IR'
        if r.returncode != 0 or not os.path.exists(out):
            el = [l for l in (r.stdout + r.stderr).splitlines() if 'error' in l] or (r.stdout + r.stderr).strip().splitlines() or ['']
            probs.append('%s: does not build: %s' % (name, el[0][:150])); continue
        if SUITE == 'shift':
            got = [(int(m.group(1)), int(m.group(2))) for m in re.finditer(r'^\S+?:(\d+):(\d+): (warning: .*)$', r.stderr, re.M) if m.group(3) == SHIFT_W]
            other = [l for l in r.stderr.splitlines() if "'>>'" in l and SHIFT_W not in l]
            if sorted(got) != sorted(locs): probs.append('%s: >> warnings at %s, want exactly once at %s' % (name, sorted(got), sorted(locs)))
            if other: probs.append('%s: a >> warning with other text: %s' % (name, other[0][:150]))
        cmd = RUNNER.replace('{}', out)
        try:
            rr = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=60)
        except subprocess.TimeoutExpired:
            probs.append('%s: timed out' % name); continue
        want_rc = 33 if XT else 0
        lines = [l.strip() for l in rr.stdout.replace('\r', '').splitlines() if l.strip()]
        if rr.returncode != want_rc: probs.append('%s: exit %d, want %d' % (name, rr.returncode, want_rc))
        if lines != exp:
            bad = [(i, exp[i] if i < len(exp) else None, lines[i] if i < len(lines) else None) for i in range(max(len(exp), len(lines)))
                   if (exp[i] if i < len(exp) else None) != (lines[i] if i < len(lines) else None)]
            probs.append('%s: %d of %d values wrong, first: #%d want %s got %s' % (name, len(bad), len(exp), bad[0][0], bad[0][1], bad[0][2]))
    if FAT and SUITE == 'shift':
        out = os.path.join(WD, 'sf_shift_fat.krbo')
        r = subprocess.run([KRC, p, '-o', out], capture_output=True, text=True, preexec_fn=lim, timeout=300)
        got = [(int(m.group(1)), int(m.group(2))) for m in re.finditer(r'^\S+?:(\d+):(\d+): (warning: .*)$', r.stderr, re.M) if m.group(3) == SHIFT_W]
        if sorted(got) != sorted(locs): probs.append('fat: >> warnings at %s, want each exactly once at %s' % (sorted(got), sorted(locs)))
    for x in probs: print('FAIL ' + x)
    if probs: print('FAIL %d problems' % len(probs)); sys.exit(1)
    print('ok %s %s: %d values x %d legs%s' % (SUITE, ARCH, len(exp), len(legs), (', %d warned sites' % len(locs)) if locs else ''))

if __name__ == '__main__':
    main()

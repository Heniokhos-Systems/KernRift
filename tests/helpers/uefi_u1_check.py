#!/usr/bin/env python3
# uefi_u1_check.py <u1_base_norm.txt> <uefi_fnchk output> -- the judge of row uefi_nv_listing_x64 (#160 U1).
#
# The fnchk output is `uefi_fnchk.py --frames --norm` of tests/fixtures/uefi_nv/u1.kr built --emit=uefi; the pin is the
# same for the BASE compiler (`<function index> <instruction>`). Functions in source order:
#   0 cb, 1 rt, 5 cb7, 7 fl, 8 main  boundaries (fn_addr targets; main the entry)
#   2 dtgt, 3 handler, 4 helper, 6 tw7  not boundaries (dead-site, pruned-arm, plain, cb7's twin)
# A boundary must, against base:
#   - push rsi, rdi after every callee-saved push but rbp, and pop them in mirror right before its ret;
#   - save xmm registers with movaps (0F 29) right after its `sub rsp`, at [rsp+S+16i] in ascending register order, and
#     restore the same ones with movaps (0F 28) at the same offsets right before its `add rsp`; the set is all ten of
#     xmm6-15 when the function calls (every boundary here but fl), else exactly the xmm6-15 its body uses (fl);
#   - S is the save area's base: a multiple of 16, above every spill/array slot the body addresses, and the rounding
#     up of base's spill+array bytes (so S is round_up_16(X_b) or round_up_16(X_b - 8), X_b base's frame); the new
#     frame is S + 16n plus 8 only if the push parity needs it, and RSP is 16-aligned in the body;
#   - every incoming stack-argument load (an rsp displacement at or above base's frame + pushes + 8) moves by
#     0x10 (the two pushes) + the frame growth; everything else equals base exactly (rsp displacements raw).
# A non-boundary must equal base exactly and push/pop no rsi/rdi and save no xmm.
# Prints nothing when the image is right, else the reasons, ' | '-separated.
import re, sys

NF, BND, ARGS, LEAF = 9, [0, 1, 5, 7, 8], (5, 6, 8), 7
pin = {}
for l in open(sys.argv[1]):
    if l.startswith('#') or not l.strip():
        continue
    i, t = l.rstrip('\n').split(' ', 1)
    pin.setdefault(int(i), []).append(t)
out = open(sys.argv[2]).read().split('\n')
fns = [l.split()[0] for l in out if re.match(r'0x[0-9a-f]+ (fn|naked) ', l)]
summ = [l for l in out if l.startswith('uefi_fnchk: ')]
if len(fns) != NF or not summ or 'verdict=ok' not in summ[0]:
    print('uefi_fnchk.py: %d functions, want %d: %s' % (len(fns), NF, (summ or out[-1:])[0][:200]))
    sys.exit()
idx = {r: n for n, r in enumerate(fns)}
why = []
bnd = [idx[r] for r in re.search(r'boundaries=(\S+)', summ[0]).group(1).split(',') if r in idx]
if bnd != BND:
    why.append('boundaries (rsi/rdi pushed) are functions %s, want %s (cb, rt, cb7, fl, main)' % (bnd or 'none', BND))
frames, norm = {}, {}
for l in out:
    m = re.match(r'frame (0x[0-9a-f]+) push=(\S+) pop=(\S+) last=(\S+)', l)
    if m:
        frames[idx[m.group(1)]] = (m.group(2).split(','), m.group(3).split(','), m.group(4))
    m = re.match(r'norm (0x[0-9a-f]+) (.*)', l)
    if m:
        norm.setdefault(idx[m.group(1)], []).append(m.group(2))

SIDI = {'push %rsi', 'push %rdi', 'pop %rdi', 'pop %rsi'}
RSPD = re.compile(r'(?<![\w$])0x([0-9a-f]+)\(%rsp\)|(?<![\w$0-9])\(%rsp\)')


def disp(t):
    m = RSPD.search(t)
    if not m:
        return None
    return int(m.group(1), 16) if m.group(1) else 0


def shape(lines):
    """(pushes, frame, index of the prologue sub or None, index of the epilogue add or None) of a listing."""
    np = 0
    while np < len(lines) and lines[np].startswith('push '):
        np += 1
    m = re.match(r'sub \$0x([0-9a-f]+),%rsp$', lines[np]) if np < len(lines) else None
    k = len(lines) - 2                         # the last instruction is ret; walk back over the pops
    while k >= 0 and re.match(r'pop %\w+$', lines[k]):
        k -= 1
    a = k if k >= 0 and re.match(r'add \$0x[0-9a-f]+,%rsp$', lines[k]) else None
    return np, int(m.group(1), 16) if m else 0, np if m else None, a


def shift_args(lines, top, by):
    res, k = [], 0
    for t in lines:
        d = disp(t)
        if d is not None and d >= top:
            m = RSPD.search(t)
            t = t[:m.start()] + '0x%x(%%rsp)' % (d + by) + t[m.end():]
            k += 1
        res.append(t)
    return res, k


def strip_frame(lines, sub_i, add_i, saves, restores):
    drop = set(saves) | set(restores)
    if sub_i is not None:
        drop.add(sub_i)
    if add_i is not None:
        drop.add(add_i)
    return [t for j, t in enumerate(lines) if j not in drop]


for n in range(NF):
    push, pop, last = frames.get(n, ([], [], ''))
    base = pin.get(n, [])
    got = norm.get(n, [])
    bnp, bx, bsub, badd = shape(base)
    btop = bx + 8 * bnp + 8
    _, nargs = shift_args(base, btop, 0)
    if n in ARGS and nargs == 0:
        why.append('function %d reads no stack argument in the base listing: the fixture no longer tests the offsets' % n)
    if n not in BND:
        if 'rsi' in push or 'rdi' in push or 'rsi' in pop or 'rdi' in pop or any('movaps' in t for t in got):
            why.append('function %d is not a boundary but pushes %s / pops %s or saves xmm' % (n, ','.join(push), ','.join(pop)))
        if got != base:
            k = next((k for k in range(max(len(got), len(base))) if got[k:k + 1] != base[k:k + 1]), 0)
            why.append('function %d differs from base modulo displacements at instruction %d: %s, want %s'
                       % (n, k, got[k:k + 1], base[k:k + 1]))
        continue
    # --- a boundary
    if not re.fullmatch(r'(rbx,)?(r12,)?(r13,)?(r14,)?(r15,)?rsi,rdi(,rbp)?', ','.join(push)):
        why.append('function %d pushes %s: want rsi, rdi after every callee-saved push but rbp' % (n, ','.join(push)))
    if pop != push[::-1] or last != 'ret':
        why.append('function %d pops %s then %s: want %s then ret' % (n, ','.join(pop), last, ','.join(push[::-1])))
    g = [t for t in got if t not in SIDI]
    nnp, nx, nsub, nadd = shape(g)
    saves, j = [], (nsub + 1 if nsub is not None else nnp)
    while j < len(g) and re.match(r'movaps %xmm\d+,', g[j]):
        saves.append(j); j += 1
    restores, j = [], (nadd - 1 if nadd is not None else -1)
    while j >= 0 and re.match(r'movaps .*,%xmm\d+$', g[j]):
        restores.insert(0, j); j -= 1
    sregs = [int(re.search(r'%xmm(\d+),', g[j]).group(1)) for j in saves]
    soffs = [disp(g[j]) for j in saves]
    rregs = [int(re.search(r'%xmm(\d+)$', g[j]).group(1)) for j in restores]
    roffs = [disp(g[j]) for j in restores]
    body = [t for j, t in enumerate(g) if j not in saves and j not in restores]
    calls = any(t.startswith('call') for t in body)
    used = sorted({int(x) for t in body for x in re.findall(r'%xmm(\d+)', t) if int(x) >= 6})
    want = list(range(6, 16)) if calls else used
    if n == LEAF and (calls or not any(r >= 8 for r in used)):
        why.append('function %d (fl) calls or uses no xmm8+: the fixture no longer tests a leaf\'s exact set' % n)
    if not saves:
        why.append('function %d saves no xmm register after its sub rsp (want movaps of xmm%s)' % (n, want))
        continue
    S = soffs[0]
    if sregs != want:
        why.append('function %d saves xmm%s, want xmm%s (%s)' % (n, sregs, want, 'it calls' if calls else 'its xmm6-15 homes'))
    if soffs != [S + 16 * i for i in range(len(saves))] or S % 16 != 0:
        why.append('function %d saves at %s: want 16-aligned S, S+16, ...' % (n, [hex(o) for o in soffs]))
    if rregs != sregs or roffs != soffs:
        why.append('function %d restores xmm%s at %s before its add rsp, want xmm%s at %s'
                   % (n, rregs, [hex(o) for o in roffs], sregs, [hex(o) for o in soffs]))
    if S not in (-(-bx // 16) * 16, -(-max(bx - 8, 0) // 16) * 16):
        why.append('function %d: save area at 0x%x, want base\'s spill+array bytes (frame 0x%x) rounded up to 16' % (n, S, bx))
    pad = 0 if (8 + 8 * nnp + S + 16 * len(saves)) % 16 == 0 else 8
    if nx != S + 16 * len(saves) + pad or (8 + 8 * nnp + nx) % 16 != 0:
        why.append('function %d: frame 0x%x, want S 0x%x + 16*%d + %d with RSP 16-aligned in the body' % (n, nx, S, len(saves), pad))
    lo = [d for d in (disp(t) for t in body) if d is not None and d < btop]
    if lo and max(lo) >= S:
        why.append('function %d addresses [rsp+0x%x], inside or above its save area at 0x%x' % (n, max(lo), S))
    if nadd is None or nsub is None:
        why.append('function %d has no sub rsp / add rsp pair around its saves' % n)
        continue
    exp, _ = shift_args(strip_frame(base, bsub, badd, [], []), btop, 0x10 + nx - bx)
    have = strip_frame(g, nsub, nadd, saves, restores)
    if have != exp:
        k = next((k for k in range(max(len(have), len(exp))) if have[k:k + 1] != exp[k:k + 1]), 0)
        why.append('function %d differs from base modulo displacements (rsi/rdi and the xmm saves aside, stack arguments '
                   '+0x10+0x%x) at instruction %d: %s, want %s' % (n, nx - bx, k, have[k:k + 1], exp[k:k + 1]))
print(' | '.join(why))

#!/usr/bin/env python3
"""win_entry_shape.py IMAGE -- FT-L2 (P2-L) row threads_win_arm64_builds' decoder.

IMAGE is a Windows x64 or arm64 PE of tests/threads/w32_shape.kr (or a mutant of std/ built into one). The two
OS -> KR entries of the threads library must never return into Windows (#160): the thread entry
(_kr_thr_win_entry) ends in ExitThread and the fiber entry (_kr_fib_win_entry) in fib_exit, each followed by a
branch to itself. PE images have no symbols, so the entries are found by their calls:

  (1) the thread entry's call = the image's only ExitThread import reference (x64: the `ff 15` call itself;
      arm64: the `blr x16` after the reference's adrp + ldr);
  (2) the fiber entry's call = the image's only direct call (x64 `e8`, arm64 `bl`) followed at once by a branch
      to itself;
  (3) each entry's start = the greatest address-forming target (x64 `lea ...(%rip)`, arm64 `adrp` + `add`) at or
      below its call; cross-check: scanning back from the call, the first `ret` or unconditional indirect jump
      (x64 `ff /4`, `ff /5`; arm64 `br`) ends the previous function, and the address after it must be that start;
  (4) the tail: x64 thread `ff 15 <disp>`, exactly one `48 83 c4 20` (add rsp, 0x20), then a dead end; x64 fiber
      `e8 <rel>` then a dead end; arm64 `blr x16` / `bl` then a dead end. A dead end is a branch to itself
      (`eb fe`, `e9 fb ff ff ff`, arm64 14000000), or an unconditional direct jump whose target is one, followed
      through at most 4 such jumps (the ExitThread call sits in a folded `get_target_os() == 2` arm, which leaves
      a jump between the call and the branch to itself); the branch to itself lies after the entry's call and
      before the first `ret` or unconditional indirect jump after it (the same function), and every jump of the
      chain lies in the same function, between the entry's start and that end (the folded arm's skip, which a
      chain may pass, sits before the call), so a branch to itself elsewhere in the image is not a dead end;
  (5) the path check: from the start to the call no `ret`, no `jmp *` / `br` (indirect CALLS, x64 `ff /2` and
      arm64 `blr`, are allowed: the entry's call_ptr), and every direct branch targets an address inside
      [start, call] or a dead end (the folded arm's skip to the branch to itself);
  (6) arm64 only: the start operand of the CreateThread call (x2), found by a backward definition scan along
      straight-line fall-through that steps over `b .+4` (14000001, a folded arm) and refuses any other branch,
      and any address that a direct branch of the image targets -- other than (a) the successor of a `b .+4` it
      steps over, when that `b .+4` is the address's only branch, and (b) an address whose only branch is one
      unconditional `b` and that nothing falls through into (the instruction before it is an unconditional
      branch other than `b .+4`, which falls through, or a `ret`): the scan then continues before that `b` (the
      folded arm around the CreateThread call
      jumps over its dead else-path) -- resolved through `mov` copies to an `adrp` + `add` pair, is the thread
      entry's start, and the instruction there is not `b .+4`.

Prints one line per check, then `shape: PASS` (exit 0) or `shape: FAIL (<the failed checks>)` (exit 1);
exit 2 when the image cannot be read.

win_entry_shape.py --selftest: the checks on synthetic arm64 instruction lists (no image, no llvm-objdump): a
well-formed one passes, and each case of the dead-end range and of rule (6)(b)'s fall-through exception fails
the check it names (a conditional branch to itself is no dead end: it falls through). Prints one line per case;
exit 0 when every case is as expected, else 1.
"""
import os
import re
import struct
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def machine(path):
    b = open(path, 'rb').read(4096)
    lfa = struct.unpack_from('<I', b, 60)[0]
    if b[lfa:lfa + 4] != b'PE\0\0':
        raise SystemExit(2)
    return struct.unpack_from('<H', b, lfa + 4)[0]


def import_refs(path):
    r = subprocess.run([sys.executable, '-I', os.path.join(HERE, 'pe_outside_idata_diff.py'), '--refs', path],
                       capture_output=True, text=True)
    out = []
    for ln in r.stdout.splitlines():
        a, n = ln.split()
        out.append((int(a, 16), n.split('!', 1)[1]))
    return out


def disasm(path, a64):
    cmd = ['llvm-objdump', '-d', path] + (['--triple=aarch64'] if a64 else [])
    ins = []
    for ln in subprocess.run(cmd, capture_output=True, text=True).stdout.splitlines():
        if a64:
            m = re.match(r'\s*([0-9a-f]+):\s+([0-9a-f]{8})\s', ln)
            if m:
                ins.append((int(m.group(1), 16), int(m.group(2), 16), ln))
        else:
            m = re.match(r'\s*([0-9a-f]+):\s+((?:[0-9a-f]{2} )+)\s*(.*)$', ln)
            if m:
                ins.append((int(m.group(1), 16), bytes.fromhex(m.group(2).replace(' ', '')), m.group(3)))
    return ins


# ---------------------------------------------------------------- x86_64

def x_core(b):
    """the opcode bytes after legacy and REX prefixes"""
    i = 0
    while i < len(b) and (b[i] in (0x66, 0xF2, 0xF3) or 0x40 <= b[i] <= 0x4F):
        i += 1
    return b[i:]


def x_kind(ins):
    a, b, t = ins
    c = x_core(b)
    if not c:
        return 'other', None
    if c[0] in (0xC3, 0xC2):
        return 'ret', None
    if c[0] == 0xFF and len(c) > 1:
        reg = (c[1] >> 3) & 7
        if reg in (4, 5):
            return 'ijmp', None
        if reg in (2, 3):
            return 'icall', None
    if c[0] == 0xE8:
        return 'call', a + len(b) + struct.unpack('<i', c[1:5])[0]
    if c[0] == 0xE9:
        return 'jmp', a + len(b) + struct.unpack('<i', c[1:5])[0]
    if c[0] == 0xEB:
        return 'jmp', a + len(b) + struct.unpack('<b', c[1:2])[0]
    if 0x70 <= c[0] <= 0x7F:
        return 'jcc', a + len(b) + struct.unpack('<b', c[1:2])[0]
    if c[0] == 0x0F and len(c) > 5 and 0x80 <= c[1] <= 0x8F:
        return 'jcc', a + len(b) + struct.unpack('<i', c[2:6])[0]
    if c[0] == 0x8D and '(%rip)' in t:
        m = re.search(r'#\s*0x([0-9a-f]+)', t)
        if m:
            return 'addr', int(m.group(1), 16)
    return 'other', None


# ---------------------------------------------------------------- arm64

def sx(v, bits):
    return v - (1 << bits) if v & (1 << (bits - 1)) else v


def a_kind(ins, nxt):
    a, w, t = ins
    if (w & 0xFFFFFC1F) == 0xD65F0000:
        return 'ret', None
    if (w & 0xFFFFFC1F) == 0xD61F0000:
        return 'ijmp', None
    if (w & 0xFFFFFC1F) == 0xD63F0000:
        return 'icall', None
    if (w & 0xFC000000) == 0x94000000:
        return 'call', a + sx(w & 0x3FFFFFF, 26) * 4
    if (w & 0xFC000000) == 0x14000000:
        return 'jmp', a + sx(w & 0x3FFFFFF, 26) * 4
    if (w & 0xFF000010) == 0x54000000 or (w & 0x7E000000) == 0x34000000:
        return 'jcc', a + sx((w >> 5) & 0x7FFFF, 19) * 4
    if (w & 0x7E000000) == 0x36000000:
        return 'jcc', a + sx((w >> 5) & 0x3FFF, 14) * 4
    if (w & 0x9F000000) == 0x90000000 and nxt is not None:
        n = nxt[1]
        if (n & 0xFFC00000) == 0x91000000 and (n >> 5) & 31 == w & 31:
            imm = (((w >> 5) & 0x7FFFF) << 2) | ((w >> 29) & 3)
            page = (a & ~0xFFF) + (sx(imm, 21) << 12)
            return 'addr', page + ((n >> 10) & 0xFFF)
    return 'other', None


def main(argv):
    if len(argv) == 2 and argv[1] == '--selftest':
        return selftest()
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    path = argv[1]
    try:
        mach = machine(path)
    except (OSError, struct.error, SystemExit):
        print('error: %s is not a PE image' % path)
        return 2
    a64 = mach == 0xAA64
    if mach not in (0x8664, 0xAA64):
        print('error: %s is neither x64 nor arm64' % path)
        return 2
    return analyse(disasm(path, a64), a64, import_refs(path))


def analyse(ins, a64, refs, out=print):
    """the checks on a decoded image: INS (address, bytes or word, text), REFS (address, import name)"""
    idx = {x[0]: k for k, x in enumerate(ins)}
    kinds = []
    for k, x in enumerate(ins):
        kinds.append(a_kind(x, ins[k + 1] if k + 1 < len(ins) else None) if a64 else x_kind(x))
    targets = sorted(t for (kd, t) in kinds if kd == 'addr')
    branch_refs = {}                      # target -> the number of direct branches of the image that target it
    branch_src = {}                       # target -> the indexes of those branches
    for k, (kd, t) in enumerate(kinds):
        if kd in ('jmp', 'jcc'):
            branch_refs[t] = branch_refs.get(t, 0) + 1
            branch_src.setdefault(t, []).append(k)

    def dead_end(addr, c, start):
        """addr is a branch to itself, or an unconditional direct jump chain (at most 4 jumps) ending in one: the
        branch to itself after the call at index c and before the first ret / indirect jump after that call (the
        function's end), every jump of the chain in [start, that end)"""
        lo = ins[c][0]
        e = c + 1
        while e < len(ins) and kinds[e][0] not in ('ret', 'ijmp'):
            e += 1
        hi = ins[e][0] if e < len(ins) else float('inf')
        for _ in range(5):
            k = idx.get(addr)
            if k is None or kinds[k][0] != 'jmp' or not (start <= addr < hi):
                return False
            if kinds[k][1] == addr:
                return lo < addr
            addr = kinds[k][1]
        return False
    fails = []

    def say(ok, msg):
        out(('ok: ' if ok else 'FAIL: ') + msg)
        if not ok:
            fails.append(msg.split(':')[0])
        return ok

    def blr_after(pc):
        """arm64: the blr x16 at most 2 words after an import reference (the adrp + ldr pair's ldr)"""
        k = idx.get(pc)
        if k is None:
            return None
        for j in range(k, min(k + 3, len(ins))):
            if ins[j][1] == 0xD63F0200:
                return j
        return None

    # (1) the thread entry's call
    ex = [a for a, n in refs if n == 'ExitThread']
    tcall = None
    if say(len(ex) == 1, '(1) ExitThread references: %d (want 1)' % len(ex)):
        tcall = blr_after(ex[0]) if a64 else idx.get(ex[0])
        say(tcall is not None, '(1) the thread entry call at 0x%x' % (ins[tcall][0] if tcall is not None else ex[0]))
    # (2) the fiber entry's call
    selfb = []
    for k in range(len(ins) - 1):
        if kinds[k][0] == 'call' and kinds[k + 1] == ('jmp', ins[k + 1][0]):
            selfb.append(k)
    fcall = selfb[0] if len(selfb) == 1 else None
    say(len(selfb) == 1, '(2) direct calls followed by a branch to itself: %d (want 1)' % len(selfb))

    def entry(name, k, thread):
        call = ins[k][0]
        below = [t for t in targets if t <= call]
        if not say(bool(below), '(3) %s: an address-forming target at or below 0x%x' % (name, call)):
            return None
        start = below[-1]
        j = k - 1
        while j >= 0 and kinds[j][0] not in ('ret', 'ijmp'):
            j -= 1
        after = ins[j + 1][0] if j >= 0 else None
        say(after == start, '(3) %s: start 0x%x; the scan back to the previous ret / indirect jump gives 0x%s'
            % (name, start, '%x' % after if after is not None else '?'))
        # (4) the tail
        if a64:
            want_call = 0xD63F0200 if thread else None
            okc = (ins[k][1] == want_call) if thread else kinds[k][0] == 'call'
            okt = k + 1 < len(ins) and dead_end(ins[k + 1][0], k, start)
            say(okc and okt, '(4) %s tail: %08x then %s%s'
                % (name, ins[k][1], '%08x' % ins[k + 1][1] if k + 1 < len(ins) else '?',
                   '' if okt or k + 1 >= len(ins) else ' (not a dead end)'))
        else:
            c = ins[k][1]
            if thread:
                okc = x_core(c)[:2] == b'\xff\x15'
                okadd = k + 1 < len(ins) and ins[k + 1][1] == b'\x48\x83\xc4\x20'
                tl = k + 2
            else:
                okc = kinds[k][0] == 'call'
                okadd = True
                tl = k + 1
            okj = tl < len(ins) and dead_end(ins[tl][0], k, start)
            say(okc and okadd and okj, '(4) %s tail: %s%s' % (name, ' | '.join(ins[i][1].hex() for i in range(k, min(tl + 1, len(ins)))),
                                                             '' if okj else ' (no dead end after it)'))
        # (5) the path check
        s = idx.get(start)
        bad = []
        if s is None:
            bad.append('the start is not an instruction')
        else:
            for i in range(s, k):
                kd, t = kinds[i]
                if kd == 'ret':
                    bad.append('ret at 0x%x' % ins[i][0])
                elif kd == 'ijmp':
                    bad.append('indirect jump at 0x%x' % ins[i][0])
                elif kd in ('jmp', 'jcc') and not (start <= t <= call) and not dead_end(t, k, start):
                    bad.append('branch at 0x%x to 0x%x outside' % (ins[i][0], t))
        say(not bad, '(5) %s path [0x%x, 0x%x]: %s' % (name, start, call, '; '.join(bad) or 'no ret, no indirect jump, every branch inside or to a dead end'))
        return start

    tstart = entry('thread entry', tcall, True) if tcall is not None else None
    if fcall is not None:
        entry('fiber entry', fcall, False)
    # (6) arm64: CreateThread's x2
    if a64:
        ct = [a for a, n in refs if n == 'CreateThread']
        ok = say(len(ct) == 1, '(6) CreateThread references: %d (want 1)' % len(ct))
        k = blr_after(ct[0]) if ok else None
        if ok and k is None:
            say(False, '(6) no blr x16 after the CreateThread reference')
        elif ok:
            reg, j, val, why = 2, k, None, None
            while True:
                # A branch target is a join point, except the successor of the `b .+4` just above it, when that
                # is its only branch (the scan steps over that b .+4 next).
                n_in = branch_refs.get(ins[j][0], 0)
                if j > 0 and ins[j - 1][1] == 0x14000001:
                    n_in -= 1
                # (b) needs nothing falling through into j: a `b .+4` above it falls through, so it does not count.
                if n_in == 1 and j > 0 and kinds[j - 1][0] in ('jmp', 'ret', 'ijmp') and ins[j - 1][1] != 0x14000001:
                    src = branch_src[ins[j][0]][0]
                    if kinds[src][0] == 'jmp' and src < j:
                        j = src                        # (b): reached only from that b; go on before it
                        continue
                if n_in > 0:
                    why = 'a branch target at 0x%x' % ins[j][0]
                    break
                j -= 1
                if j < 0:
                    why = 'ran off the image'
                    break
                a, w, _ = ins[j]
                kd = kinds[j][0]
                if w == 0x14000001:
                    continue
                if kd in ('jmp', 'jcc', 'call', 'icall', 'ijmp', 'ret'):
                    why = 'a branch at 0x%x' % a
                    break
                rd = w & 31
                if (w & 0xFFE0FFE0) == 0xAA0003E0 and rd == reg:        # mov xd, xm (orr xd, xzr, xm)
                    reg = (w >> 16) & 31
                    continue
                if (w & 0xFFC00000) == 0x91000000 and rd == reg and j > 0 and kinds[j - 1][0] == 'addr':
                    val = kinds[j - 1][1]
                    break
                if (w & 0x0A000000) == 0x08000000:                     # the load/store class
                    if (w >> 22) & 1 and rd == reg:                    # a load into the tracked register
                        why = 'x%d loaded at 0x%x' % (reg, a)
                        break
                    continue
                if rd == reg:                                          # any other definition of it
                    why = 'x%d defined at 0x%x by %08x' % (reg, a, w)
                    break
            if val is None:
                say(False, '(6) the start operand: not resolved (%s)' % why)
            else:
                k2 = idx.get(val)
                fold = k2 is not None and ins[k2][1] == 0x14000001
                say(tstart is not None and val == tstart and not fold,
                    '(6) the start operand: 0x%x (%s); the thread entry starts at 0x%s'
                    % (val, 'b .+4' if fold else '%08x' % ins[k2][1] if k2 is not None else 'not an instruction',
                       '%x' % tstart if tstart is not None else '?'))
    if fails:
        out('shape: FAIL (%s)' % ', '.join(fails))
        return 1
    out('shape: PASS')
    return 0


# ---------------------------------------------------------------- --selftest

def selftest():
    """synthetic arm64 lists: (name, edits to the base, the one failed check wanted, or None for a PASS)"""
    RET, NOP, LDR16, BLR16, SELF, BP4 = 0xD65F03C0, 0xD503201F, 0xF9400210, 0xD63F0200, 0x14000000, 0x14000001

    def b(a, t):
        return 0x14000000 | (((t - a) // 4) & 0x3FFFFFF)

    def bl(a, t):
        return 0x94000000 | (((t - a) // 4) & 0x3FFFFFF)

    def cbz(a, t):
        return 0xB4000000 | ((((t - a) // 4) & 0x7FFFF) << 5)

    def adrp(r):
        return 0x90000000 | r

    def add(r, imm):
        return 0x91000000 | (imm << 10) | (r << 5) | r

    A = lambda i: 0x1000 + 4 * i
    # 0 the previous function's ret; 1-5 the thread entry (start 0x1004, the ExitThread reference at 2, its
    # blr x16 at 3, a branch to itself at 4); 6-9 the fiber entry (start 0x1018); 10-14 CreateThread with x2 =
    # 0x1004 (the reference at 12); 15-17 the fiber start's address; 18 a branch to itself in another function.
    base = [RET, NOP, LDR16, BLR16, SELF, RET, NOP, bl(A(7), A(0)), SELF, RET,
            adrp(2), add(2, 4), LDR16, BLR16, RET, adrp(3), add(3, 0x18), RET, SELF, RET]
    refs = [(A(2), 'ExitThread'), (A(12), 'CreateThread')]
    # CreateThread's x2 with a skipped path: 10-11 x2 = 0x1004, 12 b over it to 16; 13-14 x2 = 0x1018 then
    # 15 `b .+4`, which falls through into 16 (the reference), so x2 there is not known from one path.
    ftail = [adrp(2), add(2, 4), b(A(12), A(16)), adrp(2), add(2, 0x18), BP4, LDR16, BLR16, RET,
             adrp(3), add(3, 0x18), RET]
    # the same, but 15 a dead else-path (a branch to itself): nothing falls through, (b) applies
    btail = [adrp(2), add(2, 4), b(A(12), A(14)), SELF, LDR16, BLR16, RET, adrp(3), add(3, 0x18), RET]
    # the thread entry as the compiler folds it: 2 the arm's skip over the call to 6, the branch to itself; the
    # tail's jump (5) goes back to that skip (a chain through the same function, before the call)
    chain = [RET, NOP, b(A(2), A(6)), LDR16, BLR16, b(A(5), A(2)), SELF, RET, NOP, bl(A(9), A(0)), SELF, RET,
             adrp(2), add(2, 4), LDR16, BLR16, RET, adrp(3), add(3, 0x20), RET]
    # the tail's jump (5) goes back to 0, a jump in the previous function (below the start, 2), which jumps on
    # to the branch to itself after the call (6): a chain that leaves the function
    below = [b(A(0), A(6)), RET, NOP, LDR16, BLR16, b(A(5), A(0)), SELF, RET, NOP, bl(A(9), A(1)), SELF, RET,
             NOP, adrp(2), add(2, 8), LDR16, BLR16, RET, adrp(3), add(3, 0x20), RET]
    cases = [
        ('well-formed', {}, None, refs),
        ('thread tail through the arm\'s skip before the call', chain, None,
         [(A(3), 'ExitThread'), (A(14), 'CreateThread')]),
        ('thread tail jumps to a branch to itself in another function', {4: b(A(4), A(18))},
         '(4) thread entry tail', refs),
        ('thread tail jumps back to a branch to itself before the call', {1: SELF, 4: b(A(4), A(1))},
         '(4) thread entry tail', refs),
        ('thread tail is a conditional branch to itself (b.eq ., falls through)', {4: 0x54000000},
         '(4) thread entry tail', refs),
        ('thread tail chains through a jump before the entry\'s start', below, '(4) thread entry tail',
         [(A(3), 'ExitThread'), (A(15), 'CreateThread')]),
        ('thread path branches to a branch to itself in another function', {1: cbz(A(1), A(18))},
         '(5) thread entry path', refs),
        ('rule (6)(b) with a b .+4 falling through', 'f', '(6) the start operand',
         [(A(2), 'ExitThread'), (A(16), 'CreateThread')]),
        ('rule (6)(b) after a dead else-path', 'b', None, [(A(2), 'ExitThread'), (A(14), 'CreateThread')]),
    ]
    bad = 0
    for name, ed, want, rf in cases:
        w = list(base)
        if isinstance(ed, list):
            w = ed
        elif ed == 'f':
            w = w[:10] + ftail
        elif ed == 'b':
            w = w[:10] + btail
        else:
            for i, v in ed.items():
                w[i] = v
        lines = []
        rc = analyse([(A(i), v, '') for i, v in enumerate(w)], True, rf, lines.append)
        failed = [ln[6:].split(':')[0] for ln in lines if ln.startswith('FAIL: ')]
        ok = (rc == 0 and not failed) if want is None else (rc == 1 and len(failed) == 1 and failed[0].startswith(want))
        bad += not ok
        print('%s: %s (%s)' % ('ok' if ok else 'FAIL', name, 'want ' + (want or 'PASS') + '; got '
                                + (', '.join(failed) or 'PASS')))
    print('selftest: %s' % ('PASS' if not bad else 'FAIL (%d)' % bad))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))

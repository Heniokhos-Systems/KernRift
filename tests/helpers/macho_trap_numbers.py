#!/usr/bin/env python3
"""macho_trap_numbers.py -- the syscall number at every trap of a macOS image (L2a).

A builtin's trap takes its number from an immediate a few instructions before it (x86_64
`mov eax, 0x20000NN`, arm64 `mov x16, #NN`). This decodes a Mach-O slice's code with
macho_time_ns.py's decoder (llvm-objdump over the code; data in the code is a barrier) and finds,
for each trap (`syscall` / `svc`), the last write to the number register (eax/rax, x16/w16) within
the 3 instructions before it, with no control flow in between:
    an immediate move        -> the trap's number;
    anything else, or none   -> "raw": the number is computed (a syscall_raw); ir_syscall_raw_nums.py
                                checks those from the IR.

Usage:
    macho_trap_numbers.py --table darwin_sysnums.txt [--all] [--no-raw] FILE...
    macho_trap_numbers.py --mutate NUMBER IN OUT
    macho_trap_numbers.py --selftest

Each immediate must be the encoding of a table entry of kind bsd (x86_64: 0x2000000 | n, arm64: n)
or mach (x86_64: 0x1000000 | n, arm64: -n) whose used-by names `compiler`, or be on a
`trap ARCH N[,N...] REASON` line of the table (a number std's inline asm writes, e.g. a Linux
thread module; the REASON names its bug; listed as `allowed`, not judged). With --all, every
`compiler` entry must be seen at least once over the FILEs. With --no-raw, a FILE with a raw trap is
an error. Output: one line per FILE (`FILE arch numbers=n:count,... raw=N`), the BAD lines, then
`files=N traps=N raw=N bad=N`; exit 1 when bad > 0, 2 when a FILE cannot be read or decoded.
--mutate writes IN with the first immediate load of NUMBER (as the trap uses it, e.g. 33554436 or 4)
changed to NUMBER + 1000, in place (exit 2 when there is none): the row's mutant.
"""
import os
import struct
import sys

sys.dont_write_bytecode = True                                  # no __pycache__ in the tree
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import macho_time_ns as mt                                       # noqa: E402  (decoder, Bad, asm)

Bad = mt.Bad
MASK = (1 << 64) - 1


def load_table(path):
    """(want, trap_ok): want = {arch: {encoded number: [(name, used-by)]}}, trap_ok = {arch: {N}}"""
    want = {'x86_64': {}, 'arm64': {}}
    trap_ok = {'x86_64': set(), 'arm64': set()}
    for ln, line in enumerate(open(path, encoding='utf-8'), 1):
        f = [] if line.lstrip().startswith('#') else line.split()
        if not f or f[0] in ('allow', 'floor'):
            continue
        if f[0] == 'trap':
            if len(f) < 4 or f[1] not in trap_ok:
                raise Bad('%s:%d: trap x86_64|arm64 N[,N] REASON' % (path, ln))
            trap_ok[f[1]].update(int(x, 0) & MASK for x in f[2].split(','))
            continue
        if len(f) != 5:
            raise Bad('%s:%d: NAME NUMBER KIND USED-BY PINNED-BY' % (path, ln))
        name, n, kind, used = f[0], int(f[1], 0), f[2], f[3].split(',')
        if kind == 'bsd':
            enc = {'x86_64': 0x2000000 | n, 'arm64': n}
        elif kind == 'mach':
            enc = {'x86_64': 0x1000000 | n, 'arm64': (-n) & MASK}
        else:
            continue
        for a in want:
            want[a].setdefault(enc[a], []).append((name, used))
    return want, trap_ok


def number_reg(arch, op):
    return op in (('eax', 'rax', 'ax', 'al') if arch == 'x86_64' else ('x16', 'w16'))


def imm_of(arch, ins):
    """the immediate an instruction moves into the number register, or None"""
    if len(ins.ops) != 2:
        return None
    v = ins.ops[1]
    if arch == 'x86_64':
        if ins.mn != 'mov':
            return None
    else:
        if ins.mn not in ('mov', 'movz', 'movn') or not v.startswith('#'):
            return None
        v = v[1:]
    try:
        n = int(v, 0)
    except ValueError:
        return None
    if arch == 'arm64' and ins.ops[0] == 'w16':
        return n & 0xFFFFFFFF
    return n & MASK


def traps(arch, ins):
    """[(trap index, number or None, index of the number load or None)]"""
    out = []
    for i, x in enumerate(ins):
        if not mt.is_trap(arch, x):
            continue
        nr, at = None, None
        for j in range(i - 1, max(-1, i - 4), -1):
            y = ins[j]
            if mt.control(arch, y):
                break
            if y.ops and number_reg(arch, y.ops[0]) and y.mn not in ('cmp', 'test', 'push'):
                nr = imm_of(arch, y)
                at = j if nr is not None else None
                break
        out.append((i, nr, at))
    return out


def scan(path):
    arch, code, base = mt.code_of(open(path, 'rb').read())
    if arch is None:
        raise Bad('neither x86_64 nor arm64')
    ins = mt.decode(arch, code)
    return arch, code, base, ins, traps(arch, ins)


def check(scans, want, need_all, no_raw, out, trap_ok=None):
    """scans: [(label, arch, traps)]; trap_ok: {arch: {numbers a `trap` line accepts}}"""
    bad = n_traps = n_raw = 0
    seen, archs = set(), set()
    for label, arch, ts in scans:
        archs.add(arch)
        counts, raw = {}, 0
        for _, nr, _ in ts:
            if nr is None:
                raw += 1
            else:
                counts[nr] = counts.get(nr, 0) + 1
        n_traps += len(ts)
        n_raw += raw
        out.append('%s %s numbers=%s raw=%d' % (label, arch,
                                                ','.join('%d:%d' % kv for kv in sorted(counts.items())) or '-', raw))
        for nr in sorted(counts):
            ents = [e for e in want[arch].get(nr, []) if 'compiler' in e[1]]
            if not ents and nr in (trap_ok or {}).get(arch, ()):
                out.append('allowed %s: trap number %d (%#x), on a trap line' % (label, nr, nr))
            elif not ents:
                bad += 1
                out.append('BAD %s: trap number %d (%#x) is no compiler entry of the table' % (label, nr, nr))
            else:
                seen.update((arch, e[0]) for e in ents)
        if no_raw and raw:
            bad += 1
            out.append('BAD %s: %d trap(s) without an immediate number (a syscall_raw is left)' % (label, raw))
    if need_all:
        for a in sorted(archs):
            for enc, ents in sorted(want[a].items()):
                for name, used in ents:
                    if 'compiler' in used and (a, name) not in seen:
                        bad += 1
                        out.append('BAD %s: compiler entry %s (%#x) seen at no trap' % (a, name, enc))
    out.append('files=%d traps=%d raw=%d bad=%d' % (len(scans), n_traps, n_raw, bad))
    return bad


def mutate(number, src, dst):
    b = bytearray(open(src, 'rb').read())
    arch, code, base, ins, ts = scan(src)
    for i, nr, at in ts:
        if nr != number or at is None:
            continue
        new_n = number + 1000
        y = ins[at]
        if arch == 'x86_64':
            raw = bytes(code[y.off:y.off + y.size])
            old = struct.pack('<I', number)
            k = raw.rfind(old)
            if k < 0:
                raise Bad('the immediate of %r is not a 32-bit field' % y.text)
            raw = raw[:k] + struct.pack('<I', new_n) + raw[k + 4:]
        else:
            w = struct.unpack_from('<I', code, y.off)[0]
            if w & 0x7F800000 != 0x52800000 or (w >> 5) & 0xFFFF != number:   # movz w/x, #imm16
                raise Bad('the number load %r is not a movz of the number' % y.text)
            raw = struct.pack('<I', (w & ~(0xFFFF << 5)) | ((new_n & 0xFFFF) << 5))
        b[base + y.off:base + y.off + y.size] = raw
        open(dst, 'wb').write(bytes(b))
        return
    raise Bad('no immediate load of %d before a trap' % number)


def selftest():
    want = {'x86_64': {0x2000004: [('write', ['compiler'])], 0x2000005: [('open', ['pager.kr'])]},
            'arm64': {4: [('write', ['compiler'])], 5: [('open', ['pager.kr'])]}}
    n = 0

    def case(name, arch, text, numbers, raw):
        nonlocal n
        ts = traps(arch, mt.decode(arch, mt.asm(arch, text)))
        got = sorted(nr for _, nr, _ in ts if nr is not None)
        got_raw = sum(1 for _, nr, _ in ts if nr is None)
        if got != numbers or got_raw != raw:
            raise Bad('selftest %s: numbers %s raw %d, want %s raw %d' % (name, got, got_raw, numbers, raw))
        n += 1
    case('x86_imm', 'x86_64', 'mov eax, 0x2000004\nmov edi, 1\nsyscall\n', [0x2000004], 0)
    case('x86_reg', 'x86_64', 'mov rax, rbx\nsyscall\n', [], 1)
    case('x86_far', 'x86_64', 'mov eax, 0x2000004\nnop\nnop\nnop\nsyscall\n', [], 1)
    case('x86_branch', 'x86_64', 'mov eax, 0x2000004\njmp 1f\n1:\nsyscall\n', [], 1)
    case('a64_imm', 'arm64', 'mov x16, #4\nmov x0, #1\nsvc #0x80\n', [4], 0)
    case('a64_reg', 'arm64', 'mov x16, x9\nsvc #0x80\n', [], 1)
    case('a64_mach', 'arm64', 'mov x16, #-89\nsvc #0x80\n', [(-89) & MASK], 0)
    for arch, text in (('x86_64', 'mov eax, 0x2000004\nsyscall\nmov eax, 0x2000005\nsyscall\nmov rax, rbx\nsyscall\n'),
                       ('arm64', 'mov x16, #4\nsvc #0x80\nmov x16, #5\nsvc #0x80\nmov x16, x9\nsvc #0x80\n')):
        ts = traps(arch, mt.decode(arch, mt.asm(arch, text)))
        for flags, want_bad in (((False, False), 1), ((False, True), 2), ((True, False), 1)):
            out = []
            got = check([('t', arch, ts)], want, flags[0], flags[1], out)
            if got != want_bad:
                raise Bad('selftest check %s %s: bad %d, want %d: %s' % (arch, flags, got, want_bad, out))
            n += 1
        out = []
        got = check([('t', arch, [t for t in ts if t[1] != (0x2000005 if arch == 'x86_64' else 5)])],
                    want, False, False, out)
        if got != 0:
            raise Bad('selftest clean %s: %s' % (arch, out))
        n += 1
        out = []
        if check([('t', arch, [])], want, True, False, out) != 1:          # write never seen
            raise Bad('selftest all %s: %s' % (arch, out))
        n += 1
        five = 0x2000005 if arch == 'x86_64' else 5                       # open: no compiler entry
        out = []
        if check([('t', arch, ts)], want, False, False, out, {arch: {five}}) != 0:
            raise Bad('selftest trap_line %s: %s' % (arch, out))
        n += 1
    return n


def main():
    a = sys.argv[1:]
    try:
        if a == ['--selftest']:
            print('selftest ok %d' % selftest())
            return
        if len(a) == 4 and a[0] == '--mutate':
            mutate(int(a[1], 0), a[2], a[3])
            return
        table, need_all, no_raw, files = None, False, False, []
        i = 0
        while i < len(a):
            if a[i] == '--table' and i + 1 < len(a):
                table = a[i + 1]
                i += 2
            elif a[i] == '--all':
                need_all, i = True, i + 1
            elif a[i] == '--no-raw':
                no_raw, i = True, i + 1
            elif a[i].startswith('--'):
                raise Bad('unknown option %s' % a[i])
            else:
                files.append(a[i])
                i += 1
        if not table or not files:
            sys.exit(__doc__)
        out = []
        scans = []
        for f in files:
            arch, _, _, _, ts = scan(f)
            scans.append((os.path.basename(f), arch, ts))
        want, trap_ok = load_table(table)
        bad = check(scans, want, need_all, no_raw, out, trap_ok)
    except (Bad, OSError, struct.error, ValueError) as e:
        print('macho_trap_numbers: %s' % e, file=sys.stderr)
        sys.exit(2)
    print('\n'.join(out))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()

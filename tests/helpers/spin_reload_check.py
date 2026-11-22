#!/usr/bin/env python3
"""spin_reload_check.py ARCH LISTING FN[:call] ... -- rows spin_loop_plain_read_reloaded_*.

LANGUAGE.md section 12 ("Plain reads in loops", #336): a plain read in a loop
condition or body is performed on every iteration -- no optimization moves a
memory read out of a loop. This checks that on a --emit=asm listing (x86_64 or
arm64), using only the byte/word column (the listing's own mnemonics are not
trusted): for every named function it finds the backward branches (a branch
whose target is at or before itself, inside the function), and requires a
memory READ between the loop head (the lowest backward-branch target) and the
last backward branch. FN:call requires a call there instead (the spin goes
through a function that is not inlined). FN:reads=N needs no loop: the whole
function must hold exactly N memory reads (rows cse_static_read_merged_*,
which pin how many reads common-subexpression elimination leaves).

  x86_64 reads:  REX.W? 8B /r, 3B /r, 85 /r, 39 /r, 0F B6/B7 /r with a memory
                 ModRM (mod != 3) whose base is not rsp or rbp (frame slots);
                 RIP-relative counts.
  x86_64 calls:  E8 rel32.
  arm64 reads:   LDR/LDRB/LDRH/LDRSW (unsigned offset, pre/post, unscaled,
                 register offset) and LDAR*, base register not sp or x29.
  arm64 calls:   BL.

Prints one line per function; exit 0 = every function keeps its read (call),
1 = one hoisted it (named), 2 = a function or a backward branch is missing, or
the listing cannot be read (never a pass).
"""
import re
import sys

X86_LINE = re.compile(r'^\s+([0-9a-f]{8}): ((?:[0-9a-f]{2} )*[0-9a-f]{2})(?:\s|$)')
A64_LINE = re.compile(r'^\s+([0-9a-f]{8}): ([0-9a-f]{8})(?:\s|$)')
LABEL = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*):\s*$')


def functions(path, arch):
    fns, cur = {}, None
    for line in open(path, encoding='utf-8', errors='replace'):
        m = LABEL.match(line)
        if m:
            cur = m.group(1)
            fns[cur] = []
            continue
        if cur is None:
            continue
        m = (A64_LINE if arch == 'arm64' else X86_LINE).match(line)
        if m:
            addr = int(m.group(1), 16)
            if arch == 'arm64':
                fns[cur].append((addr, int(m.group(2), 16)))
            else:
                fns[cur].append((addr, bytes(int(b, 16) for b in m.group(2).split())))
    return fns


def s32(v):
    return v - (1 << 32) if v & 0x80000000 else v


def x86_classify(addr, b):
    """-> (kind, target): kind in read/call/branch/None."""
    i = 0
    rex = 0
    while i < len(b) and b[i] in (0x66, 0xF2, 0xF3):
        i += 1
    if i < len(b) and 0x40 <= b[i] <= 0x4F:
        rex = b[i]
        i += 1
    if i >= len(b):
        return None, None
    op = b[i]
    end = addr + len(b)
    if op == 0xE8:
        return 'call', None
    if op == 0xE9 and len(b) >= i + 5:
        return 'branch', end + s32(int.from_bytes(b[i + 1:i + 5], 'little'))
    if op == 0xEB and len(b) >= i + 2:
        d = b[i + 1]
        return 'branch', end + (d - 256 if d & 0x80 else d)
    if 0x70 <= op <= 0x7F and len(b) >= i + 2:
        d = b[i + 1]
        return 'branch', end + (d - 256 if d & 0x80 else d)
    modrm_at = None
    if op in (0x8B, 0x3B, 0x85, 0x39):
        modrm_at = i + 1
    elif op == 0x0F and i + 1 < len(b):
        if 0x80 <= b[i + 1] <= 0x8F and len(b) >= i + 6:
            return 'branch', end + s32(int.from_bytes(b[i + 2:i + 6], 'little'))
        if b[i + 1] in (0xB6, 0xB7):
            modrm_at = i + 2
    if modrm_at is not None and modrm_at < len(b):
        modrm = b[modrm_at]
        mod, rm = modrm >> 6, modrm & 7
        if mod == 3:
            return None, None
        if rm == 5 and mod != 0 and not (rex & 1):   # rbp-based: a frame slot
            return None, None
        if rm == 4:   # SIB
            if modrm_at + 1 >= len(b):
                return None, None
            base = (b[modrm_at + 1] & 7) | ((rex & 1) << 3)
            if base == 4:   # rsp: a frame slot, not shared memory
                return None, None
        return 'read', None
    return None, None


def a64_classify(addr, w):
    if (w & 0xFC000000) == 0x94000000:
        return 'call', None
    if (w & 0xFC000000) == 0x14000000:
        imm = w & 0x3FFFFFF
        if imm & 0x2000000:
            imm -= 1 << 26
        return 'branch', addr + 4 * imm
    if (w & 0xFF000010) == 0x54000000 or (w & 0x7E000000) == 0x34000000:
        imm = (w >> 5) & 0x7FFFF
        if imm & 0x40000:
            imm -= 1 << 19
        return 'branch', addr + 4 * imm
    rn = (w >> 5) & 31
    load = False
    if (w & 0x3FC00000) == 0x39400000:            # LDR/LDRB/LDRH unsigned offset (any size)
        load = True
    elif (w & 0x3FE00000) == 0x38400000:          # LDUR / pre / post / register offset (size any)
        load = True
    elif (w & 0x3FE00000) == 0x38600000:          # register offset
        load = True
    elif (w & 0xFFC00000) == 0xB9800000:          # LDRSW unsigned offset
        load = True
    elif (w & 0x3FFFFC00) == 0x08DFFC00:          # LDAR / LDARB / LDARH
        load = True
    if load and rn != 31 and rn != 29:   # sp / x29: frame slots
        return 'read', None
    return None, None


def main(argv):
    if len(argv) < 4 or argv[1] not in ('x86_64', 'arm64'):
        print(__doc__)
        return 2
    arch, path = argv[1], argv[2]
    try:
        fns = functions(path, arch)
    except OSError as e:
        print('spin_reload_check: %s' % e)
        return 2
    classify = a64_classify if arch == 'arm64' else x86_classify
    rc = 0
    for spec in argv[3:]:
        name, _, want = spec.partition(':')
        want = want or 'read'
        insns = fns.get(name)
        if not insns:
            print('MISSING: %s (no such function in the listing)' % name)
            rc = 2
            continue
        lo, hi = insns[0][0], insns[-1][0]
        cls = [(a, classify(a, x)) for a, x in insns]
        if want.startswith('reads='):
            n = sum(1 for a, (k, t) in cls if k == 'read')
            if n == int(want[6:]):
                print('ok: %s holds %d memory reads' % (name, n))
            else:
                print('COUNT: %s holds %d memory reads, want %s' % (name, n, want[6:]))
                rc = max(rc, 1)
            continue
        backs = [(a, t) for a, (k, t) in cls if k == 'branch' and t is not None and lo <= t <= a]
        if not backs:
            print('MISSING: %s (no backward branch: not a loop?)' % name)
            rc = 2
            continue
        head = min(t for a, t in backs)
        tail = max(a for a, t in backs)
        found = [a for a, (k, t) in cls if k == want and head <= a <= tail]
        if found:
            print('ok: %s %s at %#x inside the loop %#x..%#x' % (name, want, found[0], head, tail))
        else:
            print('HOISTED: %s has no %s inside its loop %#x..%#x' % (name, want, head, tail))
            rc = max(rc, 1)
    return rc


if __name__ == '__main__':
    sys.exit(main(sys.argv))

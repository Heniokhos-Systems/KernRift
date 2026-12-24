#!/usr/bin/env python3
"""macho_time_ns.py -- the macOS time_ns() sequence in an image's code (#618).

Darwin's gettimeofday (syscall 116, x86_64 0x2000074) is
    int gettimeofday(struct timeval *tp, struct timezone *tzp, uint64_t *mach_absolute_time)
and XNU writes the third pointer when it is non-NULL. time_ns() used to leave that argument (rdx / x2)
holding whatever the previous call left there. The fixed sequence, in every backend:
    tp-setup (rdi = rsp / x0 = sp+off) ; zero the 16-byte timeval ; tzp = 0 ; arg 3 = 0 ; nr ; trap
    [#164 fixup] ; mask = (result == 0) ? -1 : 0 ; ... ; time &= mask      (a failed call returns 0)
and tv_usec (an int32 followed by 4 padding bytes) is loaded with a 32-bit load.

Usage:
    macho_time_ns.py FILE                  one line:
        gtod=N gtod_raw=N arg3_zero=N arg3_unwritten=N tv_zeroed=N usec32=N masked=N sentinel_arg3=N
    macho_time_ns.py --mutate KIND IN OUT  OUT = IN with KIND patched in place at every gtod site
    macho_time_ns.py --selftest            synthesized-buffer cases; "selftest ok N"

FILE is one linked image or object: Mach-O, ELF64 or PE, x86_64 or arm64. Its code is decoded with
llvm-objdump (both arches, wrapped in a minimal ELF), never searched for bytes; a decode gap or a short
decode is an error (exit 2). The code region also holds literal data (string constants): a word or
byte run llvm-objdump cannot decode becomes a `.data` barrier, never an instruction: it counts as
control flow (sentinel gap) AND as a write of every register (all other fields), so data inside a
window can only turn a field red, never complete it.

gtod trap       a trap (`syscall` / `svc`) with the number load in the 3 instructions before it
                (x86 `mov eax|rax, 0x2000074`; arm64 `mov x16, #116`) AND a tp-setup within the 12 before it
                (x86 `mov rdi, rsp`; arm64 `add x0, sp, ...` or `mov x0, sp`). The window runs from the last
                tp-setup to the trap, both exclusive.
gtod_raw        the number load without a tp-setup in range (e.g. a syscall_raw); in no other field.
arg3_zero       the last write to rdx / x2 in the window is a zeroing one. No write -> 0.
arg3_unwritten  no write to rdx / x2 in the window and no branch target in it (or at the trap): arg 3
                reaches the trap as it was at the window start. 0 for the fixed sequence by design.
tv_zeroed       x86 `mov qword ptr [rdi], 0` and `mov qword ptr [rdi + 8], 0`, arm64 `stp xzr, xzr, [x0]`,
                in the window, with no write to rdi / x0 after them before the trap.
usec32          within 16 instructions after the trap, the load from [rsp + 8] / [x11, #8] / [sp, #8] has a
                32-bit destination.
masked          right after the trap (and the #164 fixup, if there is one): x86 `neg rax; sbb rdx, rdx;
                not rdx`, arm64 `cmp x0, #0; csetm x2, eq`; then within 16 instructions `and rax, rdx` /
                `and x0, x0, x2` with no write to rdx / x2 in between.
sentinel_arg3   the nearest trap before it is a Darwin write (x86 `mov eax|rax, 0x2000004`; arm64
                `mov x16, #4`), and between the two (write trap .. tp-setup) nothing writes rdx / x2, there is
                no control flow but the #164 fixup's own `jae +3`, and no branch target (that jae's excepted):
                arg 3 at the gettimeofday trap is what the write was given, on every path.

The register-write rule over-approximates (a wrong answer can only turn a field red): see writes().
Mutant kinds (--mutate), each one in place, each turning exactly one field red:
    arg3  x86 `xor edx, edx` -> 2-byte nop        arm64 `mov x2, #0` -> nop                 arg3_zero
    tv    x86 first tv store -> 7-byte nop        arm64 `stp xzr, xzr, [x0]` -> nop         tv_zeroed
    usec  x86: none (exit 2)                      arm64 `ldr w10, [..., #8]` -> `ldr x10`   usec32
    mask  x86 `not rdx` -> 3-byte nop             arm64 `csetm x2, eq` -> `csetm x2, ne`    masked
Exit 2 with a message when FILE cannot be read or decoded, or a mutant site is missing.
"""
import os
import re
import struct
import subprocess
import sys
import tempfile


class Bad(Exception):
    pass


def code_of(b):
    """(arch, code bytes, file offset of the code)"""
    u = struct.unpack_from
    if b[:4] == b'\xcf\xfa\xed\xfe':
        arch = {0x01000007: 'x86_64', 0x0100000C: 'arm64'}.get(u('<I', b, 4)[0])
        ncmds, size = u('<II', b, 16)
        start, o, seg = 32 + size, 32, None
        for i in range(ncmds):
            cmd, sz = u('<II', b, o)
            if sz < 8 or o + sz > len(b):                       # #548: a count from the file bounds nothing by itself
                raise Bad('Mach-O load command %d at %#x: cmdsize %d' % (i, o, sz))
            if cmd == 0x19:                                     # LC_SEGMENT_64
                nsects = u('<I', b, o + 64)[0] if sz >= 72 else -1
                if not 0 <= nsects <= (sz - 72) // 80:
                    raise Bad('Mach-O load command %d at %#x: nsects %d in cmdsize %d' % (i, o, nsects, sz))
                for k in range(nsects):
                    s = o + 72 + 80 * k
                    if b[s:s + 16].rstrip(b'\0') == b'__text':
                        off, n = u('<I', b, s + 48)[0], u('<Q', b, s + 40)[0]
                        return arch, b[off:off + n], off
                fo, fs = u('<QQ', b, o + 40)
                if b[o + 8:o + 24].rstrip(b'\0') == b'__TEXT':
                    seg = fo + fs
            o += sz
        if seg is None:
            raise Bad('Mach-O without __TEXT')
        return arch, b[start:seg], start                        # an executable: __TEXT after the load commands
    if b[:4] == b'\x7fELF' and b[4] == 2:
        arch = {62: 'x86_64', 183: 'arm64'}.get(u('<H', b, 18)[0])
        phoff, phsz, phnum = u('<Q', b, 32)[0], u('<H', b, 54)[0], u('<H', b, 56)[0]
        for i in range(phnum):
            p = phoff + i * phsz
            if u('<I', b, p)[0] == 1 and u('<I', b, p + 4)[0] & 1:
                off, n = u('<Q', b, p + 8)[0], u('<Q', b, p + 32)[0]
                skip = max(0, phoff + phnum * phsz - off)
                if arch == 'arm64':
                    skip = (skip + 3) & ~3
                return arch, b[off + skip:off + n], off + skip
        raise Bad('ELF without executable PT_LOAD')
    if b[:2] == b'MZ':
        pe = u('<I', b, 60)[0]
        arch = {0x8664: 'x86_64', 0xAA64: 'arm64'}.get(u('<H', b, pe + 4)[0])
        t = pe + 24 + u('<H', b, pe + 20)[0]
        for i in range(u('<H', b, pe + 6)[0]):
            s = t + 40 * i
            if b[s:s + 8].rstrip(b'\0') == b'.text':
                n, _, _, off = u('<IIII', b, s + 8)
                return arch, b[off:off + n], off
        raise Bad('PE without .text')
    raise Bad('not a Mach-O, ELF64 or PE file')


class Insn:
    __slots__ = ('off', 'size', 'mn', 'ops', 'text')

    def __init__(self, off, size, mn, ops):
        self.off, self.size, self.mn, self.ops = off, size, mn, ops
        self.text = (mn + ' ' + ', '.join(ops)).strip()


def split_ops(s):
    """operands, split at top-level commas (not inside [] or {})"""
    out, depth, cur = [], 0, ''
    for c in s:
        if c in '[{':
            depth += 1
        elif c in ']}':
            depth -= 1
        if c == ',' and depth == 0:
            out.append(cur.strip())
            cur = ''
        else:
            cur += c
    if cur.strip():
        out.append(cur.strip())
    return out


def decode(arch, code):
    """[Insn] by llvm-objdump over a minimal ELF64 relocatable holding `code`."""
    if arch == 'arm64' and len(code) % 4:
        code = code[:len(code) & ~3]
    strs = b'\0.text\0.shstrtab\0'
    off_s = 64 + len(code)
    off_h = (off_s + len(strs) + 7) & ~7
    mach = 62 if arch == 'x86_64' else 183
    elf = b'\x7fELF' + bytes([2, 1, 1, 0]) + bytes(8)
    elf += struct.pack('<HHIQQQIHHHHHH', 1, mach, 1, 0, 0, off_h, 0, 64, 0, 0, 64, 3, 2) + code + strs
    elf += bytes(off_h - len(elf)) + bytes(64)
    elf += struct.pack('<IIQQQQIIQQ', 1, 1, 6, 0, 64, len(code), 0, 0, 16, 0)
    elf += struct.pack('<IIQQQQIIQQ', 7, 3, 0, 0, off_s, len(strs), 0, 0, 1, 0)
    opts = ['--x86-asm-syntax=intel'] if arch == 'x86_64' else ['--triple=aarch64-linux-gnu']
    with tempfile.NamedTemporaryFile(suffix='.o') as f:
        f.write(elf)
        f.flush()
        r = subprocess.run(['llvm-objdump', '-d', '-z', '--no-print-imm-hex'] + opts + [f.name],
                           capture_output=True, text=True, env=dict(os.environ, LC_ALL='C'))
    if r.returncode:
        raise Bad('llvm-objdump: ' + r.stderr.strip()[:200])
    out, pos = [], 0
    for line in r.stdout.splitlines():
        m = re.match(r'^\s*([0-9a-f]+):\s+([0-9a-f]{2}(?: [0-9a-f]{2})*|[0-9a-f]{8})\s*\t(.*)$', line)
        if not m:
            continue
        a = int(m[1], 16)
        hexs = m[2].split()
        n = 4 if arch == 'arm64' else len(hexs)
        if a != pos:
            raise Bad('decode gap at %#x' % pos)
        rest = m[3]
        rest = re.split(r'\s//', ' ' + rest, maxsplit=1)[0].strip() if arch == 'arm64' else \
            re.split(r'\s#\s', rest, maxsplit=1)[0].strip()
        if not rest or '<unknown>' in m[3] or rest.startswith('.inst') or rest.startswith('(bad)'):
            out.append(Insn(a, n, '.data', []))                 # literal data in the code (strings): a barrier
            pos = a + n
            continue
        parts = rest.split(None, 1)
        mn = parts[0]
        ops = split_ops(parts[1]) if len(parts) > 1 else []
        if arch == 'x86_64':
            # llvm-objdump prints prefixes (`lock`, `rep`) as their own mnemonic word
            while mn in ('lock', 'rep', 'repe', 'repne', 'repz', 'repnz', 'data16', 'cs', 'ds') and ops:
                p2 = ops[0].split(None, 1)
                mn, ops = p2[0], ([p2[1]] if len(p2) > 1 else []) + ops[1:]
        out.append(Insn(a, n, mn, ops))
        pos = a + n
    if pos != len(code):
        raise Bad('decoded %d of %d code bytes' % (pos, len(code)))
    return out


# ---------------------------------------------------------------------------- register writes
X86_REGS = {'rdx': ('rdx', 'edx', 'dx', 'dl', 'dh'), 'rdi': ('rdi', 'edi', 'di', 'dil')}
X86_NOT_DST = ('cmp', 'test', 'push', 'bt', 'jmp', 'call', 'ret', 'nop')
X86_IMPLICIT_RDX = ('cdq', 'cqo', 'cwd', 'mul', 'div', 'idiv', 'cmpxchg8b', 'cmpxchg16b', 'rdtsc', 'rdtscp',
                    'rdpid', 'cpuid', 'xgetbv', 'rdmsr', 'syscall', 'call')
A64_NOT_DST = ('cmp', 'cmn', 'tst', 'ccmp', 'ccmn', 'svc', 'nop', 'prfm', 'hint', 'dmb', 'dsb', 'isb',
               'br', 'blr', 'ret', 'b', 'cbz', 'cbnz', 'tbz', 'tbnz', 'stp', 'stnp', 'udf', 'brk')
A64_STORE_PFX = ('str', 'stur', 'stlr', 'stllr', 'st1', 'st2', 'st3', 'st4', 'stg')
A64_PAIR2 = ('ldp', 'ldnp', 'ldpsw', 'ldxp', 'ldaxp')
A64_LSE = ('swp', 'ldadd', 'ldclr', 'ldeor', 'ldset', 'ldsmax', 'ldsmin', 'ldumax', 'ldumin')


def a64_names(r):
    n = r[1:]
    return ('x' + n, 'w' + n)


def writes(arch, ins, reg):
    """Does `ins` (maybe) write `reg` (x86 'rdx'/'rdi', arm64 'x2'/'x0')?"""
    mn, ops = ins.mn, ins.ops
    if mn == '.data':                                           # undecoded bytes: assume they write everything
        return True
    if arch == 'x86_64':
        names = X86_REGS[reg]
        if reg == 'rdx' and (mn in X86_IMPLICIT_RDX or (mn == 'imul' and len(ops) == 1)):
            return True
        if mn in ('call',):
            return True
        if mn in ('xchg', 'xadd') or mn.startswith('cmpxchg'):
            return any(o in names for o in ops)
        if ops and ops[0] in names and not (mn in X86_NOT_DST or mn.startswith('j')):
            return True
        return False
    names = a64_names(reg)
    if mn in ('bl', 'blr'):
        return True
    if mn.startswith('cas'):                                    # cas* / casp*: every register, pair members too
        regs = []
        for o in ops[:-1]:
            m = re.fullmatch(r'([xw])(\d+)', o)
            if m:
                regs.append(int(m[2]))
        if mn.startswith('casp'):
            regs += [r + 1 for r in regs]
        return int(reg[1:]) in regs
    if any(re.search(r'\[%s(,[^\]]*)?\]!' % n, o) for o in ops for n in names):
        return True
    if len(ops) >= 2 and re.fullmatch(r'#-?\d+', ops[-1]) and \
            any(re.fullmatch(r'\[%s\]' % n, o) for o in ops[:-1] for n in names):
        return True                                             # post-index writeback [x2], #imm
    if (mn in A64_PAIR2 or any(mn.startswith(p) for p in A64_LSE)) and len(ops) > 1 and ops[1] in names:
        return True
    if any(mn.startswith(p) for p in A64_LSE):                  # swp/ld<op> Rs, Rt, [Xn]: Rs is only read
        return False
    if not ops or ops[0] not in names:
        return False
    if mn in A64_NOT_DST or mn.startswith('b.') or mn.startswith('fcmp'):
        return False
    if any(mn.startswith(p) for p in A64_STORE_PFX):
        return False
    return True


def is_zeroing(arch, ins):
    if arch == 'x86_64':
        return ins.text in ('xor edx, edx', 'xor rdx, rdx', 'mov edx, 0', 'mov rdx, 0')
    return ins.text in ('mov x2, #0', 'mov x2, xzr', 'movz x2, #0', 'mov w2, #0', 'mov w2, wzr')


def is_trap(arch, ins):
    return ins.mn == 'syscall' if arch == 'x86_64' else ins.mn == 'svc'


def nr_load(arch, ins, darwin_nr):
    if arch == 'x86_64':
        full = 0x2000000 | darwin_nr
        return ins.mn == 'mov' and len(ins.ops) == 2 and ins.ops[0] in ('eax', 'rax') and \
            ins.ops[1] in (str(full), hex(full))
    return ins.mn in ('mov', 'movz') and ins.ops == ['x16', '#%d' % darwin_nr]


def tp_setup(arch, ins):
    if arch == 'x86_64':
        return ins.text == 'mov rdi, rsp'
    return (ins.mn == 'mov' and ins.ops == ['x0', 'sp']) or \
        (ins.mn == 'add' and len(ins.ops) >= 3 and ins.ops[0] == 'x0' and ins.ops[1] == 'sp')


def control(arch, ins):
    mn = ins.mn
    if mn == '.data':
        return True
    if arch == 'x86_64':
        return mn.startswith('j') or mn.startswith('loop') or mn in ('call', 'ret', 'syscall', 'int', 'int3', 'ud2')
    return mn in ('b', 'bl', 'br', 'blr', 'ret', 'cbz', 'cbnz', 'tbz', 'tbnz', 'svc', 'brk', 'udf') or \
        mn.startswith('b.')


def branch_target(arch, ins):
    if not control(arch, ins) or ins.mn in ('ret', 'br', 'blr', 'svc', 'syscall', 'brk', 'udf', 'int', 'int3', 'ud2'):
        return None
    m = re.search(r'0x([0-9a-f]+)', ' '.join(ins.ops))
    return int(m[1], 16) if m else None


def fixup_len(arch, ins, i):
    """Instructions of the #164 fixup right after the trap at i (0 when absent)."""
    if arch == 'x86_64':
        if i + 2 < len(ins) and ins[i + 1].mn == 'jae' and ins[i + 2].text == 'neg rax' and \
                branch_target(arch, ins[i + 1]) == ins[i + 2].off + ins[i + 2].size:
            return 2
        return 0
    return 1 if i + 1 < len(ins) and ins[i + 1].text == 'cneg x0, x0, hs' else 0


def analyse(arch, code):
    ins = decode(arch, code)
    R = 'rdx' if arch == 'x86_64' else 'x2'
    TV = 'rdi' if arch == 'x86_64' else 'x0'
    targets = {}
    for k, x in enumerate(ins):
        t = branch_target(arch, x)
        if t is not None:
            targets.setdefault(t, []).append(k)
    off_idx = {x.off: k for k, x in enumerate(ins)}
    # the #164 fixups' own jae targets are not joins
    fix_jae = set()
    for k, x in enumerate(ins):
        if is_trap(arch, x) and fixup_len(arch, ins, k) == 2:
            fix_jae.add(k + 1)

    def targeted(lo, hi):                                       # a branch target in ins[lo..hi] (inclusive)
        for k in range(lo, hi + 1):
            if k < len(ins) and any(src not in fix_jae for src in targets.get(ins[k].off, [])):
                return True
        return False

    traps = [k for k, x in enumerate(ins) if is_trap(arch, x)]
    r = dict(gtod=0, gtod_raw=0, arg3_zero=0, arg3_unwritten=0, tv_zeroed=0, usec32=0, masked=0, sentinel_arg3=0)
    sites = []
    for t in traps:
        if not any(nr_load(arch, ins[k], 116) for k in range(max(0, t - 3), t)):
            continue
        tp = None
        for k in range(t - 1, max(-1, t - 13), -1):
            if tp_setup(arch, ins[k]):
                tp = k
                break
        if tp is None:
            r['gtod_raw'] += 1
            continue
        r['gtod'] += 1
        W = list(range(tp + 1, t))
        wr = [k for k in W if writes(arch, ins[k], R)]
        site = dict(t=t, tp=tp, arg3=None, tv=None, usec=None, mask=None)
        if wr and is_zeroing(arch, ins[wr[-1]]):
            r['arg3_zero'] += 1
            site['arg3'] = wr[-1]
        if not wr and not targeted(tp + 1, t):
            r['arg3_unwritten'] += 1
        # tv
        if arch == 'x86_64':
            a = [k for k in W if ins[k].text == 'mov qword ptr [rdi], 0']
            b = [k for k in W if ins[k].text == 'mov qword ptr [rdi + 8], 0']
            if a and b:
                first = min(a[0], b[0])
                if not any(writes(arch, ins[k], TV) for k in W if k > first):
                    r['tv_zeroed'] += 1
                site['tv'] = a[0]
        else:
            a = [k for k in W if ins[k].text == 'stp xzr, xzr, [x0]']
            if a:
                if not any(writes(arch, ins[k], TV) for k in W if k > a[0]):
                    r['tv_zeroed'] += 1
                site['tv'] = a[0]
        # usec
        for k in range(t + 1, min(len(ins), t + 17)):
            x = ins[k]
            src = [o for o in x.ops[1:] if re.fullmatch(r'(dword ptr |qword ptr )?\[(rsp \+ 8|x11, #8|sp, #8)\]', o)]
            if x.mn in ('mov', 'ldr', 'movzx') and src:
                if (arch == 'x86_64' and re.fullmatch(r'e[a-z]{2}|r\d+d', x.ops[0])) or \
                        (arch == 'arm64' and x.ops[0].startswith('w')):
                    r['usec32'] += 1
                site['usec'] = k
                break
        # mask
        f = t + 1 + fixup_len(arch, ins, t)
        want = ['neg rax', 'sbb rdx, rdx', 'not rdx'] if arch == 'x86_64' else ['cmp x0, #0', 'csetm x2, eq']
        if [x.text for x in ins[f:f + len(want)]] == want:
            site['mask'] = f + len(want) - 1
            andt = 'and rax, rdx' if arch == 'x86_64' else 'and x0, x0, x2'
            for k in range(f + len(want), min(len(ins), f + len(want) + 16)):
                if ins[k].text == andt:
                    r['masked'] += 1
                    break
                if writes(arch, ins[k], R):
                    break
        elif arch == 'arm64' and f + 1 < len(ins) and ins[f].text == 'cmp x0, #0' and ins[f + 1].mn == 'csetm':
            site['mask'] = f + 1                                # a mutated condition: still the mutant's site
        # sentinel
        prev = [p for p in traps if p < t]
        if prev:
            p = prev[-1]
            if any(nr_load(arch, ins[k], 4) for k in range(max(0, p - 3), p)):
                g0 = p + 1 + fixup_len(arch, ins, p)
                gap = range(g0, tp)
                if not any(writes(arch, ins[k], R) or control(arch, ins[k]) for k in gap) and \
                        not targeted(p + 1, tp):
                    r['sentinel_arg3'] += 1
        sites.append(site)
    return r, ins, sites


FIELDS = ('gtod', 'gtod_raw', 'arg3_zero', 'arg3_unwritten', 'tv_zeroed', 'usec32', 'masked', 'sentinel_arg3')


def fmt(r):
    return ' '.join('%s=%d' % (k, r[k]) for k in FIELDS)


def mutate(kind, src, dst):
    b = bytearray(open(src, 'rb').read())
    arch, code, base = code_of(bytes(b))
    if arch is None:
        raise Bad('neither x86_64 nor arm64')
    _, ins, sites = analyse(arch, code)
    if not sites:
        raise Bad('no gtod site')
    for s in sites:
        if kind == 'arg3':
            k = s['arg3']
            if k is None:
                raise Bad('a gtod site without a zeroing arg-3 write')
            new = bytes.fromhex('6690') if arch == 'x86_64' else struct.pack('<I', 0xD503201F)
        elif kind == 'tv':
            k = s['tv']
            if k is None:
                raise Bad('a gtod site without the timeval zeroing')
            new = bytes.fromhex('0f1f8000000000') if arch == 'x86_64' else struct.pack('<I', 0xD503201F)
        elif kind == 'usec':
            if arch == 'x86_64':
                raise Bad('x86_64 has no same-length 64-bit form of the tv_usec load')
            k = s['usec']
            if k is None:
                raise Bad('a gtod site without the tv_usec load')
            w = struct.unpack_from('<I', code, ins[k].off)[0]
            if w & 0xFFC00000 != 0xB9400000:
                raise Bad('tv_usec load is not a 32-bit LDR (unsigned offset): %#x' % w)
            imm = (w >> 10) & 0xFFF
            new = struct.pack('<I', 0xF9400000 | ((imm // 2) << 10) | (w & 0x3FF))
        elif kind == 'mask':
            k = s['mask']
            if k is None:
                raise Bad('a gtod site without the success mask')
            if arch == 'x86_64':
                new = bytes.fromhex('0f1f00')
            else:
                w = struct.unpack_from('<I', code, ins[k].off)[0]
                new = struct.pack('<I', w & ~0xF000)            # csetm x2, eq -> csetm x2, ne
        else:
            raise Bad('unknown mutant kind %s' % kind)
        if len(new) != ins[k].size:
            raise Bad('mutant %s does not fit in place' % kind)
        b[base + ins[k].off:base + ins[k].off + len(new)] = new
    open(dst, 'wb').write(bytes(b))


# ---------------------------------------------------------------------------- selftest
def asm(arch, text):
    """assemble with llvm-mc (selftest only)"""
    triple = ['--triple=x86_64', '-x86-asm-syntax=intel'] if arch == 'x86_64' else ['--triple=aarch64', '-mattr=+lse']
    with tempfile.TemporaryDirectory() as d:
        o = os.path.join(d, 'a.o')
        r = subprocess.run(['llvm-mc'] + triple + ['-filetype=obj', '-o', o], input=text, capture_output=True, text=True)
        if r.returncode:
            raise Bad('llvm-mc: ' + r.stderr.strip()[:300])
        b = open(o, 'rb').read()
    u = struct.unpack_from
    shoff, shnum, shstrndx = u('<Q', b, 40)[0], u('<H', b, 60)[0], u('<H', b, 62)[0]
    strtab = u('<Q', b, shoff + shstrndx * 64 + 24)[0]
    for i in range(shnum):
        sh = shoff + i * 64
        name = b[strtab + u('<I', b, sh)[0]:].split(b'\0')[0]
        if name == b'.text':
            off, size = u('<QQ', b, sh + 24)
            return b[off:off + size]
    raise Bad('llvm-mc output without .text')


X86_FIX = 'jae 1f\nneg rax\n1:\n'
X86_NEW = '''sub rsp, 16
mov rdi, rsp
mov qword ptr [rdi], 0
mov qword ptr [rdi+8], 0
xor esi, esi
xor edx, edx
mov eax, 0x2000074
syscall
{fix}neg rax
sbb rdx, rdx
not rdx
mov rax, qword ptr [rsp]
imul rax, rax, 1000000000
{usec}
imul rcx, rcx, 1000
add rax, rcx
and rax, rdx
add rsp, 16
'''
X86_OLD = '''sub rsp, 16
mov rdi, rsp
xor esi, esi
mov eax, 0x2000074
syscall
{fix}mov rax, qword ptr [rsp]
imul rax, rax, 1000000000
mov ecx, dword ptr [rsp+8]
imul rcx, rcx, 1000
add rax, rcx
add rsp, 16
'''
A64_NEW_IR = '''mov x0, #200
add x0, sp, x0
stp xzr, xzr, [x0]
{pre}mov x1, #0
mov x2, #0
{ins}mov x16, #116
svc #0x80
cneg x0, x0, hs
cmp x0, #0
csetm x2, eq
mov x11, #200
add x11, sp, x11
ldr x9, [x11]
ldr w10, [x11, #8]
mov x11, #51712
movk x11, #15258, lsl #16
mul x9, x9, x11
mov x11, #1000
mul x10, x10, x11
add x0, x9, x10
and x0, x0, x2
'''
A64_OLD_IR = '''mov x0, #200
add x0, sp, x0
mov x1, #0
mov x16, #116
svc #0x80
cneg x0, x0, hs
mov x11, #200
add x11, sp, x11
ldr x9, [x11]
ldr x10, [x11, #8]
mov x11, #51712
movk x11, #15258, lsl #16
mul x9, x9, x11
mov x11, #1000
mul x10, x10, x11
add x0, x9, x10
'''
A64_OLD_LEG = '''sub sp, sp, #16
add x0, sp, #0
mov x1, #0
mov x16, #116
svc #0x80
cneg x0, x0, hs
ldr x9, [sp]
ldr x10, [sp, #8]
add sp, sp, #16
'''


def selftest():
    n = 0

    def check(name, arch, text, **want):
        nonlocal n
        r, _, _ = analyse(arch, asm(arch, text))
        for k, v in want.items():
            if r[k] != v:
                raise Bad('selftest %s: %s=%d, want %d (%s)' % (name, k, r[k], v, fmt(r)))
        n += 1

    ok = dict(gtod=1, gtod_raw=0, arg3_zero=1, arg3_unwritten=0, tv_zeroed=1, usec32=1, masked=1)
    U32, U64 = 'mov ecx, dword ptr [rsp+8]', 'mov rcx, qword ptr [rsp+8]'
    # 1, 2: the fixed x86 sequence, with and without the #164 fixup; the x86 usec32 buffer mutant
    for fx in ('', X86_FIX):
        check('x86 fixed', 'x86_64', X86_NEW.format(fix=fx, usec=U32), **ok)
        check('x86 usec mutant', 'x86_64', X86_NEW.format(fix=fx, usec=U64), usec32=0, arg3_zero=1, tv_zeroed=1, masked=1)
        # 3: pre-fix x86
        check('x86 old', 'x86_64', X86_OLD.format(fix=fx), gtod=1, arg3_zero=0, tv_zeroed=0, masked=0, usec32=1,
              arg3_unwritten=1)
    # 4: pre-fix arm64, IR and legacy shapes; fixed arm64
    check('a64 old ir', 'arm64', A64_OLD_IR, gtod=1, arg3_zero=0, tv_zeroed=0, masked=0, usec32=0, arg3_unwritten=1)
    check('a64 old legacy', 'arm64', A64_OLD_LEG, gtod=1, arg3_zero=0, tv_zeroed=0, masked=0, usec32=0, arg3_unwritten=1)
    check('a64 fixed', 'arm64', A64_NEW_IR.format(pre='', ins=''), **ok)
    # 5, 6: the window bound
    x86_early = X86_OLD.format(fix='').replace('sub rsp, 16\n', 'xor edx, edx\nsub rsp, 16\n')
    check('x86 window bound', 'x86_64', x86_early, arg3_zero=0, arg3_unwritten=1)
    check('a64 window bound', 'arm64', 'mov x2, #0\n' + A64_OLD_IR, arg3_zero=0, arg3_unwritten=1)
    # 7: no tp-setup, and one 13 instructions back
    check('no tp-setup', 'x86_64', 'xor edx, edx\nmov eax, 0x2000074\nsyscall\n', gtod=0, gtod_raw=1, arg3_zero=0)
    far = 'mov rdi, rsp\n' + 'nop\n' * 12 + 'mov eax, 0x2000074\nsyscall\n'
    check('tp-setup 13 back', 'x86_64', far, gtod=0, gtod_raw=1)
    # 8: arm64 write rule inside the window, after mov x2, #0
    for w in ('ldr w2, [x3]', 'ldp x1, x2, [x3]', 'csetm x2, ne', 'orr x2, xzr, #1', 'ldr x3, [x2], #8',
              'ldr x3, [x2, #8]!', 'bl 0', 'swp x9, x2, [x10]', 'ldadd x9, x2, [x10]', 'ldsmax x9, x2, [x10]',
              'cas x2, x9, [x10]', 'casp x0, x1, x2, x3, [x10]', 'casp x2, x3, x4, x5, [x10]',
              'stxr w2, x9, [x10]'):
        check('a64 write ' + w, 'arm64', A64_NEW_IR.format(pre='', ins=w + '\n'), arg3_zero=0)
    for w in ('str x2, [sp]', 'cmp x2, #0', 'swp x2, x9, [x10]', 'stp x1, x2, [sp]'):
        check('a64 read ' + w, 'arm64', A64_NEW_IR.format(pre='', ins=w + '\n'), arg3_zero=1)
    # 9, 11: x86 write rule after xor edx, edx
    for w in ('mov edx, 1', 'cqo', 'mul rcx', 'pop rdx', 'xchg rax, rdx', 'xchg rdx, rax',
              'xadd qword ptr [rsp], rdx', 'cmpxchg16b xmmword ptr [rsp]', 'lock xadd qword ptr [rsp], rdx',
              'call qword ptr [rax]', 'rdtsc'):
        t = X86_NEW.format(fix='', usec=U32).replace('xor edx, edx\n', 'xor edx, edx\n' + w + '\n')
        check('x86 write ' + w, 'x86_64', t, arg3_zero=0)
    for w in ('cmp rdx, 0', 'mov qword ptr [rsp], rdx', 'cmpxchg qword ptr [rsp], rcx', 'test rdx, rdx'):
        t = X86_NEW.format(fix='', usec=U32).replace('xor edx, edx\n', 'xor edx, edx\n' + w + '\n')
        check('x86 read ' + w, 'x86_64', t, arg3_zero=1)
    # 10: arg3_unwritten
    check('x86 old + mov rdx', 'x86_64', X86_OLD.format(fix='').replace('xor esi, esi\n', 'xor esi, esi\nmov rdx, rbx\n'),
          arg3_unwritten=0, arg3_zero=0)
    check('a64 old + mov x2', 'arm64', A64_OLD_IR.replace('mov x1, #0\n', 'mov x1, #0\nmov x2, x19\n'),
          arg3_unwritten=0, arg3_zero=0)
    check('x86 old + target', 'x86_64', 'jmp 2f\n' + X86_OLD.format(fix='').replace('xor esi, esi\n', '2:\nxor esi, esi\n'),
          arg3_unwritten=0)
    check('a64 old + target', 'arm64', 'b 2f\n' + A64_OLD_IR.replace('mov x1, #0\n', '2:\nmov x1, #0\n'),
          arg3_unwritten=0)
    # 13: undecodable bytes (`.data`) inside the window or before the `and`: red, never green
    X86_BAD, A64_BAD = '.byte 0x06\n', '.inst 0xffffffff\n'      # push es (invalid in 64-bit) / udf-space word
    t = X86_NEW.format(fix='', usec=U32).replace('xor edx, edx\n', 'xor edx, edx\n' + X86_BAD)
    check('x86 .data in window', 'x86_64', t, gtod=1, arg3_zero=0, arg3_unwritten=0, tv_zeroed=0, masked=1)
    t = X86_NEW.format(fix='', usec=U32).replace('not rdx\n', 'not rdx\n' + X86_BAD)
    check('x86 .data before and', 'x86_64', t, gtod=1, arg3_zero=1, tv_zeroed=1, masked=0)
    check('x86 old .data in window', 'x86_64', X86_OLD.format(fix='').replace('xor esi, esi\n', 'xor esi, esi\n' + X86_BAD),
          gtod=1, arg3_zero=0, arg3_unwritten=0)
    check('a64 .data in window', 'arm64', A64_NEW_IR.format(pre='', ins=A64_BAD), gtod=1, arg3_zero=0, arg3_unwritten=0,
          tv_zeroed=0, masked=1)
    t = A64_NEW_IR.format(pre='', ins='').replace('csetm x2, eq\n', 'csetm x2, eq\n' + A64_BAD)
    check('a64 .data before and', 'arm64', t, gtod=1, arg3_zero=1, tv_zeroed=1, masked=0)
    check('a64 old .data in window', 'arm64', A64_OLD_IR.replace('mov x1, #0\n', 'mov x1, #0\n' + A64_BAD),
          gtod=1, arg3_zero=0, arg3_unwritten=0)
    # 12: sentinel
    wr_x86 = 'mov rdi, 9999\nmov rsi, rbx\nmov rdx, rbx\nmov eax, 0x2000004\nsyscall\n'
    old_x = X86_OLD.format(fix=X86_FIX)
    check('x86 sentinel', 'x86_64', wr_x86 + X86_FIX + 'mov r12, rax\n' + old_x, sentinel_arg3=1)
    check('x86 sentinel mov rdx', 'x86_64', wr_x86 + X86_FIX + 'mov rdx, rbx\n' + old_x, sentinel_arg3=0)
    check('x86 sentinel jmp in', 'x86_64', 'jmp 3f\n' + wr_x86 + X86_FIX + '3:\nmov r12, rax\n' + old_x, sentinel_arg3=0)
    check('x86 sentinel call', 'x86_64', wr_x86 + X86_FIX + 'call qword ptr [rax]\n' + old_x, sentinel_arg3=0)
    wr_a64 = 'mov x0, #9999\nmov x1, x19\nmov x2, x19\nmov x16, #4\nsvc #0x80\ncneg x0, x0, hs\n'
    check('a64 sentinel', 'arm64', wr_a64 + 'mov x20, x0\n' + A64_OLD_IR, sentinel_arg3=1)
    check('a64 sentinel mov x2', 'arm64', wr_a64 + 'mov x2, x19\n' + A64_OLD_IR, sentinel_arg3=0)
    check('a64 sentinel b in', 'arm64', 'b 3f\n' + wr_a64 + '3:\nmov x20, x0\n' + A64_OLD_IR, sentinel_arg3=0)
    check('a64 sentinel bl', 'arm64', wr_a64 + 'bl 0\n' + A64_OLD_IR, sentinel_arg3=0)
    return n


def main():
    a = sys.argv[1:]
    try:
        if a == ['--selftest']:
            print('selftest ok %d' % selftest())
            return
        if len(a) == 4 and a[0] == '--mutate':
            mutate(a[1], a[2], a[3])
            return
        if len(a) != 1 or a[0].startswith('--'):
            sys.exit(__doc__)
        arch, code, _ = code_of(open(a[0], 'rb').read())
        if arch is None:
            raise Bad('neither x86_64 nor arm64')
        r, _, _ = analyse(arch, code)
    except (Bad, OSError, struct.error) as e:
        print('macho_time_ns: %s: %s' % (a[-1] if a else '-', e), file=sys.stderr)
        sys.exit(2)
    print(fmt(r))


if __name__ == '__main__':
    main()

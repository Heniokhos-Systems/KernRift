#!/usr/bin/env python3
"""macho_time_ns.py -- the macOS time_ns() sequence in an image's code (#618, #621).

time_ns() on macOS is monotonic (#621): mach_absolute_time ticks scaled by the timebase. Every backend
emits, around a 16-byte area A (A+0 = mabs, A+8 = struct mach_timebase_info {u32 numer; u32 denom}):
    zero A ; gettimeofday(NULL, NULL, &mabs) [#164 fixup] ; mask: call failed -> mabs = 0
    mach_timebase_info_trap(&tb) (Mach trap 89, NO fixup) ; mask: trap failed -> mabs = 0
    load mabs, numer, denom ; mask: denom == 0 -> numer = 0, denom = 1
    ns = (mabs / denom) * numer + ((mabs % denom) * numer) / denom      (unsigned; the "helper")
A failed step gives 0. mabs == 0 needs no test: the formula maps it to 0 exactly. The helper is
emitted by one function per arch (emit_x86/emit_a64_darwin_ticks_to_ns) with a register interface,
x86 rax = mabs, ecx = numer, r8d = denom -> rax; arm64 x9, w10, w11 -> x0.

Usage:
    macho_time_ns.py FILE                  one line, the FIELDS below as name=N
    macho_time_ns.py --link FIXTURE FILE   "link=N/M": N of FILE's M time_ns sites hold, at the helper's
                                           place, the exact bytes of the helper as FIXTURE emits it (the
                                           build of tests/fixtures/darwin_ticks_to_ns.*, which calls the
                                           hidden __kr_ / __mlr_darwin_ticks_to_ns builtin)
    macho_time_ns.py --mutate KIND IN OUT  OUT = IN with KIND patched at every time_ns site
    macho_time_ns.py --selftest            synthesized-buffer cases; "selftest ok N"

FILE is one linked image or object: Mach-O, ELF64 or PE, x86_64 or arm64. Its code is decoded with
llvm-objdump (both arches, wrapped in a minimal ELF), never searched for bytes; a decode gap or a short
decode is an error (exit 2). A word or byte run llvm-objdump cannot decode (literal data in the code)
becomes a `.data` barrier: it counts as control flow AND as a write of every register, so data inside
a window can only turn a field red, never complete it.

A gtod trap is a trap (`syscall` / `svc`) with `mov eax, 0x2000074` / `mov x16, #116` in the 3
instructions before it. It is a time_ns SITE when a Mach trap 89 (`mov eax, 0x1000059` /
`mov x16, #-89` in the 3 before a trap) follows within 24 instructions; else it counts in gtod_raw
(e.g. a syscall_raw) and in no other field. The window of a site is the up to 16 instructions before
its gtod trap, cut after any control flow, branch target or `.data`. The area A: x86 = rsp; arm64 =
the sp offset of the `stp xzr, xzr` base in the window, else of x2 at the trap. A register's sp
offset is followed back through `mov xN, sp`, `add xN, sp, #i`, `mov/movk xN, #i` + `add xN, sp, xN`,
`mov xN, xM`, x86 `mov r, rsp` and `lea r, [rsp + i]` (writes() decides what writes a register).

time_ns       sites.
gtod_raw      gtod traps that are not sites.
args          the last writes of rdi and rsi / x0 and x1 in the window are zeroing (tp = tzp = NULL).
arg3_slot     the last write of rdx / x2 in the window leaves it = A + 0 (&mabs).
slot_zeroed   in the window: x86 `mov qword ptr [rsp], 0` and `mov qword ptr [rsp + 8], 0`, arm64
              `stp xzr, xzr, [xB]` with xB = A.
mask_gtod     right after the gtod trap (and its #164 fixup): x86 `neg rax; sbb rax, rax; not rax;
              and qword ptr [rsp], rax`; arm64 `cmp x0, #0; csetm x9, eq`, x10 = A,
              `ldr x11, [x10]; and x11, x11, x9; str x11, [x10]`.
tb_arg        rdi / x0 = A + 8 at the Mach trap.
nofix89       no #164 fixup after the Mach trap (x86 `jae +3; neg rax`, arm64 `cneg x0, x0, hs`).
mask_trap     the mask_gtod shape again, after the Mach trap (and a fixup, if there is one).
tb_loads      x86 `mov rax, qword ptr [rsp]; mov ecx, dword ptr [rsp + 8]; mov r8d, dword ptr [rsp + 12]`;
              arm64 `ldr x9, [xB]; ldr w11, [xB, #12]; ldr w10, [xB, #8]`, xB = A: mabs 64-bit,
              numer (A+8) and denom (A+12) 32-bit. The first load is found by its mnemonic and
              destination; the rest are positional from it.
mask_denom    after the loads: x86 `cmp r8d, 1; sbb edx, edx; sub r8d, edx; not edx; and ecx, edx`;
              arm64 `cmp w11, #0; csel w10, wzr, w10, eq; csinc w11, w11, wzr, ne`.
unsigned      the helper (after mask_denom) divides with `div r8` twice / `udiv` twice, never idiv/sdiv.
remainder     the helper's remainder term: x86 `mov rax, rdx; mul rcx; <div> r8` ... `add rax, r9`;
              arm64 `msub x13, x12, x11, x9; mul x13, x13, x10; <div> x13, x13, x11` ... `add x0, x12, x13`.
sentinel_arg3 the nearest trap before a site is a Darwin write (`mov eax, 0x2000004` / `mov x16, #4`),
              and between it (and its #164 fixup) and the site's own arg-3 write nothing writes rdx / x2,
              there is no control flow and no branch target: arg 3 reaches the time_ns sequence as the
              write was given it (gtod.kr / gtod.mlr put a sentinel address there).

Mutant kinds (--mutate), each in place, each turning exactly one field red (tail: only --link):
    arg12  x86 `xor esi, esi` -> `xor esi, ebx`           arm64 `mov x1, #0` -> `mov x1, #1`     args
    arg3   x86 `mov rdx, rsp` -> `mov rdx, rbx`           arm64 `mov x2, x0` -> `mov x2, x3`     arg3_slot
    slot   x86 first slot store -> 8-byte nop             arm64 the stp -> nop                   slot_zeroed
    maskg  the `and` of mask_gtod -> nop of its size                                             mask_gtod
    tbarg  x86 `lea rdi, [rsp + 8]` -> `[rsp + 0]`        arm64 the tb offset's movz imm += 8    tb_arg
    fix89  a #164 fixup inserted after the Mach trap; the code between it and the helper's end moves
           down, over the instruction(s) right after the helper (nops fill the rest)             nofix89
    maskt  the `and` of mask_trap -> nop                                                         mask_trap
    offs   the numer and denom load offsets swapped (8 <-> 12)                                   tb_loads
    maskd  x86 `and ecx, edx` -> 2-byte nop               arm64 the csel -> nop                  mask_denom
    idiv   both divides -> idiv r8 / sdiv                                                        unsigned
    rem    x86 `mov rax, rdx` -> `and eax, 0`             arm64 the msub -> `mov x13, #0`        remainder
    tail   x86 `imul r9, rcx` -> `imul r9, rdx`           arm64 `mul x12, x12, x10` -> `, x9`    (--link)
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
X86_REGS = {'rdx': ('rdx', 'edx', 'dx', 'dl', 'dh'), 'rdi': ('rdi', 'edi', 'di', 'dil'),
            'rsi': ('rsi', 'esi', 'si', 'sil')}
X86_NOT_DST = ('cmp', 'test', 'push', 'bt', 'jmp', 'call', 'ret', 'nop')
X86_IMPLICIT_RDX = ('cdq', 'cqo', 'cwd', 'mul', 'div', 'idiv', 'cmpxchg8b', 'cmpxchg16b', 'rdtsc', 'rdtscp',
                    'rdpid', 'cpuid', 'xgetbv', 'rdmsr', 'syscall', 'call')
X86_IMPLICIT_RDI_RSI = ('movsb', 'movsw', 'movsd', 'movsq', 'stosb', 'stosw', 'stosd', 'stosq', 'cmpsb', 'cmpsq',
                        'scasb', 'scasq', 'lodsb', 'lodsq', 'syscall', 'call')
A64_NOT_DST = ('cmp', 'cmn', 'tst', 'ccmp', 'ccmn', 'svc', 'nop', 'prfm', 'hint', 'dmb', 'dsb', 'isb',
               'br', 'blr', 'ret', 'b', 'cbz', 'cbnz', 'tbz', 'tbnz', 'stp', 'stnp', 'udf', 'brk')
A64_STORE_PFX = ('str', 'stur', 'stlr', 'stllr', 'st1', 'st2', 'st3', 'st4', 'stg')
A64_PAIR2 = ('ldp', 'ldnp', 'ldpsw', 'ldxp', 'ldaxp')
A64_LSE = ('swp', 'ldadd', 'ldclr', 'ldeor', 'ldset', 'ldsmax', 'ldsmin', 'ldumax', 'ldumin')


def a64_names(r):
    n = r[1:]
    return ('x' + n, 'w' + n)


def writes(arch, ins, reg):
    """Does `ins` (maybe) write `reg` (x86 'rdx'/'rdi'/'rsi', arm64 'xN')? Over-approximates."""
    mn, ops = ins.mn, ins.ops
    if mn == '.data':                                           # undecoded bytes: assume they write everything
        return True
    if arch == 'x86_64':
        names = X86_REGS[reg]
        if reg == 'rdx' and (mn in X86_IMPLICIT_RDX or (mn == 'imul' and len(ops) == 1)):
            return True
        if reg in ('rdi', 'rsi') and mn in X86_IMPLICIT_RDI_RSI:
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


ZEROING = {
    'x86_64': {'rdi': ('xor edi, edi', 'xor rdi, rdi', 'mov edi, 0', 'mov rdi, 0'),
               'rsi': ('xor esi, esi', 'xor rsi, rsi', 'mov esi, 0', 'mov rsi, 0')},
    'arm64': {r: ('mov %s, #0' % r, 'mov %s, xzr' % r, 'mov w%s, #0' % r[1:], 'mov w%s, wzr' % r[1:])
              for r in ('x0', 'x1')},
}


def is_trap(arch, ins):
    return ins.mn == 'syscall' if arch == 'x86_64' else ins.mn == 'svc'


def nr_load(arch, ins, nr):
    """x86 `mov eax|rax, nr`; arm64 `mov x16, #nr` (nr = the full x86 number / the signed arm64 one)"""
    if arch == 'x86_64':
        return ins.mn == 'mov' and len(ins.ops) == 2 and ins.ops[0] in ('eax', 'rax') and \
            ins.ops[1] in (str(nr), hex(nr))
    return ins.mn in ('mov', 'movz', 'movn') and ins.ops == ['x16', '#%d' % nr]


NR = {'x86_64': {'gtod': 0x2000074, 'tb': 0x1000059, 'write': 0x2000004},
      'arm64': {'gtod': 116, 'tb': -89, 'write': 4}}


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


M64 = (1 << 64) - 1


def imm(s):
    m = re.fullmatch(r'#(-?\d+)', s)
    return int(m[1]) if m else None


def sp_val(arch, ins, k, reg, lo, depth=0):
    """What reg holds right before ins[k], from its last write in ins[lo:k]: ('sp', off) for sp + off,
    ('c', v) for a constant, None for anything else (or no write in range)."""
    if depth > 8:
        return None
    for j in range(k - 1, lo - 1, -1):
        x = ins[j]
        if not writes(arch, x, reg):
            continue
        o = x.ops
        if arch == 'x86_64':
            if x.mn == 'mov' and o == [reg, 'rsp']:
                return ('sp', 0)
            if x.mn == 'lea' and len(o) == 2 and o[0] == reg:
                m = re.fullmatch(r'\[rsp(?: \+ (\d+))?\]', o[1])
                if m:
                    return ('sp', int(m[1] or 0))
            return None
        if x.mn == 'mov' and o == [reg, 'sp']:
            return ('sp', 0)
        if x.mn == 'add' and len(o) >= 3 and o[0] == reg and o[1] == 'sp':
            if imm(o[2]) is not None and len(o) == 3:
                return ('sp', imm(o[2]))
            if re.fullmatch(r'x\d+', o[2]) and (len(o) == 3 or o[3] in ('uxtx', 'uxtx #0', 'lsl #0')):
                v = sp_val(arch, ins, j, o[2], lo, depth + 1)
                return ('sp', v[1]) if v and v[0] == 'c' else None
            return None
        if x.mn == 'mov' and len(o) == 2 and o[0] == reg:
            if imm(o[1]) is not None:
                return ('c', imm(o[1]) & M64)
            if re.fullmatch(r'x\d+', o[1]):
                return sp_val(arch, ins, j, o[1], lo, depth + 1)
            return None
        if x.mn == 'movk' and len(o) >= 2 and o[0] == reg and imm(o[1]) is not None:
            sh = 0
            if len(o) == 3:
                m = re.fullmatch(r'lsl #(\d+)', o[2])
                if not m:
                    return None
                sh = int(m[1])
            v = sp_val(arch, ins, j, reg, lo, depth + 1)
            if not v or v[0] != 'c':
                return None
            return ('c', (v[1] & ~(0xFFFF << sh) & M64) | (imm(o[1]) << sh))
        return None
    return None


MASK_X86 = ['neg rax', 'sbb rax, rax', 'not rax', 'and qword ptr [rsp], rax']
LOADS_X86 = ['mov rax, qword ptr [rsp]', 'mov ecx, dword ptr [rsp + 8]', 'mov r8d, dword ptr [rsp + 12]']
DMASK = {'x86_64': ['cmp r8d, 1', 'sbb edx, edx', 'sub r8d, edx', 'not edx', 'and ecx, edx'],
         'arm64': ['cmp w11, #0', 'csel w10, wzr, w10, eq', 'csinc w11, w11, wzr, ne']}
HELPER = {'x86_64': ['xor edx, edx', 'div r8', 'mov r9, rax', 'mov rax, rdx', 'mul rcx', 'div r8',
                     'imul r9, rcx', 'add rax, r9'],
          'arm64': ['udiv x12, x9, x11', 'msub x13, x12, x11, x9', 'mul x13, x13, x10', 'udiv x13, x13, x11',
                    'mul x12, x12, x10', 'add x0, x12, x13']}

FIELDS = ('time_ns', 'gtod_raw', 'args', 'arg3_slot', 'slot_zeroed', 'mask_gtod', 'tb_arg', 'nofix89',
          'mask_trap', 'tb_loads', 'mask_denom', 'unsigned', 'remainder', 'sentinel_arg3')


class _None:
    off, size, mn, ops, text = 0, 0, '', [], ''


def analyse(arch, code):
    ins = decode(arch, code)
    at = lambda k: ins[k] if 0 <= k < len(ins) else _None   # noqa: E731
    R = 'rdx' if arch == 'x86_64' else 'x2'
    A1, A2 = ('rdi', 'rsi') if arch == 'x86_64' else ('x0', 'x1')
    targets = {}
    for k, x in enumerate(ins):
        t = branch_target(arch, x)
        if t is not None:
            targets.setdefault(t, []).append(k)
    fix_jae = set()                                             # the #164 fixups' own jae targets are not joins
    for k, x in enumerate(ins):
        if is_trap(arch, x) and fixup_len(arch, ins, k) == 2:
            fix_jae.add(k + 1)

    def is_target(k):
        return any(src not in fix_jae for src in targets.get(at(k).off, [])) if 0 <= k < len(ins) else False

    def targeted(lo, hi):                                       # a branch target in ins[lo..hi] (inclusive)
        return any(is_target(k) for k in range(lo, hi + 1))

    def window(t):                                              # first index of t's window
        for k in range(t - 1, max(-1, t - 17), -1):
            if control(arch, ins[k]) and not (k in fix_jae):
                return k + 1
            if is_target(k):
                return k
        return max(0, t - 16)

    def last_write(reg, lo, t):
        for k in range(t - 1, lo - 1, -1):
            if writes(arch, ins[k], reg):
                return k
        return None

    def mask_at(f, K):
        """(ok, index of the `and`) for the mask shape starting at f"""
        if arch == 'x86_64':
            texts = [at(f + i).text for i in range(4)]
            if texts[:3] == MASK_X86[:3]:
                return texts[3] == MASK_X86[3], f + 3
            return False, None
        if at(f).text != 'cmp x0, #0' or at(f + 1).text != 'csetm x9, eq':
            return False, None
        for j in range(f + 2, f + 8):
            if at(j).text == 'ldr x11, [x10]':
                ok = K is not None and sp_val(arch, ins, j, 'x10', f + 2) == ('sp', K) and \
                    at(j + 1).text == 'and x11, x11, x9' and at(j + 2).text == 'str x11, [x10]'
                return ok, j + 1
        return False, None

    traps = [k for k, x in enumerate(ins) if is_trap(arch, x)]
    r = {f: 0 for f in FIELDS}
    sites = []
    for t in traps:
        if not any(nr_load(arch, ins[k], NR[arch]['gtod']) for k in range(max(0, t - 3), t)):
            continue
        u = None
        for k in range(t + 1, min(len(ins), t + 25)):
            if is_trap(arch, ins[k]):
                if any(nr_load(arch, ins[j], NR[arch]['tb']) for j in range(max(0, k - 3), k)):
                    u = k
                break                                           # the next trap must be the Mach trap
        if u is None:
            r['gtod_raw'] += 1
            continue
        r['time_ns'] += 1
        site = dict(t=t, u=u)
        lo = window(t)
        # args
        ok = True
        for reg in (A1, A2):
            w = last_write(reg, lo, t)
            site['w_' + reg] = w
            if w is None or ins[w].text not in ZEROING[arch][reg]:
                ok = False
        r['args'] += ok
        # the area and the slot
        if arch == 'x86_64':
            K = 0
            a = [k for k in range(lo, t) if ins[k].text == 'mov qword ptr [rsp], 0']
            b = [k for k in range(lo, t) if ins[k].text == 'mov qword ptr [rsp + 8], 0']
            r['slot_zeroed'] += bool(a and b)
            site['slot'] = a[0] if a else None
        else:
            K = None
            st = [k for k in range(lo, t) if ins[k].mn == 'stp' and ins[k].ops[:2] == ['xzr', 'xzr'] and
                  re.fullmatch(r'\[x\d+\]', ins[k].ops[2])]
            if st:
                v = sp_val(arch, ins, st[-1], ins[st[-1]].ops[2][1:-1], lo)
                if v and v[0] == 'sp':
                    K = v[1]
            if K is None:
                v = sp_val(arch, ins, t, 'x2', lo)
                K = v[1] if v and v[0] == 'sp' else None
            r['slot_zeroed'] += bool(st) and K is not None and \
                sp_val(arch, ins, st[-1], ins[st[-1]].ops[2][1:-1], lo) == ('sp', K)
            site['slot'] = st[-1] if st else None
        # arg 3
        w3 = last_write(R, lo, t)
        site['arg3'] = w3
        r['arg3_slot'] += w3 is not None and K is not None and sp_val(arch, ins, t, R, lo) == ('sp', K)
        # mask after gettimeofday
        ok, site['maskg'] = mask_at(t + 1 + fixup_len(arch, ins, t), K)
        r['mask_gtod'] += ok
        # the Mach trap
        ulo = window(u)
        TA = 'rdi' if arch == 'x86_64' else 'x0'
        r['tb_arg'] += K is not None and sp_val(arch, ins, u, TA, ulo) == ('sp', K + 8)
        site['tbarg'] = last_write(TA, ulo, u)
        fx = fixup_len(arch, ins, u)
        r['nofix89'] += fx == 0
        ok, site['maskt'] = mask_at(u + 1 + fx, K)
        r['mask_trap'] += ok
        # loads, denominator mask, helper
        L = None
        for k in range(u + 1, min(len(ins), u + 31)):
            x = ins[k]
            if (arch == 'x86_64' and x.text == LOADS_X86[0]) or \
                    (arch == 'arm64' and x.mn == 'ldr' and x.ops[:1] == ['x9'] and len(x.ops) == 2 and
                     re.fullmatch(r'\[x\d+\]', x.ops[1])):
                L = k
                break
        site['L'] = L
        if L is not None:
            if arch == 'x86_64':
                r['tb_loads'] += [at(L + i).text for i in range(3)] == LOADS_X86
            else:
                B = ins[L].ops[1][1:-1]
                r['tb_loads'] += K is not None and sp_val(arch, ins, L, B, u + 1) == ('sp', K) and \
                    at(L + 1).text == 'ldr w11, [%s, #12]' % B and at(L + 2).text == 'ldr w10, [%s, #8]' % B
            D = L + 3
            r['mask_denom'] += [at(D + i).text for i in range(len(DMASK[arch]))] == DMASK[arch]
            H = D + len(DMASK[arch])
            site['H'] = H
            h = [at(H + i) for i in range(len(HELPER[arch]))]
            if arch == 'x86_64':
                r['unsigned'] += h[1].text == 'div r8' and h[5].text == 'div r8'
                r['remainder'] += h[3].text == 'mov rax, rdx' and h[4].text == 'mul rcx' and \
                    h[5].mn in ('div', 'idiv') and h[5].ops == ['r8'] and h[7].text == 'add rax, r9'
            else:
                r['unsigned'] += h[0].text == 'udiv x12, x9, x11' and h[3].text == 'udiv x13, x13, x11'
                r['remainder'] += h[1].text == 'msub x13, x12, x11, x9' and h[2].text == 'mul x13, x13, x10' and \
                    h[3].mn in ('udiv', 'sdiv') and h[3].ops == ['x13', 'x13', 'x11'] and \
                    h[5].text == 'add x0, x12, x13'
        else:
            site['H'] = None
        # sentinel
        prev = [p for p in traps if p < t]
        if prev:
            p = prev[-1]
            if any(nr_load(arch, ins[k], NR[arch]['write']) for k in range(max(0, p - 3), p)):
                s = w3 if w3 is not None else t
                gap = range(p + 1 + fixup_len(arch, ins, p), s)
                if not any(writes(arch, ins[k], R) or control(arch, ins[k]) for k in gap) and \
                        not targeted(p + 1, s):
                    r['sentinel_arg3'] += 1
        sites.append(site)
    return r, ins, sites


def fmt(r):
    return ' '.join('%s=%d' % (k, r[k]) for k in FIELDS)


def helper_bytes(arch, code, ins, k):
    n = len(HELPER[arch])
    if k is None or k + n > len(ins):
        return None
    return code[ins[k].off:ins[k + n - 1].off + ins[k + n - 1].size]


def link_code(arch, fcode, code):
    """(N, M): N of code's M time_ns sites carry the helper bytes found in fcode"""
    fins = decode(arch, fcode)
    n = len(HELPER[arch])
    spans = {helper_bytes(arch, fcode, fins, k) for k in range(len(fins) - n + 1)
             if [fins[k + i].text for i in range(n)] == HELPER[arch]}
    if len(spans) != 1:
        raise Bad('the fixture holds %d distinct helper byte strings, want exactly 1' % len(spans))
    ref = spans.pop()
    _, ins, sites = analyse(arch, code)
    return sum(helper_bytes(arch, code, ins, s['H']) == ref for s in sites), len(sites)


# ---------------------------------------------------------------------------- mutants
A64_NOP = struct.pack('<I', 0xD503201F)


def mutate_code(kind, arch, code):
    b = bytearray(code)
    r, ins, sites = analyse(arch, code)
    if not sites:
        raise Bad('no time_ns site')

    def word(k):
        return struct.unpack_from('<I', code, ins[k].off)[0]

    def need(k, what):
        if k is None:
            raise Bad('a time_ns site without %s' % what)
        return k

    patches = []                                                # (index, new bytes), same size
    for s in sites:
        L, H = s['L'], s['H']
        X = arch == 'x86_64'
        if kind == 'arg12':
            k = need(s['w_' + ('rsi' if X else 'x1')], 'the arg-2 write')
            patches.append((k, bytes.fromhex('31de') if X else struct.pack('<I', 0xD2800021)))
        elif kind == 'arg3':
            k = need(s['arg3'], 'the arg-3 write')
            patches.append((k, bytes.fromhex('4889da') if X else struct.pack('<I', 0xAA0303E2)))
        elif kind == 'slot':
            k = need(s['slot'], 'the slot zeroing')
            patches.append((k, bytes.fromhex('0f1f840000000000') if X else A64_NOP))
        elif kind in ('maskg', 'maskt'):
            k = need(s[kind], 'the mask')
            patches.append((k, bytes.fromhex('0f1f4000') if X else A64_NOP))
        elif kind == 'tbarg':
            k = need(s['tbarg'], 'the tb address')
            if X:
                if ins[k].text != 'lea rdi, [rsp + 8]':
                    raise Bad('tb address is not `lea rdi, [rsp + 8]`: %s' % ins[k].text)
                patches.append((k, bytes.fromhex('488d7c2400')))
            else:                                               # the movz that starts x0's offset
                j = k - 1
                while j >= 0 and not (ins[j].mn == 'mov' and ins[j].ops[:1] == ['x0'] and imm(ins[j].ops[1]) is not None):
                    j -= 1
                if j < 0 or word(j) & 0xFFE0001F != 0xD2800000:
                    raise Bad('tb offset is not a movz x0')
                w = word(j)
                patches.append((j, struct.pack('<I', w + (8 << 5))))
        elif kind == 'offs':
            need(L, 'the timebase loads')
            if X:
                patches += [(L + 1, bytes.fromhex('8b4c240c')), (L + 2, bytes.fromhex('448b442408'))]
            else:
                for k, im in ((L + 1, 2), (L + 2, 3)):
                    patches.append((k, struct.pack('<I', (word(k) & ~(0xFFF << 10)) | (im << 10))))
        elif kind == 'maskd':
            need(L, 'the timebase loads')
            patches.append((L + 7, bytes.fromhex('6690')) if X else (L + 4, A64_NOP))
        elif kind == 'idiv':
            need(H, 'the helper')
            for k in ((H + 1, H + 5) if X else (H, H + 3)):
                patches.append((k, bytes.fromhex('49f7f8') if X else struct.pack('<I', word(k) | 0x400)))
        elif kind == 'rem':
            need(H, 'the helper')
            patches.append((H + 3, bytes.fromhex('83e000')) if X else (H + 1, struct.pack('<I', 0xD280000D)))
        elif kind == 'tail':
            need(H, 'the helper')
            patches.append((H + 6, bytes.fromhex('4c0fafca')) if X else (H + 4, struct.pack('<I', 0x9B097D8C)))
        elif kind == 'fix89':
            need(H, 'the helper')
            u, n = s['u'], len(HELPER[arch])
            fix = bytes.fromhex('7303' '48f7d8') if X else struct.pack('<I', 0xDA803400)
            start = ins[u].off + ins[u].size
            end = ins[H + n - 1].off + ins[H + n - 1].size
            k, gone = H + n, 0
            while gone < len(fix):
                if k >= len(ins):
                    raise Bad('fix89: no room after the helper')
                gone += ins[k].size
                k += 1
            pad = gone - len(fix)
            b[start:end + gone] = fix + code[start:end] + (b'\x90' * pad if X else A64_NOP * (pad // 4))
        else:
            raise Bad('unknown mutant kind %s' % kind)
    for k, new in patches:
        if len(new) != ins[k].size:
            raise Bad('mutant %s does not fit in place' % kind)
        b[ins[k].off:ins[k].off + len(new)] = new
    return bytes(b)


def mutate(kind, src, dst):
    b = bytearray(open(src, 'rb').read())
    arch, code, base = code_of(bytes(b))
    if arch is None:
        raise Bad('neither x86_64 nor arm64')
    new = mutate_code(kind, arch, code)
    b[base:base + len(code)] = new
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
X86_SEQ = '''sub rsp, 16
mov rdx, rsp
mov qword ptr [rsp], 0
mov qword ptr [rsp+8], 0
xor edi, edi
xor esi, esi
mov eax, 0x2000074
syscall
{fix}neg rax
sbb rax, rax
not rax
and qword ptr [rsp], rax
lea rdi, [rsp+8]
mov eax, 0x1000059
syscall
neg rax
sbb rax, rax
not rax
and qword ptr [rsp], rax
mov rax, qword ptr [rsp]
mov ecx, dword ptr [rsp+8]
mov r8d, dword ptr [rsp+12]
cmp r8d, 1
sbb edx, edx
sub r8d, edx
not edx
and ecx, edx
xor edx, edx
div r8
mov r9, rax
mov rax, rdx
mul rcx
div r8
imul r9, rcx
add rax, r9
add rsp, 16
mov rbx, rax
'''


def a64_area(r, off):
    s = 'movz x%d, #%d\n' % (r, off & 0xFFFF)
    if off >> 16:
        s += 'movk x%d, #%d, lsl #16\n' % (r, off >> 16)
    return s + 'add x%d, sp, x%d\n' % (r, r)


def a64_seq(off, fix='cneg x0, x0, hs\n', off10=None, pre=''):
    o10 = off if off10 is None else off10
    return pre + a64_area(0, off) + '''stp xzr, xzr, [x0]
mov x2, x0
mov x0, #0
mov x1, #0
mov x16, #116
svc #0x80
''' + fix + 'cmp x0, #0\ncsetm x9, eq\n' + a64_area(10, o10) + '''ldr x11, [x10]
and x11, x11, x9
str x11, [x10]
''' + a64_area(0, off + 8) + 'mov x16, #-89\nsvc #0x80\ncmp x0, #0\ncsetm x9, eq\n' + a64_area(10, off) + '''ldr x11, [x10]
and x11, x11, x9
str x11, [x10]
ldr x9, [x10]
ldr w11, [x10, #12]
ldr w10, [x10, #8]
cmp w11, #0
csel w10, wzr, w10, eq
csinc w11, w11, wzr, ne
udiv x12, x9, x11
msub x13, x12, x11, x9
mul x13, x13, x10
udiv x13, x13, x11
mul x12, x12, x10
add x0, x12, x13
mov x19, x0
mov x20, x0
'''


# the #618 sequences (gettimeofday only) and the ones before them: no Mach trap -> gtod_raw
X86_618 = '''sub rsp, 16
mov rdi, rsp
mov qword ptr [rdi], 0
mov qword ptr [rdi+8], 0
xor esi, esi
xor edx, edx
mov eax, 0x2000074
syscall
jae 1f
neg rax
1:
neg rax
sbb rdx, rdx
not rdx
mov rax, qword ptr [rsp]
imul rax, rax, 1000000000
mov ecx, dword ptr [rsp+8]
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
mov rax, qword ptr [rsp]
add rsp, 16
'''
A64_618 = '''mov x0, #200
add x0, sp, x0
stp xzr, xzr, [x0]
mov x1, #0
mov x2, #0
mov x16, #116
svc #0x80
cneg x0, x0, hs
cmp x0, #0
csetm x2, eq
ldr x9, [sp, #200]
and x0, x0, x2
'''
A64_OLD = '''sub sp, sp, #16
add x0, sp, #0
mov x1, #0
mov x16, #116
svc #0x80
cneg x0, x0, hs
ldr x9, [sp]
ldr x10, [sp, #8]
add sp, sp, #16
'''
GOOD = dict((f, 1) for f in FIELDS if f not in ('gtod_raw', 'sentinel_arg3'))
MUT_FIELD = dict(arg12='args', arg3='arg3_slot', slot='slot_zeroed', maskg='mask_gtod', tbarg='tb_arg',
                 fix89='nofix89', maskt='mask_trap', offs='tb_loads', maskd='mask_denom', idiv='unsigned',
                 rem='remainder', tail=None)
X86_HELPER_FIXTURE = 'mov rax, rbx\nmov r8, r12\nmov ecx, r8d\nshr r8, 32\n' + '\n'.join(HELPER['x86_64']) + '\nmov rbx, rax\n'
A64_HELPER_FIXTURE = 'mov x9, x19\nmov x11, x20\nmov w10, w11\nlsr x11, x11, #32\n' + '\n'.join(HELPER['arm64']) + '\nmov x19, x0\n'


def selftest():
    n = 0

    def check(name, arch, code, **want):
        nonlocal n
        if isinstance(code, str):
            code = asm(arch, code)
        r, _, _ = analyse(arch, code)
        for k, v in want.items():
            if r[k] != v:
                raise Bad('selftest %s: %s=%d, want %d (%s)' % (name, k, r[k], v, fmt(r)))
        n += 1
        return code

    goods = [('x86 kr', 'x86_64', X86_SEQ.format(fix=X86_FIX)), ('x86 no fixup', 'x86_64', X86_SEQ.format(fix='')),
             ('a64 ir', 'arm64', a64_seq(200)), ('a64 legacy', 'arm64', 'sub sp, sp, #16\n' + a64_seq(0)),
             ('a64 movk offset', 'arm64', a64_seq(0x12340)), ('a64 no fixup', 'arm64', a64_seq(200, fix=''))]
    # 1-6: the sequence, KR (#164 fixup after gettimeofday) and ML (none yet, #622), both arches
    built = {}
    for name, arch, text in goods:
        built[name] = (arch, check(name, arch, text, gtod_raw=0, sentinel_arg3=0, **GOOD))
    # 7-10: the older sequences have no Mach trap: gtod_raw, no other field
    zero = dict((f, 0) for f in FIELDS if f != 'gtod_raw')
    check('x86 #618', 'x86_64', X86_618, gtod_raw=1, **zero)
    check('x86 pre-#618', 'x86_64', X86_OLD, gtod_raw=1, **zero)
    check('a64 #618', 'arm64', A64_618, gtod_raw=1, **zero)
    check('a64 pre-#618', 'arm64', A64_OLD, gtod_raw=1, **zero)
    # 11-34: every mutant on every good buffer of each arch's first two shapes turns exactly its field red
    for name in ('x86 kr', 'x86 no fixup', 'a64 ir', 'a64 legacy'):
        arch, code = built[name]
        for kind, field in MUT_FIELD.items():
            m = mutate_code(kind, arch, code)
            want = dict(GOOD, gtod_raw=0)
            if field:
                want[field] = 0
            check('%s mutant %s' % (name, kind), arch, m, **want)
    # link: the fixture's helper bytes sit at every site; the tail mutant breaks only that
    for name, fx in (('x86 kr', X86_HELPER_FIXTURE), ('a64 ir', A64_HELPER_FIXTURE)):
        arch, code = built[name]
        fcode = asm(arch, fx)
        got = (link_code(arch, fcode, code), link_code(arch, fcode, mutate_code('tail', arch, code)),
               link_code(arch, fcode, mutate_code('idiv', arch, code)))
        if got != ((1, 1), (0, 1), (0, 1)):
            raise Bad('selftest link %s: %s' % (name, got))
        n += 1
        try:
            link_code(arch, asm(arch, 'nop\n' if arch == 'x86_64' else 'nop\n'), code)
            raise Bad('selftest link %s: a fixture without the helper was accepted' % name)
        except Bad as e:
            if 'distinct helper' not in str(e):
                raise
        n += 1
    # writes of rdx / x2 after the arg-3 write: arg3_slot red; reads: green
    for w in ('mov edx, 1', 'cqo', 'pop rdx', 'xchg rax, rdx', 'xchg rdx, rax', 'xadd qword ptr [rsp+32], rdx',
              'cmpxchg16b xmmword ptr [rsp+32]', 'rdtsc', 'lock xadd qword ptr [rsp+32], rdx'):
        t = X86_SEQ.format(fix=X86_FIX).replace('mov rdx, rsp\n', 'mov rdx, rsp\n' + w + '\n')
        check('x86 write ' + w, 'x86_64', t, arg3_slot=0, args=1, slot_zeroed=1)
    for w in ('cmp rdx, 0', 'mov qword ptr [rsp+32], rdx', 'test rdx, rdx'):
        t = X86_SEQ.format(fix=X86_FIX).replace('mov rdx, rsp\n', 'mov rdx, rsp\n' + w + '\n')
        check('x86 read ' + w, 'x86_64', t, arg3_slot=1)
    for w in ('ldr w2, [x3]', 'ldp x1, x2, [x3]', 'csetm x2, ne', 'ldr x3, [x2], #8', 'ldr x3, [x2, #8]!',
              'swp x9, x2, [x10]', 'cas x2, x9, [x10]', 'stxr w2, x9, [x10]'):
        check('a64 write ' + w, 'arm64', a64_seq(200).replace('mov x2, x0\n', 'mov x2, x0\n' + w + '\n'),
              arg3_slot=0, slot_zeroed=1)
    for w in ('str x2, [sp, #400]', 'cmp x2, #0', 'swp x2, x9, [x10]'):
        check('a64 read ' + w, 'arm64', a64_seq(200).replace('mov x2, x0\n', 'mov x2, x0\n' + w + '\n'), arg3_slot=1)
    # rdi / rsi / x0 / x1 rewritten after their zeroing: args red
    for arch, text, a, w in (('x86_64', X86_SEQ.format(fix=''), 'xor esi, esi\n', 'mov rdi, rbx'),
                             ('x86_64', X86_SEQ.format(fix=''), 'xor esi, esi\n', 'rep movsb'),
                             ('arm64', a64_seq(200), 'mov x1, #0\n', 'mov x0, x19'),
                             ('arm64', a64_seq(200), 'mov x1, #0\n', 'ldp x1, x3, [sp, #400]')):
        check('args ' + w, arch, text.replace(a, a + w + '\n'), args=0, arg3_slot=1)
    # `.data` (undecodable bytes) in the window: red, never green
    check('x86 .data in window', 'x86_64', X86_SEQ.format(fix='').replace('xor edi, edi\n', 'xor edi, edi\n.byte 0x06\n'),
          time_ns=1, args=0, arg3_slot=0, slot_zeroed=0, mask_gtod=1)
    check('a64 .data in window', 'arm64', a64_seq(200).replace('mov x0, #0\n', 'mov x0, #0\n.inst 0xffffffff\n'),
          time_ns=1, args=0, arg3_slot=0, slot_zeroed=0, mask_gtod=0)        # no area: everything on it is red
    # a branch target inside the window cuts it
    check('x86 target in window', 'x86_64', 'jmp 2f\n' + X86_SEQ.format(fix='').replace('mov eax, 0x2000074\n', '2:\nmov eax, 0x2000074\n'),
          time_ns=1, args=0, arg3_slot=0, slot_zeroed=0)
    check('a64 target in window', 'arm64', 'b 2f\n' + a64_seq(200).replace('mov x16, #116\n', '2:\nmov x16, #116\n'),
          time_ns=1, args=0, arg3_slot=0, slot_zeroed=0)
    # the Mach trap more than 24 instructions away, or another trap first: not a site
    far = X86_SEQ.format(fix='').replace('lea rdi, [rsp+8]\n', 'nop\n' * 20 + 'lea rdi, [rsp+8]\n')
    check('x86 trap 89 too far', 'x86_64', far, time_ns=0, gtod_raw=1)
    mid = a64_seq(200).replace('mov x16, #-89\n', 'mov x16, #4\nsvc #0x80\nmov x16, #-89\n')
    check('a64 other trap first', 'arm64', mid, time_ns=0, gtod_raw=1)
    # arm64: a mask or a load through another offset than the area's
    check('a64 mask elsewhere', 'arm64', a64_seq(200, off10=208), mask_gtod=0, mask_trap=1, tb_loads=1)
    t = a64_seq(200).replace('ldr x9, [x10]\nldr w11, [x10, #12]\nldr w10, [x10, #8]\n',
                             'add x12, x10, #8\nldr x9, [x12]\nldr w11, [x12, #12]\nldr w10, [x12, #8]\n')
    check('a64 loads elsewhere', 'arm64', t, tb_loads=0, mask_trap=1)
    # sentinel: a Darwin write right before, with nothing writing arg 3 in between
    wr_x86 = 'mov rdi, 9999\nmov rsi, rbx\nmov rdx, rbx\nmov eax, 0x2000004\nsyscall\n'
    seq = X86_SEQ.format(fix=X86_FIX)
    check('x86 sentinel', 'x86_64', wr_x86 + X86_FIX + 'mov r12, rax\n' + seq, sentinel_arg3=1, **GOOD)
    check('x86 sentinel mov rdx', 'x86_64', wr_x86 + X86_FIX + 'mov rdx, rbx\n' + seq, sentinel_arg3=0)
    check('x86 sentinel jmp in', 'x86_64', 'jmp 3f\n' + wr_x86 + X86_FIX + '3:\nmov r12, rax\n' + seq, sentinel_arg3=0)
    check('x86 sentinel call', 'x86_64', wr_x86 + X86_FIX + 'call qword ptr [rax]\n' + seq, sentinel_arg3=0)
    wr_a64 = 'mov x0, #9999\nmov x1, x19\nmov x2, x19\nmov x16, #4\nsvc #0x80\ncneg x0, x0, hs\n'
    check('a64 sentinel', 'arm64', wr_a64 + 'mov x20, x0\n' + a64_seq(200), sentinel_arg3=1, **GOOD)
    check('a64 sentinel mov x2', 'arm64', wr_a64 + 'mov x2, x19\n' + a64_seq(200), sentinel_arg3=0)
    check('a64 sentinel b in', 'arm64', 'b 3f\n' + wr_a64 + '3:\nmov x20, x0\n' + a64_seq(200), sentinel_arg3=0)
    check('a64 sentinel bl', 'arm64', wr_a64 + 'bl 0\n' + a64_seq(200), sentinel_arg3=0)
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
        if len(a) == 3 and a[0] == '--link':
            fa, fcode, _ = code_of(open(a[1], 'rb').read())
            arch, code, _ = code_of(open(a[2], 'rb').read())
            if arch is None or fa != arch:
                raise Bad('fixture arch %s, image arch %s' % (fa, arch))
            print('link=%d/%d' % link_code(arch, fcode, code))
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

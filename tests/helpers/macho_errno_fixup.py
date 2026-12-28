#!/usr/bin/env python3
"""macho_errno_fixup.py FILE -- the errno fixup after each trap in FILE's code (#164).

Darwin reports a failed syscall with the carry set and a POSITIVE errno. The compiler turns that into
Linux's -errno right after its own traps on macOS:
    x86_64  syscall ; jae +3 ; neg rax       73 03 48 F7 D8
    arm64   svc     ; cneg x0, x0, hs        0xDA803400
FILE is one linked image or object: Mach-O, ELF64 or PE, x86_64 or arm64. Its code is decoded (x86_64 with
llvm-objdump), never searched for bytes. One line on stdout:

    traps=N fixed=F mach=M mach_fixed=X alloc=A alloc_ok=K exit1_x16=I exit1_x8=E exit1_jmp_bad=B

traps          trap instructions (`syscall`, `svc` with any immediate) that are not Mach traps
fixed          of those, how many the exact fixup follows
mach           Mach traps (#621): x86_64 a `syscall` with `mov eax, 0x1000000 | n` in the 2 instructions
               before it, arm64 an `svc` right after `movn x16, #n-1` (x16 = -n). A Mach trap returns a
               kern_return_t with no carry convention, so it must stay raw; mach_fixed: of those, how many
               the fixup follows anyway (want 0)
alloc          macOS mmap traps (number 0x20000C5 / 197); alloc_ok: of those, how many are followed by the
               fixup and then the carry test (jb / b.cs), with at most a `pop` in between -- the fixup must
               not cost alloc its failure signal
exit1_x16/_x8  arm64 `mov x0, #1` then `mov x16, #1` / `mov x8, #94` then svc: the --debug traps, by the
               register that holds the syscall number (macOS reads x16, Linux x8)
exit1_jmp_bad  the branch over such a trap (the bounds check's b.lo, the divide traps' cbnz) that does not land
               on the instruction right after the trap and its fixup

Exit 2, with a message, if FILE cannot be read or decoded.
"""
import os
import re
import struct
import subprocess
import sys
import tempfile

FIX_X86 = bytes.fromhex('730348f7d8')
CNEG = 0xDA803400
MOV_X0_1 = 0xD2800020


class Bad(Exception):
    pass


def code_of(b):
    """(arch, code bytes)"""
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
                        return arch, b[off:off + n]
                fo, fs = u('<QQ', b, o + 40)
                if b[o + 8:o + 24].rstrip(b'\0') == b'__TEXT':
                    seg = fo + fs
            o += sz
        if seg is None:
            raise Bad('Mach-O without __TEXT')
        return arch, b[start:seg]                               # an executable: __TEXT after the load commands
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
                return arch, b[off + skip:off + n]
        raise Bad('ELF without executable PT_LOAD')
    if b[:2] == b'MZ':
        pe = u('<I', b, 60)[0]
        arch = {0x8664: 'x86_64', 0xAA64: 'arm64'}.get(u('<H', b, pe + 4)[0])
        t = pe + 24 + u('<H', b, pe + 20)[0]
        for i in range(u('<H', b, pe + 6)[0]):
            s = t + 40 * i
            if b[s:s + 8].rstrip(b'\0') == b'.text':
                n, _, _, off = u('<IIII', b, s + 8)
                return arch, b[off:off + n]
        raise Bad('PE without .text')
    raise Bad('not a Mach-O, ELF64 or PE file')


def x86_insns(code):
    """[(offset, size, mnemonic, operands)], by llvm-objdump over a minimal ELF object holding `code`."""
    strs = b'\0.text\0.shstrtab\0'
    off_s = 64 + len(code)
    off_h = (off_s + len(strs) + 7) & ~7
    elf = b'\x7fELF' + bytes([2, 1, 1, 0]) + bytes(8)
    elf += struct.pack('<HHIQQQIHHHHHH', 1, 62, 1, 0, 0, off_h, 0, 64, 0, 0, 64, 3, 2) + code + strs
    elf += bytes(off_h - len(elf)) + bytes(64)
    elf += struct.pack('<IIQQQQIIQQ', 1, 1, 6, 0, 64, len(code), 0, 0, 16, 0)
    elf += struct.pack('<IIQQQQIIQQ', 7, 3, 0, 0, off_s, len(strs), 0, 0, 1, 0)
    with tempfile.NamedTemporaryFile(suffix='.o') as f:
        f.write(elf)
        f.flush()
        r = subprocess.run(['llvm-objdump', '-d', '-z', '--x86-asm-syntax=intel', '--no-print-imm-hex', f.name],
                           capture_output=True, text=True, env=dict(os.environ, LC_ALL='C'))
    if r.returncode:
        raise Bad('llvm-objdump: ' + r.stderr.strip()[:200])
    out, pos = [], 0
    for m in re.finditer(r'^\s*([0-9a-f]+): ((?:[0-9a-f]{2} )*[0-9a-f]{2})\s+(\S+)[ \t]*(.*)$', r.stdout, re.M):
        a, n = int(m[1], 16), len(m[2].split())
        if a != pos:
            raise Bad('decode gap at %#x' % pos)
        out.append((a, n, m[3], m[4]))
        pos += n
    if pos != len(code):
        raise Bad('decoded %d of %d code bytes' % (pos, len(code)))
    return out


def x86(code):
    ins = x86_insns(code)
    traps = fixed = mach = mfix = al = ok = 0
    for i, (a, n, mn, _) in enumerate(ins):
        if mn != 'syscall':
            continue
        fx = code[a + n:a + n + 5] == FIX_X86
        if any(re.fullmatch(r'(rax|eax), (1677[0-9]{4}|0x1000[0-9a-f]{3})', x[3]) and
               0x1000000 <= int(x[3].split(', ')[1], 0) < 0x2000000 for x in ins[max(0, i - 2):i]):
            mach += 1
            mfix += fx
            continue
        traps += 1
        fixed += fx
        if any(re.fullmatch(r'(rax|eax), (33554629|0x20000c5)', x[3]) for x in ins[max(0, i - 2):i]):
            al += 1
            rest = [x[2] for x in ins[i + 3:i + 5]] if fx else []
            ok += rest[:1] == ['jb'] or rest == ['pop', 'jb']
    return traps, fixed, mach, mfix, al, ok, 0, 0, 0


def arm64(code):
    w = [x[0] for x in struct.iter_unpack('<I', code[:len(code) & ~3])] + [0] * 4
    svc = lambda x: x & 0xFFE0001F == 0xD4000001
    traps = fixed = mach = mfix = al = ok = x16 = x8 = jbad = 0
    for i, x in enumerate(w):
        if not svc(x):
            continue
        fx = w[i + 1] == CNEG
        if i and w[i - 1] & 0xFFE0001F == 0x92800010:          # movn x16, #k: a Mach trap
            mach += 1
            mfix += fx
            continue
        traps += 1
        fixed += fx
        if i and w[i - 1] == 0xD28018B0:                        # mov x16, #197
            al += 1
            ok += fx and w[i + 2] & 0xFF00001F == 0x54000002    # b.cs
        if i >= 2 and w[i - 2] == MOV_X0_1 and w[i - 1] in (0xD2800030, 0xD2800BC8):
            if w[i - 1] & 31 == 16:
                x16 += 1
            else:
                x8 += 1
            j = w[i - 3] if i >= 3 else 0
            if j & 0xFF00001F == 0x54000003 or j & 0xFF000000 == 0xB5000000:    # b.lo / cbnz x
                jbad += (j >> 5 & 0x7FFFF) != 4 + fx
    return traps, fixed, mach, mfix, al, ok, x16, x8, jbad


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    try:
        arch, code = code_of(open(sys.argv[1], 'rb').read())
        if arch is None:
            raise Bad('neither x86_64 nor arm64')
        r = x86(code) if arch == 'x86_64' else arm64(code)
    except (Bad, OSError, struct.error) as e:
        print('macho_errno_fixup: %s: %s' % (sys.argv[1], e), file=sys.stderr)
        sys.exit(2)
    print('traps=%d fixed=%d mach=%d mach_fixed=%d alloc=%d alloc_ok=%d exit1_x16=%d exit1_x8=%d exit1_jmp_bad=%d' % r)


main()

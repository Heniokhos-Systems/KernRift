#!/usr/bin/env python3
"""static_align_check.py FILE [--flat BASE] -- rows static_u64_naturally_aligned_*.

LANGUAGE.md section 10: every static begins 8-aligned in memory, on every
backend and container (FT-K3, #334). The probe program the rows build has two
8-byte marker statics, M1 = 0x1122334455667788 FIRST and M2 =
0x8877665544332211 LAST, around statics of mixed widths; the program never
reads them, so they cannot appear as code immediates. This finds every copy of
the pair in FILE (some containers carry the static block twice: Android, PE
arm64 and Mach-O arm64 keep one copy in each of two segments), requires the two
markers to occur equally often, and maps EVERY copy's file offset to the address
it is loaded at through the container's own headers:

  ELF executable    the PT_LOAD that holds it (p_vaddr + offset - p_offset)
  ELF relocatable   the section that holds it: offset in the section, and the
                    section's sh_addralign must be >= 8
  PE                the section that holds it (ImageBase + VirtualAddress + ...)
  COFF object       the section: offset in it, IMAGE_SCN_ALIGN_* >= 8
  Mach-O            the section (or, with no sections, the segment); in an
                    MH_OBJECT the section's align must be >= 2^3
  --flat BASE       a raw image loaded at BASE: BASE + offset

Prints one line per copy; exit 0 = every copy 8-aligned (and the section
alignment holds), 1 = a copy misaligned (with the addresses), 2 = a marker
missing, the two markers' counts differ, or a copy no section/segment holds or
a container this does not parse (never a pass).
"""
import struct
import sys

M1 = struct.pack('<Q', 0x1122334455667788)
M2 = struct.pack('<Q', 0x8877665544332211)


def all_of(d, m):
    out, i = [], d.find(m)
    while i >= 0:
        out.append(i)
        i = d.find(m, i + 1)
    return out


def verdict(kind, addrs, sec_align_ok=True, extra=''):
    bad = [a for a in addrs if a % 8]
    msg = '%s m1=%#x m2=%#x %s' % (kind, addrs[0], addrs[1], extra)
    if bad or not sec_align_ok:
        print('MISALIGNED: ' + msg)
        return 1
    print('ok: ' + msg)
    return 0


def elf(d, offs):
    if d[4] != 2:
        return None
    e_type = struct.unpack_from('<H', d, 16)[0]
    phoff, shoff = struct.unpack_from('<QQ', d, 32)
    phentsz, phnum, shentsz, shnum = struct.unpack_from('<HHHH', d, 54)
    if e_type == 1:
        for i in range(shnum):
            sh = struct.unpack_from('<IIQQQQIIQQ', d, shoff + i * shentsz)
            if sh[1] != 8 and sh[4] <= offs[0] < sh[4] + sh[5] and sh[4] <= offs[1] < sh[4] + sh[5]:
                return verdict('ELF-rel', [o - sh[4] for o in offs], sh[8] >= 8, 'sh_addralign=%d' % sh[8])
        return None
    for i in range(phnum):
        p = struct.unpack_from('<IIQQQQQQ', d, phoff + i * phentsz)
        if p[0] == 1 and p[2] <= offs[0] < p[2] + p[5] and p[2] <= offs[1] < p[2] + p[5]:
            return verdict('ELF', [p[3] + o - p[2] for o in offs])
    return None


def pe(d, offs):
    pe_off = struct.unpack_from('<I', d, 0x3c)[0]
    if d[pe_off:pe_off + 4] != b'PE\0\0':
        return None
    nsec = struct.unpack_from('<H', d, pe_off + 6)[0]
    osz = struct.unpack_from('<H', d, pe_off + 20)[0]
    magic = struct.unpack_from('<H', d, pe_off + 24)[0]
    ib = struct.unpack_from('<Q', d, pe_off + 48)[0] if magic == 0x20b else struct.unpack_from('<I', d, pe_off + 52)[0]
    sec = pe_off + 24 + osz
    for i in range(nsec):
        name, vs, va, rs, rp = struct.unpack_from('<8sIIII', d, sec + 40 * i)
        if rp <= offs[0] < rp + rs and rp <= offs[1] < rp + rs:
            return verdict('PE', [ib + va + o - rp for o in offs], True, name.rstrip(b'\0').decode('latin-1'))
    return None


def coff(d, offs):
    nsec = struct.unpack_from('<H', d, 2)[0]
    osz = struct.unpack_from('<H', d, 16)[0]
    for i in range(nsec):
        base = 20 + osz + 40 * i
        name, vs, va, rs, rp = struct.unpack_from('<8sIIII', d, base)
        ch = struct.unpack_from('<I', d, base + 36)[0]
        if rp <= offs[0] < rp + rs and rp <= offs[1] < rp + rs:
            al = (ch >> 20) & 0xF
            align = (1 << (al - 1)) if al else 16
            return verdict('COFF-rel', [o - rp for o in offs], align >= 8, 'align=%d' % align)
    return None


def macho(d, offs):
    ftype, ncmds = struct.unpack_from('<II', d, 12)
    p = 32
    seg_hit = None
    for _ in range(ncmds):
        cmd, sz = struct.unpack_from('<II', d, p)
        if cmd == 0x19:
            vmaddr, vmsz, fo, fs = struct.unpack_from('<QQQQ', d, p + 24)
            nsects = struct.unpack_from('<I', d, p + 64)[0]
            for s in range(nsects):
                sp = p + 72 + 80 * s
                addr, size, off, align = struct.unpack_from('<QQII', d, sp + 32)
                if off <= offs[0] < off + size and off <= offs[1] < off + size:
                    ok = align >= 3 if ftype == 1 else True
                    return verdict('MachO-rel' if ftype == 1 else 'MachO', [addr + o - off for o in offs], ok, 'align=2^%d' % align)
            if nsects == 0 and fo <= offs[0] < fo + fs and fo <= offs[1] < fo + fs and ftype != 1:
                seg_hit = [vmaddr + o - fo for o in offs]
        p += sz
    if seg_hit:
        return verdict('MachO-seg', seg_hit)
    return None


def main(argv):
    args = argv[1:]
    flat = None
    if len(args) == 3 and args[1] == '--flat':
        flat = int(args[2], 0)
        args = args[:1]
    if len(args) != 1:
        print(__doc__)
        return 2
    d = open(args[0], 'rb').read()
    a1, a2 = all_of(d, M1), all_of(d, M2)
    if not a1 or len(a1) != len(a2):
        print('static_align_check: markers missing or unpaired in %s (%d and %d copies)' % (args[0], len(a1), len(a2)))
        return 2
    worst = 0
    for offs in zip(a1, a2):
        offs = list(offs)
        if flat is not None:
            r = verdict('flat', [flat + o for o in offs])
        elif d[:4] == b'\x7fELF':
            r = elf(d, offs)
        elif d[:2] == b'MZ':
            r = pe(d, offs)
        elif d[:4] == b'\xcf\xfa\xed\xfe':
            r = macho(d, offs)
        elif struct.unpack_from('<H', d, 0)[0] in (0x8664, 0xaa64):
            r = coff(d, offs)
        else:
            r = None
        if r is None:
            print('static_align_check: no section/segment of %s holds the copy at %#x (or the container is not parsed)' % (args[0], offs[0]))
            return 2
        worst = max(worst, r)
    return worst


if __name__ == '__main__':
    sys.exit(main(sys.argv))

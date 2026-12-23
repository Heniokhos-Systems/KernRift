#!/usr/bin/env python3
"""pe_outside_idata_diff.py -- compare two PE32+ images outside their import page (FT-K1, P2-K).

  pe_outside_idata_diff.py BASE BRANCH [--new NAME...]
      Exit 0 when BRANCH is BASE with only the import table changed:
        - the files have the same size, and the bytes before the first section (headers and the section
          table) are identical;
        - outside the .idata section, every byte is identical, except the address field of an import
          reference (x86_64: the rip-relative disp32; arm64: the adrp + ldr pair), and every such
          reference sits at the same address in both images and names the SAME import (DLL!name), read
          through each image's own descriptors;
        - each DLL's import list in BRANCH is BASE's plus only names given with --new (a DLL that BASE
          lacks may appear only if all its names are --new names).
      Otherwise exit 1 with the first difference on stdout.
  pe_outside_idata_diff.py --refs IMAGE
      One line per import reference in IMAGE's .text: `0x<pc> <dll>!<name>`.
  pe_outside_idata_diff.py --imports IMAGE
      One line per import descriptor: `<dll>: <name> <name> ...` (the ILT, in order).

The references are decoded by tests/helpers/a64_adrp_targets.py --list (x86_64 operands through
llvm-objdump, arm64 adrp pairs from the bytes). The suite runs one compiler, so the BASE/BRANCH comparison
is gate G-PE of the P2-K plan; row pe_outside_idata_diff_selftest drives this helper on doctored images.
"""
import os
import struct
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


class Image:
    def __init__(self, path):
        self.path = path
        b = self.b = open(path, 'rb').read()
        if b[:2] != b'MZ':
            raise SystemExit('error: %s is not a PE image' % path)
        lfa = struct.unpack_from('<I', b, 60)[0]
        if b[lfa:lfa + 4] != b'PE\0\0' or struct.unpack_from('<H', b, lfa + 24)[0] != 0x20B:
            raise SystemExit('error: %s is not a PE32+ image' % path)
        self.machine = struct.unpack_from('<H', b, lfa + 4)[0]
        nsec = struct.unpack_from('<H', b, lfa + 6)[0]
        optsz = struct.unpack_from('<H', b, lfa + 20)[0]
        opt = lfa + 24
        self.base = struct.unpack_from('<Q', b, opt + 24)[0]
        self.secs = []
        for i in range(nsec):
            h = opt + optsz + 40 * i
            name = b[h:h + 8].rstrip(b'\0').decode('latin-1')
            vs, va, raw, ptr = struct.unpack_from('<IIII', b, h + 8)
            self.secs.append((name, va, max(vs, raw), ptr, raw))
        self.hdr_end = min(s[3] for s in self.secs if s[4])
        self.imp = struct.unpack_from('<I', b, opt + 120)[0]
        self.idata = [s for s in self.secs if s[0] == '.idata']
        self._descs = None

    def off(self, rva):
        for _, va, size, ptr, raw in self.secs:
            if va <= rva < va + size and rva - va < raw:
                return rva - va + ptr
        return None

    def cstr(self, o):
        return self.b[o:self.b.index(0, o)].decode('latin-1')

    def descs(self):
        """[(dll, first_thunk_rva, [names])] in descriptor order."""
        if self._descs is not None:
            return self._descs
        out = []
        if self.imp:
            d = self.off(self.imp)
            while True:
                oft, _, _, name, ft = struct.unpack_from('<IIIII', self.b, d)
                if name == 0 and ft == 0:
                    break
                names = []
                t = self.off(oft if oft else ft)
                while True:
                    e = struct.unpack_from('<Q', self.b, t)[0]
                    if e == 0:
                        break
                    names.append('#%d' % (e & 0xFFFF) if e >> 63 else self.cstr(self.off((e & 0x7FFFFFFF) + 2)))
                    t += 8
                out.append((self.cstr(self.off(name)), ft, names))
                d += 20
        self._descs = out
        return out

    def import_at(self, rva):
        for dll, ft, names in self.descs():
            if ft <= rva < ft + 8 * len(names) and (rva - ft) % 8 == 0:
                return '%s!%s' % (dll, names[(rva - ft) // 8])
        return None

    def refs(self):
        """[(pc_rva, 'dll!name', target_rva)] for every reference into .idata, in address order."""
        p = subprocess.run([sys.executable, '-I', os.path.join(HERE, 'a64_adrp_targets.py'), '--list', self.path],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
        out = []
        for line in p.stdout.splitlines():
            f = line.split()
            if len(f) >= 5 and f[2] == '->' and f[-1] == '.idata':
                pc = int(f[0], 16) - self.base
                t = int(f[3], 16) - self.base
                out.append((pc, self.import_at(t) or '?0x%x' % t, t))
        return sorted(out)


def compare(a, b, new):
    if len(a.b) != len(b.b):
        return 'file size %d != %d' % (len(a.b), len(b.b))
    if a.b[:a.hdr_end] != b.b[:b.hdr_end]:
        i = next(i for i in range(a.hdr_end) if a.b[i] != b.b[i])
        return 'headers differ at file offset 0x%x' % i
    # import lists
    da = {d: n for d, _, n in a.descs()}
    for dll, _, names in b.descs():
        extra = [n for n in names if n not in da.get(dll, [])]
        if dll not in da:
            if any(n not in new for n in names):
                return 'DLL %s is new in BRANCH with names that are not --new: %s' % (dll, [n for n in names if n not in new])
            continue
        if [n for n in names if n not in new] != da[dll]:
            return 'DLL %s imports %s in BRANCH, want BASE\'s %s plus --new names' % (dll, names, da[dll])
        bad = [n for n in extra if n not in new]
        if bad:
            return 'DLL %s gains names that are not --new: %s' % (dll, bad)
    db = {d for d, _, _ in b.descs()}
    for dll in da:
        if dll not in db:
            return 'DLL %s is missing from BRANCH' % dll
    # references
    ra, rb = a.refs(), b.refs()
    if [r[0] for r in ra] != [r[0] for r in rb]:
        return 'the import references are at different addresses (%d in BASE, %d in BRANCH)' % (len(ra), len(rb))
    for (pc, na, _), (_, nb, _) in zip(ra, rb):
        if na != nb:
            return 'the reference at RVA 0x%x names %s in BASE and %s in BRANCH' % (pc, na, nb)
    # bytes outside .idata, with each reference's address field masked
    lo, hi = None, None
    if a.idata:
        lo, hi = a.idata[0][3], a.idata[0][3] + a.idata[0][4]
    masked = set()
    arm = a.machine == 0xAA64
    for (pc, _, ta), (_, _, tb) in zip(ra, rb):
        o = a.off(pc)
        if o is None:
            continue
        if arm:
            # the adrp at pc and the ldr after it
            masked.update(range(o, o + 8))
            continue
        # x86_64: the disp32 inside the instruction whose BRANCH - BASE difference is exactly the target's
        # move (same next-instruction address in both images); unchanged when the target did not move
        if ta == tb:
            continue
        hit = None
        for p in range(o, o + 12):
            va = struct.unpack_from('<I', a.b, p)[0]
            vb = struct.unpack_from('<I', b.b, p)[0]
            if (vb - va) % (1 << 32) == (tb - ta) % (1 << 32):
                hit = p
                break
        if hit is None:
            return 'the reference at RVA 0x%x moved by %d but no disp32 in its instruction moved by that' % (pc, tb - ta)
        masked.update(range(hit, hit + 4))
    for i in range(a.hdr_end, len(a.b)):
        if lo is not None and lo <= i < hi:
            continue
        if a.b[i] != b.b[i] and i not in masked:
            return 'byte at file offset 0x%x differs outside .idata and outside every import reference' % i
    return None


def main():
    args = sys.argv[1:]
    if len(args) == 2 and args[0] == '--refs':
        im = Image(args[1])
        for pc, n, _ in im.refs():
            print('0x%x %s' % (pc + im.base, n))
        return 0
    if len(args) == 2 and args[0] == '--imports':
        for dll, _, names in Image(args[1]).descs():
            print('%s: %s' % (dll, ' '.join(names)))
        return 0
    if len(args) < 2:
        sys.stderr.write(__doc__)
        return 2
    new = set()
    if len(args) > 2:
        if args[2] != '--new':
            sys.stderr.write(__doc__)
            return 2
        new = set(args[3:])
    why = compare(Image(args[0]), Image(args[1]), new)
    if why:
        print('DIFFER: ' + why)
        return 1
    print('SAME outside .idata (%d import references)' % len(Image(args[0]).refs()))
    return 0


if __name__ == '__main__':
    sys.exit(main())

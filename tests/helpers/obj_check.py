#!/usr/bin/env python3
"""obj_check.py MODE FILE ARGS... -- read symbol names out of a krc object.

  names FILE N L   FILE is an ELF (32- or 64-bit). Every .symtab name must
                   be a well-formed identifier, the N names obj_gen.py makes
                   for length L must all be there, and .text must hold no
                   run of 16 'y' (name bytes written over the code). Prints
                   the sha256 of .text on success.
  macho FILE       FILE is a Mach-O object: print the LC_SYMTAB names, one
                   per line, in symbol-table order.

Exit 1 with the reason on stderr when a check fails.
"""
import hashlib
import re
import struct
import sys

IDENT = re.compile(rb'[A-Za-z_.$][A-Za-z0-9_.$]*\Z')


def die(msg):
    sys.stderr.write('obj_check: %s\n' % msg)
    sys.exit(1)


def elf_sections(f):
    if f[:4] != b'\x7fELF':
        die('not an ELF file')
    if f[4] == 1:
        shoff, = struct.unpack_from('<I', f, 0x20)
        ent, n, si = struct.unpack_from('<HHH', f, 0x2e)
        sh = [struct.unpack_from('<IIIIIIIIII', f, shoff + i * ent) for i in range(n)]
    else:
        shoff, = struct.unpack_from('<Q', f, 0x28)
        ent, n, si = struct.unpack_from('<HHH', f, 0x3a)
        sh = [struct.unpack_from('<IIQQQQIIQQ', f, shoff + i * ent) for i in range(n)]
    so = sh[si][4]
    out = {}
    for s in sh:
        nm = f[so + s[0]:f.index(b'\0', so + s[0])].decode('latin-1')
        out[nm] = (s, f[s[4]:s[4] + s[5]] if s[1] != 8 else b'')
    return out


def elf_names(f):
    secs = elf_sections(f)
    if '.symtab' not in secs or '.strtab' not in secs:
        die('no .symtab/.strtab')
    hdr, symtab = secs['.symtab']
    strtab = secs['.strtab'][1]
    ent = 16 if f[4] == 1 else 24
    names = []
    for i in range(1, len(symtab) // ent):
        st_name, = struct.unpack_from('<I', symtab, i * ent)
        if st_name >= len(strtab):
            die('symbol %d: st_name %d is past the %d-byte .strtab' % (i, st_name, len(strtab)))
        end = strtab.find(b'\0', st_name)
        names.append(strtab[st_name:end if end >= 0 else len(strtab)])
    return secs, names


def main():
    mode, path = sys.argv[1], sys.argv[2]
    f = open(path, 'rb').read()
    if mode == 'names':
        n, length = int(sys.argv[3]), int(sys.argv[4])
        secs, names = elf_names(f)
        bad = [x for x in names if x and not IDENT.match(x)]
        if bad:
            die('%d malformed .symtab names, first %r' % (len(bad), bad[0][:40]))
        have = set(names)
        miss = [i for i in range(n) if (('f%04d_' % i) + 'y' * (length - 6)).encode() not in have]
        if miss:
            die('%d of the %d names missing from .symtab, first f%04d' % (len(miss), n, miss[0]))
        text = secs.get('.text', (None, b''))[1]
        if b'y' * 16 in text:
            die('.text holds name bytes (%d runs of 16 y)' % text.count(b'y' * 16))
        print(hashlib.sha256(text).hexdigest())
    elif mode == 'macho':
        magic, = struct.unpack_from('<I', f, 0)
        if magic != 0xfeedfacf:
            die('not a 64-bit Mach-O file')
        ncmds, = struct.unpack_from('<I', f, 16)
        off = 32
        for _ in range(ncmds):
            cmd, size = struct.unpack_from('<II', f, off)
            if cmd == 2:
                symoff, nsyms, stroff, strsize = struct.unpack_from('<IIII', f, off + 8)
                for i in range(nsyms):
                    strx, = struct.unpack_from('<I', f, symoff + i * 16)
                    if strx >= strsize:
                        die('symbol %d: n_strx %d is past the %d-byte string table' % (i, strx, strsize))
                    s = f[stroff + strx:stroff + strsize]
                    print(s[:s.find(b'\0')].decode('latin-1') if b'\0' in s else s.decode('latin-1') + '<no NUL>')
                return
            off += size
        die('no LC_SYMTAB')
    else:
        die('unknown mode %r' % mode)


main()

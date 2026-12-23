#!/usr/bin/env python3
"""pe_patch_import_name.py IN OUT OLD NEW -- rename one import of a PE image in place (FT-K1, P2-K).

Rewrites the hint/name entry whose name is OLD to NEW and writes the result to OUT. Used by row
th_wine_bound_catches_stub to make an import that no DLL exports AFTER the build: krc refuses an extern
outside its import table, so a bogus import cannot be compiled in.

Refused (exit 2, message on stderr), so a patch can never land in the wrong place:
  - IN is not a PE32+ image with an import directory;
  - OLD is not the name of exactly one hint/name entry reached from an import descriptor;
  - NEW is empty, or longer than OLD and the bytes it would take after OLD's NUL are not all zero
    (KernRift's 40-byte entries leave that padding; another image's next entry must not be overwritten).
Exit 0 when OUT was written.
"""
import struct
import sys


def fail(msg):
    sys.stderr.write('pe_patch_import_name.py: ' + msg + '\n')
    sys.exit(2)


def main():
    if len(sys.argv) != 5:
        fail('usage: pe_patch_import_name.py IN OUT OLD NEW')
    src, dst, old, new = sys.argv[1], sys.argv[2], sys.argv[3].encode(), sys.argv[4].encode()
    if not old or not new:
        fail('OLD and NEW must not be empty')
    b = bytearray(open(src, 'rb').read())
    if b[:2] != b'MZ':
        fail('%s is not a PE image' % src)
    lfa = struct.unpack_from('<I', b, 60)[0]
    if b[lfa:lfa + 4] != b'PE\0\0' or struct.unpack_from('<H', b, lfa + 24)[0] != 0x20B:
        fail('%s is not a PE32+ image' % src)
    nsec = struct.unpack_from('<H', b, lfa + 6)[0]
    optsz = struct.unpack_from('<H', b, lfa + 20)[0]
    opt = lfa + 24
    secs = []
    for i in range(nsec):
        h = opt + optsz + 40 * i
        vs, va, raw, ptr = struct.unpack_from('<IIII', b, h + 8)
        secs.append((va, max(vs, raw), ptr, raw))

    def off(rva):
        for va, size, ptr, raw in secs:
            if va <= rva < va + size and rva - va < raw:
                return rva - va + ptr
        fail('RVA 0x%x is in no section' % rva)

    imp = struct.unpack_from('<I', b, opt + 120)[0]
    if imp == 0:
        fail('%s has no import directory' % src)
    hits = []
    d = off(imp)
    while True:
        oft, _, _, name, ft = struct.unpack_from('<IIIII', b, d)
        if name == 0 and ft == 0:
            break
        t = off(oft if oft else ft)
        while True:
            e = struct.unpack_from('<Q', b, t)[0]
            if e == 0:
                break
            if not e >> 63:
                n = off((e & 0x7FFFFFFF) + 2)
                end = b.index(0, n)
                if bytes(b[n:end]) == old and n not in hits:
                    hits.append(n)
            t += 8
        d += 20
    if len(hits) != 1:
        fail('%d hint/name entries are named %s (want exactly 1)' % (len(hits), old.decode()))
    n = hits[0]
    if len(new) > len(old) and any(b[n + len(old) + 1:n + len(new) + 1]):
        fail('%s does not fit: the bytes after %s are not padding' % (new.decode(), old.decode()))
    for i in range(max(len(old), len(new)) + 1):
        b[n + i] = new[i] if i < len(new) else 0
    open(dst, 'wb').write(bytes(b))


if __name__ == '__main__':
    main()

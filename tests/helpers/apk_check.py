#!/usr/bin/env python3
"""Verify an APK with code that shares nothing with krc (standard library only).

usage: apk_check.py APK [--v1] [--asset HOSTFILE:NAME]... [--has NAME]... [--string TEXT]... [--version-code N] [--min-sdk N]

Checked: every byte before the signing block belongs to exactly one local entry, in central-directory order, and
the two headers of an entry agree; names are unique; CRC-32 and size of every entry; .so data on a 16 KiB
boundary, other data on 4 bytes; each --asset's bytes; each --has name; the manifest's
string pool, each --string in it, its versionCode and minSdkVersion; the v2 signature (block layout, chunked
digest, ECDSA P-256, the certificate's key); with --v1 the JAR signature (one MANIFEST.MF section per payload
entry with its digest, CERT.SF's digests of the manifest and of each section, the CERT.EC signature of CERT.SF).
Prints "OK" and exits 0, or prints the first thing that is wrong and exits 1.
"""
import base64
import hashlib
import struct
import sys
import zlib

P = 0xFFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF
N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
B = 0x5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B
G = (0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296,
     0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5)
SPKI_HEAD = bytes.fromhex('3059301306072a8648ce3d020106082a8648ce3d03010703420004')


class Bad(Exception):
    pass


def need(cond, what):
    if not cond:
        raise Bad(what)


def add(a, b):
    if a is None:
        return b
    if b is None:
        return a
    if a[0] == b[0]:
        if (a[1] + b[1]) % P == 0:
            return None
        m = (3 * a[0] * a[0] - 3) * pow(2 * a[1], -1, P) % P
    else:
        m = (b[1] - a[1]) * pow(b[0] - a[0], -1, P) % P
    x = (m * m - a[0] - b[0]) % P
    return x, (m * (a[0] - x) - a[1]) % P


def mul(k, pt):
    r = None
    while k:
        if k & 1:
            r = add(r, pt)
        pt = add(pt, pt)
        k >>= 1
    return r


def der(b, o):
    """(tag, body, offset after) of the DER element at o."""
    need(o + 2 <= len(b), 'DER: truncated')
    tag, n, o = b[o], b[o + 1], o + 2
    if n & 0x80:
        k = n & 0x7F
        n = int.from_bytes(b[o:o + k], 'big')
        o += k
    need(o + n <= len(b), 'DER: an element runs past its parent')
    return tag, b[o:o + n], o + n


def ders(b):
    out, o = [], 0
    while o < len(b):
        t, v, o = der(b, o)
        out.append((t, v))
    return out


def ecdsa_ok(spki, msg, sig):
    need(len(spki) == 91 and spki[:27] == SPKI_HEAD, 'the public key is not a P-256 SubjectPublicKeyInfo')
    q = int.from_bytes(spki[27:59], 'big'), int.from_bytes(spki[59:], 'big')
    need((q[1] ** 2 - q[0] ** 3 + 3 * q[0] - B) % P == 0, 'the public key is not on the curve')
    t, body, end = der(sig, 0)
    need(t == 0x30 and end == len(sig), 'the signature is not one DER SEQUENCE')
    r, s = (int.from_bytes(v, 'big') for _, v in ders(body))
    if not (0 < r < N and 0 < s < N):
        return False
    e, w = int.from_bytes(hashlib.sha256(msg).digest(), 'big'), pow(s, -1, N)
    pt = add(mul(e * w % N, G), mul(r * w % N, q))
    return pt is not None and pt[0] % N == r


def show(name):
    return repr(name if len(name) <= 40 else name[:40] + '...[%d]' % len(name))


def read_zip(apk):
    end = len(apk) - 22
    need(end >= 0 and apk[end:end + 4] == b'PK\5\6', 'no end-of-central-directory record at the end of the file')
    _, d1, d2, n1, n2, cd_len, cd_off, clen = struct.unpack('<IHHHHIIH', apk[end:])
    need((d1, d2, clen) == (0, 0, 0) and n1 == n2, 'bad end-of-central-directory record')
    need(cd_off + cd_len == end, 'the central directory (%d+%d) does not end at its end record (%d)' % (cd_off, cd_len, end))
    entries, o, pos = {}, cd_off, 0
    for i in range(n1):
        need(o + 46 <= end and apk[o:o + 4] == b'PK\1\2', 'central directory: entry %d of %d is not an entry' % (i + 1, n1))
        ch = struct.unpack('<IHHHHHHIIIHHHHHII', apk[o:o + 46])
        flags, meth, crc, csz, usz, nl, xl, cl, off = ch[3], ch[4], ch[7], ch[8], ch[9], ch[10], ch[11], ch[12], ch[16]
        name = apk[o + 46:o + 46 + nl].decode('utf-8')
        o += 46 + nl + xl + cl
        need(o <= end, 'central directory: entry %d runs past its end' % (i + 1))
        need(name and '\0' not in name, 'entry %d: empty name or a NUL in it' % (i + 1))
        need(name not in entries, 'the name %s appears twice' % show(name))
        need(off == pos, '%s: local header at %d, the previous entry ended at %d' % (show(name), off, pos))
        need(apk[off:off + 4] == b'PK\3\4', '%s: no local header at %d' % (show(name), off))
        lh = struct.unpack('<IHHHHHIIIHH', apk[off:off + 30])
        need((lh[2], lh[3], lh[6], lh[7], lh[8], lh[9]) == (flags, meth, crc, csz, usz, nl),
             '%s: the local header disagrees with the central directory' % show(name))
        need(apk[off + 30:off + 30 + nl].decode('utf-8') == name, '%s: another name in the local header' % show(name))
        data = off + 30 + nl + lh[10]
        pos = data + csz
        need(pos <= cd_off, '%s: its data runs into the central directory' % show(name))
        al = 16384 if name.endswith('.so') else 4
        need(data % al == 0, '%s: its data at %d is not %d-byte aligned' % (show(name), data, al))
        raw = apk[data:pos]
        need(meth in (0, 8), '%s: compression method %d' % (show(name), meth))
        if meth == 8:
            try:
                z = zlib.decompressobj(-15)
                raw = z.decompress(raw)
                need(z.eof and not z.unused_data, '%s: the DEFLATE stream does not end with its data' % show(name))
            except zlib.error as e:
                raise Bad('%s: %s' % (show(name), e))
        need(len(raw) == usz, '%s: %d bytes, the header says %d' % (show(name), len(raw), usz))
        need(zlib.crc32(raw) == crc, '%s: wrong CRC-32' % show(name))
        entries[name] = raw
    need(o == end, 'the central directory has %d bytes after its last entry' % (end - o))
    return entries, pos, cd_off, end


def lp(b, o=0):
    need(o + 4 <= len(b), 'v2 block: truncated')
    n, = struct.unpack_from('<I', b, o)
    need(o + 4 + n <= len(b), 'v2 block: a length runs past its parent')
    return b[o + 4:o + 4 + n], o + 4 + n


def cert_spki(cert):
    t, c, end = der(cert, 0)
    need(t == 0x30 and end == len(cert), 'the certificate is not one DER SEQUENCE')
    _, tbs, tbs_end = der(c, 0)
    need(ecdsa_ok(SPKI_HEAD + ders(tbs)[6][1][-64:], c[:tbs_end], ders(c)[2][1][1:]), "the certificate's self-signature is wrong")
    return SPKI_HEAD + ders(tbs)[6][1][-64:]


def check_manifest(x, want):
    """The string pool is well formed and holds each `want` string; versionCode and minSdkVersion are returned."""
    need(struct.unpack_from('<HHI', x) == (3, 8, len(x)), 'AndroidManifest.xml: wrong size in its header')
    kind, head, size, n, _, flags, start, _ = struct.unpack_from('<HHIIIIII', x, 8)
    need((kind, head, flags) == (1, 28, 0), 'AndroidManifest.xml: no UTF-16 string pool')
    at, pool = 8 + start, []
    for i, off in enumerate(struct.unpack_from('<%dI' % n, x, 36)):
        need(8 + start + off == at, 'AndroidManifest.xml: string %d does not start where the previous one ended' % i)
        k, = struct.unpack_from('<H', x, at)
        need(k < 0x8000, 'AndroidManifest.xml: string %d has a bad length' % i)
        end = at + 2 + 2 * k
        need(end + 2 <= 8 + size and x[end:end + 2] == b'\0\0', 'AndroidManifest.xml: string %d does not end after its %d characters' % (i, k))
        pool.append(x[at + 2:end].decode('utf-16le'))
        at = end + 2
    for s in want:
        need(s in pool, 'AndroidManifest.xml: no string %s' % show(s))
    o, ids, num = 8 + size, (), {}
    while o < len(x):
        kind, head, size = struct.unpack_from('<HHI', x, o)
        need(size >= 8 and o + size <= len(x), 'AndroidManifest.xml: a chunk runs past the end')
        if kind == 0x0180:
            ids = struct.unpack_from('<%dI' % ((size - 8) // 4), x, o + 8)
        elif kind == 0x0102:
            for i in range(struct.unpack_from('<H', x, o + 28)[0]):
                name, _, _, data = struct.unpack_from('<IIII', x, o + 36 + 20 * i + 4)
                if name < len(ids):
                    num.setdefault(ids[name], data)
        o += size
    return num.get(0x0101021B), num.get(0x0101020C)


def check_v2(apk, sig_off, cd_off, end):
    need(apk[cd_off - 16:cd_off] == b'APK Sig Block 42', 'no APK signing block before the central directory')
    size, = struct.unpack_from('<Q', apk, cd_off - 24)
    need(cd_off - size - 8 == sig_off, 'the signing block does not start where the entries end')
    need(struct.unpack_from('<Q', apk, sig_off)[0] == size, 'the two sizes of the signing block differ')
    plen, pid = struct.unpack_from('<QI', apk, sig_off + 8)
    need(pid == 0x7109871A and sig_off + 16 + plen == cd_off - 24, 'the signing block is not exactly one v2 pair')
    signer = lp(lp(apk[sig_off + 20:sig_off + 16 + plen])[0])[0]
    signed, o = lp(signer)
    sigs, o = lp(signer, o)
    spki, o = lp(signer, o)
    need(o == len(signer), 'v2 block: bytes after the signer')
    digests, o = lp(signed)
    certs, o = lp(signed, o)
    item, sig = lp(digests)[0], lp(sigs)[0]
    need(item[:4] == sig[:4] == struct.pack('<I', 0x0201), 'v2 block: not ECDSA P-256 with SHA-256')
    tail = bytearray(apk[end:])
    struct.pack_into('<I', tail, 16, sig_off)
    dig = []
    for sec in (apk[:sig_off], apk[cd_off:end], bytes(tail)):
        for i in range(0, len(sec), 1 << 20):
            c = sec[i:i + (1 << 20)]
            dig.append(hashlib.sha256(b'\xa5' + struct.pack('<I', len(c)) + c).digest())
    want = hashlib.sha256(b'\x5a' + struct.pack('<I', len(dig)) + b''.join(dig)).digest()
    need(lp(item, 4)[0] == want, 'the v2 digest does not match the file')
    need(ecdsa_ok(spki, signed, lp(sig, 4)[0]), 'the v2 signature is wrong')
    need(cert_spki(lp(certs)[0]) == spki, "the v2 public key is not the certificate's")


def sections(b, what):
    need(b.endswith(b'\r\n\r\n'), '%s: does not end with an empty line' % what)
    out = []
    for raw in b[:-4].split(b'\r\n\r\n'):
        attrs = {}
        for line in raw.replace(b'\r\n ', b'').split(b'\r\n'):
            k, sep, v = line.partition(b': ')
            need(sep and k not in attrs, '%s: bad line %r' % (what, line[:60]))
            attrs[k.decode()] = v.decode('utf-8')
        out.append((raw + b'\r\n\r\n', attrs))
    return out


def b64sha(b):
    return base64.b64encode(hashlib.sha256(b).digest()).decode()


def check_v1(entries):
    meta = ['META-INF/MANIFEST.MF', 'META-INF/CERT.SF', 'META-INF/CERT.EC']
    for m in meta:
        need(m in entries, 'no %s' % m)
    mf, sf, ec = (entries[m] for m in meta)
    msec, ssec = sections(mf, 'MANIFEST.MF'), sections(sf, 'CERT.SF')
    payload = [n for n in entries if n not in meta]
    need([a.get('Name') for _, a in msec[1:]] == payload, 'MANIFEST.MF does not name the payload entries')
    need([a.get('Name') for _, a in ssec[1:]] == payload, 'CERT.SF does not name the payload entries')
    need(ssec[0][1].get('SHA-256-Digest-Manifest') == b64sha(mf), "CERT.SF: wrong digest of the manifest")
    for (raw, a), (_, s) in zip(msec[1:], ssec[1:]):
        need(a['SHA-256-Digest'] == b64sha(entries[a['Name']]), '%s: wrong digest in MANIFEST.MF' % show(a['Name']))
        need(s['SHA-256-Digest'] == b64sha(raw), '%s: wrong digest in CERT.SF' % show(a['Name']))
    t, ci, end = der(ec, 0)
    need(t == 0x30 and end == len(ec), 'CERT.EC is not one DER SEQUENCE')
    sd = ders(ders(ders(ci)[1][1])[0][1])
    need([t for t, _ in sd] == [0x02, 0x31, 0x30, 0xA0, 0x31], 'CERT.EC is not a PKCS#7 SignedData')
    spki = cert_spki(sd[3][1])
    need(ecdsa_ok(spki, sf, ders(ders(sd[4][1])[0][1])[-1][1]), 'the v1 signature of CERT.SF is wrong')


def main(argv):
    apk = open(argv[0], 'rb').read()
    entries, sig_off, cd_off, end = read_zip(apk)
    check_v2(apk, sig_off, cd_off, end)
    need('AndroidManifest.xml' in entries, 'no AndroidManifest.xml')
    want = [argv[i + 1] for i in range(1, len(argv) - 1) if argv[i] == '--string']
    vcode, min_sdk = check_manifest(entries['AndroidManifest.xml'], want)
    i = 1
    while i < len(argv):
        if argv[i] == '--v1':
            check_v1(entries)
        elif argv[i] == '--asset':
            i += 1
            host, _, name = argv[i].partition(':')
            need(name in entries, 'the asset %s is missing' % show(name))
            need(entries[name] == open(host, 'rb').read(), 'the asset %s has other bytes' % show(name))
        elif argv[i] == '--has':
            i += 1
            need(argv[i] in entries, 'no entry %s' % show(argv[i]))
        elif argv[i] == '--string':
            i += 1
        elif argv[i] in ('--version-code', '--min-sdk'):
            i += 1
            got = vcode if argv[i - 1] == '--version-code' else min_sdk
            need(got == int(argv[i]), '%s is %s, want %s' % (argv[i - 1][2:], got, argv[i]))
        else:
            sys.exit('apk_check.py: unknown argument %s' % argv[i])
        i += 1


if __name__ == '__main__':
    try:
        main(sys.argv[1:])
    except (Bad, struct.error, IndexError, ValueError) as e:
        print('%s: %s' % (type(e).__name__, e) if not isinstance(e, Bad) else e)
        sys.exit(1)
    print('OK')

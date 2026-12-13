#!/usr/bin/env python3
"""The APK signer against RFC 6979: check_sign.py <krc> <scratch dir>

The expected signatures come from the RFC (A.2.5) and from the independent implementation below, which is itself
checked against the RFC and, when openssl is installed, verified by it.

The probe is a program of its own for this machine, x86_64 or arm64; 32-bit krc builds are checked by check_key.py."""
import hashlib, hmac, os, platform, random, shutil, subprocess, sys

ARCH = {"aarch64": "arm64"}.get(platform.machine(), platform.machine())

P = 2**256 - 2**224 + 2**192 + 2**96 - 1
N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
G = (0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296,
     0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5)


def add(a, b):
    if a is None: return b
    if b is None: return a
    if a[0] == b[0]:
        if (a[1] + b[1]) % P == 0: return None
        m = (3 * a[0] * a[0] - 3) * pow(2 * a[1], -1, P) % P
    else:
        m = (b[1] - a[1]) * pow(b[0] - a[0], -1, P) % P
    x = (m * m - a[0] - b[0]) % P
    return x, (m * (a[0] - x) - a[1]) % P


def mul(k, pt=G):
    r = None
    while k:
        if k & 1: r = add(r, pt)
        pt = add(pt, pt)
        k >>= 1
    return r


def candidates(d, h):
    mac = lambda k, m: hmac.new(k, m, hashlib.sha256).digest()
    x, z = d.to_bytes(32, "big"), (int.from_bytes(h, "big") % N).to_bytes(32, "big")
    K, V = bytes(32), b"\x01" * 32
    for sep in (b"\0", b"\1"):
        K = mac(K, V + sep + x + z)
        V = mac(K, V)
    while True:
        V = mac(K, V)
        k = int.from_bytes(V, "big")
        if 0 < k < N: yield k
        K = mac(K, V + b"\0")
        V = mac(K, V)


def sign(d, h):
    for k in candidates(d, h):
        r = mul(k)[0] % N
        s = pow(k, -1, N) * (int.from_bytes(h, "big") + r * d) % N
        if r and s: return r, s


def der(r, s):
    one = lambda v: (lambda b: bytes([2, len(b)]) + b)(v.to_bytes(v.bit_length() // 8 + 1, "big"))
    body = one(r) + one(s)
    return bytes([0x30, len(body)]) + body


def main():
    krc, tmp = sys.argv[1:3]
    here = os.path.dirname(os.path.abspath(__file__))
    sha = lambda m: hashlib.sha256(m).digest()
    x = 0xC9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721
    rfc = [
        (x, sha(b"sample"), 0xEFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716,
         0xF7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8),
        (x, sha(b"test"), 0xF1ABB023518351CD71D881567B1EA663ED3EFCF6C5132B354F28D3B0B7D38367,
         0x019F4113742A2B14BD25926B49C649155F267E60D3814B4C0CC84250E46F0083),
    ]
    cases = [(d, h, der(r, s)) for d, h, r, s in rfc]
    rnd = random.Random(6979)
    b32 = lambda v: v.to_bytes(32, "big")
    edge = [(d, h) for d in (1, 2, N - 1, N - 2)
            for h in (bytes(32), b32(1), b32(N - 1), b32(N), b32(N + 1), b"\xff" * 32)]
    edge += [(rnd.randrange(1, N), b32(rnd.randrange(N, 2**256))) for _ in range(8)]      # digest above n
    short = []                                                                             # r or s with a zero byte
    while len(short) < 6:
        c = rnd.randrange(1, N), rnd.randbytes(32)
        r, s = sign(*c)
        if min(r, s) < 2**247: short.append(c)
    cases += [(d, h, der(*sign(d, h))) for d, h in edge + short]
    cases += [(d, h, der(*sign(d, h))) for d, h in ((rnd.randrange(1, N), rnd.randbytes(32)) for _ in range(40))]
    for d, h, _ in cases[:2]:
        if der(*sign(d, h)) != _: sys.exit("the checker itself disagrees with RFC 6979")
    bad = [0, N, N + 5, 2**256 - 1]                                                        # not private keys

    probe, recs = os.path.join(tmp, "sign_probe"), os.path.join(tmp, "sign.recs")
    subprocess.run([krc, "--arch=" + ARCH, "--target=linux", os.path.join(here, "sign_probe.kr"), "-o", probe],
                   check=True, stdout=subprocess.DEVNULL)
    open(recs, "wb").write(b"".join(b32(d) + h for d, h, _ in cases) + b"".join(b32(d) + sha(b"") for d in bad))
    out = subprocess.run([probe, recs], capture_output=True, check=True, text=True).stdout.split("\n")[:-1]
    fails = 0
    if len(out) != len(cases) + len(bad): sys.exit(f"{len(out)} lines for {len(cases) + len(bad)} records")
    for (d, h, want), line in zip(cases, out):
        g = candidates(d, h)
        next(g)
        if line != f"{want.hex()} {b32(next(g)).hex()}":
            fails += 1
            print(f"FAIL d={d:x} h={h.hex()}\n  got  {line}\n  want {want.hex()}")
    for d, line in zip(bad, out[len(cases):]):
        if line != " ":
            fails += 1
            print(f"FAIL the invalid key {d:x} was used")

    if shutil.which("openssl"):
        f = lambda n: os.path.join(tmp, n)
        for (d, h, _), line in list(zip(cases, out))[:34:3]:
            q = mul(d)
            open(f("pub.der"), "wb").write(bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d030107034200")
                                           + b"\4" + b32(q[0]) + b32(q[1]))
            open(f("h"), "wb").write(h)
            open(f("sig"), "wb").write(bytes.fromhex(line.split(" ")[0]))
            r = subprocess.run(["openssl", "pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", f("pub.der"),
                                "-in", f("h"), "-sigfile", f("sig")], capture_output=True)
            if r.returncode != 0:
                fails += 1
                print(f"FAIL openssl refuses the signature for d={d:x}")
    print(f"{len(cases)} signatures, {len(bad)} refusals, {fails} wrong")
    sys.exit(1 if fails else 0)


main()

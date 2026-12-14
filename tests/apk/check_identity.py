#!/usr/bin/env python3
"""APK manifest strings, package names and the signing certificate: check_identity.py <krc> <scratch dir>"""
import hashlib, os, shutil, struct, subprocess, sys, zipfile

krc, tmp = sys.argv[1:3]
here = os.path.dirname(os.path.abspath(__file__))
f = lambda n: os.path.join(tmp, n)
KEY = "00000000000000000000000000000000000000000000000000000000deadbeef"    # a test key, for nothing else
# The certificate of that key. If this changes, NO user can update an app they have published: see apk_build_x509_cert.
PINNED = "802e01c8a4ec99f23ab739b824b8da15814996c51d4e7a42b088b12b5beb7205"
fails = total = 0


def check(name, got, want=True):
    global fails, total
    total += 1
    if got != want:
        fails += 1
        print(f"FAIL {name}\n  got  {got!r:.300}\n  want {want!r:.300}")


def apk(*flags, key=KEY):
    open(f("key"), "w").write(key)
    os.chmod(f("key"), 0o600)
    if os.path.exists(f("o.apk")): os.remove(f("o.apk"))
    r = subprocess.run([krc, "--emit=apk", "--arch=arm64", "--target=android", "--apk-key=" + f("key"), *flags,
                        f("a.kr"), "-o", f("o.apk")], capture_output=True)
    return r.returncode, (r.stdout + r.stderr).decode(errors="replace")


def strings():
    x = zipfile.ZipFile(f("o.apk")).read("AndroidManifest.xml")
    count, _, _, start, _ = struct.unpack_from("<IIIII", x, 16)
    out = []
    for o in struct.unpack_from(f"<{count}I", x, 36):
        n, = struct.unpack_from("<H", x, 8 + start + o)
        raw = x[10 + start + o:10 + start + o + 2 * n]
        assert x[10 + start + o + 2 * n:][:2] == b"\0\0", "no terminator"
        out.append(raw.decode("utf-16-le"))                          # strict: a lone surrogate raises
    return out


def v2_cert():
    b = open(f("o.apk"), "rb").read()
    cd, = struct.unpack_from("<I", b, b.rfind(b"PK\5\6") + 16)
    size, = struct.unpack_from("<Q", b, cd - 24)
    v = b[cd - size - 8 + 20:]
    lp = lambda b, o=0: (b[o + 4:o + 4 + struct.unpack_from("<I", b, o)[0]], o + 4 + struct.unpack_from("<I", b, o)[0])
    sd = lp(lp(lp(v)[0])[0])[0]
    return lp(lp(sd, lp(sd)[1])[0])[0]


def v1_ok():
    """openssl finds the signer's certificate by the issuer and serial number the signature names."""
    z = zipfile.ZipFile(f("o.apk"))
    for n in ("CERT.SF", "CERT.EC"): open(f(n), "wb").write(z.read("META-INF/" + n))
    r = subprocess.run(["openssl", "cms", "-verify", "-inform", "DER", "-in", f("CERT.EC"), "-content", f("CERT.SF"),
                        "-noverify", "-certsout", f("v1.pem"), "-out", os.devnull], capture_output=True)
    if r.returncode != 0: return r.stderr.decode()
    return openssl("x509", "-in", f("v1.pem"), "-outform", "DER") == v2_cert()


def openssl(*a):
    return subprocess.run(["openssl", *a], check=True, capture_output=True).stdout


def main():
    open(f("icon.png"), "wb").write(b"\x89PNG\r\n\x1a\n")
    open(f("a.kr"), "w").write("@export\nfn ANativeActivity_onCreate(u64 a, u64 s, u64 n) { }\n")

    # strings
    for label in ["Plain App", "Ωμέγα", "café", "日本語アプリ", "🚀 app 🎉", "߿ࠀ￿\U00010000\U0010ffff"]:
        rc, err = apk("--apk-label=" + label, "--apk-version-name=1.0-" + label)
        check(f"label {label!r}: builds", (rc, err if rc else ""), (0, ""))
        if rc == 0:
            s = strings()
            check(f"label {label!r}: in the manifest", (s[23], s[19]), (label, "1.0-" + label))
    for name, raw in [("stray byte", b"\xff"), ("continuation first", b"a\x80"), ("overlong", b"\xc0\xaf"),
                      ("overlong 3", b"\xe0\x80\xaf"), ("surrogate", b"\xed\xa0\x80"), ("cut short", b"a\xe2\x82"),
                      ("too large", b"\xf4\x90\x80\x80"), ("latin-1", b"caf\xe9")]:
        rc, err = apk(b"--apk-label=" + raw)
        check(f"not UTF-8, {name}", (rc, "--apk-label: not valid UTF-8" in err, os.path.exists(f("o.apk"))), (1, True, False))
        rc, err = apk(b"--apk-asset=" + os.fsencode(f("icon.png")) + b":assets/" + raw)
        check(f"asset name not UTF-8, {name}", (rc, "--apk-asset: the name in the APK is not valid UTF-8" in err, os.path.exists(f("o.apk"))), (1, True, False))
    rc, err = apk("--apk-asset=" + f("icon.png") + ":assets/Ωμέγα 🚀")
    check("asset name in UTF-8", (rc, "assets/Ωμέγα 🚀".encode() in open(f("o.apk"), "rb").read()), (0, True))
    for what, label, ok in [("32767 letters", "a" * 32767, True), ("32768 letters", "a" * 32768, False),
                            ("16383 emoji", "🚀" * 16383, True), ("16384 emoji", "🚀" * 16384, False),
                            ("32767 Greek letters", "Ω" * 32767, True)]:
        rc, err = apk("--apk-label=" + label)
        check(f"length: {what}", rc == 0, ok)
        if rc == 0 and ok: check(f"length: {what}: in the manifest", strings()[23] == label)

    # the label from a file
    for name, data, want in [("a line", "Ωμέγα\n", "Ωμέγα"), ("no line end", "🚀 app", "🚀 app"), ("CR LF", "a b\r\n", "a b"),
                             ("byte order mark", "\ufeffcafé\r\n", "café"), ("two lines", "a\nb\n", None), ("empty", "", None),
                             ("only a line end", "\n", None), ("a tab", "a\tb", None), ("not UTF-8", b"caf\xe9\n", None), ("UTF-16", "a\n".encode("utf-16-le"), None),
                             ("UTF-16 with its mark", b"\xff\xfea\0", None), ("big-endian", b"\xfe\xff\0a", None),
                             ("too long", "a" * 32768, None)]:
        open(f("label"), "wb").write(data if isinstance(data, bytes) else data.encode())
        rc, err = apk("--apk-label-file=" + f("label"))
        if want is None: check(f"label file, {name}", (rc, "--apk-label-file: " in err, os.path.exists(f("o.apk"))), (1, True, False))
        else: check(f"label file, {name}", (rc, rc == 0 and strings()[23]), (0, want))
    for order in "le", "be":
        open(f("label"), "wb").write("\ufeffΩ".encode("utf-16-" + order))
        check(f"label file, UTF-16 {order}: what to do", "save it as UTF-8" in apk("--apk-label-file=" + f("label"))[1])
    open(f("label"), "w").write("One")
    rc, err = apk("--apk-label-file=" + f("label"), b"--apk-label=\xff")
    check("--apk-label after --apk-label-file", (rc, "--apk-label: " in err), (1, True))
    rc, err = apk("--apk-label-file=" + f("none"))
    check("label file, missing", (rc, "cannot open file" in err), (1, True))

    # package names
    for pkg, ok in [("org.example.app", True), ("a.b", True), ("Org.Ex_1.a2", True), ("a." + "b" * 125, True),
                    ("a." + "b" * 126, False), ("app", False), ("", False), (".a.b", False), ("a.b.", False),
                    ("a..b", False), ("a.1b", False), ("a._b", False), ("a.b-c", False), ("a.b c", False),
                    ("org.x.Ωμ", False)]:
        rc, err = apk("--apk-pkg=" + pkg, "--apk-icon=" + f("icon.png"))
        check(f"package {pkg[:20]!r}", (rc == 0, "--apk-pkg" in err), (ok, not ok))

    # the certificate
    apk("--apk-label=One")
    one = v2_cert()
    apk("--apk-label=Two", "--apk-pkg=org.other.app", "--apk-v1")
    check("the certificate does not depend on the app", v2_cert() == one)
    check("v1 signature", v1_ok())
    check("the certificate never changes", hashlib.sha256(one).hexdigest(), PINNED)
    open(f("one.der"), "wb").write(one)
    openssl("x509", "-inform", "DER", "-in", f("one.der"), "-out", f("one.pem"))
    check("the certificate verifies", openssl("verify", "-CAfile", f("one.pem"), f("one.pem")).endswith(b": OK\n"))

    # --apk-cert: from an APK made by v2.12.0 with this key and another label, and a large one made by openssl
    open(f("old.der"), "wb").write(bytes.fromhex(open(os.path.join(here, "v2.12.0_cert.hex")).read()))
    priv = bytes.fromhex("30310201010420" + KEY + "a00a06082a8648ce3d030107")
    open(f("k.der"), "wb").write(priv)
    openssl("ec", "-inform", "DER", "-in", f("k.der"), "-out", f("k.pem"))
    san = ",".join(f"DNS:host{i}.example.org" for i in range(400))
    openssl("req", "-new", "-x509", "-key", f("k.pem"), "-sha256", "-days", "9999", "-outform", "DER", "-out", f("big.der"),
            "-set_serial", "0x7f" + "ab" * 19, "-subj", "/C=GR/O=An Organisation/OU=Apps/CN=Someone", "-addext",
            "subjectAltName=" + san)
    for name in ("old.der", "big.der"):
        der = open(f(name), "rb").read()
        rc, err = apk("--apk-cert=" + f(name), "--apk-v1", "--apk-label=New name")
        check(f"--apk-cert={name}: builds", (rc, err if rc else ""), (0, ""))
        if rc == 0:
            check(f"--apk-cert={name}: used as it is", v2_cert() == der)
            check(f"--apk-cert={name}: v1 signature", v1_ok())
    check("the large certificate is large", os.path.getsize(f("big.der")) > 8000)
    for n in range(0, len(one), 7):                                     # cut short anywhere
        open(f("cut.der"), "wb").write(one[:n])
        rc, err = apk("--apk-cert=" + f("cut.der"))
        if (rc, "--apk-cert" in err) != (1, True): check(f"--apk-cert cut at {n}", (rc, err), 1)
    open(f("cut.der"), "wb").write(one + b"\0")
    check("--apk-cert with a byte too many", apk("--apk-cert=" + f("cut.der"))[0], 1)
    rc, err = apk("--apk-cert=" + f("one.pem"))
    check("--apk-cert in PEM form", (rc, "not a DER certificate" in err), (1, True))
    rc, err = apk("--apk-cert=" + f("one.der"), key="11" * 32)
    check("--apk-cert of another key", (rc, "belongs to another key" in err), (1, True))

    # Android's own tool, where it is installed
    if shutil.which("apksigner"):
        apk("--apk-label=Ωμέγα", "--apk-min-sdk=21")
        r = subprocess.run(["apksigner", "verify", "--verbose", "--print-certs", "--min-sdk-version", "21", f("o.apk")], capture_output=True, text=True)
        check("apksigner", (r.returncode, PINNED in r.stdout, r.stdout.count("scheme (JAR signing): true") + r.stdout.count("v2): true")
                            + r.stdout.count("Scheme v2): true") > 0), (0, True, True))

    # keys that are no keys
    n = "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551"
    for k in ("00" * 32, n, "ff" * 32):
        rc, err = apk(key=k)
        check(f"key {k[:8]}", (rc, "--apk-key: not a P-256 private key" in err), (1, True))

    print(f"{total - fails}/{total} checks passed")
    sys.exit(1 if fails else 0)


main()

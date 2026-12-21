#!/usr/bin/env bash
# Regression gate for --emit=so (ELF64 ET_DYN) and --emit=apk (pure-KernRift Android APK)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KRC="${1:-$ROOT/krc}"
TMP="$(mktemp -d -t kr_apk_gate.XXXXXX)"
. "$ROOT/tests/helpers/apk_test_key.sh"; kr_apk_test_key "$TMP/xdg"
trap 'rm -rf "$TMP"' EXIT

echo "[1/4] Testing --emit=so (x86_64 live ctypes + extern GLOB_DAT + RW statics)..."
cat << 'EOF' > "$TMP/lib.kr"
extern fn strlen(uint64 s) -> uint64
extern fn dlsym(uint64 handle, uint64 sym) -> uint64

static uint64 g_counter = 100

@export
fn my_strlen() -> uint64 { return strlen("Heniokhos") }

@export
fn my_resolve() -> uint64 { return dlsym(0, "strlen") }

@export
fn bump(uint64 d) -> uint64 {
    g_counter = g_counter + d
    return g_counter
}
EOF

"$KRC" --arch=x86_64 --target=linux --emit=so "$TMP/lib.kr" -o "$TMP/libx64.so"
python3 - "$TMP/libx64.so" << 'PY'
import ctypes, sys
lib = ctypes.CDLL(sys.argv[1])
lib.my_strlen.restype = ctypes.c_uint64
lib.my_resolve.restype = ctypes.c_uint64
lib.bump.argtypes = [ctypes.c_uint64]
lib.bump.restype = ctypes.c_uint64
assert lib.my_strlen() == 9
assert lib.my_resolve() != 0
assert lib.bump(7) == 107
assert lib.bump(3) == 110
print("  PASS: x86_64 .so live dlopen + GLOB_DAT + RW static data")
PY

echo "[2/4] Testing --emit=so (arm64 Android R_AARCH64_GLOB_DAT + adrp/ldr/br stubs)..."
"$KRC" --arch=arm64 --target=android --emit=so "$TMP/lib.kr" -o "$TMP/liba64.so"
python3 - "$TMP/liba64.so" << 'PY'
import struct, subprocess, sys
so = sys.argv[1]
out = subprocess.check_output(["readelf", "-r", "--use-dynamic", so]).decode()
assert "R_AARCH64_GLOB_DA" in out and "strlen" in out and "dlsym" in out
b = open(so, "rb").read()
offs = []
for line in out.splitlines():
    if "R_AARCH64_GLOB_DA" in line:
        offs.append(int(line.split()[0], 16))
assert len(offs) == 2
for i, expected in enumerate(offs):
    off = 0x400 + i * 12
    i0, i1, i2 = struct.unpack_from("<III", b, off)
    page_delta = (((i0 >> 5) & 0x7FFFF) << 2) | ((i0 >> 29) & 3)
    imm12 = (i1 >> 10) & 0xFFF
    target = ((off >> 12) + page_delta) * 4096 + imm12 * 8
    assert target == expected and i2 == 0xD61F0200, f"stub {i}: {hex(target)} != {hex(expected)}"
print("  PASS: arm64 .so R_AARCH64_GLOB_DAT + adrp/ldr/br x16 stubs exact")
PY

echo "[3/4] Testing --emit=apk (single-ABI + dual-ABI --apk-fat + custom pkg/label/ver/perm/icon/key)..."
python3 - "$TMP/icon.png" "$TMP/key.hex" << 'PY'
import struct, zlib, sys
w, h = 16, 16
raw = b"".join(b"\x00" + b"\xf5\xbe\x2d\xff" * w for _ in range(h))
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
open(sys.argv[2], "w").write("1a2b3c4d5e6f708192a3b4c5d6e7f809112233445566778899aabbccddeeff01\n")
PY

"$KRC" --arch=arm64 --target=android --emit=apk "$ROOT/examples/android_hello_apk.kr" -o "$TMP/single.apk"
"$KRC" --emit=apk --apk-fat \
    --apk-pkg=org.heniokhos.gate \
    --apk-label=GateApp \
    --apk-version-code=9 \
    --apk-version-name=3.4 \
    --apk-perm=INTERNET \
    --apk-perm=RECORD_AUDIO \
    --apk-icon="$TMP/icon.png" \
    --apk-key="$TMP/key.hex" \
    "$ROOT/examples/android_hello_apk.kr" -o "$TMP/fat.apk"

"$KRC" --emit=apk --apk-fat --apk-min-sdk=21 \
    --apk-pkg=org.heniokhos.v1gate \
    --apk-label=V1GateApp \
    "$ROOT/examples/android_hello_apk.kr" -o "$TMP/v1v2.apk"

echo "[4/4] Running 4-way oracle (ZIP CRC + 16KiB align + AXML/ARSC + v1 PKCS#7 + v2 Merkle + OpenSSL ECDSA/X.509)..."
unzip -tq "$TMP/single.apk"
unzip -tq "$TMP/fat.apk"
unzip -tq "$TMP/v1v2.apk"

python3 - "$TMP/v1v2.apk" << 'PY'
import zipfile, subprocess, tempfile, sys
zf = zipfile.ZipFile(sys.argv[1])
for req in ("META-INF/MANIFEST.MF", "META-INF/CERT.SF", "META-INF/CERT.EC"):
    assert req in zf.namelist(), f"Missing {req}"
with tempfile.TemporaryDirectory() as td:
    open(f"{td}/CERT.SF", "wb").write(zf.read("META-INF/CERT.SF"))
    open(f"{td}/CERT.EC", "wb").write(zf.read("META-INF/CERT.EC"))
    out = subprocess.check_output([
        "openssl", "cms", "-verify", "-inform", "DER",
        "-in", f"{td}/CERT.EC", "-content", f"{td}/CERT.SF",
        "-noverify", "-out", "/dev/null"
    ], stderr=subprocess.STDOUT).decode().strip()
    assert "CMS Verification successful" in out, out
print("  PASS: Android 5.x v1 PKCS#7 CMS ECDSA verification passed!")
PY

python3 - "$TMP/single.apk" "$TMP/fat.apk" << 'PY'
import struct, hashlib, subprocess, tempfile, zipfile, sys

def verify_apk(path, expect_fat):
    apk = open(path, "rb").read()
    zf = zipfile.ZipFile(path, "r")
    names = [i.filename for i in zf.infolist()]
    for info in zf.infolist():
        lh = info.header_offset
        sig, _, _, comp, _, _, _, _, _, nlen, elen = struct.unpack_from("<IHHHHHIIIHH", apk, lh)
        assert sig == 0x04034b50 and comp == 0
        doff = lh + 30 + nlen + elen
        if info.filename.endswith(".so"):
            assert doff % 16384 == 0, f"{path}: {info.filename} not 16KiB aligned"
        else:
            assert doff % 4 == 0

    if expect_fat:
        assert "lib/arm64-v8a/libmain.so" in names
        assert "lib/x86_64/libmain.so" in names
        assert "resources.arsc" in names
        assert "res/drawable/icon.png" in names
        arsc = zf.read("resources.arsc")
        rt, rh, rs, pc = struct.unpack_from("<HHII", arsc, 0)
        assert rt == 0x0002 and rh == 12 and rs == len(arsc) and pc == 1
    else:
        assert "lib/arm64-v8a/libmain.so" in names

    # Parse AXML string pool
    axml = zf.read("AndroidManifest.xml")
    rt, rh, rs = struct.unpack_from("<HHI", axml, 0)
    assert rt == 0x0003 and rh == 8 and rs == len(axml)
    sc, _, flags, sstart, _ = struct.unpack_from("<IIIII", axml, 16)
    assert flags == 0
    offs = struct.unpack_from(f"<{sc}I", axml, 36)
    strs = []
    for o in offs:
        p = 8 + sstart + o
        sl, = struct.unpack_from("<H", axml, p)
        strs.append(axml[p+2:p+2+sl*2].decode("utf-16le"))
    if expect_fat:
        assert "org.heniokhos.gate" in strs
        assert "GateApp" in strs
        assert "3.4" in strs
        assert "android.permission.INTERNET" in strs
        assert "android.permission.RECORD_AUDIO" in strs

    # Verify APK Signature Scheme v2 + OpenSSL ECDSA P-256 + X.509 cert
    eocd_off = apk.rfind(b"PK\x05\x06")
    cd_size, cd_off = struct.unpack_from("<II", apk, eocd_off + 12)
    assert apk[cd_off - 16 : cd_off] == b"APK Sig Block 42"
    sz_t, = struct.unpack_from("<Q", apk, cd_off - 24)
    sb_off = cd_off - sz_t - 8
    sz_l, = struct.unpack_from("<Q", apk, sb_off)
    assert sz_l == sz_t
    plen, pid = struct.unpack_from("<QI", apk, sb_off + 8)
    assert pid == 0x7109871a
    v2 = apk[sb_off + 20 : sb_off + 16 + plen]

    def lp(b, o):
        n, = struct.unpack_from("<I", b, o)
        return b[o+4:o+4+n], o+4+n

    signers, _ = lp(v2, 0)
    signer, _ = lp(signers, 0)
    sd, o = lp(signer, 0)
    sigs, o = lp(signer, o)
    spki, o = lp(signer, o)
    digs, so = lp(sd, 0)
    certs, so = lp(sd, so)
    dig_item, _ = lp(digs, 0)
    top_dig, _ = lp(dig_item, 4)
    cert_der, _ = lp(certs, 0)
    sig_item, _ = lp(sigs, 0)
    sig_der, _ = lp(sig_item, 4)

    sec1 = apk[:sb_off]
    sec3 = apk[cd_off:eocd_off]
    sec4 = bytearray(apk[eocd_off:])
    struct.pack_into("<I", sec4, 16, sb_off)
    chunks = []
    for sec in (sec1, sec3, bytes(sec4)):
        for i in range(0, max(1, len(sec)), 1048576):
            ch = sec[i:i+1048576]
            chunks.append(hashlib.sha256(b"\xa5" + struct.pack("<I", len(ch)) + ch).digest())
    ref = hashlib.sha256(b"\x5a" + struct.pack("<I", len(chunks)) + b"".join(chunks)).digest()
    assert ref == top_dig

    with tempfile.TemporaryDirectory() as td:
        open(f"{td}/sd", "wb").write(sd)
        open(f"{td}/sig", "wb").write(sig_der)
        open(f"{td}/spki", "wb").write(spki)
        open(f"{td}/cert", "wb").write(cert_der)
        out = subprocess.check_output(["openssl", "dgst", "-sha256", "-verify", f"{td}/spki", "-keyform", "DER", "-signature", f"{td}/sig", f"{td}/sd"]).decode().strip()
        assert out == "Verified OK"
        cpub = subprocess.check_output(["openssl", "x509", "-inform", "DER", "-in", f"{td}/cert", "-noout", "-pubkey"])
        spub = subprocess.check_output(["openssl", "pkey", "-pubin", "-inform", "DER", "-in", f"{td}/spki", "-outform", "PEM"])
        assert cpub == spub

verify_apk(sys.argv[1], False)
verify_apk(sys.argv[2], True)
print("  PASS: single-ABI + dual-ABI fat APK 4-way oracle verified!")
PY

echo "[5/5] Testing --apk-media-service (pure-KernRift Dalvik DEX v035 + AXML FGS) + --apk-asset=..."
printf 'hello-sovereign-asset-payload\n' > "$TMP/sample.txt"
"$KRC" --emit=apk --apk-min-sdk=21 \
    --apk-pkg=com.test.mediasvc \
    --apk-label="MediaGate" \
    --apk-media-service \
    --apk-asset="$TMP/sample.txt:assets/sample.txt" \
    "$ROOT/examples/android_hello_apk.kr" -o "$TMP/media.apk" >/dev/null
unzip -tq "$TMP/media.apk"
python3 - "$TMP/media.apk" "$TMP/sample.txt" <<'PY'
import sys, struct, zipfile, hashlib, zlib

apk_path, asset_src = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(apk_path, "r") as z:
    names = set(z.namelist())
    assert "classes.dex" in names, "classes.dex missing"
    assert "assets/sample.txt" in names, "bundled --apk-asset missing"
    assert z.read("assets/sample.txt") == open(asset_src, "rb").read(), "asset payload mismatch"

    dex = z.read("classes.dex")
    assert dex[:8] == b"dex\n035\x00", f"bad DEX magic: {dex[:8]!r}"
    adler, = struct.unpack_from("<I", dex, 8)
    sha1 = dex[12:32]
    fsz, hsz, endian = struct.unpack_from("<III", dex, 32)
    assert fsz == len(dex), f"DEX file_size mismatch: {fsz} vs {len(dex)}"
    assert hsz == 0x70 and endian == 0x12345678
    assert sha1 == hashlib.sha1(dex[32:]).digest(), "DEX SHA-1 mismatch"
    assert adler == (zlib.adler32(dex[12:]) & 0xFFFFFFFF), "DEX Adler-32 mismatch"
    cls_defs_sz, = struct.unpack_from("<I", dex, 96)
    assert cls_defs_sz == 3, f"expected 3 DEX classes, got {cls_defs_sz}"
    for sym in (b"Lorg/heniokhos/KrAudioReceiver;", b"Lorg/heniokhos/KrMediaCallback;", b"Lorg/heniokhos/KrMediaService;"):
        assert sym in dex, f"missing DEX class {sym!r}"

    axml = z.read("AndroidManifest.xml")
    for perm in ("FOREGROUND_SERVICE_MEDIA_PLAYBACK", "POST_NOTIFICATIONS", "WAKE_LOCK", "org.heniokhos.KrMediaService"):
        assert perm.encode("utf-16le") in axml, f"missing {perm} in AXML"
    # Verify foregroundServiceType resource ID (0x01010599) is present in AXML resource map
    assert struct.pack("<I", 0x01010599) in axml, "missing android:foregroundServiceType (0x01010599)"
    # Verify v1 MANIFEST.MF covers classes.dex and assets/sample.txt
    mf = z.read("META-INF/MANIFEST.MF").decode()
    assert "Name: classes.dex" in mf and "Name: assets/sample.txt" in mf

print(f"  PASS: --apk-media-service (DEX v035 {len(dex)}B, 3 classes, FGS AXML) + --apk-asset= verified!")
PY

echo "[6/6] Testing APK signing (RFC 6979) + manifest strings, package names and certificates, the user's key, backup rules..."
python3 "$ROOT/tests/apk/check_sign.py" "$KRC" "$TMP"
python3 "$ROOT/tests/apk/check_identity.py" "$KRC" "$TMP"
python3 "$ROOT/tests/apk/check_key.py" "$KRC" "$TMP"
python3 "$ROOT/tests/apk/check_backup.py" "$KRC" "$TMP"

echo "ALL --emit=so AND --emit=apk REGRESSION GATES PASSED!"

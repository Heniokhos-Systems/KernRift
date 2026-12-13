#!/usr/bin/env python3
"""Text arguments of a Windows krc, in the ANSI code page and outside it: check_windows.py <krc.exe> <scratch dir> [runner ...]
The runner is wine on other systems. Everything that goes into the APK must arrive letter by letter."""
import os, shutil, struct, subprocess, sys, zipfile

krc, tmp, runner = os.path.abspath(sys.argv[1]), os.path.join(sys.argv[2], "wintest"), sys.argv[3:]
shutil.rmtree(tmp, ignore_errors=True)
os.makedirs(tmp)
os.chdir(tmp)
pe = open(krc, "rb").read(1024)
bits32 = struct.unpack_from("<H", pe, struct.unpack_from("<I", pe, 60)[0] + 4)[0] == 0x14C
fails = total = 0


def check(name, got, want=True):
    global fails, total
    total += 1
    if got != want:
        fails += 1
        print(f"FAIL {name}\n  got  {got!r:.300}\n  want {want!r:.300}")


def apk(*flags):
    if os.path.exists("o.apk"): os.remove("o.apk")
    r = subprocess.run([*runner, krc, "--emit=apk", "--arch=arm64", "--target=android", "--apk-key=key", *flags, "a.kr", "-o", "o.apk"],
                       capture_output=True, timeout=120)
    return r.returncode, (r.stdout + r.stderr).decode(errors="replace")


def strings():
    x = zipfile.ZipFile("o.apk").read("AndroidManifest.xml")
    count, _, _, start, _ = struct.unpack_from("<IIIII", x, 16)
    out = []
    for o in struct.unpack_from(f"<{count}I", x, 36):
        n, = struct.unpack_from("<H", x, 8 + start + o)
        out.append(x[10 + start + o:10 + start + o + 2 * n].decode("utf-16-le"))
    return out


open("a.kr", "w").write("@export\nfn ANativeActivity_onCreate(u64 a, u64 s, u64 n) { }\n")
open("f.bin", "wb").write(b"asset")
open("key", "w").write("0" * 56 + "deadbeef")

# ASCII; in code page 1252; a look-alike there (it was an O); in no European page (it was ??); UTF-8 read as 1252 (it was
# an e with an accent); a full-width quote (the code page has a real one for it); what quoting and splitting treats specially
for label in ["Plain App", "café", "Ω", "日本 🚀", "Ã©", "Ａ＂Ｂ c", 'a "b c" d', "back\\slash\\", 'x\\" y\\\\"z\\\\', "\ttab ", "a  b", "?"]:
    rc, err = apk("--apk-label=" + label, "--apk-version-name=1 " + label, "--apk-perm=org.x." + label, "--apk-asset=f.bin:assets/Ω日.bin")
    if "＂" in label or (bits32 and '"' in label):
        # argv is split differently then (by the code page; by the 32-bit PE's own splitter, #499): refused, never guessed
        check(f"{label!r}: refused", (rc, "cannot read this argument exactly" in err), (1, True))
        continue
    check(f"{label!r}: builds", (rc, err if rc else ""), (0, ""))
    if rc == 0:
        s = strings()
        check(f"{label!r}: label and version name", (s[23], s[19]), (label, "1 " + label))
        check(f"{label!r}: permission", "org.x." + label in s)
        check(f"{label!r}: asset name", "assets/Ω日.bin".encode() in open("o.apk", "rb").read())
open("label", "wb").write("日本 Ωμέγα café\r\n".encode())
check("label file", (apk("--apk-label-file=label")[0], strings()[23]), (0, "日本 Ωμέγα café"))
rc, err = apk("--apk-pkg=org.example.Ω")
check("a package name is ASCII, look-alikes are not", (rc, "--apk-pkg: not a package name" in err), (1, True))
drive = os.path.join(tmp, "f.bin") if os.name == "nt" else "Z:" + os.path.join(tmp, "f.bin")
for p in (drive, drive.replace("/", "\\")):
    rc, err = apk(f"--apk-asset={p}:assets/d.bin")
    check(f"asset from {p[:3]}", (rc, rc == 0 and zipfile.ZipFile("o.apk").read("assets/d.bin")), (0, b"asset"))

os.chdir("..")
shutil.rmtree(tmp)
print(f"{total - fails}/{total} checks passed")
sys.exit(1 if fails else 0)

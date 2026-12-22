#!/usr/bin/env python3
"""Text arguments of a Windows krc, in the ANSI code page and outside it: check_windows.py <krc.exe> <scratch dir> [runner ...]
The runner starts a Windows program: tests/helpers/wine/wine, or tests/windows/native_exec.sh for the laptop. Everything
that goes into the APK must arrive letter by letter, or krc must refuse."""
import atexit, os, shutil, struct, subprocess, sys, zipfile
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "helpers"))
sys.dont_write_bytecode = True   # the import below writes no helpers/__pycache__ into the checkout
import proc_group   # every start in its own process group; the Wine prefix stopped at exit (#532)

krc, tmp, runner = os.path.abspath(sys.argv[1]), os.path.abspath(os.path.join(sys.argv[2], "wintest")), sys.argv[3:]
if runner: runner[0] = os.path.abspath(shutil.which(runner[0]) or runner[0])
atexit.register(proc_group.stop_wine, runner[0] if runner else None)
shutil.rmtree(tmp, ignore_errors=True)
os.makedirs(tmp)
os.chdir(tmp)
sys.stdout.reconfigure(errors="backslashreplace")
pe = open(krc, "rb").read(1024)
bits32 = struct.unpack_from("<H", pe, struct.unpack_from("<I", pe, 60)[0] + 4)[0] == 0x14C
fails = total = 0
# Wine takes the encoding of its arguments and the ANSI code page (here 1252) from the locale
env = {**os.environ, "LC_ALL": "C.UTF-8", "WINEDLLOVERRIDES": "winedbg.exe=d"}


def check(name, got, want=True):
    global fails, total
    total += 1
    if got != want:
        fails += 1
        print(f"FAIL {name}\n  got  {got!r:.300}\n  want {want!r:.300}")


def run(*args):
    if os.path.exists("o.apk"): os.remove("o.apk")
    r = proc_group.run_group([a if os.name == "nt" else a.encode() for a in (*runner, *args)], 300, stdin=subprocess.DEVNULL, capture_output=True, env=env)
    return r.returncode, (r.stdout + r.stderr).decode(errors="replace")


BUILD = ["--emit=apk", "--arch=arm64", "--target=android", "--apk-key=key"]


def apk(*flags):
    return run(krc, *BUILD, *flags, "a.kr", "-o", "o.apk")


def raw(line):
    """krc started with exactly this command line; {} stands for the flags every build needs"""
    open("line", "wb").write(line.replace("{}", " ".join([*BUILD, "a.kr -o o.apk"])).encode("utf-16-le", "surrogatepass") + b"\0\0")
    return run(os.path.join(tmp, "raw.exe"))


def strings():
    x = zipfile.ZipFile("o.apk").read("AndroidManifest.xml")
    count, _, _, start, _ = struct.unpack_from("<IIIII", x, 16)
    out = []
    for o in struct.unpack_from(f"<{count}I", x, 36):
        n, = struct.unpack_from("<H", x, 8 + start + o)
        out.append(x[10 + start + o:10 + start + o + 2 * n].decode("utf-16-le"))
    return out


def refused(rc, err):
    return rc == 1 and "cannot read the arguments exactly" in err and not os.path.exists("o.apk")


def exact(label=None, version=None, perms=(), assets=()):
    """What is wrong in o.apk, or \"\""""
    s = strings()
    if label is not None and s[23] != label: return f"label {s[23]!r:.80}"
    if version is not None and s[19] != version: return f"version name {s[19]!r:.80}"
    if not set(perms) <= set(s): return f"permissions {[p for p in perms if p not in s]!r:.80} missing"
    z = zipfile.ZipFile("o.apk")
    # Android reads every name as UTF-8; zipfile does so only when a flag bit says it, and else as code page 437
    files = {i.filename if i.flag_bits & 0x800 else i.filename.encode("cp437").decode(): z.read(i) for i in z.infolist()}
    return "".join(f"asset {n!r:.80}" for n, f in assets if files.get(n) != open(f, "rb").read())


open("a.kr", "w").write("@export\nfn ANativeActivity_onCreate(u64 a, u64 s, u64 n) { }\n")
for f in ("f.bin", "a.bin", "b.bin", "z.bin"): open(f, "w").write("asset " + f)
open("key", "w").write("0" * 56 + "deadbeef")
shutil.copy(krc, "my krc.exe")
open("raw.kr", "w").write(r'''extern fn LoadLibraryA(u64 name) -> u64
extern fn GetProcAddress(u64 dll, u64 name) -> u64
extern fn WaitForSingleObject(u64 h, u64 ms) -> u64
extern fn GetExitCodeProcess(u64 h, u64 code) -> u64
fn main() {
    u64 fd = file_open("line", 0)
    u64 line = alloc(1 << 17)
    file_read(fd, line, 1 << 17)
    u64 app = "m\0y\0 \0k\0r\0c\0.\0e\0x\0e\0\0\0"
    u64[16] si
    u64[4] pi
    u64[1] code
    u64 i = 0
    while i < 16 { store64(si + i * 8, 0); i = i + 1 }
    store32(si, 104)
    u64 f = GetProcAddress(LoadLibraryA("kernel32.dll"), "CreateProcessW")
    if (call_ptr(f, app, line, 0, 0, 1, 0, 0, 0, si, pi) & 0xFFFFFFFF) == 0 { exit(99) }
    WaitForSingleObject(load64(pi), 0xFFFFFFFF)
    GetExitCodeProcess(load64(pi), code)
    exit(load32(code))
}
''')
# --legacy: there call_ptr passes arguments as Windows functions take them
rc, err = run(krc, "--legacy", "--arch=x86_64", "--target=windows", "--emit=pe", "raw.kr", "-o", "raw.exe")
check("the starter for raw command lines", (rc, err if rc else ""), (0, ""))

# ASCII; in code page 1252; a look-alike there (it was an O); in no European page (it was ??); UTF-8 read as 1252 (it was
# an e with an accent); a full-width quote (the code page has a real one for it); what quoting and splitting treats specially;
# as long as it gets
for label in ["Plain App", "café", "Ω", "日本 🚀", "Ã©", "Ａ＂Ｂ c", 'a "b c" d', "back\\slash\\", 'x\\" y\\\\"z\\\\', "\ttab ", "a  b", "?", "日" * 30000]:
    name = f"{label!r:.40}"
    flags = ["--apk-label=" + label, "--apk-asset=f.bin:assets/Ω日.bin"]
    if len(label) < 99: flags += ["--apk-version-name=1 " + label, "--apk-perm=org.x." + label]
    rc, err = apk(*flags)
    if bits32 and '"' in label:
        check(f"{name}: refused", refused(rc, err))       # the 32-bit PE's own splitter (#499)
    elif "＂" not in label or not refused(rc, err):         # argv may be split differently then
        check(f"{name}: builds", (rc, err if rc else ""), (0, ""))
        if rc == 0: check(name, exact(label, "1 " + label if len(label) < 99 else None, ["org.x." + label] if len(label) < 99 else [], [("assets/Ω日.bin", "f.bin")]), "")
    else: check(f"{name}: refused", True)

# Command lines as they are. The first ones are correct and must build; in the last ones the code page or the 32-bit
# splitter may split elsewhere, so that flags vanish or a file gets another one's name: refused, or exact.
for name, line, must_build, want in (
    ("quoted program name", '"C:\\a b\\krc.exe" {} --apk-label=X', True, dict(label="X")),
    ("quotes inside the program name", 'C:\\"a b"\\krc.exe {} --apk-label=X', True, dict(label="X")),
    ("tabs between arguments", 'krc\t{}\t--apk-label=X\t \t--apk-perm=a.b\t', True, dict(label="X", perms=["a.b"])),
    ("tab in quotes", 'krc {} "--apk-label=a\tb"', True, dict(label="a\tb")),
    ('"" in quotes is a quote', 'krc {} "--apk-label=a ""b c"" d" --apk-perm=a.b', True, dict(label='a "b c" d', perms=["a.b"])),
    ('"" outside quotes is nothing', 'krc {} --apk-label=a""b --apk-perm=a.b', True, dict(label="ab", perms=["a.b"])),
    ("an empty value", 'krc {} --apk-perm=a.b --apk-version-name="" --apk-label=X', True, dict(label="X", version="", perms=["a.b"])),
    ("backslashes before the last quote", 'krc {} "--apk-label=a b\\\\" --apk-perm=a.b', True, dict(label="a b\\", perms=["a.b"])),
    ("a quote open at the end", 'krc {} --apk-perm=a.b "--apk-label=a b', True, dict(label="a b", perms=["a.b"])),
    ("full-width blank in quotes", 'krc {} "--apk-label=日本　東京" --apk-perm=a.b', True, dict(label="日本　東京", perms=["a.b"])),
    ("full-width blank", "krc {} --apk-label=日本　東京 --apk-perm=a.b", False, dict(label="日本　東京", perms=["a.b"])),
    ("two permissions become one", "krc {} --apk-perm=a.＂x --apk-perm=b.y＂ --apk-perm=c.WANTED", False, dict(perms=["a.＂x", "b.y＂", "c.WANTED"])),
    ("two assets become one", "krc {} --apk-asset=a.bin:＂x --apk-asset=b.bin:y＂ --apk-asset=z.bin:WANTED", False,
     dict(assets=[("＂x", "a.bin"), ("y＂", "b.bin"), ("WANTED", "z.bin")])),
    ("flags inside a label", "krc {} --apk-label=＂x --apk-v1 --apk-perm=p.P --apk-version-name=2＂", False, dict(label="＂x", version="2＂", perms=["p.P"])),
    # two arguments become one and one becomes two, so each flag is the next one's beginning; never a correct line
    ("flags move up by one", "krc {} --apk-label=a＂ ＂ --apk-fat --apk-fat-all --apk-fat-all　--apk-fat-all", False, dict(label="(an error)")),
    # as many arguments, but others: one shorter, one as long, one the beginning of the other
    *((f"{x} and {y} change places", f'krc --apk-perm=a.＂x {x} --apk-label=b＂ {y} "--apk-label=c＂ {y} ＂" {{}}', False,
       dict(label=f"c＂ {y} ＂", perms=["a.＂x"])) for x, y in (("--apk-fat", "--apk-v1"), ("--apk-v1", "--legacy"), ("--apk-fat", "--apk-fat-all"))),
    ("escaped quotes", 'krc {} --apk-perm=a.\\"x --apk-perm=b.\\"y --apk-perm=c.WANTED', False, dict(perms=['a."x', 'b."y', "c.WANTED"])),
):
    rc, err = raw(line)
    if must_build or not refused(rc, err): check(name, (rc, exact(**want) if rc == 0 else err), (0, ""))
    else: check(name, True)
rc, err = raw("krc {} --apk-asset=f.bin:assets/x\ud83d")
check("half a surrogate pair in an asset name", (rc, "--apk-asset: the name in the APK is not valid UTF-8" in err), (1, True))

open("label", "wb").write("日本 Ωμέγα café\r\n".encode())
rc, err = apk("--apk-label-file=label")
check("label file", (rc, exact("日本 Ωμέγα café") if rc == 0 else err), (0, ""))
rc, err = apk("--apk-pkg=org.example.Ω")
check("a package name is ASCII, look-alikes are not", (rc, "--apk-pkg: not a package name" in err), (1, True))
# A file every Windows has, and Wine too: the program may run on another machine than this script
for p in ("C:/Windows/win.ini", "C:\\Windows\\win.ini"):
    rc, err = apk(f"--apk-asset={p}:assets/d.ini")
    check(f"asset from {p}", (rc, b"[mail]" in zipfile.ZipFile("o.apk").read("assets/d.ini").lower() if rc == 0 else err), (0, True))

os.chdir("..")
shutil.rmtree(tmp)
print(f"{total - fails}/{total} checks passed")
sys.exit(1 if fails else 0)

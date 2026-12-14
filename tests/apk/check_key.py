#!/usr/bin/env python3
"""The user's own APK signing key: check_key.py <krc> <scratch dir> [runner ...]
A runner (qemu-aarch64, ...) is put in front of krc, to check a krc built for another host."""
import os, re, shutil, stat, subprocess, sys, time

krc, tmp, runner = sys.argv[1], sys.argv[2], sys.argv[3:]
T = os.path.join(tmp, "keytest")
shutil.rmtree(T, ignore_errors=True)
os.makedirs(T)
f = lambda n: os.path.join(T, n)
fails = total = 0


def check(name, got, want=True):
    global fails, total
    total += 1
    if got != want:
        fails += 1
        print(f"FAIL {name}\n  got  {got!r:.500}\n  want {want!r:.500}")


def env(**kw):
    e = {k: v for k, v in os.environ.items() if k not in ("HOME", "XDG_CONFIG_HOME", "CI")}
    return {**e, **kw}


def run(*args, **kw):
    r = subprocess.run([*runner, krc, *args], capture_output=True, text=True, env=env(**kw), timeout=120)
    return r.returncode, r.stdout, r.stderr


def build(out, *flags, **kw):
    return run("--emit=apk", "--arch=arm64", "--target=android", *flags, f("a.kr"), "-o", f(out), **kw)


def sha(err):
    m = re.search(r"certificate SHA-256 ([0-9a-f]{64})$", err, re.M)
    return m and m.group(1)


open(f("a.kr"), "w").write("@export\nfn ANativeActivity_onCreate(u64 a, u64 s, u64 n) { }\n")

# made on first use, private, said once; then the same key every time
home = f("home")
os.mkdir(home)
key = os.path.join(home, ".config/kernrift/apk-signing.key")
rc, _, err = build("1.apk", HOME=home)
check("first build", (rc, "created your APK signing key: " + key in err, "BACK IT UP" in err), (0, True, True))
text = open(key).read()
check("64 hex characters and a line end", bool(re.fullmatch(r"[0-9a-f]{64}\n", text)))
check("only the user can read it", stat.S_IMODE(os.stat(key).st_mode), 0o600)
check("nor its directory", stat.S_IMODE(os.stat(os.path.dirname(key)).st_mode), 0o700)
one = sha(err)
check("the certificate is named", one is not None)
rc, _, err = build("2.apk", "--apk-label=Other", HOME=home)
check("second build", (rc, "created" in err, sha(err)), (0, False, one))
check("the key file is left alone", open(key).read(), text)
check("--apk-key-info agrees", run("--apk-key-info=" + key), (0, one + "\n", ""))
rc, _, err = build("1.apk", "--apk-key=" + key, HOME=f("nowhere"))
check("--apk-key: nothing is created or said", (rc, "note:" in err, os.path.exists(f("nowhere"))), (0, False, False))

os.chmod(key, 0o644)
rc, _, err = build("1.apk", HOME=home)
check("a key others can read: a warning", (rc, "chmod 600 " + key in err, sha(err)), (0, True, one))
os.chmod(key, 0o600)
rc, _, err = build("1.apk", HOME=home)
check("a private key: no warning", (rc, "warning: other users" in err), (0, False))
# Not a secret: what krc signed with up to v2.12.0, in every copy of that source. Nothing is signed with it any more.
OLD = "0661485490a1b8bf1b21e306dfd8605e7aec7987ffb47919c05593e3bdce04d7"
open(f("old"), "w").write(OLD)
os.chmod(f("old"), 0o600)
rc, _, err = build("1.apk", "--apk-key=" + f("old"))
check("the key that was public: a warning", (rc, "this signing key is public" in err), (0, True))
rc, _, err = build("1.apk", "--apk-key=" + key)
check("another key: no such warning", (rc, "public" in err), (0, False))

# what a key file may hold
raw = bytes(range(1, 33))
for name, data, want in (("raw", raw, None), ("hex", raw.hex(), None), ("no line end", text.strip(), one), ("upper case, 0x, blanks", " 0x" + text.upper().strip() + "\r\n \t", one),
                         ("half a hex key", text[:32], "cut off"), ("two keys", text.strip() * 2, "more than 64"), ("two lines", text + text, "more than 64"),
                         ("a word after it", text + "key", "more than 64"), ("33 raw bytes", raw + b"!", "shorter")):
    open(f("kf"), "wb").write(data if isinstance(data, bytes) else data.encode())
    rc, out, err = run("--apk-key-info=" + f("kf"))
    if want is None: want = raw_fp = globals().get("raw_fp") or out.strip()
    if len(want) == 64: check(f"key file, {name}", (rc, out), (0, want + "\n"))
    else: check(f"key file, {name}", (rc, out, want in err, f("kf") in err), (1, "", True, True))

# XDG_CONFIG_HOME, and values that are no absolute path
xdg = f("xdg")
rc, _, err = build("3.apk", HOME=home, XDG_CONFIG_HOME=xdg)
check("XDG_CONFIG_HOME", (rc, os.path.exists(xdg + "/kernrift/apk-signing.key"), sha(err) not in (None, one)), (0, True, True))
for v in ("", "relative"):
    rc, _, err = build("4.apk", HOME=home, XDG_CONFIG_HOME=v)
    check(f"XDG_CONFIG_HOME={v!r} is ignored", (rc, sha(err)), (0, one))
for kw in ({}, {"HOME": ""}, {"HOME": "relative"}):
    rc, _, err = build("5.apk", **kw)
    check(f"no home directory {kw}", (rc, "--apk-keygen" in err, os.path.exists(f("5.apk"))), (1, True, False))

# CI: never a new identity, but an existing key is used
rc, _, err = build("6.apk", HOME=f("ci"), CI="true")
check("CI without a key", (rc, "CI is set" in err, os.path.exists(f("6.apk")),
                           os.path.exists(f("ci/.config/kernrift/apk-signing.key"))), (1, True, False, False))
rc, _, err = build("6.apk", HOME=home, CI="true")
check("CI with a key", (rc, sha(err)), (0, one))

slow = 1.9 if not runner else 60       # krc gives another krc 2 seconds to finish writing a key
# a damaged key is an error and is never replaced
for name, bad in (("empty", ""), ("cut short", text[:40]), ("not hex", "x" * 65), ("zero", "0" * 64 + "\n")):
    h = f("bad")
    shutil.rmtree(h, ignore_errors=True)
    os.makedirs(h + "/.config/kernrift")
    p = h + "/.config/kernrift/apk-signing.key"
    open(p, "w").write(bad)
    rc, _, err = build("7.apk", HOME=h)
    check(f"damaged key, {name}", (rc, open(p).read() == bad, os.path.exists(f("7.apk")), p in err), (1, True, False, True))
    if len(bad) < 64: check(f"damaged key, {name}: what to do", "put your backup in its place" in err)
# no key at all: nothing to wait for, and no advice to delete it
for name in ("a raw key and a line end", "a directory"):
    os.remove(p)
    if name == "a directory": os.mkdir(p)
    else: open(p, "wb").write(raw + b"\n")
    t = time.time()
    rc, _, err = build("7.apk", HOME=h)
    check(f"{name}: not a key", (rc, "this is not a signing key" in err, "delete" in err, p in err, time.time() - t < slow), (1, True, False, True, True))
os.rmdir(p)
h2 = f("filedir")
os.makedirs(h2 + "/.config")
open(h2 + "/.config/kernrift", "w").close()
t = time.time()
rc, _, err = build("7.apk", HOME=h2)
check("~/.config/kernrift is a file", (rc, "is not a directory" in err, h2 + "/.config/kernrift/" in err, time.time() - t < slow), (1, True, True, True))
open(p, "wb").write(raw)
rc, _, err = build("7.apk", HOME=h)
check("a raw key, as --apk-key takes", (rc, sha(err)), (0, raw_fp))
os.chmod(p, 0)
if os.getuid() != 0:
    rc, _, err = build("7.apk", HOME=h)
    check("unreadable key", (rc, "cannot read your signing key" in err), (1, True))
    rc, _, err = build("7.apk", HOME=h, CI="true")
    check("unreadable key, CI", (rc, "cannot read your signing key" in err), (1, True))
ro = f("ro")
os.makedirs(ro)
os.chmod(ro, 0o500)
if os.getuid() != 0:
    rc, _, err = build("7.apk", HOME=ro)
    check("a home that cannot be written", (rc, "cannot create a signing key" in err), (1, True))
os.chmod(ro, 0o700)

# --apk-keygen
rc, out, err = run("--apk-keygen=" + f("k"))
check("--apk-keygen", (rc, bool(re.fullmatch(r"[0-9a-f]{64}\n", out)), stat.S_IMODE(os.stat(f("k")).st_mode)), (0, True, 0o600))
before = open(f("k")).read()
rc, _, err = run("--apk-keygen=" + f("k"))
check("--apk-keygen never overwrites", (rc, "never overwritten" in err, open(f("k")).read() == before), (1, True, True))
rc, _, err = run("--apk-keygen=" + f("no/such/k"))
check("--apk-keygen in no directory", (rc, "cannot create the file" in err), (1, True))
os.symlink(f("target"), f("link"))
rc, _, err = run("--apk-keygen=" + f("link"))
check("--apk-keygen does not follow a link", (rc, os.path.exists(f("target"))), (1, False))
keys = set()
for i in range(20):
    run("--apk-keygen=" + f(f"r{i}"))
    keys.add(open(f(f"r{i}")).read())
check("20 keys, all different", len(keys), 20)
rc, _, err = build("8.apk", "--apk-key=" + f("missing"), HOME=home)
check("a mistyped --apk-key makes no key", (rc, os.path.exists(f("missing"))), (1, False))

# several first builds at once agree on one key
for rnd in range(5):
    h = f(f"race{rnd}")
    os.mkdir(h)
    ps = [subprocess.Popen([*runner, krc, "--emit=apk", "--arch=arm64", "--target=android", f("a.kr"), "-o", f(f"race{i}.apk")],
                           env=env(HOME=h), stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True) for i in range(8)]
    errs = [p.communicate(timeout=120)[1] for p in ps]
    check(f"race {rnd}: all succeed", [p.returncode for p in ps], [0] * 8)
    check(f"race {rnd}: one certificate, created once", (len({sha(e) for e in errs}), sum("created" in e for e in errs)), (1, 1))

# a build that finds the file while another krc is writing it waits for the rest
for part in ("", text[:20]):
    h = f("slow")
    shutil.rmtree(h, ignore_errors=True)
    os.makedirs(h + "/.config/kernrift")
    p = h + "/.config/kernrift/apk-signing.key"
    open(p, "w").write(part)
    b = subprocess.Popen([*runner, krc, "--emit=apk", "--arch=arm64", "--target=android", f("a.kr"), "-o", f("slow.apk")],
                         env=env(HOME=h), stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    time.sleep(0.7)
    check("slow writer: still waiting", b.poll(), None)
    with open(p, "a") as o: o.write(text[len(part):])
    err = b.communicate(timeout=120)[1]
    check("slow writer: the same key", (b.returncode, sha(err)), (0, one))

# the key reaches the disk before krc says it exists: the file, then the directory that names it
if not runner and shutil.which("strace"):
    r = subprocess.run(["strace", "-e", "trace=open,openat,write,fsync", krc, "--apk-keygen=" + f("synced")], capture_output=True, text=True, env=env())
    if r.returncode == 0:
        calls = re.sub(r"\s*=\s.*", "", r.stderr[r.stderr.index(f("synced")):], flags=re.M)
        names = re.findall(r"^(open|write|fsync)(?:at)?\(", calls, re.M)
        check("written, synced, directory synced, then reported", names[:5], ["write", "fsync", "open", "fsync", "open"])
        check("the directory", T + '/"' in calls)

shutil.rmtree(T)
print(f"{total - fails}/{total} checks passed")
sys.exit(1 if fails else 0)

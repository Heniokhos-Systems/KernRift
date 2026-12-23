#!/usr/bin/env python3
"""--apk-backup-*: what Android's backup takes along. check_backup.py <krc> <scratch dir> [--like <krc> [runner ...]]
The files krc writes are read here by a parser that shares nothing with it, and followed as Android does: manifest attribute,
resource id, the configuration for the API level, the file, its elements. With --like: <krc>, started by the runner (qemu,
wine), writes the same bytes as the other krc."""
import atexit, hashlib, os, shutil, struct, subprocess, sys, zipfile
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "helpers"))
sys.dont_write_bytecode = True   # the import below writes no helpers/__pycache__ into the checkout
import proc_group   # every start in its own process group; the Wine prefix stopped at exit (#532)

krc, tmp, runner = os.path.abspath(sys.argv[1]), os.path.join(os.path.abspath(sys.argv[2]), "backuptest"), sys.argv[5:]
like = os.path.abspath(sys.argv[4]) if sys.argv[3:4] == ["--like"] else None
atexit.register(proc_group.stop_wine, runner[0] if runner else None)
helper = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "helpers/apk_check.py")
fails = total = 0
shutil.rmtree(tmp, ignore_errors=True)
os.makedirs(tmp)
os.chdir(tmp)
env = {**os.environ, "LC_ALL": "C.UTF-8"}


def check(name, got, want=True):
    global fails, total
    total += 1
    if got != want:
        fails += 1
        print(f"FAIL {name}\n  got  {got!r:.600}\n  want {want!r:.600}")


def finish(note=""):
    shutil.rmtree(tmp, ignore_errors=True)
    print(f"{total - fails}/{total} checks passed{note}")
    sys.exit(1 if fails else 0)


def need(ok, what):
    if not ok: raise ValueError(what)


def run(*args, who=None, out="o.apk"):
    """(exit status, the first error line, whether an APK was written)"""
    if os.path.exists(out): os.remove(out)
    r = proc_group.run_group([*(runner if who is None else ()), who or krc, *args], 300, stdin=subprocess.DEVNULL, capture_output=True, env=env)
    err = [l for l in r.stderr.decode(errors="replace").splitlines() if l.startswith("error: ")]
    return r.returncode, err[0] if err else "", os.path.exists(out)


def apk(*flags, arch="--arch=arm64", **kw):
    return run("--emit=apk", *([arch] if arch else []), "--apk-key=key", *flags, "a.kr", "-o", "o.apk", **kw)


# ---- readers ----
def pool(b, o):
    kind, head, size, n, styles, flags, start, _ = struct.unpack_from("<HHIIIIII", b, o)
    need((kind, head, styles, flags) == (1, 28, 0, 0) and start == 28 + 4 * n and size % 4 == 0, "string pool header")
    out, at = [], 0
    for off in struct.unpack_from(f"<{n}I", b, o + 28):
        need(off == at, "a string does not start where the last one ended")
        p = o + start + off
        k, = struct.unpack_from("<H", b, p)
        need(k < 0x8000 and b[p + 2 + 2 * k:p + 4 + 2 * k] == b"\0\0", "string length")
        out.append(b[p + 2:p + 2 + 2 * k].decode("utf-16-le"))
        at += 4 + 2 * k
    need(0 <= size - start - at < 4, "string pool size")
    return out, o + size


def xml(b):
    """The document as (name, {attribute: value}, [children]); a value is a string or (type, data). Also the attribute ids."""
    need(struct.unpack_from("<HHI", b) == (3, 8, len(b)), "xml header")
    s, o = pool(b, 8)
    ids, root, stack, spaces = (), None, [], 0
    while o < len(b):
        kind, head, size = struct.unpack_from("<HHI", b, o)
        need(size >= 8 and size % 4 == 0 and o + size <= len(b), "xml chunk size")             # >= its header (#548)
        if kind == 0x180:
            ids = struct.unpack_from(f"<{(size - 8) // 4}I", b, o + 8)
            need(list(ids) == sorted(set(ids)), "the resource map is not in order")
        elif kind in (0x100, 0x101):
            need((s[struct.unpack_from("<I", b, o + 16)[0]], s[struct.unpack_from("<I", b, o + 20)[0]]) == ("android", NS), "namespace")
            spaces += 1 if kind == 0x100 else -1
        elif kind == 0x102:
            ns, name, start, each, count = struct.unpack_from("<IIHHH", b, o + 16)
            need((ns, start, each, size) == (NONE, 20, 20, 36 + 20 * count), "start element")
            attrs, last = {}, 0
            for i in range(count):
                ans, an, raw, vs, _, vt, v = struct.unpack_from("<IIIHBBI", b, o + 36 + 20 * i)
                need(vs == 8 and (raw == v if vt == 3 else raw == NONE), "attribute value")
                if ans != NONE:
                    need(s[ans] == NS and an < len(ids), "attribute without an id")
                    need(ids[an] > last, f"attribute ids out of order in {s[name]}")     # Android looks them up in order
                    last = ids[an]
                key = s[an] if ans == NONE else (s[an], ids[an])
                need(key not in attrs, "an attribute twice")
                attrs[key] = s[v] if vt == 3 else (vt, v)
            e = (s[name], attrs, [])
            if stack: stack[-1][2].append(e)
            else:
                need(root is None, "two roots")
                root = e
            stack.append(e)
        elif kind == 0x103:
            need(size == 24 and stack.pop()[0] == s[struct.unpack_from("<I", b, o + 20)[0]], "end element")
        else: need(False, f"xml chunk {kind:#x}")
        o += size
    need(root and not stack and not spaces, "an open element")
    return root


def table(b):
    """{resource id: {minimum API level: file}}, {id: what its value depends on}, the package"""
    need(struct.unpack_from("<HHII", b) == (2, 12, len(b), 1), "table header")
    files, p = pool(b, 12)
    kind, head, size, pid = struct.unpack_from("<HHII", b, p)
    need((kind, head, p + size, pid) == (0x200, 288, len(b), 0x7F), "package header")
    name = b[p + 12:p + 268].decode("utf-16-le").rstrip("\0")
    ts, pub_t, ks, pub_k, off = struct.unpack_from("<IIIII", b, p + 268)
    types, o = pool(b, p + ts)
    need(o == p + ks, "key strings")
    keys, o = pool(b, p + ks)
    need((pub_t, pub_k, off) == (len(types), len(keys), 0), "public types and keys")
    values, flags, names, n = {}, {}, {}, {}
    while o < len(b):
        kind, head, size, t, r0, r1, count = struct.unpack_from("<HHIBBHI", b, o)
        need(size >= 16 and size % 4 == 0 and o + size <= len(b) and 1 <= t <= len(types) and r0 == r1 == 0, "type chunk")   # >= its header (#548)
        if kind == 0x202:
            need(head == 16 and size == 16 + 4 * count and t not in n, "type spec")
            n[t] = count
            for i in range(count): flags[0x7F000000 | t << 16 | i] = struct.unpack_from("<I", b, o + 16 + 4 * i)[0]
        else:
            need((kind, head, n.get(t)) == (0x201, 84, count), "type")
            start, csize = struct.unpack_from("<II", b, o + 16)
            config = b[o + 24:o + 84]
            sdk, = struct.unpack_from("<H", config, 20)
            need(csize == 64 and config == bytes(20) + struct.pack("<H", sdk) + bytes(38), "configuration")
            need(start == 84 + 4 * count, "entries")
            for i, e in enumerate(struct.unpack_from(f"<{count}I", b, o + 84)):
                if e == NONE: continue
                es, ef, key, vs, vr, vt, v = struct.unpack_from("<HHIHBBI", b, o + start + e)
                need((es, ef, vs, vr, vt) == (8, 0, 8, 0, 3) and start + e + 16 <= size, "entry")
                rid = 0x7F000000 | t << 16 | i
                need(names.setdefault(rid, f"{types[t - 1]}/{keys[key]}") == f"{types[t - 1]}/{keys[key]}", "two names for one id")
                need(sdk not in values.setdefault(rid, {}), "a value twice")
                values[rid][sdk] = files[v]
        o += size
    for rid, v in values.items(): need(flags[rid] == (0x400 if len(v) > 1 else 0), f"spec flags of {rid:#x}: {flags[rid]:#x}")
    return values, names, name


NONE, NS = 0xFFFFFFFF, "http://schemas.android.com/apk/res/android"
ICON, FULL, RULES = ("icon", 0x01010002), ("fullBackupContent", 0x010104EB), ("dataExtractionRules", 0x0101063E)
BACKUP = "res/xml/backup.xml", "res/xml-v28/backup.xml", "res/xml/extraction.xml"


def rules(excludes=(), secret=None, transfer=False):
    """What each file must say"""
    inc = lambda d, p, **kw: ("include", {"domain": d, "path": p, **kw}, [])
    files = [inc("file", ".")]
    out = [("exclude", {"domain": "file", "path": e}, []) for e in excludes]
    key = [inc("root", secret)] if secret else []
    v28 = [inc("root", secret, requireFlags="clientSideEncryption")] if secret else []
    if transfer: v28.append(inc("root", secret, requireFlags="deviceToDeviceTransfer"))
    cloud = {"disableIfNoEncryptionCapabilities": "true"} if secret else {}
    return (("full-backup-content", {}, files + out), ("full-backup-content", {}, files + v28 + out),
            ("data-extraction-rules", {}, [("cloud-backup", cloud, files + key + out), ("device-transfer", {}, files + (key if transfer else []) + out)]))


def canon(e):
    """An element without the order of its attributes and children, which says nothing in these files"""
    return e[0], sorted(e[1].items()), sorted(map(canon, e[2]))


def read():
    z = zipfile.ZipFile("o.apk")
    return {i.filename: z.read(i) for i in z.infolist()}


def follow(entries, attribute, sdk):
    """The file an <application> attribute leads to on a device of this API level"""
    app = [c for c in xml(entries["AndroidManifest.xml"])[2] if c[0] == "application"][0]
    vt, rid = app[1][attribute]
    need(vt == 1, "not a reference")
    values = table(entries["resources.arsc"])[0][rid]
    return values[max(v for v in values if v <= sdk)]


def has_text(data, text):
    return text.encode() in data or text.encode("utf-16-le") in data


def check_rules(name, entries, excludes=(), secret=None, transfer=False):
    try:
        old, v28, new = rules(excludes, secret, transfer)
        for sdk in (21, 23, 27, 28, 30, 31, 34, 37):
            path = follow(entries, FULL, sdk)
            check(f"{name}: fullBackupContent on {sdk}", path, BACKUP[sdk >= 28])
            check(f"{name}: what it says on {sdk}", canon(xml(entries[path])), canon(v28 if sdk >= 28 else old))
            check(f"{name}: dataExtractionRules on {sdk}", follow(entries, RULES, sdk), BACKUP[2])
        check(f"{name}: extraction.xml", canon(xml(entries[BACKUP[2]])), canon(new))
        if secret:
            # Below 28 Android ignores the conditions on an <include>: nothing there may name the secret
            check(f"{name}: the secret by API level", [has_text(entries[p], secret) for p in BACKUP], [False, True, True])
            check(f"{name}: not elsewhere", [n for n in entries if has_text(entries[n], secret)], list(BACKUP[1:]))
        # Android 17 backs an app up to another platform only when it has this section
        check(f"{name}: no cross-platform transfer", [n for n in entries if has_text(entries[n], "cross-platform")], [])
    except (ValueError, KeyError, IndexError, struct.error) as e:
        check(f"{name}: {type(e).__name__}", str(e), "no error")


open("key", "w").write("0" * 56 + "deadbeef\n")
os.chmod("key", 0o600)
open("a.kr", "w").write("@export\nfn ANativeActivity_onCreate(u64 a, u64 s, u64 n) { }\n")
open("icon.png", "wb").write(b"\x89PNG\r\n\x1a\n")
open("f.bin", "wb").write(b"f\n")
EX, SECRET, MOVE = "--apk-backup-exclude=", "--apk-backup-secret=", "--apk-backup-secret-transfer"
KEY = "signing/apk-signing.key"
LONG = [f"{i}/" + "e" * 198 for i in range(8)]
MOST = ["--apk-fat-all", "--apk-min-sdk=21", "--apk-media-service", "--apk-icon=icon.png", *[f"--apk-asset=f.bin:assets/{i}" for i in range(16)],
        *[f"--apk-perm=P{i}" for i in range(12)], *[EX + e for e in LONG], SECRET + "s/" + "k" * 198, MOVE, "--apk-label=" + "L" * 20000]

if like:
    for name, flags in [("small", [EX + "std", SECRET + KEY]), ("the most", MOST)]:
        check(f"{name}: builds", apk(*flags, arch=None if flags is MOST else "--arch=arm64"), (0, "", True))
        got = hashlib.sha256(open("o.apk", "rb").read()).hexdigest() if os.path.exists("o.apk") else ""
        apk(*flags, arch=None if flags is MOST else "--arch=arm64", who=like)
        check(f"{name}: the same bytes", got, hashlib.sha256(open("o.apk", "rb").read()).hexdigest())
    check("a..b", apk(EX + "a..b")[::2], (1, False))
    finish()

# ---- what is written ----
apk()
plain = read()
check("without the options", [n for n in plain if n.startswith("res")], [])
bare = xml(plain["AndroidManifest.xml"])
for name, flags, args in [
        ("one exclude", [EX + "std"], {"excludes": ["std"]}),
        ("a secret", [SECRET + KEY], {"secret": KEY}),
        ("a secret that may be transferred", [MOVE, SECRET + KEY], {"secret": KEY, "transfer": True}),
        ("all", [EX + "std", SECRET + KEY, EX + "a b/c.kr", MOVE], {"excludes": ["std", "a b/c.kr"], "secret": KEY, "transfer": True}),
        ("8 excludes", [EX + e for e in LONG], {"excludes": LONG})]:
    for icon in ([], ["--apk-icon=icon.png"]):
        check(f"{name} {icon}: builds", apk(*flags, *icon), (0, "", True))
        if not os.path.exists("o.apk"): continue
        e = read()
        check_rules(f"{name} {icon}", e, **args)
        check(f"{name} {icon}: files", sorted(e), sorted([*plain, "resources.arsc", *BACKUP, *(["res/drawable/icon.png"] if icon else [])]))
        check(f"{name} {icon}: names", table(e["resources.arsc"])[1:], ({**({0x7F010000: "drawable/icon"} if icon else {}),
              0x7F020000: "xml/backup", 0x7F020001: "xml/extraction"}, "org.heniokhos.app"))
        if icon: check(f"{name}: the icon", [follow(e, ICON, sdk) for sdk in (21, 28, 37)], ["res/drawable/icon.png"] * 3)
        m = xml(e["AndroidManifest.xml"])
        app = [c for c in m[2] if c[0] == "application"][0][1]
        for a in (FULL, RULES, *([ICON] if icon else [])): app.pop(a, None)
        check(f"{name} {icon}: the rest of the manifest", m, bare)

MORE = [EX + "std", SECRET + KEY]
apk("--apk-media-service", "--apk-perm=INTERNET")
before = xml(read()["AndroidManifest.xml"])
apk("--apk-media-service", "--apk-perm=INTERNET", *MORE)
m = xml(read()["AndroidManifest.xml"])
check_rules("media service", read(), ["std"], KEY)
app = [c for c in m[2] if c[0] == "application"][0][1]
check("media service: both attributes", [app.pop(FULL, None), app.pop(RULES, None)], [(1, 0x7F020000), (1, 0x7F020001)])
check("media service: the rest of the manifest", m, before)
check("media service: its type", [c[1].get(("foregroundServiceType", 0x01010599)) for a in m[2] for c in a[2] if c[0] == "service"], [(0x11, 2)])

for size in (16000, 20000, 32767):                                      # the manifest's buffer grows: the files have their own
    check(f"label of {size}", apk("--apk-label=" + "L" * size, *MORE), (0, "", True))
    check_rules(f"label of {size}", read(), ["std"], KEY)

check("the most: builds", apk(*MOST, arch=None), (0, "", True))
check("the most: 30 entries", len(read()), 30)
check_rules("the most", read(), LONG, "s/" + "k" * 198, True)
for flags in (MOST, [*MORE, "--apk-v1"], MORE):
    apk(*flags, arch=None if flags is MOST else "--arch=arm64")
    r = subprocess.run([sys.executable, "-I", helper, "o.apk", *(["--v1"] if flags is not MORE else []), *[a for n in BACKUP for a in ("--has", n)]], capture_output=True, text=True)
    check(f"signatures and ZIP structure, {len(flags)} options", r.stdout, "OK\n")

# ---- paths ----
for p in ("files2/key", "cache2/x", "filesx", "library", "shared_prefs/x.xml", "databases/x", "databases2", "shared_prefs2", ".hidden", "a.b/.c", "x" * 200): check(f"secret {p[:20]}", apk(SECRET + p), (0, "", True))
for p in ("files", ".hidden", "a.b", "a/.b/c.", "x" * 200): check(f"exclude {p[:20]}", apk(EX + p), (0, "", True))
REL = "the path must be relative, without `.`, `..`, `//` or a `/` at its end"
SIGNS = "only printable ASCII characters other than < > & \" ' \\ are allowed"
for opt in (EX, SECRET):
    bad = [("", "the path is empty"), ("x" * 201, "longer than 200 bytes")]
    bad += [(p, REL) for p in ("/a", "/", ".", "./a", "a/.", "a/./b", "..", "../a", "a/..", "a/../b", "a..b", "..a", "a//b", "a/")]
    bad += [(p, SIGNS) for p in ("a<", "a>", "a&b", 'a"', "a'", "a\\b", "a\tb", "a\nb", "a\x7f", "é", "Ω/x")]
    bad += [(p, "Android takes `*` for a part of the name, not for a wildcard") for p in ("*", "*.apk", "a/*", "a*b")]
    for p, why in bad:
        rc, err, out = apk(opt + p)
        check(f"{opt}{p[:20]!r}", (rc, err.startswith(f"error: {opt[:-1]}: {why}"), out), (1, True, False))
for p in ("files", "files/a", "no_backup/k", "no_backup", "cache/x", "code_cache/x", "lib", "lib/x"):
    check(f"secret {p}", apk(SECRET + p), (1, f"error: --apk-backup-secret: Android backs up files/ by other rules, and no_backup/, cache/, code_cache/ and lib/ never: '{p}'", False))
for p in ("databases", "shared_prefs"):
    check(f"secret {p}", apk(SECRET + p), (1, f"error: --apk-backup-secret: Android does not back up this directory as a whole; name a file in it: '{p}'", False))
    check(f"exclude {p}", apk(EX + p), (0, "", True))

# ---- options ----
ONLY = "error: --apk-backup-exclude, --apk-backup-secret and --apk-backup-secret-transfer are only for --emit=apk"
check("a second secret", apk(SECRET + "a", SECRET + "a"), (1, "error: --apk-backup-secret: there can be only one: 'a'", False))
check("a ninth exclude", apk(*[f"{EX}{i}" for i in range(9)]), (1, "error: --apk-backup-exclude: at most 8 paths; refusing the 9th: '8'", False))
check("an exclude twice", apk(EX + "a", EX + "b", EX + "a"), (1, "error: --apk-backup-exclude: this path is excluded already: 'a'", False))
check("a transfer without a secret", apk(MOVE, EX + "a"), (1, "error: --apk-backup-secret-transfer needs --apk-backup-secret", False))
check("a value for the transfer", apk(SECRET + "a", MOVE + "=1"), (1, f"error: unknown option '{MOVE}=1'", False))
for o in ("--apk-backup-exclude", "--apk-backup-secret", "--apk-backup"): check(o, apk(o), (1, f"error: unknown option '{o}'", False))
for o in (EX + "std", SECRET + "a"):
    check(f"{o}: an executable", run("--arch=arm64", o, "a.kr", "-o", "o.apk"), (1, ONLY, False))
    check(f"{o}: a later --emit=", run("--emit=apk", o, "--emit=so", "--arch=arm64", "a.kr", "-o", "o.apk"), (1, ONLY, False))
    check(f"{o}: check", run("check", o, "a.kr"), (1, ONLY, False))
    check(f"{o}: check --emit=apk", run("check", "--emit=apk", o, "a.kr"), (1, ONLY, False))
    check(f"{o}: a fat binary", run(o, "a.kr", "-o", "o.apk"), (1, ONLY, False))
for o in (EX + "std", SECRET + "a", MOVE):
    check(f"{o}: a new key", run("--apk-keygen=new.key", o, out="new.key"), (1, ONLY, False))
    check(f"{o}: a key's certificate", run("--emit=apk", o, "--apk-key-info=key"), (1, ONLY, False))
check("the transfer alone, not an APK", run("--arch=arm64", MOVE, "a.kr", "-o", "o.apk"), (1, ONLY, False))

# ---- names ----
for n in (*BACKUP, "resources.arsc"):
    check(f"an asset named {n}", apk("--apk-asset=f.bin:" + n, EX + "std"), (1, f"error: --apk-asset: the APK has a file of this name already: '{n}'", False))
    check(f"{n} is free otherwise", apk("--apk-asset=f.bin:" + n), (0, "", True))

# ---- old option sets: the bytes of v2.12.1 ----
PINS = {                                                                # the first half of their SHA-256
    "plain": ["299ec1b145ec0aa5e4ad524ffd569fd5", None],
    "icon": ["020aa72535bc9de60517b40fe9a63644", "2576d65c4330d00b8acbaf0e48d25453"],
    "media": ["cd7affba37ad06bdfa6572a5a46560f4", None],
    "all": ["274ed04ff754c1889b6f74497e8c2fea", "cfe9c1ac2051e4ea496b612c7e83b6fa"]}
for name, flags in [("plain", []), ("icon", ["--apk-icon=icon.png"]), ("media", ["--apk-media-service"]),
                    ("all", ["--apk-media-service", "--apk-icon=icon.png", "--apk-min-sdk=21", "--apk-label=Ωμέγα", "--apk-pkg=org.example.app", *[f"--apk-perm=P{i}" for i in range(12)]])]:
    apk(*flags)
    e = read()
    got = [hashlib.sha256(e[n]).hexdigest()[:32] if n in e else None for n in ("AndroidManifest.xml", "resources.arsc")]
    check(f"{name}: as v2.12.1 wrote it", got, PINS.get(name))

# ---- Android's own reader, where it is installed ----
tool = shutil.which("aapt2")
for sdk in filter(None, (os.environ.get("ANDROID_HOME"), os.environ.get("ANDROID_SDK_ROOT"), os.path.expanduser("~/android-sdk"))):
    d = os.path.join(sdk, "build-tools")
    for v in sorted(os.listdir(d)) if not tool and os.path.isdir(d) else ():
        if os.access(os.path.join(d, v, "aapt2"), os.X_OK): tool = os.path.join(d, v, "aapt2")
if not tool: finish("; aapt2 is not installed, so it did not read the files")
for icon in ([], ["--apk-icon=icon.png"]):
    apk(*MORE, MOVE, *icon)
    a = lambda *args: subprocess.run([tool, "dump", *args], capture_output=True, text=True)
    r = a("resources", "o.apk")
    check("aapt2: the table", (r.returncode, r.stderr, [w in r.stdout for w in ("resource 0x7f020000 xml/backup", "(v28) (file) res/xml-v28/backup.xml",
          "resource 0x7f020001 xml/extraction", "() (file) res/xml/extraction.xml")], "resource 0x7f010000 drawable/icon" in r.stdout), (0, "", [True] * 4, bool(icon)))
    for n in BACKUP:
        r = a("xmltree", "--file", n, "o.apk")
        check(f"aapt2: {n}", (r.returncode, r.stderr, r.stdout.count("E: include"), KEY in r.stdout), (0, "", {BACKUP[0]: 1, BACKUP[1]: 3, BACKUP[2]: 4}[n], n != BACKUP[0]))
    r = a("badging", "o.apk")
    check("aapt2: badging", (r.returncode, r.stderr), (0, ""))
finish("; aapt2 agrees")

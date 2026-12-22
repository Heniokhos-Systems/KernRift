#!/usr/bin/env python3
"""Options krc does not know are refused, and nothing is written (#533): check_options.py <krc> <scratch dir> [runner ...]
A runner (qemu-aarch64, wine, ...) is put in front of krc, to check a krc built for another host."""
import atexit, os, re, shutil, subprocess, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "helpers"))
sys.dont_write_bytecode = True   # the import below writes no helpers/__pycache__ into the checkout
import proc_group   # every start in its own process group; the Wine prefix stopped at exit (#532)

krc, tmp, runner = os.path.abspath(sys.argv[1]), os.path.join(os.path.abspath(sys.argv[2]), "opttest"), sys.argv[3:]
atexit.register(proc_group.stop_wine, runner[0] if runner else None)
src = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src/main.kr")
fails = total = 0


def check(name, got, want=True):
    global fails, total
    total += 1
    if got != want:
        fails += 1
        print(f"FAIL {name}\n  got  {got!r:.400}\n  want {want!r:.400}")


def run(*args, argv0=None):
    """(exit status, first line of stderr, files written) of krc run in a directory with three sources"""
    shutil.rmtree(tmp, ignore_errors=True)
    os.makedirs(os.path.join(tmp, "b=1"))
    for n, text in SOURCES.items(): open(os.path.join(tmp, n), "w").write(text)
    r = proc_group.run_group([*runner, krc, *args] if argv0 is None else [argv0, *args], 300, executable=None if argv0 is None else krc,
                             cwd=tmp, stdin=subprocess.DEVNULL, capture_output=True)
    err = [l for l in r.stderr.decode(errors="replace").splitlines() if l.startswith("error: ")]
    files = {os.path.relpath(os.path.join(d, n), tmp) for d, _, names in os.walk(tmp) for n in names}
    return r.returncode, err[0] if err else "", sorted(files - set(SOURCES))


def finish():
    shutil.rmtree(tmp, ignore_errors=True)
    print(f"{total - fails}/{total} checks passed")
    sys.exit(1 if fails else 0)


SOURCES = {"a.kr": "fn main() { exit(0) }\n", "bad.kr": "fn main() { nothere() }\n", "-x.kr": "fn main() { exit(0) }\n"}
ARCH = "--arch=x86_64"


def refused(name, message, *args):
    check(name, run(*args), (1, "error: " + message, []))


def unknown(opt):
    refused(f"{opt!r}", f"unknown option '{opt}'", ARCH, opt, "a.kr", "-o", "out")


OPTIONS = ["--bogus", "-O0", "-", "--", "--apk-name=App"]
wine = krc.endswith(".exe")                                     # every start takes seconds there: only what differs by host
if not wine:
    OPTIONS += """--bogus=1 -x -x=1 --O1 --- -x.kr --arch --archs=arm64 --emits=obj --versions --version=1 --helpme -help -ww -g2 -cc --irr
                  --O00 --apk-key --targets --fixx --cix --promoted --legacy=1 --debug=1 --test-nothing --apk-fat-arm64""".split()
for opt in OPTIONS: unknown(opt)
refused("an empty argument", "an argument is empty", ARCH, "", "a.kr", "-o", "out")
refused("two sources", "more than one source file: 'bad.kr' and 'a.kr'", ARCH, "bad.kr", "a.kr", "-o", "out")
check("a build", run(ARCH, "a.kr", "-o", "out"), (0, "", ["out"]))
if wine: finish()
refused("after the source", "unknown option '--bogus'", ARCH, "a.kr", "-o", "out", "--bogus")
refused("with check", "unknown option '--bogus'", "check", "--bogus", "a.kr")
refused("with fmt", "unknown option '--bogus'", "fmt", "a.kr", "--bogus")
refused("with lc --fix", "unknown option '--dry-runn'", "lc", "--fix", "--dry-runn", "a.kr")
refused("no proposal is promoted", "unknown option '--promoted'", "lc", "--promoted", "tail_call_intrinsic")
refused("no key is made", "unknown option '--bogus'", "--apk-keygen=new.key", "--bogus")
refused("no key is shown", "unknown option '--bogus'", "--apk-key-info=a.kr", "--bogus")
for a, b in (("--apk-keygen=1.key", "--apk-keygen=2.key"), ("--apk-keygen=1.key", "--apk-key-info=a.kr"), ("--apk-key-info=a.kr", "--apk-keygen=1.key")):
    refused(f"{a} {b}", "--apk-keygen= and --apk-key-info= work on one key file at a time", a, b)
refused("check of two sources", "more than one source file: 'bad.kr' and 'a.kr'", "check", "bad.kr", "a.kr")
refused("a source twice", "more than one source file: 'a.kr' and 'a.kr'", ARCH, "a.kr", "-o", "out", "a.kr")
for opt in ("-output=o", "-o=o", "-oa=b", "-oa=b/c"):
    refused(opt, f"unknown option '{opt}'; write -o <path> to name the output", ARCH, opt, "a.kr")

# what must go on working
for name, args, out in [("-o file", ("-o", "out"), "out"), ("-ofile", ("-oout",), "out"), ("-o with = in the name", ("-o", "a=b"), "a=b"),
                        ("-o./ with = in the name", ("-o./a=b",), "a=b"), ("-o./ with = in a directory", ("-o./b=1/out",), "b=1/out"),
                        ("-o.\\ with = in the name", ("-o.\\a=b",), ".\\a=b")]:
    check(name, run(ARCH, "a.kr", *args), (0, "", [out]))
check("./ in front of a dash", run(ARCH, "./-x.kr", "-o", "out"), (0, "", ["out"]))
check("--help=anything", run("--help=x", "a.kr")[0], 0)
check("--version", run("--version"), (0, "", []))

if not runner:
    # Every option that takes no value, from main.kr's own list: alone it is known, with a letter or a value it is not.
    text = open(src).read()
    valued = set(re.findall(r'str_starts_with\(arg, "(--?[A-Za-z0-9-]+)=", ', text))
    flags = sorted(set(re.findall(r'str_eq_full\(arg, "(--?[A-Za-z0-9-]+)"\)', text)))
    check("options without a value", len(flags) > 35)
    check("no option is matched by its beginning", re.findall(r'str_starts_with\(arg, "(--?[A-Za-z0-9-]+)"', text), ["-o"])
    for f in flags:
        check(f"{f}: known", "unknown option" in run(f, "a.kr")[1], False)
        check(f"{f}z", run(ARCH, f + "z", "a.kr", "-o", "out"), (1, f"error: unknown option '{f}z'", []))
        rc, err, files = run(ARCH, f + "=1", "a.kr", "-o", "out")
        if f not in valued or f in ("-c", "-h", "--image-header", "--reset-vector"): check(f"{f}=1", (rc, err != "", files), (1, True, []))
    for f in sorted(valued - set(flags) - {"-h"}): unknown(f)
    # Android started with its linker, or by Termux: argv[1] is krc itself and no second source
    for argv0 in ("/system/bin/linker64", "/apex/com.android.runtime/bin/linker64", krc):
        check(f"argv[0] = {argv0}", run(krc, ARCH, "a.kr", "-o", "out", argv0=argv0), (0, "", ["out"]))
        check(f"argv[0] = {argv0}: an unknown option", run(krc, "--bogus", "a.kr", argv0=argv0), (1, "error: unknown option '--bogus'", []))
    check("argv[0] without a slash", run("a.kr", ARCH, "-o", "out", argv0="a.kr"), (0, "", ["out"]))

finish()

#!/usr/bin/env bash
# An inlined call gives the result of the same call made for real (#451). Every case below is
# written twice, `i_N` (inlined) and `c_N`, an @export twin of the same body (never inlined), over a
# table of parameter types, result types, bodies and argument shapes. x86, arm32 and riscv32.
# `T` is a type parameter (#670): one unsigned word through the call, so the inlined copy narrows
# and zero-extends a 64-bit, signed or float argument the same way; its twin is @export generic.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/helpers/test_tmp.sh"
. "$ROOT/tests/helpers/qemu_bin.sh"
KRC="${1:?usage: $0 <path-to-krc>}"
KRC="$(realpath "$KRC")"
TMP="$(mktemp -d "$(kr_test_root "$ROOT")/kr_32bit_inline.XXXXXX")"
export TMPDIR="$TMP"   # child mktemp / tempfile stay in the run's scratch dir (#534)
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

QEMU_ARM="$(qemu_bin arm || true)"
QEMU_RV32="$(qemu_bin riscv32 || true)"
QEMU_I386=""
if [ "$(uname -m)" != x86_64 ]; then QEMU_I386="$(qemu_bin i386 || true)"; fi
if [ -z "$QEMU_ARM" ] || [ -z "$QEMU_RV32" ]; then echo "error: qemu-arm and qemu-riscv32 are needed" >&2; exit 1; fi
emu() { case "$1" in x86) echo "$QEMU_I386" ;; arm32) echo "$QEMU_ARM" ;; riscv32) echo "$QEMU_RV32" ;; esac; }

python3 -I - "$ROOT" "$TMP" <<'PYGEN'
import sys
root, tmp = sys.argv[1:]
PARAM = "uint8 uint16 uint32 uint64 int8 int16 int32 int64 bool Wide Wide2 Word Sint Swide T".split()
RES = ["uint32", "uint64", "uint8", "bool", "Wide", "Word", "Swide"]
# Each parameter once; `rot` is the three-statement shape the inliner takes as well, `rotu` the same with
# uint32 locals.
BODY = {
    "id": "a", "add": "a + b", "sub": "a - b", "neg": "0 - a", "not": "~a", "mul": "a * b",
    "and": "a && b", "or": "a || b", "andlit": "a && (0 - 2)", "lt": "a < b", "eq": "a == b",
    "eqlit": "a == 0xFFFFFFFE", "shr": "a >> 1", "shl": "a << 4", "div": "a / 3",
    "mix": "(a ^ 5) - (b | 1)", "rot": None, "rotu": None,
}
# argument pairs: variables of each width and sign, literals, and expressions that widen
ARGS = [("uw", "e"), ("ud", "e"), ("sw", "e"), ("sd", "uw"), ("sd", "sw"), ("e - 3", "ud"),
        ("0 - 2", "0xFFFFFFFE"), ("-2", "e"), ("~e", "-e"), ("0x1FFFFFFFF", "0 - 1"),
        ("e && sw", "e || ud"), ("e && (0 - 2)", "e - 2"), ("uw", "ud + 1"), ("id32(ud)", "id64(sw)"),
        ("fs", "fd"), ("fd", "e")]
TRIVIAL = [("uw", "e"), ("ud", "e"), ("sw", "e"), ("id32(ud)", "e"), ("0x1FFFFFFFF", "4")]

# Floats: (type, its names, a literal, argument pairs). The result has the type of the parameters, or is a
# comparison. Here the twin is declared with the type itself, not its alias, and a third function is the
# @export twin with the alias: an alias that is taken for an integer gives the same wrong value in both.
FLOAT = [("f64", ["f64", "Real", "Real2"], "2.0", [("fd", "fe"), ("fe", "fd"), ("3.5", "fd"), ("fe", "0.5")]),
         ("f32", ["f32", "Half", "Half2"], "2.0f", [("fs", "ft"), ("ft", "fs"), ("3.5f", "fs"), ("ft", "0.5f")])]
FBODY = {"fid": "a", "fadd": "a + b", "fsub": "a - b", "fmul": "a * LIT"}
FCMP = {"flt": "a < b", "fgt": "a > LIT", "fneg": "a < ZERO", "fsum": "a + b > LIT"}

# (`rot` declares its locals with the parameter's type, which a type parameter cannot name yet.)
cases = [(p, r, b) for b in BODY for p in PARAM for r in RES if not (p == "T" and b == "rot")]
for base, names, lit, args in FLOAT:
    cases += [(p, r, b) for b in FBODY for p in names for r in names]
    cases += [(p, r, b) for b in FCMP for p in names for r in ("uint32", "uint64", "bool")]
def ffn(prefix, n, p, r, b):
    base, names, lit, args = [f for f in FLOAT if p in f[1]][0]
    body = {**FBODY, **FCMP}[b].replace("LIT", lit).replace("ZERO", lit.replace("2", "0"))
    if prefix == "c": p = base; r = base if r in names else r
    two = " b" in body
    return ("" if prefix == "i" else "@export ") + f"fn {prefix}_{n}({p} a{f', {p} b' if two else ''}) -> {r} {{ return {body} }}\n", two, args
def fn(prefix, n, p, r, b):
    ret = f" -> {r}"
    rot = b in ("rot", "rotu")
    two = rot or "b" in BODY[b].replace("0b", "")
    sig = f"{p} a, {p} b" if two else f"{p} a"
    gen = "<T>" if p == "T" else ""
    head = ("@export " if prefix == "c" else "") + f"fn {prefix}_{n}{gen}({sig}){ret} "
    if rot:
        t = p if b == "rot" else "uint32"
        return head + f"{{\n    {t} lo = (a >> b) & 0xFFFFFFFF\n    {t} hi = (a << (32 - b)) & 0xFFFFFFFF\n" \
                      f"    return (lo | hi) & 0xFFFFFFFF\n}}\n", two
    return head + f"{{ return {BODY[b]} }}\n", two
PER = 120
files = 0
for start in range(0, len(cases), PER):
    out = [f'import "{root}/std/io.kr"\n',
           "type Wide2 = Wide\ntype Wide = uint64\ntype Word = uint32\ntype Sint = int32\ntype Swide = int64\n",
           "type Real2 = Real\ntype Real = f64\ntype Half2 = Half\ntype Half = f32\n",
           "static uint64 bad = 0\n",
           "fn id32(uint32 v) -> uint32 { return v }\nfn id64(uint64 v) -> uint64 { return v }\n",
           "@export fn chk(uint64 n, uint64 x, uint64 y) {\n    if x == y { return }\n    bad = bad + 1\n"
           "    if bad > 4 { return }\n    print(n) print_str(\":\") print(x >> 32) print_str(\".\") print(x & 0xFFFFFFFF)\n"
           "    print_str(\"/\") print(y >> 32) print_str(\".\") print(y & 0xFFFFFFFF) print_str(\" \")\n}\n",
           "@export fn one(uint64 k) -> uint64 { uint64 i = 0  while i < k { i = i + 1 }  return i }\n"]
    mains = []
    for n, (p, r, b) in enumerate(cases[start:start + PER], start):
        calls = []
        if b in FBODY or b in FCMP:
            f, two, args = ffn("i", n, p, r, b)
            out += [f, ffn("c", n, p, r, b)[0], ffn("x", n, p, r, b)[0]]
            for k, (x, y) in enumerate(args):
                a = f"{x}, {y}" if two else x
                calls.append(f"    chk({n * 100 + k}, i_{n}({a}), c_{n}({a}))\n    chk({n * 100 + k + 50}, x_{n}({a}), c_{n}({a}))\n")
        else:
            f, two = fn("i", n, p, r, b); g, _ = fn("c", n, p, r, b)
            out += [f, g]
        for k, (x, y) in enumerate([] if calls else TRIVIAL if b.startswith("rot") else ARGS):
            a = f"{x}, {y}" if two else x
            calls.append(f"    chk({n * 100 + k}, i_{n}({a}), c_{n}({a}))\n")
            # the result in an expression that shows its width and its sign
            if k < 4:
                calls.append(f"    chk({n * 100 + k + 50}, (i_{n}({a}) < 7) + ((i_{n}({a}) >> 3) ^ big), (c_{n}({a}) < 7) + ((c_{n}({a}) >> 3) ^ big))\n")
        # several functions: a riscv32 branch reaches 4 KiB
        for k in range(0, len(calls), 4):
            out.append(f"@export fn t_{n}_{k}(uint32 e) {{\n    uint32 uw = 0 - e - 1  int32 sw = 0 - 7 * e  uint64 big = 0\n"
                       "    uint64 ud = one(1) * 0x5FFFFFFF0  int64 sd = 0 - one(9)  f64 fd = 1.5  f32 fs = 2.5f\n"
                       "    f64 fe = 0.0 - 3.25  f32 ft = 0.0f - 3.25f\n" + "".join(calls[k:k + 4]) + "}\n")
            mains.append(f"    t_{n}_{k}(e)\n")
    out.append("fn main() -> uint32 {\n    uint32 e = one(1)\n" + "".join(mains) +
               "    if bad != 0 { print(bad) println_str(\" differ\")  return 1 }\n    return 42\n}\n")
    open(f"{tmp}/t{files}.kr", "w").write("".join(out))
    with open(f"{tmp}/t{files}.names", "w") as f:
        for n, (p, r, b) in enumerate(cases[start:start + PER], start): f.write(f"{n} {b} ({p}) -> {r}\n")
    files += 1
open(f"{tmp}/count", "w").write(f"{files} {len(cases)}\n")
PYGEN
# fixture NAME FILE WANT [ARCHES]: the same output on every target
fixture() {
    local a rc why=""
    for a in ${4:-x86 arm32 riscv32}; do
        rm -f "$TMP/prog"; rc=0
        "$KRC" --arch="$a" --target=linux "$ROOT/tests/fixtures/errno32/$2" -o "$TMP/prog" > /dev/null 2> "$TMP/err" || { why="$why [$a: build]"; continue; }
        timeout 60 $(emu "$a") "$TMP/prog" > "$TMP/out" 2> /dev/null || rc=$?
        if [ "$rc" != 42 ] || [ "$(cat "$TMP/out")" != "$3" ]; then why="$why [$a: rc $rc: $(head -c 300 "$TMP/out")]"; fi
    done
    if [ -z "$why" ]; then ok "$1"; else fail "$1:$why"; fi
}
read -r FILES CASES < "$TMP/count"

for A in x86 arm32 riscv32; do
    BAD=""
    for ((I = 0; I < FILES; I++)); do
        if ! timeout 120 "$KRC" --arch="$A" --target=linux "$TMP/t$I.kr" -o "$TMP/prog" > /dev/null 2> "$TMP/err"; then
            BAD="$BAD [t$I: build: $(grep -m 1 'error' "$TMP/err" || true)]"; continue
        fi
        RC=0
        timeout 60 $(emu "$A") "$TMP/prog" > "$TMP/out" 2> /dev/null || RC=$?
        if [ "$RC" != 42 ]; then
            # the first differing case by name
            N="$(grep -o '^[0-9]*' "$TMP/out" | head -n 1 || true)"
            NAME=""; if [ -n "$N" ]; then NAME="$(grep "^$((N / 100)) " "$TMP/t$I.names" || true)"; fi
            BAD="$BAD [t$I rc $RC: $(tr '\n' ' ' < "$TMP/out" | { head -c 200; cat > /dev/null; })<$NAME>]"
        fi
    done
    if [ -z "$BAD" ]; then ok "T1_$A (inlined = called: $CASES functions, $FILES programs)"
    else fail "T1_$A:$(echo "$BAD" | head -c 1500)"; fi
done

fixture "T2_inline (conversions at an inlined call)" inline.kr \
    "111 2147483647:4294967295 0:3 0:4294967294 0:4294967294 0:4294967294 0:4294967294 "
fixture "T3_struct (a struct given to an integer parameter)" inline_struct.kr "10" "arm32 riscv32"

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]

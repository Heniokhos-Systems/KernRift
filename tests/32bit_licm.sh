#!/usr/bin/env bash
# #490: on the 32-bit targets the legaliser splits a block at a 64-bit shift or division. LICM
# must still know which loop the pieces belong to, and must hoist behind the split, not above it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/helpers/test_tmp.sh"
. "$ROOT/tests/helpers/qemu_bin.sh"
KRC="${1:?usage: $0 <path-to-krc>}"
TMP="$(mktemp -d "$(kr_test_root "$ROOT")/kr_32bit_licm.XXXXXX")"
export TMPDIR="$TMP"   # child mktemp / tempfile stay in the run's scratch dir (#534)
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

run_for() {   # arch -> the command prefix that runs its programs
    case "$1" in
        x86_64)  if [ "$(uname -m)" != x86_64 ]; then qemu_bin x86_64; fi ;;
        x86)     if [ "$(uname -m)" != x86_64 ]; then qemu_bin i386; fi ;;
        arm32)   qemu_bin arm ;;
        riscv32) qemu_bin riscv32 ;;
    esac
}

# row NAME SOURCE STDIN WANT: build for every target and compare stdout with the file WANT
row() {
    local name=$1 src=$2 in=$3 want=$4 a q rc why=""
    for a in x86_64 x86 arm32 riscv32; do
        q="$(run_for "$a" || true)"
        if [ -z "$q" ] && { [ "$a" = arm32 ] || [ "$a" = riscv32 ]; }; then why="$why [$a: no qemu]"; continue; fi
        rm -f "$TMP/prog"
        if ! "$KRC" --arch="$a" --target=linux "$src" -o "$TMP/prog" >/dev/null 2>"$TMP/err"; then
            why="$why [$a: build failed: $(grep error: "$TMP/err" | head -n 1 || true)]"; continue
        fi
        rc=0
        timeout 120 $q "$TMP/prog" < "$in" > "$TMP/got" 2>/dev/null || rc=$?
        if [ "$rc" -ne 0 ]; then why="$why [$a: rc $rc]"
        elif ! cmp -s "$want" "$TMP/got"; then why="$why [$a: wrong output: $(head -c 120 "$TMP/got" | tr -c '[:print:]' ' ')]"; fi
    done
    if [ -z "$why" ]; then ok "$name"; else fail "$name:$why"; fi
}

# 1. One function per place a split can be in: preheader, body, header, every level of a nest, around
# break and continue, after the loop, and a never-split function compiled after a split one.
printf '%s\n' 412 0 1030792205 10 2023406824 86 14624190 0 114 0 199640255 0 1500186674 102646 27 10 \
    2147483649 2 45 > "$TMP/01.want"
row "01_split_blocks" "$ROOT/tests/fixtures/licm_split_blocks.kr" /dev/null "$TMP/01.want"

# 2. std/gzip.kr over 70000 bytes (two stored blocks): what gunzip makes of it must be the input.
head -c 70000 "$ROOT/src/ir_riscv.kr" > "$TMP/02.in"
python3 - "$TMP/02.in" > "$TMP/02.want" << 'EOF'
import struct, sys, zlib
d = open(sys.argv[1], "rb").read()
o = bytes([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3])
for p in range(0, len(d), 65535):
    c = d[p:p + 65535]
    o += struct.pack("<BHH", p + 65535 >= len(d), len(c), len(c) ^ 0xFFFF) + c
o += struct.pack("<II", zlib.crc32(d), len(d))
sys.stdout.buffer.write(o)
EOF
[ "$(wc -c < "$TMP/02.want")" -eq 70028 ] || { echo "cannot make the expected gzip stream"; exit 1; }
row "02_gzip" "$ROOT/examples/gzip_stored.kr" "$TMP/02.in" "$TMP/02.want"

# 3. SHA-256 of 16 MiB of zeros; crashed on arm32 and x86.
echo 080acf35a507ac9849cfcba47dc2ad83e01b75663a516279c8b9d243b719643e > "$TMP/03.want"
row "03_sha256_16mib" "$ROOT/benchmarks/sha256.kr" /dev/null "$TMP/03.want"

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]

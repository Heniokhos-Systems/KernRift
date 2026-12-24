#!/bin/bash
# df_syncflood_ovmf.sh <krc> <scratch dir> [--check-stack-align]
#
# #160 gate step S1-3 (design note §8.1), not a suite row: examples/uefi/amd_df_syncflood.kr -- the user's pending
# hardware tool, which no suite row builds and whose entry prologue stage 1 changes -- built --target=none
# --arch=x86_64 --emit=uefi by <krc> (with the optional flag) and booted under OVMF (q35, OVMF_CODE_4M.fd and a
# private copy of OVMF_VARS_4M.fd per boot) through all three of its paths, committed with DO_WRITE = 0:
#   not found -- fresh VARS: the banner, `GetVariable FAILED (AmdSetupRPL not present?). Status:` and
#                0x800000000000000e (EFI_NOT_FOUND);
#   found     -- tests/fixtures/uefi_seed_amdsetup.kr first writes AmdSetupRPL (0x39 = 0, 0x3A = 255, 0x3B = 1) into
#                a fresh private VARS file and reports status 0; the fixer then boots on that file and must print
#                `GetVariable OK. ...`, the three values (Sync flood ENABLED, Auto, Enabled) and the DRY RUN line;
#   write     -- a SCRATCH copy of the fixer with line 36 set to `DO_WRITE = 1` (made here, never in examples/; its
#                diff against the committed file must be line 36 and nothing else), seeded the same way, prints the
#                three found values and `SUCCESS: ...`; the committed build then boots on the same VARS file and must
#                read back 1, 1, 0 and the DRY RUN line.
# No boot may print an exception (`Exception`, `!!!!`). The fixer ends in hold() (a Stall loop), so a boot ends when
# its last expected line appears (or at the deadline); the seeder shuts the machine down itself.
# With --check-stack-align every image must also carry the check in every function (uefi_fnchk.py --expect=check):
# the flag build is what proves the fixer's code meets the alignment contract.
# HOME and XDG_CONFIG_HOME point into <scratch dir>; the scratch source, images and VARS files are deleted at the
# end, and the worktree's `git status --porcelain` must be what it was before. Run QEMU work through
# ~/.cache/suite_slots/run_in_slot.sh. Exit 0 when every step passes, 1 otherwise, 2 on a usage error.
set -u
[ $# -ge 2 ] && [ $# -le 3 ] || { echo "usage: $0 <krc> <scratch dir> [--check-stack-align]" >&2; exit 2; }
KRC=$(readlink -f "$1"); S=$2; FLAG=${3:-}
[ -z "$FLAG" ] || [ "$FLAG" = --check-stack-align ] || { echo "$0: unknown option $FLAG" >&2; exit 2; }
REPO=$(cd "$(dirname "$0")/../.." && pwd)
FIX="$REPO/examples/uefi/amd_df_syncflood.kr"; SEED="$REPO/tests/fixtures/uefi_seed_amdsetup.kr"
CODE=/usr/share/OVMF/OVMF_CODE_4M.fd; VARS=/usr/share/OVMF/OVMF_VARS_4M.fd
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  $1: PASS${2:+ ($2)}"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $1${2:+ ($2)}"; }
for f in "$KRC" "$FIX" "$SEED" "$CODE" "$VARS"; do [ -e "$f" ] || { echo "FAIL: df_setup (missing $f)"; exit 1; }; done
command -v qemu-system-x86_64 > /dev/null || { echo "FAIL: df_setup (no qemu-system-x86_64)"; exit 1; }
# The flag check disassembles x86-64: run_tests.sh's x86_objdump rule (an arm64 host's plain objdump cannot).
X86_OD=""
if [ -n "$FLAG" ]; then
    if objdump -i 2>/dev/null | grep -q 'i386'; then X86_OD=objdump
    elif command -v x86_64-linux-gnu-objdump > /dev/null 2>&1; then X86_OD=x86_64-linux-gnu-objdump
    else echo "FAIL: df_setup (--check-stack-align needs an objdump that disassembles x86-64: objdump -i names no i386, and no x86_64-linux-gnu-objdump)"; exit 1; fi
fi
mkdir -p "$S" || exit 2
S=$(cd "$S" && pwd); D=$(mktemp -d "$S/df.XXXXXX")
export HOME="$D/home" XDG_CONFIG_HOME="$D/home/.config"; mkdir -p "$HOME"
GIT0=$(git -C "$REPO" status --porcelain 2>&1)

# bld <tag> <source>: $D/esp_<tag>/EFI/BOOT/BOOTX64.EFI
bld() {
    mkdir -p "$D/esp_$1/EFI/BOOT"
    if ! ( ulimit -v 2000000; timeout 60 "$KRC" --arch=x86_64 --target=none --emit=uefi $FLAG "$2" \
            -o "$D/esp_$1/EFI/BOOT/BOOTX64.EFI" ) > "$D/build_$1.txt" 2>&1; then
        bad "df_build_$1" "$(head -3 "$D/build_$1.txt" | paste -sd'|' | cut -c1-300)"; return 1
    fi
    if [ -n "$FLAG" ]; then
        local c
        c=$(python3 -I "$REPO/tests/helpers/uefi_fnchk.py" --objdump="$X86_OD" --expect=check "$D/esp_$1/EFI/BOOT/BOOTX64.EFI" 2>&1 | tail -1)
        case $c in *verdict=ok) ok "df_build_$1" "the check in every function: $(printf '%s' "$c" | grep -oE 'functions=[0-9]+ naked=[0-9]+ check=[0-9]+')" ;;
                   *) bad "df_build_$1" "the flag image: $(printf '%s' "$c" | cut -c1-300)"; return 1 ;; esac
    else
        ok "df_build_$1"
    fi
}
# boot <tag> <vars> <out> <last line ERE>: COM1 (the firmware console) -> $D/<out>.txt, escapes and CR stripped
boot() {
    rm -f "$D/$3.raw"
    timeout 120 qemu-system-x86_64 -M q35 -m 512 -net none -display none -vga none -monitor none \
        -drive if=pflash,format=raw,unit=0,readonly=on,file="$CODE" \
        -drive if=pflash,format=raw,unit=1,file="$D/$2" \
        -drive format=raw,file=fat:rw:"$D/esp_$1" -serial file:"$D/$3.raw" > "$D/$3.qerr" 2>&1 &
    local q=$! i
    for i in $(seq 1 1100); do
        grep -qaE "$4|Exception|!!!!" "$D/$3.raw" 2>/dev/null && break
        kill -0 $q 2>/dev/null || break
        sleep 0.1
    done
    sleep 2; kill $q 2>/dev/null; wait $q 2>/dev/null
    tr -d '\r' < "$D/$3.raw" 2>/dev/null | sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g' > "$D/$3.txt"
}
# need <name> <out> <fixed string>...: every string on some line of the capture, and no exception
need() {
    local name=$1 out=$2 miss="" s; shift 2
    for s in "$@"; do grep -qaF -- "$s" "$D/$out.txt" || miss="$miss [$s]"; done
    grep -qaE 'Exception|!!!!' "$D/$out.txt" && miss="$miss [an exception: $(grep -maE 'Exception|!!!!' "$D/$out.txt" | head -1 | cut -c1-120)]"
    if [ -z "$miss" ]; then ok "$name"; else bad "$name" "missing:$miss (capture $D/$out.txt)"; fi
}

echo "--- DF sync-flood fixer under OVMF (#160 S1-3)${FLAG:+, $FLAG} ---"
sed '36s/^static uint64 DO_WRITE = 0$/static uint64 DO_WRITE = 1/' "$FIX" > "$D/fix_w1.kr"
W1D=$(diff "$FIX" "$D/fix_w1.kr")
if [ "$W1D" = "$(printf '36c36\n< static uint64 DO_WRITE = 0\n---\n> static uint64 DO_WRITE = 1')" ]; then ok df_write_copy_is_line_36_only
else bad df_write_copy_is_line_36_only "diff: $(printf '%s' "$W1D" | head -6 | paste -sd'|')"; fi
B=1
bld fix "$FIX" || B=0
bld seed "$SEED" || B=0
bld w1 "$D/fix_w1.kr" || B=0
SEEDOK="SEED AmdSetupRPL (64 bytes, NV|BS|RT). Status:"
FOUND=("GetVariable OK. Current sync-flood setting:" "value 0  : Sync flood ENABLED" "value 255: Auto" "value 1  : Enabled")
DRY="DRY RUN: nothing written. Rebuild with DO_WRITE=1 to apply."
if [ $B = 1 ]; then
    cp "$VARS" "$D/v_nf.fd"; boot fix v_nf.fd notfound 'Status:'
    need df_not_found notfound "=== KernRift: AMD DF sync-flood fixer (AmdSetupRPL) ===" \
        "GetVariable FAILED (AmdSetupRPL not present?). Status:" "0x800000000000000e"
    cp "$VARS" "$D/v_s.fd"; boot seed v_s.fd seed '0x[0-9a-f]{16}'
    need df_seed seed "$SEEDOK" "0x0000000000000000"
    boot fix v_s.fd found 'DRY RUN'
    need df_found found "${FOUND[@]}" "$DRY"
    cp "$VARS" "$D/v_w.fd"; boot seed v_w.fd seed_w '0x[0-9a-f]{16}'
    need df_write_seed seed_w "$SEEDOK" "0x0000000000000000"
    boot w1 v_w.fd w1 'SUCCESS|FAILED'
    need df_write w1 "${FOUND[@]}" "SUCCESS: DF sync-flood propagation DISABLED. Reboot to apply."
    boot fix v_w.fd w0 'DRY RUN'
    need df_write_read_back w0 "value 0  : Disabled  (no immediate flood -- desired)" "$DRY"
    n=$(grep -caF "value 1  : Sync flood disabled  (contained -- desired)" "$D/w0.txt")
    if [ "$n" = 2 ]; then ok df_write_read_back_both_flood_bytes
    else bad df_write_read_back_both_flood_bytes "'value 1  : Sync flood disabled' $n times, want 2 (0x39 and 0x3A)"; fi
fi
rm -rf "$D/fix_w1.kr" "$D/esp_w1" "$D"/*.fd            # the DO_WRITE = 1 source and image, and every VARS file, always
if [ $FAIL = 0 ]; then rm -rf "$D"; else echo "  (captures and build logs kept for diagnosis: $D)"; fi
GIT1=$(git -C "$REPO" status --porcelain 2>&1)
if [ "$GIT0" = "$GIT1" ]; then ok df_worktree_untouched; else bad df_worktree_untouched "git status changed: $(diff <(echo "$GIT0") <(echo "$GIT1") | head -4 | paste -sd'|')"; fi
echo "df gate: $PASS pass, $FAIL FAIL"
[ $FAIL = 0 ]

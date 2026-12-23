#!/bin/bash
# native_handles.sh -- row threads_win_handles_wine's native proof (FT-L2,
# P2-L): thr_join closes the thread's HANDLE on Windows. Under Wine the row
# checks only that 1100 spawn / join cycles run; natively this script reads
# the process's HandleCount, which Wine does not report as Windows does.
# Laptop side: inline PowerShell only (user ruling).
#
#   native_handles.sh <compiler> <threads dir>
#
# tests/threads/w32_handles.kr runs 100 cycles, prints `A` and pauses 3 s,
# runs 1000 more, prints `B` and pauses 3 s, then exits 42. It is built twice:
# as it is, and against a copy of std/ whose _kr_thr_join_w lacks its
# CloseHandle line (an exact-once edit; the mutant leaks one HANDLE a cycle).
# Each runs on the laptop with stdout to a file; when the file holds `A`
# (then `B`) the script reads (Get-Process).HandleCount. PASS needs the real
# program to exit 42 with a delta B - A <= 32, and the mutant to exit 42 with
# a delta >= 500 (it leaks ~1000), so the reading is shown to see a leak.
# Prints "threads_win_handles_wine: PASS|FAIL (detail)" (native_judge.py
# replaces the row by it: native_reclass.lst, class handles); exits 0 on
# PASS, 1 on FAIL, 2 on a transport error. The remote folder is removed and
# checked gone with Test-Path.
set -u -o pipefail
NATIVE_HOST="${NATIVE_HOST:-laptop}"
KRC="${1:?usage: native_handles.sh <compiler> <threads dir>}"; TH="${2:?threads dir}"
TH=$(cd "$TH" && pwd) || { echo "native_handles.sh: no threads dir $2" >&2; exit 2; }
STD=$(cd "$TH/../../std" && pwd) || { echo "native_handles.sh: no std/ next to $TH" >&2; exit 2; }
mkdir -p "$HOME/.cache/pe_unwind"
L=$(mktemp -d "$HOME/.cache/pe_unwind/nhd.XXXXXX")
RD="C:\\Users\\pante\\pe_unwind_scratch\\nhd$$"; RDF="C:/Users/pante/pe_unwind_scratch/nhd$$"
SSH_OPTS_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SSH_OPTS_DIR/ssh_opts.sh"   # NATIVE_SSH_OPTS (#268)
rps() { ssh "${NATIVE_SSH_OPTS[@]}" "$NATIVE_HOST" "powershell -NoProfile -NonInteractive -Command \"\$ProgressPreference='SilentlyContinue'; $1\"" < /dev/null; }
cleanup() {
    rm -rf "$L"
    rps "for (\$i=0; \$i -lt 120 -and (Test-Path -LiteralPath '$RD'); \$i++) { Remove-Item -LiteralPath '$RD' -Recurse -Force -ErrorAction SilentlyContinue; if (Test-Path -LiteralPath '$RD') { Start-Sleep -Milliseconds 500 } }; if ((Test-Path 'C:\\Users\\pante\\pe_unwind_scratch') -and -not (Get-ChildItem -Force 'C:\\Users\\pante\\pe_unwind_scratch')) { Remove-Item -Force 'C:\\Users\\pante\\pe_unwind_scratch' }; 'GONE=' + (-not (Test-Path -LiteralPath '$RD')); if (Test-Path -LiteralPath '$RD') { exit 1 }; exit 0" \
        || { echo "native_handles.sh: remote $RD not removed" >&2; exit 2; }
}
# the mutant: std/ and tests/threads copied, the join's CloseHandle line removed exactly once
mkdir -p "$L/m/tests" && cp -r "$STD" "$L/m/std" && cp -r "$TH" "$L/m/tests/threads" || { rm -rf "$L"; echo "native_handles.sh: copy failed" >&2; exit 2; }
python3 -I - "$L/m/std/thread.kr" <<'NHPY' || { rm -rf "$L"; echo "native_handles.sh: the mutant could not be made (the CloseHandle line is not in std/thread.kr exactly once)"; exit 1; }
import sys
p = sys.argv[1]
s = open(p).read()
a = '    if get_target_os() == 2 { if get_arch_id() != 15 { _kr_w32_CloseHandle(load64(h + 8)) } }   // #556: not id 15\n'
if s.count(a) != 1:
    sys.exit(1)
open(p, 'w').write(s.replace(a, ''))
NHPY
for v in real:"$TH" mut:"$L/m/tests/threads"; do
    ( ulimit -v 2000000; timeout 60 "$KRC" --arch=x86_64 --target=windows --emit=pe "${v#*:}/w32_handles.kr" -o "$L/${v%%:*}.exe" ) > "$L/b.log" 2>&1 \
        || { echo "threads_win_handles_wine: FAIL (native_handles.sh: the ${v%%:*} build failed: $(grep -m1 error "$L/b.log"))"; rm -rf "$L"; exit 1; }
done
rps "New-Item -ItemType Directory -Force '$RD' | Out-Null; exit 0" > /dev/null || { rm -rf "$L"; echo "native_handles.sh: remote mkdir failed" >&2; exit 2; }
scp -q "${NATIVE_SSH_OPTS[@]}" "$L/real.exe" "$L/mut.exe" "$NATIVE_HOST:$RDF/" < /dev/null || { cleanup > /dev/null; exit 2; }
# one program: started with stdout to a file; HandleCount read when the file holds A, then B (each within 60 s);
# then its exit code (within 60 s). Prints <tag>_A=, <tag>_B=, <tag>_RC= lines.
run1() {
    rps "\$p = Start-Process -FilePath '$RD\\$1.exe' -WorkingDirectory '$RD' -RedirectStandardOutput '$RD\\$1.out' -NoNewWindow -PassThru; \$null = \$p.Handle; \$c = @{}; foreach (\$m in 'A', 'B') { \$c[\$m] = -1; for (\$i = 0; \$i -lt 600 -and \$c[\$m] -lt 0; \$i++) { Start-Sleep -Milliseconds 100; if ((Test-Path '$RD\\$1.out') -and ((Get-Content '$RD\\$1.out' -ErrorAction SilentlyContinue) -contains \$m)) { \$p.Refresh(); \$c[\$m] = \$p.HandleCount } } }; if (-not \$p.WaitForExit(60000)) { \$p.Kill(); '$1_RC=timeout' } else { '$1_RC=' + \$p.ExitCode }; '$1_A=' + \$c['A']; '$1_B=' + \$c['B']; exit 0"
}
OUT=$(run1 real && run1 mut)
TRC=$?   # the transport's status (no pipeline before it)
OUT=$(tr -d '\r' <<< "$OUT")
G=$(cleanup) || exit 2
[ "$TRC" = 0 ] || { echo "native_handles.sh: remote run failed ($TRC)" >&2; exit 2; }
val() { sed -n "s/^$1=//p" <<< "$OUT" | head -1; }
RA=$(val real_A); RB=$(val real_B); RR=$(val real_RC); MA=$(val mut_A); MB=$(val mut_B); MR=$(val mut_RC)
num() { [[ "$1" =~ ^[0-9]+$ ]]; }
W=""
if [ "$RR" != 42 ] || ! num "$RA" || ! num "$RB"; then W="$W real: rc $RR, A $RA, B $RB (want rc 42 and both counts read);"
elif [ $((RB - RA)) -gt 32 ]; then W="$W real: delta $((RB - RA)) > 32 (A $RA, B $RB);"; fi
if [ "$MR" != 42 ] || ! num "$MA" || ! num "$MB"; then W="$W mutant: rc $MR, A $MA, B $MB (want rc 42 and both counts read);"
elif [ $((MB - MA)) -lt 500 ]; then W="$W mutant (join without CloseHandle): delta $((MB - MA)) < 500 -- the reading does not see a leak;"; fi
if [ -z "$W" ]; then
    echo "threads_win_handles_wine: PASS (natively, HandleCount A -> B over 1000 spawn/join cycles: delta $((RB - RA)) ($RA -> $RB) <= 32; the join-without-CloseHandle mutant: delta $((MB - MA)) >= 500; remote folder $G)"
    exit 0
fi
echo "threads_win_handles_wine: FAIL (natively:$W remote folder $G)"
exit 1

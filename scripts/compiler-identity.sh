#!/bin/bash
# compiler-identity.sh LANG WT BASE FIX OUTDIR -- does a compiler change move
# any program? Built for #711; not run by the suite. Same file in both repos.
#   LANG kr|ml. WT = the checkout whose sources are built; BASE and FIX = two
#   compiler binaries; OUTDIR = scratch, outside WT (made absolute, refused
#   inside WT). Every .kr/.mlr under WT's tests, std, examples (+ benchmarks
#   for kr) is built by both on each Linux target (kr: x86_64 arm64 arm32 x86
#   riscv32; ml: x86_64 arm64 riscv32). Identical bytes pass. A DIFF pair is
#   reported with its ROR-site count base->fix and both binaries are run in a
#   bwrap sandbox (no network, minimal /dev without dri/kfd, no /sys, empty
#   /proc/bus; only OUTDIR writable; stdin /dev/null; 10 s; qemu for non-host
#   targets, names from $QEMU_AARCH64 $QEMU_ARM $QEMU_I386 $QEMU_RISCV32, so a
#   box with only qemu-*-static sets those). A sandbox self-test runs first;
#   if it fails, nothing runs. A source (or a file it imports) that mentions
#   kfd, amdgpu, MMIO, BAR, PCI sysfs, resource<N>, hipkfd, /dev/dri or
#   /dev/mem is never run: "run=not-run:hardware", bytes compared only.
#   run= outcomes (stdout md5 + exit status of both):
#     DIFFERENT             md5 or status differ
#     same                  both match and printed something
#     same(exit-code-only)  both match, printed nothing, status < 124
#     unverified            both match with status 124..255: 124 timeout,
#                           126/127 could not exec (no qemu), 128+N signal N
#                           -- and a program that really exits 124..255
# A source neither compiler builds is retried with --freestanding (ml also
# --target=amdgpu-native, --arch=xtensa --freestanding --target=esp32), build
# and byte/ROR compare only; the summary says how many that rescued -- the
# rest are NOT covered. BUILD-MISMATCH = one compiler builds, the other not.
# HOME and XDG_CONFIG_HOME are set to OUTDIR/home (ml: with
# .local/share/mlrift/std -> WT/std, so `import "std/..."` is WT's std).
# Exit 0 only if no run is DIFFERENT and no build mismatches; 1 otherwise;
# 2 usage; 3 sandbox missing or self-test failed.
# compiler-identity.sh --check-sandbox OUTDIR -- prove the self-test fails
#   closed: it must pass in the real sandbox and refuse each simulated leak
#   (an ordinary file or directory from OUTDIR bound at /dev/kfd, /dev/dri,
#   /dev/mem, /sys/bus/pci, /proc/bus/pci; the host network). No host device
#   node or PCI sysfs path is bound, opened or stat'ed. Exit 0 if all hold.
usage() { sed -n '2,36p' "$0"; exit 2; }
if [ "${1-}" = --check-sandbox ]; then
    [ $# -eq 2 ] || usage
    MODE=check; O=$(realpath -ms -- "$2")
else
    [ $# -eq 5 ] || usage
    MODE=run; L=$1
    case $L in kr|ml) ;; *) usage ;; esac
    # absolute, symlinks kept as given (a compiler may look at its argv[0])
    WT=$(realpath -es -- "$2") && B=$(realpath -es -- "$3") && F=$(realpath -es -- "$4") || usage
    O=$(realpath -ms -- "$5")
    for o in "$O" "$(realpath -m -- "$O")"; do for w in "$WT" "$(realpath -e -- "$WT")"; do
        case "$o/" in "$w/"*) echo "compiler-identity: OUTDIR $5 is inside WT $2" >&2; exit 2 ;; esac
    done; done
    H="$WT/tests/helpers/ror_sites.py"
fi
mkdir -p "$O/home" || exit 2
# SBX CMD... -- runs CMD with the host's /usr and /etc read-only, OUTDIR
# writable (and the cwd), nothing else.
SBX=(bwrap --unshare-all --die-with-parent --new-session
     --ro-bind /usr /usr --symlink usr/lib /lib --symlink usr/lib64 /lib64
     --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc
     --dev /dev --proc /proc --tmpfs /proc/bus
     --bind "$O" "$O" --chdir "$O" --setenv HOME "$O/home")
# st_run PREFIX... -- the self-test program under the sandbox PREFIX; prints
# what it found. It must neither see nor open /dev/kfd, /dev/dri, /dev/mem,
# /sys/bus/pci or /proc/bus/pci, must see no interface but lo, and must open
# /dev/null (so a sandbox that runs nothing cannot pass). It stats a path
# before opening it, so anything visible is reported, never opened; and it
# only ever looks inside the sandbox, whose /dev is bwrap's minimal one.
st_run() {
    local t="$O/selftest.sh"
    cat > "$t" << 'EOS'
#!/bin/sh
for p in /dev/kfd /dev/dri /dev/mem /sys/bus/pci /proc/bus/pci/devices; do
    if [ -e "$p" ]; then echo "SEES $p"; else ( exec 3< "$p" ) 2> /dev/null && echo "OPENED $p"; fi
done
tail -n +3 /proc/net/dev | grep -v '^ *lo:' | cut -d: -f1 | sed 's/^ */NET /'
( exec 3< /dev/null ) && echo "NULL-OK"
EOS
    chmod +x "$t"
    timeout -k 2 10 "$@" "$t" 2>&1
    rm -f "$t"
}
self_test() { # self_test PREFIX...: 0 only if the program found nothing
    local out
    command -v bwrap > /dev/null || { echo "compiler-identity: no bwrap; refusing to run programs" >&2; return 1; }
    out=$(st_run "$@")
    [ "$out" = "NULL-OK" ] || { echo "compiler-identity: sandbox self-test failed: $(echo $out)" >&2; return 1; }
}
if [ $MODE = check ]; then
    # Fakes only: ordinary files and directories under OUTDIR.
    FK="$O/fake"; mkdir -p "$FK/dir/sub" && : > "$FK/file" && : > "$FK/dir/devices" || exit 2
    bad=0
    check() { # check NAME WANT PREFIX...: real must pass; a leak must be refused, naming WANT
        local name=$1 want=$2 out rc; shift 2
        out=$(self_test "$@" 2>&1); rc=$?
        if [ "$name" = real ]; then
            [ $rc -eq 0 ] && echo "  real sandbox: PASS" || { echo "  real sandbox: FAIL ($out)"; bad=1; }
        elif [ $rc -ne 0 ] && [[ "$out" == *"$want"* ]]; then echo "  leak $name: PASS (${out#compiler-identity: })"
        else echo "  leak $name: FAIL (rc $rc, want '$want': $out)"; bad=1; fi
    }
    command -v bwrap > /dev/null || { echo "compiler-identity: no bwrap" >&2; exit 3; }
    check real "" "${SBX[@]}"
    check /dev/kfd "SEES /dev/kfd" "${SBX[@]}" --ro-bind "$FK/file" /dev/kfd
    check /dev/dri "SEES /dev/dri" "${SBX[@]}" --ro-bind "$FK/dir" /dev/dri
    check /dev/mem "SEES /dev/mem" "${SBX[@]}" --ro-bind "$FK/file" /dev/mem
    check /sys/bus/pci "SEES /sys/bus/pci" "${SBX[@]}" --ro-bind "$FK/dir" /sys/bus/pci
    check /proc/bus/pci "SEES /proc/bus/pci/devices" "${SBX[@]}" --ro-bind "$FK/dir" /proc/bus/pci
    check network "NET " "${SBX[@]/--unshare-all/--unshare-user}"
    rm -rf "$FK"
    exit $((bad ? 3 : 0))
fi
self_test "${SBX[@]}" || exit 3
: > "$O/legs.txt"
export HOME="$O/home" XDG_CONFIG_HOME="$O/home"
if [ "$L" = ml ]; then mkdir -p "$HOME/.local/share/mlrift" && ln -sfn "$WT/std" "$HOME/.local/share/mlrift/std" || exit 2; fi
QEMU_AARCH64=${QEMU_AARCH64:-qemu-aarch64}; QEMU_ARM=${QEMU_ARM:-qemu-arm}
QEMU_I386=${QEMU_I386:-qemu-i386}; QEMU_RISCV32=${QEMU_RISCV32:-qemu-riscv32}
if [ "$L" = kr ]; then EXT=kr; ARCHS="x86_64 arm64 arm32 x86 riscv32"; ROOTS=("$WT/tests" "$WT/std" "$WT/examples" "$WT/benchmarks")
else EXT=mlr; ARCHS="x86_64 arm64 riscv32"; ROOTS=("$WT/tests" "$WT/std" "$WT/examples"); fi


# runit ARCH BIN -> "md5 rcN"
runit() {
    local q=()
    case $1 in arm64) q=("$QEMU_AARCH64") ;; arm32) q=("$QEMU_ARM") ;; x86) q=("$QEMU_I386") ;; riscv32) q=("$QEMU_RISCV32" -R 0x20000000) ;; esac
    ( ulimit -c 0; timeout -k 2 10 "${SBX[@]}" "${q[@]}" "$2" < /dev/null 2> /dev/null | md5sum | cut -c1-8; echo "rc${PIPESTATUS[0]}" ) 2> /dev/null | tr '\n' ' '
}
HW_RE='kfd|amdgpu|mmio|/sys/bus/pci|/sys/devices/pci|/proc/bus/pci|resource[0-9]|/dev/dri|/dev/mem'
# hw_source SRC: true if SRC or anything it imports (transitively, resolved
# against WT and SRC's directory) mentions hardware access.
hw_source() {
    python3 -I - "$WT" "$1" "$HW_RE" << 'EOP'
import os, re, sys
wt, src, pat = sys.argv[1], sys.argv[2], re.compile(sys.argv[3], re.I)
bar = re.compile(r'\bBAR[0-9]?\b')
imp = re.compile(r'^\s*import\s+"([^"]+)"', re.M)
seen, todo = set(), [src]
while todo:
    p = os.path.realpath(todo.pop())
    if p in seen or not os.path.isfile(p): continue
    seen.add(p)
    t = open(p, errors='replace').read()
    if pat.search(t) or bar.search(t): sys.exit(0)
    for m in imp.findall(t):
        todo += [os.path.join(wt, m), os.path.join(os.path.dirname(p), m)]
sys.exit(1)
EOP
}
same=0; diff=0; rundiff=0; unver=0; exonly=0; hw=0; bm=0; nb=0; fs_built=0; fs_same=0; fs_diff=0; fs_bm=0
while IFS= read -r -d '' src; do
  case $src in */rot711/xtensa.*) continue ;; esac   # xtensa-only fixture
  rel=${src#"$WT"/}; ishw=""
  for a in $ARCHS; do
    n="$(printf '%s' "$rel" | tr '/ ' '__')_$a"; ob="$O/$n.b"; of="$O/$n.f"; rm -f "$ob" "$of"
    ( cd "$WT" && ulimit -v 2000000 && timeout 20 "$B" --arch=$a "$src" -o "$ob" > /dev/null 2>&1 )
    ( cd "$WT" && ulimit -v 2000000 && timeout 20 "$F" --arch=$a "$src" -o "$of" > /dev/null 2>&1 )
    if [ ! -s "$ob" ] && [ ! -s "$of" ]; then
      nb=$((nb+1))
      # Retry legs, first that builds wins; ml's amdgpu-native and esp32 legs
      # once per source (on the x86_64 pass). Byte/ROR compare only.
      LEGS=("--arch=$a --freestanding")
      [ "$L" = ml ] && [ $a = x86_64 ] && LEGS+=("--target=amdgpu-native" "--arch=xtensa --freestanding --target=esp32")
      built=""
      for lg in "${LEGS[@]}"; do
        rm -f "$ob" "$of"
        ( cd "$WT" && ulimit -v 4000000 && timeout 60 "$B" $lg "$src" -o "$ob" > /dev/null 2>&1 )
        ( cd "$WT" && ulimit -v 4000000 && timeout 60 "$F" $lg "$src" -o "$of" > /dev/null 2>&1 )
        if [ -s "$ob" ] && [ -s "$of" ]; then built=$lg; break; fi
        if [ -s "$ob" ] || [ -s "$of" ]; then fs_bm=$((fs_bm+1)); echo "RETRY-BUILD-MISMATCH $n [$lg]"; fi
      done
      if [ -n "$built" ]; then
        fs_built=$((fs_built+1)); la=$a; case $built in *xtensa*) la=xtensa ;; *amdgpu*) la=x86_64 ;; esac
        echo "LEG $n [$built]" >> "$O/legs.txt"
        if cmp -s "$ob" "$of"; then fs_same=$((fs_same+1))
        else
          fs_diff=$((fs_diff+1))
          if [ $la = xtensa ]; then rr="n/a"; else rr="$(python3 -I -B "$H" $la "$ob" 2>&1)->$(python3 -I -B "$H" $la "$of" 2>&1)"; fi
          echo "RETRY-DIFF $n [$built] ror $rr (not run)"
        fi
      fi
      rm -f "$ob" "$of"; continue
    fi
    if [ ! -s "$ob" ] || [ ! -s "$of" ]; then
      bm=$((bm+1)); echo "BUILD-MISMATCH $n (base $([ -s "$ob" ] && echo built || echo refused), fix $([ -s "$of" ] && echo built || echo refused))"
      rm -f "$ob" "$of"; continue
    fi
    if cmp -s "$ob" "$of"; then same=$((same+1)); rm -f "$ob" "$of"; continue; fi
    diff=$((diff+1)); chmod +x "$ob" "$of"
    ror="$(python3 -I -B "$H" $a "$ob" 2>&1)->$(python3 -I -B "$H" $a "$of" 2>&1)"
    [ -n "$ishw" ] || { if hw_source "$src"; then ishw=yes; else ishw=no; fi; }
    if [ $ishw = yes ]; then
      hw=$((hw+1)); echo "DIFF $n ror $ror run=not-run:hardware"
    else
      rb=$(runit $a "$ob"); rf=$(runit $a "$of")
      if [ "$rb" != "$rf" ]; then r=DIFFERENT; rundiff=$((rundiff+1))
      else
        rc=${rb##*rc}; rc=${rc%% *}
        if [ "$rc" -ge 124 ]; then r=unverified; unver=$((unver+1))
        elif [ "${rb%% *}" = d41d8cd9 ]; then r="same(exit-code-only)"; exonly=$((exonly+1))
        else r=same; fi
      fi
      echo "DIFF $n ror $ror run=$r [$rb| $rf]"
    fi
    rm -f "$ob" "$of"
  done
done < <(find "${ROOTS[@]}" -name "*.$EXT" -print0 2> /dev/null | sort -z)
echo "identical=$same differ=$diff (run-different=$rundiff run-unverified=$unver run-exit-code-only=$exonly not-run-hardware=$hw) build-mismatch=$bm not-built=$nb; retry legs rescued $fs_built of $nb (identical=$fs_same differ=$fs_diff) retry-build-mismatch=$fs_bm, $((nb - fs_built)) not covered"
[ $rundiff -eq 0 ] && [ $bm -eq 0 ] && [ $fs_bm -eq 0 ]

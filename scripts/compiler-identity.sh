#!/bin/bash
# compiler-identity.sh LANG WT BASE FIX OUTDIR -- does a compiler change move
# any program? Built for #711; not run by the suite. Same file in both repos.
#   LANG kr|ml. WT = the checkout whose sources are built; BASE and FIX = two
#   compiler binaries; OUTDIR = scratch: new or empty, not inside WT, not
#   holding WT, BASE or FIX, not $HOME or above it (the programs can write
#   there). Every .kr/.mlr under WT's tests, std, examples (+ benchmarks for
#   kr) is built by both on each Linux target (kr: x86_64 arm64 arm32 x86
#   riscv32; ml: x86_64 arm64 riscv32). Identical bytes pass. A DIFF pair is
#   reported with its ROR-site count base->fix and both binaries are run in a
#   bwrap sandbox: no network, bwrap's minimal /dev, no /sys, empty
#   /proc/bus, a private /tmp, read-only /usr and /etc, only OUTDIR writable;
#   stdin /dev/null; 10 s. Non-host targets run under $QEMU_AARCH64 $QEMU_ARM
#   $QEMU_I386 $QEMU_RISCV32 (default qemu-<arch>; one outside /usr is bound
#   read-only). Before any build the checks below must pass, and BASE builds
#   a one-line RUNNER-OK program per arch that must print exactly that through
#   that arch's runner in the sandbox; an arch where it does not has its pairs
#   reported "unverified:no-runner". A source that mentions kfd,
#   amdgpu, MMIO, BAR, PCI sysfs, resource<N>, hipkfd, /dev/dri or /dev/mem
#   (comments included), or imports a file whose code (`//` comments outside
#   literals stripped) does, is never run: "run=not-run:hardware", bytes compared only.
#   run= outcomes (stdout md5 + exit status of both):
#     DIFFERENT             md5 or status differ
#     same                  both match and printed something
#     same(exit-code-only)  both match, printed nothing, status < 124
#     unverified            both match with status 124..255: 124 timeout,
#                           126/127 the runner could not exec the program,
#                           128+N signal N -- and a program that really exits
#                           124..255
#     unverified:launch-failed  the sandbox did not start the program (counted
#                               as run-launch-failed)
#     unverified:no-runner      this arch's runner failed its check
# A source neither compiler builds is retried with --freestanding (ml also
# --target=amdgpu-native, --arch=xtensa --freestanding --target=esp32), build
# and byte/ROR compare only; the summary says how many that rescued -- the
# rest are NOT covered. BUILD-MISMATCH = one compiler builds, the other not.
# HOME must be set (OUTDIR may not be it or above it); HOME and
# XDG_CONFIG_HOME are then set to OUTDIR/home (ml: with
# .local/share/mlrift/std -> WT/std, so `import "std/..."` is WT's std).
# Exit 0 only if no run is DIFFERENT, no build mismatches, and some pair that
# needed a run did run (not all launch-failed or no-runner); 1 otherwise; 2 usage or a refused argument; 3 sandbox or
# a check failed.
# compiler-identity.sh --check-sandbox OUTDIR -- prove the sandbox self-test
#   fails closed: it must pass in the real sandbox and refuse each simulated
#   leak (an ordinary file or directory from OUTDIR bound at /dev/kfd,
#   /dev/dri, /dev/mem, /dev/vfio, /sys/bus/pci, /sys/class/drm,
#   /proc/bus/pci; the host network). No host device node or PCI sysfs path
#   is bound, opened or stat'ed. It also checks the hardware scanner on a fake
#   tree (code after a "/*" or "http://" string still counts; a // comment
#   does not). A corpus run does both first. Exit 0 if all hold.
usage() { sed -n '2,50p' "$0"; exit 2; }
die() { echo "compiler-identity: $*" >&2; exit 2; }
RH=$HOME   # the caller's HOME, before it is replaced
# under PARENT CHILD: CHILD is PARENT or inside it (literal and resolved)
under() {
    local p c
    for p in "$1" "$(realpath -m -- "$1")"; do for c in "$2" "$(realpath -m -- "$2")"; do
        case "${c%/}/" in "${p%/}/"*) return 0 ;; esac   # a parent of / is "/"
    done; done
    return 1
}
[ -n "$RH" ] || die "HOME is unset or empty; the \$HOME guard on OUTDIR needs it"
if [ "${1-}" = --check-sandbox ]; then
    [ $# -eq 2 ] || usage
    MODE=check; O=$(realpath -ms -- "$2")
else
    [ $# -eq 5 ] || usage
    MODE=run; L=$1
    case $L in kr|ml) ;; *) usage ;; esac
    [ -d "$2" ] || die "WT $2 is not a directory"
    for c in "$3" "$4"; do [ -f "$c" ] && [ -x "$c" ] || die "compiler $c is not an executable file"; done
    # absolute, symlinks kept as given (a compiler may look at its argv[0])
    WT=$(realpath -s -- "$2"); B=$(realpath -s -- "$3"); F=$(realpath -s -- "$4"); O=$(realpath -ms -- "$5")
    under "$WT" "$O" && die "OUTDIR $5 is inside WT $2"
    under "$O" "$WT" && die "WT $2 is inside OUTDIR $5"
    under "$O" "$B" && die "BASE $3 is inside OUTDIR $5"
    under "$O" "$F" && die "FIX $4 is inside OUTDIR $5"
    H="$WT/tests/helpers/ror_sites.py"
fi
under "$O" "$RH" && die "OUTDIR $O is \$HOME or above it"
if [ -e "$O" ]; then
    [ -d "$O" ] && [ -z "$(ls -A -- "$O")" ] || die "OUTDIR $O exists and is not an empty directory"
fi
mkdir -p "$O/home" || exit 2
command -v bwrap > /dev/null || { echo "compiler-identity: no bwrap; refusing to run programs" >&2; exit 3; }
# SBX CMD... -- runs CMD with the host's /usr and /etc read-only, OUTDIR
# writable (and the cwd), a private /tmp, nothing else.
SBX=(bwrap --unshare-all --die-with-parent --new-session
     --ro-bind /usr /usr --symlink usr/lib /lib --symlink usr/lib64 /lib64
     --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc
     --dev /dev --proc /proc --tmpfs /proc/bus --tmpfs /tmp
     --bind "$O" "$O" --chdir "$O" --setenv HOME "$O/home")
# st_run PREFIX... -- the self-test program under the sandbox PREFIX; prints
# what it found. Wanted: no /sys; /dev holding only bwrap's minimal set; no
# /dev/kfd, /dev/dri, /dev/mem, /sys/bus/pci or /proc/bus/pci; no interface
# but lo; and /dev/null opens (so a sandbox that runs nothing cannot pass).
# It stats a path before opening it, so anything visible is reported, never
# opened; and it only looks inside the sandbox.
st_run() {
    local t="$O/selftest.sh"
    cat > "$t" << 'EOS'
#!/bin/sh
[ -e /sys ] && echo "SEES /sys"
for e in $(ls -A /dev); do
    case " core fd full null ptmx pts random shm stderr stdin stdout tty urandom zero " in
        *" $e "*) ;; *) echo "EXTRA-DEV /dev/$e" ;;
    esac
done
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
    out=$(st_run "$@")
    [ "$out" = "NULL-OK" ] || { echo "compiler-identity: sandbox self-test failed: $(echo $out)" >&2; return 1; }
}
HW_RE='kfd|amdgpu|mmio|/sys/bus/pci|/sys/devices/pci|/proc/bus/pci|resource[0-9]|/dev/dri|/dev/mem'
# hw_source ROOT SRC: true if SRC (comments included) or the code of anything
# it imports (transitively, resolved against ROOT and the importer's
# directory; `//` comments stripped as the lexers read them -- not inside a
# "..." or '...' literal; neither language has block comments) mentions
# hardware access.
hw_source() {
    python3 -I - "$1" "$2" "$HW_RE" << 'EOP'
import os, re, sys
wt, src, pat = sys.argv[1], sys.argv[2], re.compile(sys.argv[3], re.I)
bar = re.compile(r'\bBAR[0-9]?\b')
imp = re.compile(r'^\s*import\s+"([^"]+)"', re.M)
def strip(t):
    out, i, n, q = [], 0, len(t), None
    while i < n:
        c = t[i]
        if q:
            out.append(c)
            if c == '\\' and i + 1 < n: out.append(t[i + 1]); i += 2; continue
            if c == q or c == '\n': q = None
        elif c in '"\'': q = c; out.append(c)
        elif t.startswith('//', i):
            j = t.find('\n', i); i = n if j < 0 else j; continue
        else: out.append(c)
        i += 1
    return ''.join(out)
first = os.path.realpath(src)
seen, todo = set(), [src]
while todo:
    p = os.path.realpath(todo.pop())
    if p in seen or not os.path.isfile(p): continue
    seen.add(p)
    t = open(p, errors='replace').read()
    code = t if p == first else strip(t)
    if pat.search(code) or bar.search(code): sys.exit(0)
    for m in imp.findall(t):
        todo += [os.path.join(wt, m), os.path.join(os.path.dirname(p), m)]
sys.exit(1)
EOP
}
# scanner_check: hw_source on a fake tree -- code in an import after a
# string holding "/*", or after "http://", is still code; a mention inside a
# // comment is not; a comment after a string is a comment.
scanner_check() {
    local T="$O/scanfake" bad=0 f want
    mkdir -p "$T/std" || return 1
    printf 'fn g() {\n    uint64 a = "/dev/*"\n    kfd_open_device()\n    uint64 b = "*/"\n}\n' > "$T/std/glob.mlr"
    printf 'fn u() {\n    uint64 u = "http://example"; kfd_open_device()\n}\n' > "$T/std/url.mlr"
    printf 'fn c() {\n    kfd_open_device()\n}\n' > "$T/std/ctl.mlr"
    printf 'fn n() {\n    // the KFD shim lives elsewhere\n}\n' > "$T/std/cmt.mlr"
    printf 'fn s() {\n    uint64 u = "http://x" // see amdgpu docs\n    uint64 q = 39 // a quote char: '"'"'\n}\n' > "$T/std/strcmt.mlr"
    for f in glob:1 url:1 ctl:1 cmt:0 strcmt:0; do
        want=${f#*:}; f=${f%:*}
        printf 'import "std/%s.mlr"\nfn main() { }\n' "$f" > "$T/$f.mlr"
        if hw_source "$T" "$T/$f.mlr"; then got=1; else got=0; fi
        if [ $got = "$want" ]; then echo "  scanner $f: PASS"; else echo "  scanner $f: FAIL (flagged=$got, want $want)"; bad=1; fi
    done
    rm -rf "$T"
    return $bad
}
# sandbox_check: the real sandbox must pass, every simulated leak must be
# refused and named. Fakes only: ordinary files and directories under OUTDIR.
sandbox_check() {
    local FK="$O/fake" bad=0 n=0
    mkdir -p "$FK/dir" && : > "$FK/file" && : > "$FK/dir/devices" || return 1
    check() { # check NAME WANT PREFIX...
        local name=$1 want=$2 out rc; shift 2
        n=$((n+1)); out=$(self_test "$@" 2>&1); rc=$?
        if [ "$name" = real ]; then
            [ $rc -eq 0 ] && echo "  real sandbox: PASS" || { echo "  real sandbox: FAIL ($out)"; bad=1; }
        elif [ $rc -ne 0 ] && [[ "$out" == *"$want"* ]]; then echo "  leak $name: PASS (${out#compiler-identity: })"
        else echo "  leak $name: FAIL (rc $rc, want '$want': $out)"; bad=1; fi
    }
    check real "" "${SBX[@]}"
    check /dev/kfd "SEES /dev/kfd" "${SBX[@]}" --ro-bind "$FK/file" /dev/kfd
    check /dev/dri "SEES /dev/dri" "${SBX[@]}" --ro-bind "$FK/dir" /dev/dri
    check /dev/mem "SEES /dev/mem" "${SBX[@]}" --ro-bind "$FK/file" /dev/mem
    check /dev/vfio "EXTRA-DEV /dev/vfio" "${SBX[@]}" --ro-bind "$FK/dir" /dev/vfio
    check /sys/bus/pci "SEES /sys/bus/pci" "${SBX[@]}" --ro-bind "$FK/dir" /sys/bus/pci
    check /sys/class/drm "SEES /sys" "${SBX[@]}" --ro-bind "$FK/dir" /sys/class/drm
    check /proc/bus/pci "SEES /proc/bus/pci/devices" "${SBX[@]}" --ro-bind "$FK/dir" /proc/bus/pci
    check network "NET " "${SBX[@]/--unshare-all/--unshare-user}"
    rm -rf "$FK"
    echo "  $n cases"
    return $bad
}
if [ $MODE = check ]; then sandbox_check; r1=$?; scanner_check; r2=$?; exit $(( r1 || r2 ? 3 : 0 )); fi
SC=$(sandbox_check) || { echo "$SC"; echo "compiler-identity: sandbox check failed; nothing built or run" >&2; exit 3; }
echo "sandbox check: passed ($(echo "$SC" | tail -1 | tr -dc 0-9) cases)"
SC=$(scanner_check) || { echo "$SC"; echo "compiler-identity: hardware-scanner check failed; nothing built or run" >&2; exit 3; }
echo "scanner check: passed"
: > "$O/legs.txt"
export HOME="$O/home" XDG_CONFIG_HOME="$O/home"
if [ "$L" = ml ]; then mkdir -p "$HOME/.local/share/mlrift" && ln -sfn "$WT/std" "$HOME/.local/share/mlrift/std" || exit 2; fi
if [ "$L" = kr ]; then EXT=kr; ARCHS="x86_64 arm64 arm32 x86 riscv32"; ROOTS=("$WT/tests" "$WT/std" "$WT/examples" "$WT/benchmarks")
else EXT=mlr; ARCHS="x86_64 arm64 riscv32"; ROOTS=("$WT/tests" "$WT/std" "$WT/examples"); fi

# Runners. RUNQ[arch] = the qemu path (empty for x86_64); a qemu found
# outside /usr is bound read-only at its own path (QBIND).
declare -A RUNQ RUNOK
QBIND=()
for a in $ARCHS; do
    case $a in
        x86_64) RUNQ[$a]=""; continue ;;
        arm64) qn=${QEMU_AARCH64:-qemu-aarch64} ;; arm32) qn=${QEMU_ARM:-qemu-arm} ;;
        x86) qn=${QEMU_I386:-qemu-i386} ;; riscv32) qn=${QEMU_RISCV32:-qemu-riscv32} ;;
    esac
    qp=$(command -v -- "$qn" 2> /dev/null); case $qp in /*) ;; *) qp="" ;; esac
    RUNQ[$a]=$qp
    if [ -n "$qp" ]; then case $qp in /usr/*) ;; *) QBIND+=(--ro-bind "$(realpath -e -- "$qp")" "$qp") ;; esac; fi
done
SBXR=("${SBX[@]}" "${QBIND[@]}")
# Programs start behind a marker, so a sandbox that never started one is told
# apart from one that did.
LAUNCH=(/bin/sh -c 'printf "<S>"; exec "$@"' sh)
# runit ARCH BIN -> "md5 rcN", or "nolaunch rcN" if the sandbox never started it
runit() {
    local q=() rc o="$O/.run.out"
    case $1 in x86_64) ;; riscv32) q=("${RUNQ[$1]}" -R 0x20000000) ;; *) q=("${RUNQ[$1]}") ;; esac
    ( ulimit -c 0; timeout -k 2 10 "${SBXR[@]}" "${LAUNCH[@]}" "${q[@]}" "$2" < /dev/null > "$o" 2> /dev/null ); rc=$?
    if [ "$(head -c 3 "$o")" = "<S>" ]; then printf '%s rc%s ' "$(tail -c +4 "$o" | md5sum | cut -c1-8)" $rc
    else printf 'nolaunch rc%s ' $rc; fi
    rm -f "$o"
}
# The runner check: BASE builds a one-line RUNNER-OK program for each arch
# into OUTDIR, and it must print exactly that through the real runner, in the
# sandbox (this also proves OUTDIR allows exec). An arch that fails has its
# pairs reported "unverified:no-runner".
RSRC="$O/runner_ok.$EXT"
printf 'fn main() {\n    println("RUNNER-OK")\n    exit(0)\n}\n' > "$RSRC"
RWANT="$(printf 'RUNNER-OK\n' | md5sum | cut -c1-8) rc0 "
for a in $ARCHS; do
    rb="$O/runner_ok_$a"; rm -f "$rb"
    ( cd "$O" && ulimit -v 2000000 && timeout 20 "$B" --arch=$a "$RSRC" -o "$rb" > /dev/null 2>&1 )
    if [ ! -s "$rb" ]; then why="BASE did not build the runner program"
    elif [ $a != x86_64 ] && [ -z "${RUNQ[$a]}" ]; then why="no qemu found"
    else chmod +x "$rb"; got=$(runit $a "$rb"); [ "$got" = "$RWANT" ] && why="" || why="runner program gave '$got', want '$RWANT'"; fi
    rm -f "$rb"
    if [ -z "$why" ]; then RUNOK[$a]=1; else RUNOK[$a]=0; echo "runner $a: FAILED ($why); its pairs are unverified:no-runner"; fi
done
rm -f "$RSRC"
same=0; diff=0; rundiff=0; unver=0; lfail=0; nrun=0; norun=0; exonly=0; hw=0; bm=0; nb=0; fs_built=0; fs_same=0; fs_diff=0; fs_bm=0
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
    [ -n "$ishw" ] || { if hw_source "$WT" "$src"; then ishw=yes; else ishw=no; fi; }
    if [ $ishw = yes ]; then
      hw=$((hw+1)); echo "DIFF $n ror $ror run=not-run:hardware"
    elif [ "${RUNOK[$a]}" != 1 ]; then
      norun=$((norun+1)); echo "DIFF $n ror $ror run=unverified:no-runner"
    else
      rb=$(runit $a "$ob"); rf=$(runit $a "$of"); nrun=$((nrun+1))
      if [ "${rb%% *}" = nolaunch ] || [ "${rf%% *}" = nolaunch ]; then r="unverified:launch-failed"; lfail=$((lfail+1))
      elif [ "$rb" != "$rf" ]; then r=DIFFERENT; rundiff=$((rundiff+1))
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
echo "identical=$same differ=$diff (run-different=$rundiff run-unverified=$unver run-launch-failed=$lfail run-no-runner=$norun run-exit-code-only=$exonly not-run-hardware=$hw) build-mismatch=$bm not-built=$nb; retry legs rescued $fs_built of $nb (identical=$fs_same differ=$fs_diff) retry-build-mismatch=$fs_bm, $((nb - fs_built)) not covered"
# pairs that needed a run, and how many of them actually ran
need=$((nrun + norun)); ran=$((nrun - lfail))
[ $need -gt 0 ] && [ $ran -eq 0 ] && echo "compiler-identity: no run launched ($lfail failed to launch, $norun had no runner)" >&2
[ $rundiff -eq 0 ] && [ $bm -eq 0 ] && [ $fs_bm -eq 0 ] && { [ $need -eq 0 ] || [ $ran -gt 0 ]; }

#!/bin/bash
# compiler-identity.sh LANG WT BASE FIX OUTDIR -- does a compiler change move
# any program? Built for #711 (the rotate peephole); not run by the suite.
#   LANG kr|ml. Compiles every .kr/.mlr under WT's tests, std, examples (and
#   benchmarks for kr) with both compilers on each Linux target (kr: x86_64
#   arm64 arm32 x86 riscv32; ml: x86_64 arm64 riscv32). Per pair:
#   identical bytes, or DIFF with the ROR-site count base->fix AND a run of
#   both binaries (stdin /dev/null, 10 s timeout, qemu for non-host targets)
#   whose stdout+exit status must match ("run=same" / "run=DIFFERENT").
#   Matching runs that both died (signal or timeout: status >= 124) or both
#   printed nothing prove little, so they print "run=unverified" instead.
#   A source neither compiler builds is retried with --freestanding (and, for
#   ml, --target=amdgpu-native and --target=esp32); build and byte/ROR compare
#   only -- such images are not run. The summary says how many of the
#   not-built sources a leg rescued: the rest are NOT covered. Run it with
#   HOME (and XDG_CONFIG_HOME) set to a scratch directory; ml: that HOME must carry
#   .local/share/mlrift/std -> WT/std so `import "std/..."` resolves.
[ $# -eq 5 ] || { sed -n '2,20p' "$0"; exit 2; }
L=$1; WT=$2; B=$3; F=$4; O=$5; mkdir -p $O; H=$WT/tests/helpers/ror_sites.py
if [ $L = kr ]; then EXT=kr; ARCHS="x86_64 arm64 arm32 x86 riscv32"; ROOTS="$WT/tests $WT/std $WT/examples $WT/benchmarks"
else EXT=mlr; ARCHS="x86_64 arm64 riscv32"; ROOTS="$WT/tests $WT/std $WT/examples"; fi
runner() { case $1 in x86_64) echo "" ;; arm64) echo qemu-aarch64 ;; arm32) echo qemu-arm ;; x86) echo qemu-i386 ;; riscv32) echo "qemu-riscv32 -R 0x20000000" ;; esac; }
runit() { ( cd $O; ulimit -c 0; timeout -k 2 10 $(runner $1) "$2" < /dev/null 2>/dev/null | md5sum | cut -c1-8; echo "rc${PIPESTATUS[0]}" ) 2>/dev/null | tr '\n' ' '; }
same=0; diff=0; rundiff=0; unver=0; nb=0; fs_built=0; fs_same=0; fs_diff=0
for src in $(find $ROOTS -name "*.$EXT" | sort); do
  case $src in */rot711/xtensa.*) continue ;; esac
  for a in $ARCHS; do
    n=$(echo ${src#$WT/} | tr / _)_$a; rm -f $O/$n.b $O/$n.f
    ( cd $WT; ulimit -v 2000000; timeout 20 $B --arch=$a $src -o $O/$n.b > /dev/null 2>&1 )
    ( cd $WT; ulimit -v 2000000; timeout 20 $F --arch=$a $src -o $O/$n.f > /dev/null 2>&1 )
    if [ ! -s $O/$n.b ] && [ ! -s $O/$n.f ]; then
      nb=$((nb+1)); rm -f $O/$n.b $O/$n.f
      # Retry legs, first that builds wins: --freestanding on this arch; and,
      # once per source (on the x86_64 pass), ML's --target=amdgpu-native
      # (compile only, never run) and --arch=xtensa --freestanding
      # --target=esp32. Byte/ROR compare only.
      legs="--arch=$a --freestanding"
      if [ $L = ml ] && [ $a = x86_64 ]; then legs="$legs|--target=amdgpu-native|--arch=xtensa --freestanding --target=esp32"; fi
      built=""
      IFS='|' read -ra LEGS <<< "$legs"
      for lg in "${LEGS[@]}"; do
        rm -f $O/$n.b $O/$n.f
        ( cd $WT; ulimit -v 4000000; timeout 60 $B $lg $src -o $O/$n.b > /dev/null 2>&1 )
        ( cd $WT; ulimit -v 4000000; timeout 60 $F $lg $src -o $O/$n.f > /dev/null 2>&1 )
        if [ -s $O/$n.b ] && [ -s $O/$n.f ]; then built="$lg"; break; fi
        if [ -s $O/$n.b ] || [ -s $O/$n.f ]; then echo "FS-BUILD-MISMATCH $n [$lg]"; fi
      done
      if [ -n "$built" ]; then
        fs_built=$((fs_built+1)); la=$a; case "$built" in *xtensa*) la=xtensa ;; *amdgpu*) la=x86_64 ;; esac
        echo "LEG $n [$built]" >> $O/legs.txt
        if cmp -s $O/$n.b $O/$n.f; then fs_same=$((fs_same+1)); else fs_diff=$((fs_diff+1)); echo "FS-DIFF $n [$built] ror $( [ $la = xtensa ] && echo n/a || python3 -I -B $H $la $O/$n.b 2>&1)->$( [ $la = xtensa ] && echo n/a || python3 -I -B $H $la $O/$n.f 2>&1)"; fi
      fi
      rm -f $O/$n.b $O/$n.f; continue
    fi
    if [ ! -s $O/$n.b ] || [ ! -s $O/$n.f ]; then echo "BUILD-MISMATCH $n"; rm -f $O/$n.b $O/$n.f; continue; fi
    if cmp -s $O/$n.b $O/$n.f; then same=$((same+1)); rm -f $O/$n.b $O/$n.f; continue; fi
    diff=$((diff+1)); chmod +x $O/$n.b $O/$n.f
    rb=$(runit $a $O/$n.b); rf=$(runit $a $O/$n.f)
    r=same
    if [ "$rb" != "$rf" ]; then r=DIFFERENT; rundiff=$((rundiff+1))
    else
      rc=${rb##*rc}; rc=${rc%% *}
      if [ "$rc" -ge 124 ] || [ "${rb%% *}" = d41d8cd9 ]; then r=unverified; unver=$((unver+1)); fi
    fi
    echo "DIFF $n ror $(python3 -I -B $H $a $O/$n.b 2>&1)->$(python3 -I -B $H $a $O/$n.f 2>&1) run=$r [$rb| $rf]"
    rm -f $O/$n.b $O/$n.f
  done
done
echo "identical=$same differ=$diff (run-different=$rundiff run-unverified=$unver) not-built=$nb; retry legs rescued $fs_built of $nb (identical=$fs_same differ=$fs_diff), $((nb - fs_built)) not covered"

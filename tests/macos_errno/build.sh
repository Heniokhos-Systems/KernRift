#!/bin/bash
# build.sh KRC OUT -- cross-build the #164, #618 and #620 probes for macOS into OUT, for run_macos.sh,
# tests/fixtures/time_basic.kr and w_sleep.kr (the #619 rows), and three programs the Linux suite can
# only build for macOS: tests/diff/corpus/device_narrow_width.kr (#636), the tutorial pager
# examples/tutorial-btree (#650) and tests/fixtures/io_read_line_eof.kr (#637, run on a piped stdin).
# KRC is a Linux krc. Names: OUT/<program>-<arch>-<ir|legacy>.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
KRC=$(realpath "$1"); mkdir -p "$2"; OUT=$(cd "$2" && pwd)
SRC=$(mktemp -d); trap 'rm -rf "$SRC"' EXIT
cp "$HERE"/*.kr "$SRC/"; ln -s "$HERE/../../std" "$SRC/std"     # lasterr.kr imports std/sys.kr
cd "$SRC"
for arch in x86_64 arm64; do
    "$KRC" --arch=$arch --emit=macho lasterr.kr -o "$OUT/lasterr-$arch-ir"
    for be in ir legacy; do
        f=; [ $be = legacy ] && f=--legacy
        "$KRC" $f --arch=$arch --emit=macho calls.kr -o "$OUT/calls-$arch-$be"
        "$KRC" $f --arch=$arch --emit=macho --debug traps.kr -o "$OUT/traps-$arch-$be"
        "$KRC" $f --arch=$arch --emit=macho --debug inbounds.kr -o "$OUT/inbounds-$arch-$be"
        "$KRC" $f --arch=$arch --emit=macho gtod.kr -o "$OUT/gtod-$arch-$be"           # #618
        "$KRC" $f --arch=$arch --emit=macho darwin_nums.kr -o "$OUT/darwin_nums-$arch-$be"   # #620 L3
        "$KRC" $f --arch=$arch --emit=macho "$HERE/w_sleep.kr" -o "$OUT/w_sleep-$arch-$be"   # #619 (imports ../../std/time.kr)
        # #619: built where it is (it imports ../../std/time.kr)
        "$KRC" $f --arch=$arch --emit=macho "$HERE/../fixtures/time_basic.kr" -o "$OUT/time_basic-$arch-$be"
        # #636 / #650 / #637: built where they are (relative imports)
        "$KRC" $f --arch=$arch --emit=macho "$HERE/../diff/corpus/device_narrow_width.kr" -o "$OUT/device_narrow_width-$arch-$be"
        "$KRC" $f --arch=$arch --emit=macho "$HERE/../../examples/tutorial-btree/main.kr" -o "$OUT/pager-$arch-$be"
        "$KRC" $f --arch=$arch --emit=macho "$HERE/../fixtures/io_read_line_eof.kr" -o "$OUT/io_read_line_eof-$arch-$be"
    done
done

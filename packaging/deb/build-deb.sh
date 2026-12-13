#!/bin/bash
# Build the .deb packages for KernRift.
#
#   build-deb.sh VERSION                      release mode: download the v$VERSION release assets
#   build-deb.sh --local DIST_DIR VERSION     local mode: take the binaries from DIST_DIR (release.yml's
#                                             asset names) and std/, kr.sh, LICENSE, NOTICE from this tree
#
# Produces kernrift_VERSION_amd64.deb and kernrift_VERSION_arm64.deb in the CURRENT directory (local mode:
# kernrift_VERSION_ARCH_local.deb) -- both or neither -- and prints their paths. It never uploads or copies a package anywhere:
# publishing is packaging/deb/update-apt-repo.sh, run on the apt host.
#
# Layout (the `make install` layout, every channel): /usr/bin/krc, /usr/bin/kr-bin (the runner),
# /usr/bin/kr (packaging/kr.sh, the wrapper that runs kr-bin and handles the Termux exec fallback),
# /usr/share/kernrift/std/*.kr, /usr/share/doc/kernrift/{LICENSE,NOTICE}. Control: Package kernrift,
# Provides krc, kr; Depends bash (kr is a bash script). A local build carries `X-KernRift-Build: local`,
# which update-apt-repo.sh refuses, so a local package cannot be published by accident.
#
# Refuses to write any package (exit 1) when: a binary is not an ELF of the package's architecture; the
# host-architecture krc does not report VERSION; std/ has fewer than 30 modules; the built control lacks
# the Provides line.
set -euo pipefail

REPO="Heniokhos-Systems/KernRift"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOCAL=""
if [ "${1:-}" = "--local" ]; then
    LOCAL="${2:?--local needs DIST_DIR}"; VERSION="${3:?--local needs VERSION}"
    [ -d "$LOCAL" ] || { echo "ERROR: --local: no directory $LOCAL" >&2; exit 1; }
    LOCAL="$(cd "$LOCAL" && pwd)"
else
    VERSION="${1:?usage: build-deb.sh VERSION | build-deb.sh --local DIST_DIR VERSION}"
fi
printf '%s' "$VERSION" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "ERROR: bad version '$VERSION'" >&2; exit 1; }
BASE="https://github.com/$REPO/releases/download/v$VERSION"
RAW="https://raw.githubusercontent.com/$REPO/v$VERSION"

die() { echo "ERROR: $*" >&2; exit 1; }
# Both packages are built into OUT and moved into the current directory only when BOTH succeeded: a refusal
# leaves no package at all.
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT

# fetch SRC_NAME DEST: a release asset (or, local mode, DIST_DIR/SRC_NAME)
fetch_asset() {
    if [ -n "$LOCAL" ]; then cp "$LOCAL/$1" "$2" 2>/dev/null || die "--local: $LOCAL/$1 is missing"
    else curl -sSLf -o "$2" "$BASE/$1" || die "download failed: $BASE/$1"; fi
}
# fetch_tree PATH DEST: a file of the tagged tree (or, local mode, this tree)
fetch_tree() {
    if [ -n "$LOCAL" ]; then cp "$ROOT/$1" "$2" 2>/dev/null || die "--local: $ROOT/$1 is missing"
    else curl -sSLf -o "$2" "$RAW/$1" || die "download failed: $RAW/$1"; fi
}
# The ELF e_machine of FILE: 62 = x86-64, 183 = AArch64 (od only; `file` is not required).
elf_machine() {
    [ "$(head -c 4 "$1" | od -An -tx1 | tr -d ' \n')" = "7f454c46" ] || { echo none; return; }
    od -An -tu2 -j 18 -N 2 "$1" | tr -d ' \n'
}

build_deb() {
    local arch="$1" asset_arch="$2" want_machine="$3"
    local name="kernrift_${VERSION}_${arch}"
    [ -n "$LOCAL" ] && name="${name}_local"
    # the package tree lives inside OUT, so the EXIT trap removes it on every path (a die included)
    local PKG="$OUT/tree.$arch/$name"
    mkdir -p "$PKG/DEBIAN" "$PKG/usr/bin" "$PKG/usr/share/kernrift/std" "$PKG/usr/share/doc/kernrift"

    fetch_asset "krc-linux-$asset_arch" "$PKG/usr/bin/krc"
    fetch_asset "kr-linux-$asset_arch" "$PKG/usr/bin/kr-bin"
    fetch_tree "packaging/kr.sh" "$PKG/usr/bin/kr"
    chmod 755 "$PKG/usr/bin/krc" "$PKG/usr/bin/kr-bin" "$PKG/usr/bin/kr"
    for b in krc kr-bin; do
        m=$(elf_machine "$PKG/usr/bin/$b")
        [ "$m" = "$want_machine" ] || die "$arch: usr/bin/$b is not an ELF for $arch (e_machine $m, want $want_machine)"
    done
    # the host can run its own architecture's krc: it must report VERSION
    local host_m=""
    case "$(uname -m)" in x86_64) host_m=62 ;; aarch64|arm64) host_m=183 ;; esac
    if [ "$host_m" = "$want_machine" ]; then
        "$PKG/usr/bin/krc" --version 2>/dev/null | grep -q "^krc $VERSION " \
            || die "$arch: usr/bin/krc --version does not report $VERSION ($("$PKG/usr/bin/krc" --version 2>&1 | head -1))"
    fi

    # stdlib: the module list comes from the tree being packaged (this one, or the tag's via the API)
    local mods n=0
    if [ -n "$LOCAL" ]; then mods=$(cd "$ROOT/std" && ls *.kr)
    else mods=$(curl -sSLf "https://api.github.com/repos/$REPO/contents/std?ref=v$VERSION" \
                | grep -oE '"name": *"[a-zA-Z0-9_]+\.kr"' | sed -E 's/.*"([^"]+\.kr)"/\1/' | sort -u); fi
    for f in $mods; do fetch_tree "std/$f" "$PKG/usr/share/kernrift/std/$f"; n=$((n + 1)); done
    [ "$n" -ge 30 ] || die "only $n stdlib modules -- expected 30+; a silently short stdlib is worse than no package"
    fetch_tree LICENSE "$PKG/usr/share/doc/kernrift/LICENSE"
    fetch_tree NOTICE "$PKG/usr/share/doc/kernrift/NOTICE"

    {
        echo "Package: kernrift"
        echo "Version: $VERSION"
        echo "Section: devel"
        echo "Priority: optional"
        echo "Architecture: $arch"
        echo "Depends: bash"
        echo "Provides: krc, kr"
        [ -n "$LOCAL" ] && echo "X-KernRift-Build: local"
        echo "Maintainer: Pantelis Christou <contact@heniokhos.com>"
        echo "Homepage: https://kernrift.org"
        cat <<'EOF'
Description: Self-hosted systems language compiler for kernel and bare-metal development
 KernRift is a self-hosting systems language compiler with an optimising IR
 backend (not SSA) that emits native machine code directly -- no LLVM, no C,
 no external assembler. It produces native executables for x86_64, AArch64,
 ARM32 (ARMv7-A), x86 (IA-32 / Win32 PE32), RISC-V 32 (RV32IMAFD) and
 Xtensa LX6, including direct-boot ESP32 images, bare-metal flat images,
 shared libraries, signed Android APKs, and Linux kernel modules. It
 self-compiles in about half a second on modern hardware, reaching a
 bit-identical bootstrap fixed point. Kernel-first features include device
 blocks for typed MMIO, inline assembly, atomic and bitfield operations,
 signed comparisons, slice parameters, and a freestanding mode for targets
 with no operating system.
 .
 krc is a single static binary with no dependencies; the kr launcher is a
 bash script that runs the kr-bin runner.
EOF
    } > "$PKG/DEBIAN/control"

    dpkg-deb --build --root-owner-group "$PKG" "$OUT/$name.deb" > /dev/null
    rm -rf "$OUT/tree.$arch"
    dpkg-deb -f "$OUT/$name.deb" Provides | grep -qx 'krc, kr' || die "$name.deb: no 'Provides: krc, kr'"
}

echo "=== KernRift $VERSION .deb packages${LOCAL:+ (local build from $LOCAL -- not publishable)} ===" >&2
build_deb amd64 x86_64 62
build_deb arm64 arm64 183
for f in "$OUT"/*.deb; do mv "$f" ./; echo "$PWD/$(basename "$f")"; done

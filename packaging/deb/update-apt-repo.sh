#!/bin/bash
# Check, rebuild and re-sign the KernRift apt repository (a flat repo: `deb <url> ./`, the .debs in debs/).
#
#   update-apt-repo.sh --key=KEYID REPO_DIR                  check, then rebuild + sign + install the metadata
#   update-apt-repo.sh --check-only [--sums=FILE] REPO_DIR   check only: writes nothing, needs no gpg
#
# The key ID may also come from KERNRIFT_APT_KEY. This script holds no key material and no private path;
# it signs with the key already in the running user's gpg keyring (the apt host's).
#
# Checks (any failure: exit 1, nothing signed, the live metadata untouched):
#   - every debs/*.deb: its control's Package / Version / Architecture name it exactly
#     (<Package>_<Version>_<Architecture>.deb); no `X-KernRift-Build` field (a build-deb.sh --local package);
#     no two files with the same (Package, Version, Architecture);
#   - the newest version (dpkg --compare-versions) exists for BOTH amd64 and arm64;
#   - that version's usr/bin/krc and usr/bin/kr-bin match the GitHub release's SHA256SUMS
#     (krc-linux-x86_64 / kr-linux-x86_64, the -arm64 ones). A signing run always fetches SHA256SUMS from the
#     release of that tag and refuses if it cannot; --sums=FILE is accepted ONLY with --check-only;
#   - the Packages index lists every .deb exactly once, each Filename exists with the stated Size and SHA256;
#   - Release's MD5Sum / SHA1 / SHA256 / SHA512 lines match Packages and Packages.gz; Packages.gz passes
#     `gzip -t` and decompresses to Packages.
# A signing run also requires:
#   - the newest version's usr/bin/kr to equal packaging/kr.sh of the v<newest> tag (fetched);
#   - the key: --key= must name exactly ONE secret key, and its fingerprint must EQUAL the one primary key in
#     the LIVE REPO_DIR/kernrift-archive-keyring.gpg (what every client trusts). The signatures are verified
#     with gpgv against that live keyring. The public-key files (kernrift-archive-keyring.gpg,
#     kernrift-repo-public.asc) are never written: a new repository's first keyring is placed by hand;
#   - the new Release's header (every field but Date) to equal the live Release's, when there is one.
# --check-only runs them on the live repo (its Packages / Release, when present). A signing run builds
# Packages, Packages.gz, Release, Release.gpg and InRelease in REPO_DIR/.staging.<pid>, checks and signs there,
# verifies the signatures with gpgv against the live public keyring and the Release hashes against the
# staged files, and only then renames them into place: Packages and Packages.gz first, Release, Release.gpg
# and InRelease last. Accepted window (renames are atomic per file, not as a set): a client that fetches
# between the two groups may see one hash mismatch, which the next `apt update` clears.
# There is no option or variable that skips a check.
set -uo pipefail

REPO_GH="Heniokhos-Systems/KernRift"
CHECK_ONLY=0; KEY="${KERNRIFT_APT_KEY:-}"; SUMS=""; DIR=""
for a in "$@"; do
    case "$a" in
        --check-only) CHECK_ONLY=1 ;;
        --key=*) KEY="${a#--key=}" ;;
        --sums=*) SUMS="${a#--sums=}" ;;
        -*) echo "update-apt-repo: unknown option '$a' (accepted: --check-only, --key=, --sums= with --check-only)" >&2; exit 2 ;;
        *) [ -z "$DIR" ] || { echo "update-apt-repo: one REPO_DIR only" >&2; exit 2; }; DIR="$a" ;;
    esac
done
[ -n "$DIR" ] && [ -d "$DIR/debs" ] || { echo "update-apt-repo: REPO_DIR with a debs/ directory required" >&2; exit 2; }
if [ -n "$SUMS" ] && [ $CHECK_ONLY = 0 ]; then
    echo "update-apt-repo: --sums= is accepted only with --check-only; a signing run fetches SHA256SUMS from the release" >&2; exit 2
fi
if [ $CHECK_ONLY = 0 ] && [ -z "$KEY" ]; then
    echo "update-apt-repo: a signing run needs --key=KEYID (or KERNRIFT_APT_KEY)" >&2; exit 2
fi
DIR="$(cd "$DIR" && pwd)"
SCRATCH="$(mktemp -d)"; STAGE=""
cleanup() { rm -rf "$SCRATCH"; [ -n "$STAGE" ] && rm -rf "$STAGE"; }
trap cleanup EXIT
fail() { echo "update-apt-repo: FAIL: $*" >&2; exit 1; }

# ---- 1. the .debs themselves -------------------------------------------------------------------
cd "$DIR"
shopt -s nullglob
debs=(debs/*.deb)
[ ${#debs[@]} -gt 0 ] || fail "debs/ holds no .deb"
declare -A seen
newest=""
for f in "${debs[@]}"; do
    p=$(dpkg-deb -f "$f" Package 2>/dev/null) || fail "$f: not a readable .deb"
    v=$(dpkg-deb -f "$f" Version); ar=$(dpkg-deb -f "$f" Architecture)
    [ -z "$(dpkg-deb -f "$f" X-KernRift-Build)" ] || fail "$f: a local build (X-KernRift-Build: $(dpkg-deb -f "$f" X-KernRift-Build)) -- never published"
    # the duplicate check comes before the name check: a renamed copy of a package is reported as what it is
    k="$p|$v|$ar"
    [ -z "${seen[$k]:-}" ] || fail "$f: duplicate (Package, Version, Architecture) = ($p, $v, $ar), also ${seen[$k]}"
    seen[$k]="$f"
    [ "$(basename "$f")" = "${p}_${v}_${ar}.deb" ] || fail "$f: its control says ${p}_${v}_${ar} -- the file name and the control disagree"
    if [ "$p" = kernrift ]; then
        if [ -z "$newest" ] || dpkg --compare-versions "$v" gt "$newest"; then newest="$v"; fi
    fi
done
[ -n "$newest" ] || fail "no kernrift package in debs/"
for ar in amd64 arm64; do
    [ -n "${seen[kernrift|$newest|$ar]:-}" ] || fail "the newest version $newest has no $ar package (both amd64 and arm64 are required)"
done
echo "update-apt-repo: ${#debs[@]} packages; newest kernrift $newest for amd64 and arm64"

# ---- 2. the newest binaries against the release's SHA256SUMS --------------------------------------
if [ $CHECK_ONLY = 0 ]; then
    SUMS="$SCRATCH/SHA256SUMS"
    curl --fail --location --silent --show-error --retry 3 --connect-timeout 15 -o "$SUMS" \
        "https://github.com/$REPO_GH/releases/download/v$newest/SHA256SUMS" \
        || fail "cannot fetch SHA256SUMS of the v$newest release -- refusing to sign"
fi
if [ -n "$SUMS" ]; then
    [ -r "$SUMS" ] || fail "--sums: cannot read $SUMS"
    for pair in amd64:x86_64 arm64:arm64; do
        ar=${pair%%:*}; aa=${pair#*:}; f="${seen[kernrift|$newest|$ar]}"
        for b in krc:krc kr-bin:kr; do
            inpkg=${b%%:*}; asset="${b#*:}-linux-$aa"
            want=$(awk -v n="$asset" '$2 == n && $1 ~ /^[0-9a-f]{64}$/ {print $1}' "$SUMS")
            [ -n "$want" ] || fail "SHA256SUMS has no entry for $asset"
            got=$(dpkg-deb --fsys-tarfile "$f" | tar -xOf - "./usr/bin/$inpkg" 2>/dev/null | sha256sum | cut -d' ' -f1)
            [ "$got" = "$want" ] || fail "$f: usr/bin/$inpkg is not the released $asset (sha256 $got, release $want)"
        done
    done
    echo "update-apt-repo: v$newest binaries match the release's SHA256SUMS"
else
    echo "update-apt-repo: note: --check-only without --sums: the release binaries were not compared"
fi
if [ $CHECK_ONLY = 0 ]; then
    curl --fail --location --silent --show-error --retry 3 --connect-timeout 15 -o "$SCRATCH/kr.sh" \
        "https://raw.githubusercontent.com/$REPO_GH/v$newest/packaging/kr.sh" \
        || fail "cannot fetch packaging/kr.sh of the v$newest tag -- refusing to sign"
    for ar in amd64 arm64; do
        f="${seen[kernrift|$newest|$ar]}"
        dpkg-deb --fsys-tarfile "$f" | tar -xOf - ./usr/bin/kr 2>/dev/null | cmp -s - "$SCRATCH/kr.sh" \
            || fail "$f: usr/bin/kr is not packaging/kr.sh of the v$newest tag"
    done
    echo "update-apt-repo: v$newest usr/bin/kr is the tag's packaging/kr.sh"
fi

# ---- 3. an index and its Release ----------------------------------------------------------------
check_index() {   # <Packages> : every .deb listed once, each Filename present with its Size / SHA256
    local pk="$1" fn sz sh n
    declare -A listed=()
    while IFS='|' read -r fn sz sh; do
        [ -n "$fn" ] || continue
        [ -z "${listed[$fn]:-}" ] || fail "$pk lists $fn twice"
        listed[$fn]=1
        [ -f "$fn" ] || fail "$pk lists $fn, which does not exist"
        [ "$(stat -c %s "$fn")" = "$sz" ] || fail "$pk: $fn Size $sz, the file has $(stat -c %s "$fn")"
        [ "$(sha256sum < "$fn" | cut -d' ' -f1)" = "$sh" ] || fail "$pk: $fn SHA256 differs from the file"
    done < <(awk '/^Filename:/ {f=$2} /^Size:/ {s=$2} /^SHA256:/ {h=$2} /^$/ {if (f!="") print f "|" s "|" h; f=s=h=""} END {if (f!="") print f "|" s "|" h}' "$pk")
    for f in "${debs[@]}"; do [ -n "${listed[$f]:-}" ] || fail "$pk does not list $f"; done
}
check_gz() {   # <dir with Packages, Packages.gz>: Packages.gz is a valid gzip of exactly Packages
    gzip -t "$1/Packages.gz" 2> /dev/null || fail "$1/Packages.gz is not a valid gzip file"
    gzip -cd "$1/Packages.gz" 2> /dev/null | cmp -s - "$1/Packages" || fail "$1/Packages.gz does not decompress to Packages"
}
check_release() {   # <Release> <dir with Packages, Packages.gz>
    local rel="$1" d="$2" alg tool f line
    for alg in MD5Sum:md5sum SHA1:sha1sum SHA256:sha256sum SHA512:sha512sum; do
        tool=${alg#*:}
        for f in Packages Packages.gz; do
            line=$(awk -v sec="${alg%%:*}:" -v f="$f" '$0 == sec {on=1; next} /^[A-Za-z]/ {on=0} on && $3 == f {print $1, $2}' "$rel")
            [ "$line" = "$($tool < "$d/$f" | cut -d' ' -f1) $(stat -c %s "$d/$f")" ] \
                || fail "$rel: the ${alg%%:*} line for $f does not match the file"
        done
    done
}
if [ $CHECK_ONLY = 1 ]; then
    if [ -f Packages ]; then check_index Packages; echo "update-apt-repo: Packages lists every .deb, each present and matching"
    else echo "update-apt-repo: note: no Packages yet"; fi
    if [ -f Packages ] && [ -f Packages.gz ]; then check_gz "$DIR"; echo "update-apt-repo: Packages.gz is Packages, gzipped"; fi
    if [ -f Release ] && [ -f Packages.gz ]; then check_release Release "$DIR"; echo "update-apt-repo: Release matches Packages / Packages.gz"; fi
    echo "update-apt-repo: check-only: OK (nothing written)"
    exit 0
fi

# ---- 4. signing run: build, check, sign and verify in staging; then install ----------------------
command -v dpkg-scanpackages > /dev/null || fail "dpkg-scanpackages (dpkg-dev) is required to rebuild the index"
# The key: exactly one secret key matches KEY, and it is the one key of the LIVE keyring every client trusts
# (a wrong or ambiguous --key= would publish a repository no client can verify).
LIVE_KR="$DIR/kernrift-archive-keyring.gpg"
[ -s "$LIVE_KR" ] || fail "no live $LIVE_KR: the signing key is checked against it (a new repository's first keyring is placed by hand)"
primary_fprs() { awk -F: '$1 == "pub" || $1 == "sec" {p = 1; next} p && $1 == "fpr" {print $10; p = 0}'; }
live_fpr=$(gpg --batch --with-colons --show-keys "$LIVE_KR" 2> /dev/null | primary_fprs)
[ "$(printf '%s' "$live_fpr" | grep -c .)" = 1 ] \
    || fail "the live keyring holds $(printf '%s' "$live_fpr" | grep -c .) primary keys ($(echo $live_fpr)); want exactly one"
sec_fprs=$(gpg --batch --with-colons --list-secret-keys -- "$KEY" 2> /dev/null | primary_fprs)
n=$(printf '%s' "$sec_fprs" | grep -c .)
[ "$n" -ge 1 ] || fail "no secret key '$KEY' in this user's gpg keyring -- refusing to sign"
[ "$n" = 1 ] || fail "--key=$KEY matches $n secret keys ($(echo $sec_fprs)) -- give the full fingerprint"
[ "$sec_fprs" = "$live_fpr" ] || fail "--key=$KEY is $sec_fprs, but the live keyring's key is $live_fpr -- refusing to sign"
echo "update-apt-repo: signing key $live_fpr is the live keyring's"
STAGE="$DIR/.staging.$$"; mkdir "$STAGE" || fail "cannot create $STAGE"
dpkg-scanpackages --multiversion debs /dev/null > "$STAGE/Packages" 2> "$SCRATCH/scan.err" || fail "dpkg-scanpackages: $(head -1 "$SCRATCH/scan.err")"
gzip -9cn "$STAGE/Packages" > "$STAGE/Packages.gz" || fail "gzip could not compress Packages"
check_gz "$STAGE"
check_index "$STAGE/Packages"
{
    printf 'Origin: KernRift\nLabel: KernRift\nSuite: stable\nCodename: stable\nArchitectures: amd64 arm64\nComponents: main\n'
    printf 'Date: %s\n' "$(date -R -u)"
    for alg in MD5Sum:md5sum SHA1:sha1sum SHA256:sha256sum SHA512:sha512sum; do
        echo "${alg%%:*}:"
        for f in Packages Packages.gz; do
            printf ' %s %16d %s\n' "$(${alg#*:} < "$STAGE/$f" | cut -d' ' -f1)" "$(stat -c %s "$STAGE/$f")" "$f"
        done
    done
} > "$STAGE/Release"
if [ -f Release ]; then   # the header clients see: every field but Date as the live Release has it
    hdr() { sed -n '/^MD5Sum:/q; /^Date:/d; p' "$1"; }
    [ "$(hdr Release)" = "$(hdr "$STAGE/Release")" ] || fail "the new Release header differs from the live one: $(diff <(hdr Release) <(hdr "$STAGE/Release") | grep '^[<>]' | tr '\n' ' ')"
fi
gpg --batch --yes --local-user "$live_fpr" -abs -o "$STAGE/Release.gpg" "$STAGE/Release" || fail "gpg could not sign Release with $KEY"
gpg --batch --yes --local-user "$live_fpr" --clearsign -o "$STAGE/InRelease" "$STAGE/Release" || fail "gpg could not clearsign with $KEY"
gpgv --keyring "$LIVE_KR" "$STAGE/Release.gpg" "$STAGE/Release" 2> /dev/null || fail "Release.gpg does not verify against the live keyring"
gpgv --keyring "$LIVE_KR" "$STAGE/InRelease" 2> /dev/null || fail "InRelease does not verify against the live keyring"
check_release "$STAGE/Release" "$STAGE"
for f in Packages Packages.gz Release Release.gpg InRelease; do
    mv -f "$STAGE/$f" "$DIR/$f" || fail "could not install $f (the files before it are installed; re-run)"
done
rmdir "$STAGE"; STAGE=""
echo "update-apt-repo: signed and installed: kernrift $newest (amd64, arm64); ${#debs[@]} packages"

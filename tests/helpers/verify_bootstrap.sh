#!/bin/bash
# tests/helpers/verify_bootstrap.sh FILE -- check a downloaded bootstrap
# compiler against the pin (#661).
#
# Every workflow that downloads the released krc-linux-x86_64 to bootstrap from
# runs this on the file it downloaded, before using it. The sha256 comes from
# the one record of the pin, the `bootstrap_pin TAG sha256 SHA ...` line of
# tests/helpers/token_caps.txt (found next to this script, not in the current
# directory; KR_CAP_PIN_FILE overrides it, as for cap_headroom.sh). A release
# asset can be re-uploaded under the same tag; without this, CI would then
# bootstrap from a binary nobody measured.
# Exit 0 and an `OK:` line = the file is the pin; exit 1 and a `FAIL:` line
# otherwise (no pin file, no well-formed pin line, no FILE, no sha256sum, a
# FILE it cannot hash, or a different sha256).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
F=${1:?usage: verify_bootstrap.sh FILE}
PINF=${KR_CAP_PIN_FILE:-$HERE/token_caps.txt}
if ! [ -f "$PINF" ]; then
    echo "FAIL: verify_bootstrap: the pin file $PINF is missing"
    exit 1
fi
set -- $(grep -E '^bootstrap_pin ' "$PINF" 2> /dev/null | head -1)
TAG=${2:-}; SHA=${4:-}
if [ "${3:-}" != sha256 ] || ! printf '%s\n' "$SHA" | grep -qxE '[0-9a-f]{64}'; then
    echo "FAIL: verify_bootstrap: $PINF has no 'bootstrap_pin TAG sha256 SHA ...' line with a 64-hex-digit sha256"
    exit 1
fi
if ! [ -f "$F" ]; then
    echo "FAIL: verify_bootstrap: $F is missing (want the bootstrap pin $TAG)"
    exit 1
fi
if ! command -v sha256sum > /dev/null 2>&1; then
    echo "FAIL: verify_bootstrap: no sha256sum here; refusing to trust $F unchecked"
    exit 1
fi
GOT=$(sha256sum "$F" 2> /dev/null | cut -c1-64)
if ! printf '%s\n' "$GOT" | grep -qxE '[0-9a-f]{64}'; then
    echo "FAIL: verify_bootstrap: could not hash $F (unreadable?); refusing to trust it unchecked"
    exit 1
fi
if [ "$GOT" != "$SHA" ]; then
    echo "FAIL: verify_bootstrap: $F has sha256 $GOT, but $PINF records $SHA for the bootstrap pin $TAG; refusing to bootstrap from it"
    exit 1
fi
echo "OK: verify_bootstrap: $F is the bootstrap pin $TAG (sha256 $SHA)"
exit 0

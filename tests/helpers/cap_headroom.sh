#!/bin/bash
# tests/helpers/cap_headroom.sh KRC KRC_KR -- `make check`'s token/AST cap
# headroom gate (#338).
#
# 1. The compiler's own caps. KRC_TOKEN_CAP (src/lexer.kr) and
#    KRC_AST_NODE_CAP (src/ast.kr) are read from their one definition each.
#    KRC self-compiles KRC_KR, and the gate FAILs at >= 80 % of either cap.
# 2. The bootstrap pin. CI and release.yml bootstrap from a released compiler
#    (tests/helpers/token_caps.txt names it, with its sha256 and its own caps).
#    Its caps bind until the pin moves to a release with the current ones: if
#    KRC_KR outgrows them, every CI bootstrap breaks. The pin's count is
#    judged, FAIL at >= 95 % and WARN at >= 80 % of either of its caps:
#    - measured, by running the pinned compiler as CI does, when it is here:
#      $KR_PIN_COMPILER, else <cache>/krc-<tag>-linux-x86_64 on an x86_64
#      Linux host (<cache> = $KR_PIN_CACHE_DIR, else ~/.cache/kernrift/pin;
#      nothing is downloaded). Its sha256 must match, and the margin between
#      its count and KRC's must equal the recorded one, or the gate FAILs: a
#      parser change that moves the margin is caught on the first run that
#      has the pin.
#    - otherwise estimated as KRC's count plus the recorded margin, and says so.
# Inputs for the suite's fixtures: KR_CAP_SRC_DIR (where the cap definitions
# are read; default src/), KR_CAP_PIN_FILE (default
# tests/helpers/token_caps.txt). Exit 0 = pass (WARN lines allowed), 1 = FAIL,
# 2 = the scratch root was refused.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# Scratch under the one scratch root (#250): $KR_TEST_TMP, else $TMPDIR,
# else /tmp (tests/helpers/test_tmp.sh; refuses a bad root, exit 2).
. "$REPO/tests/helpers/test_tmp.sh"
KRT_R=$(kr_test_root "$REPO") || exit 2
export TMPDIR="$KRT_R"

KRC=${1:?usage: cap_headroom.sh KRC KRC_KR}
KRKR=${2:?usage: cap_headroom.sh KRC KRC_KR}
SRC=${KR_CAP_SRC_DIR:-$REPO/src}
PINF=${KR_CAP_PIN_FILE:-$REPO/tests/helpers/token_caps.txt}
CACHE=${KR_PIN_CACHE_DIR:-$HOME/.cache/kernrift/pin}
D=$(mktemp -d "$KRT_R/krc_caphr.XXXXXX") || exit 2
trap 'rm -rf "$D"' EXIT
BAD=0
fail() { echo "FAIL: $*"; BAD=1; }

cap_of() {   # NAME HOME-FILE -> the value, or nothing if it is not defined exactly once there
    n=$(cat "$SRC"/*.kr 2> /dev/null | grep -cE "^static uint64 $1 = [0-9]+\$")
    v=$(grep -E "^static uint64 $1 = [0-9]+\$" "$SRC/$2" 2> /dev/null | grep -oE '[0-9]+$')
    [ "$n" = 1 ] && [ -n "$v" ] && echo "$v"
}
counts() {   # LOGFILE -> "TOKENS NODES" from the compiler's summary line
    sed -n 's/^\([0-9][0-9]*\) tokens, \([0-9][0-9]*\) nodes.*/\1 \2/p' "$1" | tail -1
}
TCAP=$(cap_of KRC_TOKEN_CAP lexer.kr)
NCAP=$(cap_of KRC_AST_NODE_CAP ast.kr)
[ -n "$TCAP" ] || { fail "KRC_TOKEN_CAP: want exactly one 'static uint64 KRC_TOKEN_CAP = N' line, in $SRC/lexer.kr"; TCAP=0; }
[ -n "$NCAP" ] || { fail "KRC_AST_NODE_CAP: want exactly one 'static uint64 KRC_AST_NODE_CAP = N' line, in $SRC/ast.kr"; NCAP=0; }

"$KRC" --arch=x86_64 "$KRKR" -o "$D/own" > "$D/own.log" 2>&1
set -- $(counts "$D/own.log")
TOK=${1:-}; NOD=${2:-}
if [ -z "$TOK" ] || [ -z "$NOD" ]; then
    fail "the self-compile printed no 'N tokens, M nodes' line ($(tail -1 "$D/own.log"))"
    exit 1
fi
if [ "$TCAP" != 0 ] && [ "$NCAP" != 0 ]; then
    echo "self-compile: $TOK / $TCAP tokens ($((TOK * 100 / TCAP))%), $NOD / $NCAP nodes ($((NOD * 100 / NCAP))%)"
    [ $((TOK * 5)) -ge $((TCAP * 4)) ] && fail "the self-compile's $TOK tokens are >= 80% of KRC_TOKEN_CAP ($TCAP, src/lexer.kr)"
    [ $((NOD * 5)) -ge $((NCAP * 4)) ] && fail "the self-compile's $NOD nodes are >= 80% of KRC_AST_NODE_CAP ($NCAP, src/ast.kr)"
fi

# The pin: bootstrap_pin TAG sha256 SHA tokens T nodes N margin_tokens MT margin_nodes MN
PL=$(grep -E '^bootstrap_pin ' "$PINF" 2> /dev/null | head -1)
set -- $PL
if [ $# -ne 12 ] || [ "$3" != sha256 ] || [ "$5" != tokens ] || [ "$7" != nodes ] || [ "$9" != margin_tokens ] || [ "${11}" != margin_nodes ]; then
    fail "$PINF has no well-formed 'bootstrap_pin TAG sha256 SHA tokens T nodes N margin_tokens MT margin_nodes MN' line"
    exit 1
fi
PTAG=$2; PSHA=$4; PTCAP=$6; PNCAP=$8; MT=${10}; MN=${12}
PIN=""
if [ -n "${KR_PIN_COMPILER:-}" ]; then PIN=$KR_PIN_COMPILER
elif [ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ] && [ -f "$CACHE/krc-$PTAG-linux-x86_64" ]; then PIN="$CACHE/krc-$PTAG-linux-x86_64"; fi
HOW=""
if [ -n "$PIN" ]; then
    GOT=$(sha256sum "$PIN" 2> /dev/null | cut -c1-64)
    if [ "$GOT" != "$PSHA" ]; then
        fail "the pinned compiler $PIN has sha256 $GOT, $PINF records $PSHA; refusing to judge with it"
        exit 1
    fi
    ( ulimit -v 2000000; timeout 300 "$PIN" --legacy --arch=x86_64 "$KRKR" -o "$D/pin" ) > "$D/pin.log" 2>&1
    set -- $(counts "$D/pin.log")
    PTOK=${1:-}; PNOD=${2:-}
    if [ -z "$PTOK" ] || [ -z "$PNOD" ]; then
        fail "the pinned compiler $PTAG could not compile $KRKR ($(grep -m1 -E 'error' "$D/pin.log"))"
        exit 1
    fi
    HOW="measured with $PIN"
    if [ $((PTOK - TOK)) != "$MT" ] || [ $((PNOD - NOD)) != "$MN" ]; then
        fail "the pin's margin is now $((PTOK - TOK)) tokens / $((PNOD - NOD)) nodes, $PINF records $MT / $MN: update margin_tokens / margin_nodes there"
    fi
else
    PTOK=$((TOK + MT)); PNOD=$((NOD + MN))
    HOW="estimated (pinned compiler not cached): $TOK+$MT / $NOD+$MN"
    echo "pin count estimated (pinned compiler not cached): $TOK+$MT tokens / $NOD+$MN nodes"
fi
echo "bootstrap pin $PTAG: $PTOK / $PTCAP tokens ($((PTOK * 100 / PTCAP))%), $PNOD / $PNCAP nodes ($((PNOD * 100 / PNCAP))%) -- $HOW"
for K in tokens nodes; do
    if [ $K = tokens ]; then C=$PTOK; L=$PTCAP; else C=$PNOD; L=$PNCAP; fi
    if [ $((C * 100)) -ge $((L * 95)) ]; then
        fail "the bootstrap pin $PTAG would see $C $K, >= 95% of its cap $L: CI's bootstrap is about to break (move the pin, K10)"
    elif [ $((C * 100)) -ge $((L * 80)) ]; then
        echo "WARN: the bootstrap pin $PTAG sees $C $K, >= 80% of its cap $L (FAIL at 95%)"
    fi
done
exit $BAD

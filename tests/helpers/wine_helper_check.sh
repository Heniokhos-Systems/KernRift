#!/bin/bash
# wine_helper_check.sh [--prefix | --starts | --stop-waits | --timeout-kill] SCRATCH [WINE]: prints what is wrong
# with helpers/wine/wine and helpers/wine/wineserver, nothing when they are right.
# Real Wine is not started: a stand-in says what it was given. With WINE, its
# wineserver must be found (that one real call gets a prefix that is never created).
#   (no option)    the display, GPU, bwrap and wineserver-lookup legs (row
#                  no_display_no_gpu_for_pe_programs)
#   --prefix       the WINEPREFIX refusals of both helpers, the wineserver helper never
#                  writing the start log, and kr_wine_prefix_stop's legs: nothing here needs
#                  the wine helper to start a program (row wine_helper_refuses_home_prefix)
#   --starts       the legs where the wine helper starts the stand-in: winemenubuilder, the
#                  start log (KR_WINE_START_LOG) and a --version prefix that is never created
#                  (row wine_helper_starts_and_logs; it SKIPs where the helper starts nothing,
#                  run_tests.sh's wine_box_probe, #585)
#   --stop-waits   kr_wine_prefix_stop returns only after the prefix's wineserver has
#                  gone (row wine_prefix_stop_waits)
#   --timeout-kill the setup and then only the timeout -s KILL/TERM legs, which the main
#                  run also runs (#612; row no_display_no_gpu_for_pe_programs runs this mode
#                  under a subreaper that never reaps). Where they cannot run here it prints
#                  "not run: <why>" and exits 3.
# The suite's own prefix root and start log are not this script's: each leg sets its own.
unset KR_WINE_PREFIX_ROOT KR_WINE_START_LOG
MODE=""; case "${1-}" in --prefix|--starts|--stop-waits|--timeout-kill) MODE=$1; shift ;; esac
D=$1; H=$(dirname "$(realpath -- "$0")")/wine
bad() { echo "[$1]"; }
mkdir -p "$D"
alive() { [ -n "$1" ] && kill -0 "$1" 2> /dev/null && [ "$(awk '{ print $3 }' "/proc/$1/stat" 2> /dev/null)" != Z ]; }

if [ "$MODE" = --stop-waits ]; then
    # A stand-in wineserver beside a stand-in wine: -k sends TERM to a fake server, which
    # lingers 0.5 s writing *.reg files before it exits (wineserver's save on exit); -w
    # waits until that server is gone. When kr_wine_prefix_stop returns, it must be gone.
    S="$D/sw"; mkdir -p "$S/bin" "$S/root/pfx"
    printf '#!/bin/bash\nexit 0\n' > "$S/bin/stand-in"
    cat > "$S/bin/wineserver" <<'W'
#!/bin/bash
p=$(cat "$WINEPREFIX/server.pid")
echo "$* $WINEPREFIX" >> "$WINEPREFIX/../server.log"
case "$1" in
    -k) kill -TERM "$p" 2> /dev/null ;;
    -w) while kill -0 "$p" 2> /dev/null && [ "$(awk '{ print $3 }' "/proc/$p/stat" 2> /dev/null)" != Z ]; do sleep 0.05; done ;;
esac
W
    cat > "$S/server" <<'F'
#!/bin/bash
trap 'sleep 0.5; : > "$1/system.reg"; exit 0' TERM
while :; do sleep 0.05; done
F
    chmod +x "$S/bin/stand-in" "$S/bin/wineserver" "$S/server"
    ( setsid "$S/server" "$S/root/pfx" > /dev/null 2>&1 < /dev/null & echo $! > "$S/root/pfx/server.pid" )
    p=$(cat "$S/root/pfx/server.pid"); sleep 0.2
    alive "$p" || bad "stop waits: the fake server did not start"
    out=$(. "$H/prefix.sh"; KR_WINE_REAL="$S/bin/stand-in" KR_WINE_PREFIX_ROOT="$S/root" kr_wine_prefix_stop "$S/root/pfx" 2>&1); rc=$?
    if alive "$p"; then bad "stop waits: kr_wine_prefix_stop returned while the prefix's wineserver still ran"; kill -9 "$p" 2> /dev/null
    elif [ ! -e "$S/root/pfx/system.reg" ]; then bad "stop waits: the fake server was not stopped through -k"; fi
    [ "$rc/$out" = 0/ ] || bad "stop waits: rc $rc '$out', want 0 and no output"
    want="-k $S/root/pfx|-w $S/root/pfx|"; got=$(tr '\n' '|' < "$S/root/server.log" 2> /dev/null)
    [ "$got" = "$want" ] || bad "stop waits: the wineserver helper got '$got', want '$want'"
    exit 0
fi

if [ "$MODE" = --prefix ] || [ "$MODE" = --starts ]; then
    P="$D/pl"; R="$P/root"; mkdir -p "$P/bin" "$R"
    # The stand-in wine says what it was given; its wineserver says it ran. Both log
    # their start to $P/ran, so a leg can tell that nothing was started.
    cat > "$P/bin/stand-in" <<'S'
#!/bin/bash
echo "wine $* <${WINEDLLOVERRIDES-unset}>" | tee -a "$(dirname "$0")/../ran"; exit 0
S
    cat > "$P/bin/wineserver" <<'S'
#!/bin/bash
echo "server $*" >> "$(dirname "$0")/../ran"; exit 0
S
    chmod +x "$P/bin/stand-in" "$P/bin/wineserver"
    pl() {   # NAME WANT-STATUS WANT-OUTPUT [VAR=VALUE...] -- ARGS: the wine helper with the stand-in
        local name=$1 wrc=$2 wout=$3 out rc; shift 3; local e=()
        while [ "$1" != -- ]; do e+=("$1"); shift; done; shift
        out=$(env "${e[@]}" KR_WINE_REAL="$P/bin/stand-in" "$H/wine" "$@" 2>&1 < /dev/null); rc=$?
        [ "$rc" = "$wrc" ] && [[ $out == $wout ]] || bad "$name: rc $rc '${out:0:160}', want $wrc '$wout'"
    }
    L="$P/starts"; rm -f "$L"
    if [ "$MODE" = --prefix ]; then
        # the prefix rules: each of these is refused (126) by both helpers, and nothing is started
        PH=$(getent passwd "$(id -u)" | cut -d: -f6); mkdir -p "$P/home" "$P/out" "$R/x"; ln -sfn "$P/out" "$R/lnk"
        for c in "unset|-u WINEPREFIX" "empty|WINEPREFIX=" "relative|WINEPREFIX=pfx" \
                 "HOME's .wine|HOME=$P/home WINEPREFIX=$P/home/.wine" "under HOME's .wine|HOME=$P/home WINEPREFIX=$P/home/.wine/sub" \
                 "the passwd home's .wine, HOME elsewhere|HOME=$P/home WINEPREFIX=$PH/.wine" \
                 "outside the root|WINEPREFIX=$P/out/pfx KR_WINE_PREFIX_ROOT=$R" "a sibling of the root|WINEPREFIX=${R}2/pfx KR_WINE_PREFIX_ROOT=$R" \
                 "the root itself|WINEPREFIX=$R KR_WINE_PREFIX_ROOT=$R" "the root, with a slash|WINEPREFIX=$R/ KR_WINE_PREFIX_ROOT=$R" \
                 "through a symlink out of the root|WINEPREFIX=$R/lnk/pfx KR_WINE_PREFIX_ROOT=$R" \
                 "the template, the rows' root set|WINEPREFIX=$P/s/wine/tmpl/ready KR_WINE_PREFIX_ROOT=$P/s/wine/pfx"; do
            IFS='|' read -r name vars <<< "$c"
            for h in wine wineserver; do   # WINE-START-OK: the two helpers themselves, with the stand-in
                : > "$P/ran"
                # shellcheck disable=SC2086
                out=$(env $vars KR_WINE_REAL="$P/bin/stand-in" KR_WINE_START_LOG="$P/refused.log" "$H/$h" -k < /dev/null 2>&1); rc=$?
                [ "$rc" = 126 ] && [[ $out == *"not started: "*WINEPREFIX* ]] && [ ! -s "$P/ran" ] && [ ! -e "$P/refused.log" ] \
                    || bad "$h, prefix $name: rc $rc '${out:0:120}', ran '$(head -1 "$P/ran")'; want 126, refused, nothing started or logged"
            done
        done
        # no exemption: a bare --version (no WINEPREFIX) is refused like anything else
        : > "$P/ran"
        pl "--version with no prefix" 126 "*not started: WINEPREFIX is unset*" -u WINEPREFIX KR_WINE_PREFIX_ROOT="$R" -- --version
        [ ! -s "$P/ran" ] || bad "--version with no prefix: the stand-in was started"
    else
        # winemenubuilder: off, and the caller's own overrides are kept
        pl "winemenubuilder, caller's overrides kept" 0 "wine x <winedbg.exe=d;winemenubuilder.exe=d>" \
            WINEDLLOVERRIDES=winedbg.exe=d WINEPREFIX="$R/a" KR_WINE_PREFIX_ROOT="$R" -- x
        pl "winemenubuilder, no caller overrides" 0 "wine x <winemenubuilder.exe=d>" \
            -u WINEDLLOVERRIDES WINEPREFIX="$R/a" KR_WINE_PREFIX_ROOT="$R" -- x
        # the start log: one line, the resolved prefix, per start
        pl "start log" 0 "wine x *" WINEPREFIX="$R/b/../a" KR_WINE_PREFIX_ROOT="$R" KR_WINE_START_LOG="$L" -- x
        [ "$(cat "$L" 2> /dev/null)" = "$R/a" ] || bad "start log: '$(cat "$L" 2> /dev/null)', want '$R/a'"
        # --version with a prefix that is never created: started, and the prefix is still absent
        pl "--version, never-created prefix" 0 "wine --version *" WINEPREFIX="$R/.version" KR_WINE_PREFIX_ROOT="$R" KR_WINE_START_LOG="$L" -- --version
        [ ! -e "$R/.version" ] || bad "--version: the never-created prefix $R/.version exists"
        [ "$(tail -1 "$L" 2> /dev/null)" = "$R/.version" ] || bad "--version: start log ends '$(tail -1 "$L" 2> /dev/null)', want '$R/.version'"
        # a start log that cannot be written (a path under a regular file: ENOTDIR, even as root): not started
        : > "$P/f"; : > "$P/ran"
        pl "start log not writable" 126 "*cannot write the start log $P/f/log*" WINEPREFIX="$R/a" KR_WINE_PREFIX_ROOT="$R" KR_WINE_START_LOG="$P/f/log" -- x
        [ ! -s "$P/ran" ] || bad "start log not writable: the stand-in was started: $(head -1 "$P/ran")"
        exit 0
    fi
    # --prefix goes on (--starts is done): the wineserver helper never writes the start log
    printf '%s\n' "$R/a" "done $R/a" > "$L"; cp "$L" "$L.before"
    for a in -k -w; do
        out=$(KR_WINE_REAL="$P/bin/stand-in" WINEPREFIX="$R/a" KR_WINE_PREFIX_ROOT="$R" KR_WINE_START_LOG="$L" "$H/wineserver" $a 2>&1); rc=$?
        [ "$rc" = 0 ] || bad "wineserver $a: rc $rc '$out'"
    done
    cmp -s "$L" "$L.before" || bad "wineserver -k/-w changed the start log: $(tr '\n' '|' < "$L")"
    # kr_wine_prefix_stop: silent and status 0 with no prefix, and with no Wine (127)
    : > "$P/ran"
    out=$(. "$H/prefix.sh"; KR_WINE_REAL="$P/bin/stand-in" kr_wine_prefix_stop "" 2>&1); rc=$?
    [ "$rc/$out" = 0/ ] && [ ! -s "$P/ran" ] || bad "kr_wine_prefix_stop '': rc $rc '$out', ran '$(head -1 "$P/ran")'; want 0, silent, nothing run"
    out=$(. "$H/prefix.sh"; KR_WINE_REAL="$P/missing" KR_WINE_PREFIX_ROOT="$R" kr_wine_prefix_stop "$R/a" 2>&1); rc=$?
    [ "$rc/$out" = 0/ ] || bad "kr_wine_prefix_stop with no Wine: rc $rc '$out', want 0 and silent"
    out=$(. "$H/prefix.sh"; KR_WINE_REAL="$P/bin/stand-in" KR_WINE_PREFIX_ROOT="$R" kr_wine_prefix_stop "$R/a" 2>&1); rc=$?
    [ "$rc/$out" = 0/ ] && [ "$(tr '\n' '|' < "$P/ran")" = "server -k|server -w|" ] \
        || bad "kr_wine_prefix_stop: rc $rc '$out', ran '$(tr '\n' '|' < "$P/ran")'; want 0, silent, -k then -w"
    # under set -e (the 32-bit scripts' EXIT trap), a -k that fails (no server running)
    # still leads to -w, and the caller goes on to its rm
    printf '#!/bin/bash\necho "server $*" >> "$(dirname "$0")/../ran"; exit 1\n' > "$P/bin/wineserver"; : > "$P/ran"
    out=$(set -e; . "$H/prefix.sh"; KR_WINE_REAL="$P/bin/stand-in" KR_WINE_PREFIX_ROOT="$R" kr_wine_prefix_stop "$R/a"; echo after 2>&1); rc=$?
    [ "$rc/$out" = 0/after ] && [ "$(tr '\n' '|' < "$P/ran")" = "server -k|server -w|" ] \
        || bad "kr_wine_prefix_stop under set -e, -k failing: rc $rc '$out', ran '$(tr '\n' '|' < "$P/ran")'; want 0, 'after', -k then -w"
    exit 0
fi
mkdir -p "$D/nobox" "$D/opt/bin" "$D/deb/bin" "$D/deb/lib/arch/wine" "$D/none"
export KR_WINE_PREFIX_ROOT="$D/root" WINEPREFIX="$D/root/pfx"   # a private prefix (never created) for these legs
cat > "$D/stand-in" <<'S'
#!/bin/bash
[ "$1" != sleep ] || { echo $$ > "$2"; exec sleep 100; }
echo "[${DISPLAY-}${WAYLAND_DISPLAY-}] $XDG_RUNTIME_DIR $* $(cat) $(ls -d /dev/dri /dev/kfd /dev/dxg /dev/nvidia* 2> /dev/null)"; exit 42
S
printf '#!/bin/bash\nexit 1\n' > "$D/nobox/bwrap"; chmod +x "$D/stand-in" "$D/nobox/bwrap"
export DISPLAY=:0 WAYLAND_DISPLAY=wayland-0 XDG_RUNTIME_DIR=/run/user/0 KR_WINE_REAL="$D/stand-in"

ran="42 [] /nonexistent a b  c in "
run() {   # NAME WANT COMMAND...: the status and output of the helper
    local name=$1 want=$2 out; shift 2
    out=$(echo in | "$@" "$H/wine" a "b  c" 2>&1); out="$? $out"
    [[ $out == $want ]] || bad "$name: '$out', want '$want'"
}
gpu=$(ls -d /dev/dri /dev/kfd /dev/dxg /dev/nvidia* 2> /dev/null)
box=""; bwrap --bind / / --dev /dev true > /dev/null 2>&1 && box=1
timeout_kill() {   # [why]: the timeout -s KILL/TERM legs; with "why", say why they cannot run here (status 3)
    if [ -z "$box$gpu" ] || { [ -n "$box" ] && setpriv --pdeathsig KILL true 2> /dev/null; }; then
        for s in KILL TERM; do
            rm -f "$D/pid"; timeout -s $s 1 "$H/wine" sleep "$D/pid" > /dev/null 2>&1; p=$(cat "$D/pid" 2> /dev/null)
            # alive, not kill -0 (#612): killed with bwrap, the program is reparented to the nearest
            # subreaper and is a zombie until that one reaps it -- gone, not still running
            for _ in 1 2 3 4 5 6 7 8 9 10; do alive "${p:-0}" || break; sleep 0.2; done
            if [ -z "$p" ]; then bad "timeout -s $s: the program did not start"
            elif alive "$p"; then bad "timeout -s $s leaves the program running"; kill -9 "$p"; fi
        done
        return 0
    fi
    [ -z "${1-}" ] && return 0
    if [ -n "$box" ]; then echo "not run: bwrap works but setpriv has no --pdeathsig"
    else echo "not run: there is a GPU device and bwrap does not work"; fi
    return 3
}
if [ "$MODE" = --timeout-kill ]; then timeout_kill why; exit; fi
[ -z "$box" ] && [ -n "$gpu" ] || run "as it is here" "$ran" env
if [ -n "$gpu" ]; then run "no bwrap, a GPU" "126 *not started: bwrap does not work here*" env PATH="$D/nobox:$PATH"
else run "no bwrap, no GPU" "$ran" env PATH="$D/nobox:$PATH"; fi
if [ -n "$box" ]; then   # bwrap that fails twice and then works
    mkdir -p "$D/late"; printf '#!/bin/bash\necho >> "%s"; [ $(wc -l < "%s") -gt 2 ] || exit 1\nexec %q "$@"\n' "$D/late/n" "$D/late/n" "$(command -v bwrap)" > "$D/late/bwrap"; chmod +x "$D/late/bwrap"
    run "bwrap works the third time" "$ran" env PATH="$D/late:$PATH"
fi
if [ -n "$box" ]; then   # the same in a /dev of our own: no GPU, then an empty directory or file for one
    run "no bwrap, no GPU (made)" "$ran" bwrap --bind / / --dev /dev env PATH="$D/nobox:$PATH"
    run "no bwrap, /dev/dri (made)" "126 *" bwrap --bind / / --dev /dev --dir /dev/dri env PATH="$D/nobox:$PATH"
    for d in kfd dxg nvidia0; do run "no bwrap, /dev/$d (made)" "126 *" bwrap --bind / / --dev /dev --ro-bind /dev/null /dev/$d env PATH="$D/nobox:$PATH"; done
fi

ln -sf "$H/wine" "$D/link"
for s in wine wineserver; do   # WINE-START-OK
    for r in "$H/wine" "$H/../wine/wine" "$D/link" wine ""; do   # WINE-START-OK
        out=$(PATH="$H:$PATH" KR_WINE_REAL=$r timeout 10 "$H/$s" x 2>&1); rc=$?
        [ $rc = 126 ] && [[ $out == *"is this helper"* ]] || bad "$s with KR_WINE_REAL='$r' and itself in PATH: rc $rc '${out:0:80}', want an error"
    done
done
want=42; [ -n "$box" ] || [ -z "$gpu" ] || want=126     # not started: no bwrap, a GPU
out=$(KR_WINE_REAL="$D/stand-in" "$D/link" a < /dev/null 2>&1); rc=$?
[ $rc = $want ] || bad "through a link: $rc '$out', want $want"

timeout_kill

for d in opt/bin deb/bin none; do printf '#!/bin/bash\n' > "$D/$d/wine"; chmod +x "$D/$d/wine"; done
printf '#!/bin/bash\necho "server $*"; exit 3\n' > "$D/opt/bin/wineserver"; chmod +x "$D/opt/bin/wineserver"; cp "$D/opt/bin/wineserver" "$D/deb/lib/arch/wine/"
ln -sf "$D/deb/bin/wine" "$D/wine"
for c in "opt/bin/wine|-k|3 server -k" "deb/bin/wine|-w|3 server -w" "wine|-k|3 server -k" "none/wine|-k|127 *no wineserver found for $D/none/wine"; do
    IFS='|' read -r w a want <<< "$c"
    out=$(KR_WINE_REAL="$D/$w" "$H/wineserver" "$a" 2>&1); out="$? $out"
    [[ $out == $want ]] || bad "wineserver $a for $w: '$out', want '$want'"
done
unset KR_WINE_PREFIX_ROOT WINEPREFIX   # the real call below must name its own prefix, or it is refused (126)
if [ -n "${2-}" ]; then   # the real one: --version opens no prefix, so this one is never created
    out=$(KR_WINE_REAL=$2 KR_WINE_PREFIX_ROOT="$D/vers" WINEPREFIX="$D/vers/pfx" "$H/wineserver" --version 2>&1) || bad "wineserver of $2: $out"
    [ ! -e "$D/vers" ] || bad "wineserver --version of $2 created $D/vers"
fi

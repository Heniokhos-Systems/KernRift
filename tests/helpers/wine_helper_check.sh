#!/bin/bash
# wine_helper_check.sh SCRATCH [WINE]: prints what is wrong with helpers/wine/wine and
# helpers/wine/wineserver, nothing when they are right. Real Wine is not started:
# a stand-in says what it was given. With WINE, its wineserver must be found.
D=$1; H=$(dirname "$(realpath -- "$0")")/wine
bad() { echo "[$1]"; }
mkdir -p "$D/nobox" "$D/opt/bin" "$D/deb/bin" "$D/deb/lib/arch/wine" "$D/none"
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

if [ -z "$box$gpu" ] || { [ -n "$box" ] && setpriv --pdeathsig KILL true 2> /dev/null; }; then
    for s in KILL TERM; do
        rm -f "$D/pid"; timeout -s $s 1 "$H/wine" sleep "$D/pid" > /dev/null 2>&1; p=$(cat "$D/pid" 2> /dev/null)
        for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "${p:-0}" 2> /dev/null || break; sleep 0.2; done
        if [ -z "$p" ]; then bad "timeout -s $s: the program did not start"
        elif kill -0 "$p" 2> /dev/null; then bad "timeout -s $s leaves the program running"; kill -9 "$p"; fi
    done
fi

for d in opt/bin deb/bin none; do printf '#!/bin/bash\n' > "$D/$d/wine"; chmod +x "$D/$d/wine"; done
printf '#!/bin/bash\necho "server $*"; exit 3\n' > "$D/opt/bin/wineserver"; chmod +x "$D/opt/bin/wineserver"; cp "$D/opt/bin/wineserver" "$D/deb/lib/arch/wine/"
ln -sf "$D/deb/bin/wine" "$D/wine"
for c in "opt/bin/wine|-k|3 server -k" "deb/bin/wine|-w|3 server -w" "wine|-k|3 server -k" "none/wine|-k|127 *no wineserver found for $D/none/wine"; do
    IFS='|' read -r w a want <<< "$c"
    out=$(KR_WINE_REAL="$D/$w" "$H/wineserver" "$a" 2>&1); out="$? $out"
    [[ $out == $want ]] || bad "wineserver $a for $w: '$out', want '$want'"
done
if [ -n "$2" ]; then out=$(KR_WINE_REAL=$2 "$H/wineserver" --version 2>&1) || bad "wineserver of $2: $out"; fi

# Sourced. kr_wine_prefix_stop PFX: stops the wineserver of the Wine prefix PFX
# and waits until it has gone (wineserver -k, then -w, through the wineserver
# helper beside this file; -w ends after a minute). Wineserver saves the
# registry when it exits, so a prefix is removed only after this returns, or
# rm -rf races the save and leaves *.reg files behind. -k also ends what the
# Windows program left running in the prefix (`cmd /c start /b ...`).
# A cleanup: always status 0 and silent, also with no PFX, no Wine (the helper
# exits 127), a refused prefix (126) or no server running (-k fails), and safe
# under the caller's set -e (an EXIT trap that goes on to rm -rf).
kr_wine_prefix_stop() {
    [ -n "${1-}" ] || return 0
    local server rc=0
    server=$(dirname "$(realpath -- "${BASH_SOURCE[0]}")")/wineserver
    WINEPREFIX=$1 "$server" -k > /dev/null 2>&1 || rc=$?   # || : safe under the caller's set -e
    case $rc in 126|127) return 0 ;; esac
    WINEPREFIX=$1 "$server" -w > /dev/null 2>&1 || :
    return 0
}

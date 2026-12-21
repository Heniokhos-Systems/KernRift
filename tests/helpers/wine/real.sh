# Sourced by wine and wineserver: sets `real` to the Wine to run, which must not
# be the helper itself (it would start itself for ever).
here=$(dirname "$(realpath -- "$0")")
me=tests/helpers/wine/$(basename "$0")
real=${KR_WINE_REAL:-$(command -v wine)}   # WINE-START-OK
[ -n "$real" ] || { echo "$me: no wine" >&2; exit 127; }
real=$(command -v -- "$real") || { echo "$me: KR_WINE_REAL is not a program" >&2; exit 127; }   # a bare name is looked up as exec does
[ "$(realpath -- "$real")" != "$here/wine" ] || {
    echo "$me: KR_WINE_REAL, or the first wine in PATH, is this helper; it must be a real Wine" >&2; exit 126; }
# kr_wine_prefix_check: refuses (126, one line; Wine is not started) a WINEPREFIX
# that is not a private prefix of this run (#535): unset, empty or relative (Wine
# would use ~/.wine); $HOME/.wine or the passwd home's .wine, or anything under
# them; and, when KR_WINE_PREFIX_ROOT is set, anything not strictly under that
# root. Paths are compared by component after realpath -m, so a symlink cannot
# lead out of the root and /x/root2 is not under /x/root. There is no exemption:
# a --version call passes a prefix path that is never created.
kr_wine_prefix_check() {
    local p=${WINEPREFIX-} rp h root
    refuse() { echo "$me: not started: $1" >&2; exit 126; }
    [ -n "$p" ] || refuse "WINEPREFIX is unset or empty (Wine would use ~/.wine); a test uses a private prefix"
    [ "${p#/}" != "$p" ] || refuse "WINEPREFIX '$p' is not an absolute path"
    rp=$(realpath -m -- "$p")
    for h in "${HOME-}" "$(getent passwd "$(id -u)" 2> /dev/null | cut -d: -f6)"; do
        [ -n "$h" ] || continue
        h=$(realpath -m -- "$h/.wine")
        [ "$rp" != "$h" ] && [ "${rp#"$h"/}" = "$rp" ] || refuse "WINEPREFIX '$p' is $h or under it: a test never uses the home's Wine prefix"
    done
    if [ -n "${KR_WINE_PREFIX_ROOT-}" ]; then
        root=$(realpath -m -- "$KR_WINE_PREFIX_ROOT")
        [ "${rp#"$root"/}" != "$rp" ] && [ -n "${rp#"$root"/}" ] \
            || refuse "WINEPREFIX '$p' is not under KR_WINE_PREFIX_ROOT '$KR_WINE_PREFIX_ROOT'"
    fi
}

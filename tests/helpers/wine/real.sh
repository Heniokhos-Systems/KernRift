# Sourced by wine and wineserver: sets `real` to the Wine to run, which must not
# be the helper itself (it would start itself for ever).
here=$(dirname "$(realpath -- "$0")")
me=tests/helpers/wine/$(basename "$0")
real=${KR_WINE_REAL:-$(command -v wine)}   # WINE-START-OK
[ -n "$real" ] || { echo "$me: no wine" >&2; exit 127; }
real=$(command -v -- "$real") || { echo "$me: KR_WINE_REAL is not a program" >&2; exit 127; }   # a bare name is looked up as exec does
[ "$(realpath -- "$real")" != "$here/wine" ] || {
    echo "$me: KR_WINE_REAL, or the first wine in PATH, is this helper; it must be a real Wine" >&2; exit 126; }

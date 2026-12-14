# Prints file:line of every line of a shell script, Python script, workflow or
# Makefile that starts Wine, or looks it up to start it, without
# tests/helpers/wine/wine. Run it with shell_strip.awk before it. Row
# no_display_no_gpu_for_pe_programs; the spellings it must and must not report
# are in tests/fixtures/wine_start.txt. A line that may is marked WINE-START-OK.
#
# A filter over lines, not a parser. What it does not see: wine in a string that
# is run later (eval, sh -c "...", a one-line Python command string that does not
# begin with it), a name put together from parts, a Python list over several
# lines, a command that begins with a wrapper that is not in WRAP, and other
# programs of Wine (wineboot, wineconsole, winecfg).
BEGIN {
    Q = "[\"']"; NAME = "wine(64|32)?(-stable|-staging|-development)?"
    WINE = "^(([^ \t]*/)?" NAME "|\\$\\{?KR_WINE(_REAL)?([:}].*)?)$"
    WORD = "^(if|while|until|then|do|else|elif|!|\\{|run:|[A-Za-z_][A-Za-z0-9_]*\\+?=.*|[0-9&]*[<>].*)$"
    WRAP = "^(([^ \t]*/)?(timeout|env|nice|setsid|stdbuf|nohup|sudo|xargs|xvfb-run|setpriv|strace|bwrap|catchsegv|flock)|time|exec|command|builtin|coproc)$"
    ARG = "^(-.*|[0-9.]+[smhd]?|[A-Z]+[0-9]*)$"   # of a wrapper: an option, a duration, a signal
}
function unquote(s,   out, w) {   # "$KR_WINE", "wine", '/usr/bin/wine' without their quotes
    out = ""
    while (match(s, /"[^" \t'`(]*"|'[^' \t"`(]*'/)) {
        w = substr(s, RSTART + 1, RLENGTH - 2)
        out = out substr(s, 1, RSTART - 1) (w ~ WINE ? w : substr(s, RSTART, RLENGTH)); s = substr(s, RSTART + RLENGTH)
    }
    return out s
}
function starts(c,   w, n, i, wrap) {   # does the simple command c start Wine?
    n = split(c, w, /[ \t]+/); wrap = ""
    for (i = 1; i <= n; i++) {
        if (w[i] == "" || w[i] ~ WORD || (i == 1 && w[i] ~ /^[-@+]+$/)) continue
        if (wrap == "command" && w[i] ~ /^-[vV]/) return 0
        if (w[i] ~ WRAP) { wrap = w[i]; continue }
        if (wrap != "" && w[i] ~ ARG) continue
        return w[i] ~ WINE && w[i] !~ /helpers\/wine\/wine$/
    }
    return 0
}
/WINE-START-OK/ { next }
FILENAME ~ /\.py$/ || /^#py / {
    sub(/^#py /, "")
    if ($0 ~ /^[ \t]*#/) next
    if ($0 ~ "\\[([^]]*,)?[ \t]*" Q "([^\"' ]*/)?" NAME Q "[ \t]*[],]" ||
        $0 ~ "(which|system|popen|Popen|run|call|check_call|check_output|getoutput|exec[lv]p?e?|spawn[lv]p?e?)\\([^\"']*" Q "([^\"' ]*/)?" NAME "[\"' ]") print FILENAME ":" FNR
    next
}
{
    line = strip(unquote($0)); sub(/^[ \t]*[-@+]+/, "", line)
    hit = line ~ /(^|[^A-Za-z0-9_])which wine|[(`][ \t]*(command -v|type -[pP]) wine/
    gsub(/[<>]&|&>/, ">", line); gsub(/[<>]+[ \t]+/, ">", line); gsub(/\$?\(|`|\)[^ \t;|&]*|;|\||&/, "\n", line)
    n = split(line, cmd, "\n")
    for (k = 1; k <= n; k++) if (starts(cmd[k])) hit = 1
    if (hit) print FILENAME ":" FNR
}

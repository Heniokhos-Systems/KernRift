# Prints file:line of every line of a shell script, Python script, workflow or
# Makefile that starts Wine, looks it up to start it, or puts its name into a
# variable for that, without tests/helpers/wine/wine. Run it with shell_strip.awk before it. Row
# no_display_no_gpu_for_pe_programs; the spellings it must and must not report
# are in tests/fixtures/wine_start.txt. A line that may is marked WINE-START-OK.
#
# A filter over lines, not a parser. What it does not see: wine in a string that
# is run later (eval, trap, sh -c "...", a one-line Python command string that does not
# begin with it), a name put together from parts, a Python list over several
# lines, a variable that gets its value with read, printf -v or from an array or
# another file, a command that begins with a wrapper that is not in WRAP, and other
# programs of Wine (wineboot, wineconsole, winecfg).
BEGIN {
    Q = "[\"']"; NAME = "wine(64|32)?(-stable|-staging|-development)?"
    WINE = "^(([^ \t]*/)?" NAME "|\\$\\{?KR_WINE(_REAL)?([:}].*)?)$"
    WORD = "^(if|while|until|then|do|else|elif|coproc|!|\\{|run:|[A-Za-z_][A-Za-z0-9_]*\\+?=.*|[0-9&]*[<>].*)$"
    WRAP = "^(([^ \t]*/)?(timeout|env|nice|setsid|stdbuf|nohup|sudo|xargs|xvfb-run|setpriv|strace)|time|exec|command|builtin)$"
    ARG = "^(-.*|[0-9.]+[smhd]?|[A-Z]+[0-9]*)$"   # of a wrapper: an option, a duration, a signal
}
function unquote(s,   out, w) {   # "$KR_WINE", "wine", '/usr/bin/wine' without their quotes
    out = ""
    while (match(s, /"[^" \t'`(]*"|'[^' \t"`(]*'/)) {
        w = substr(s, RSTART + 1, RLENGTH - 2)
        out = out substr(s, 1, RSTART - 1) (bare(w) ~ WINE ? w : substr(s, RSTART, RLENGTH)); s = substr(s, RSTART + RLENGTH)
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
        return bare(w[i]) ~ WINE && bare(w[i]) !~ /helpers\/wine\/wine$/
    }
    return 0
}
function bare(v) {   # the default in ${W:-wine}
    while (v ~ /^\$\{[A-Za-z0-9_]+:?[-=+].*\}$/) { sub(/^[^-=+]*[-=+]/, "", v); sub(/\}$/, "", v) }
    return v
}
function named(c,   w, n, i, v) {   # does c put Wine's name into a variable: W=wine, W=${WINE:-wine}, : ${W:=wine}, for w in wine wine64? RUNNER=wine says which one ran
    n = split(c, w, /[ \t]+/); i = 1
    while (i <= n && (w[i] == "" || w[i] ~ /^(then|do|else|\{|export|local|declare|typeset|readonly|-.*)$/)) i++
    if (w[i] == ":") { for (i++; i <= n; i++) if (w[i] ~ /^\$\{[A-Za-z_][A-Za-z0-9_]*:?=/ && w[i] !~ /^\$\{[A-Za-z0-9_]*RUNNER/ && bare(w[i]) ~ ("^([^ \t]*/)?" NAME "$") && bare(w[i]) !~ /helpers\/wine\/wine$/) return 1; return 0 }
    if (w[i] == "for" && w[i + 2] == "in") { for (i += 3; i <= n; i++) if (w[i] ~ WINE) return 1; return 0 }
    for (; i <= n && w[i] ~ /^[A-Za-z_][A-Za-z0-9_]*\+?=/; i++) {
        v = bare(substr(w[i], index(w[i], "=") + 1))
        if (w[i] !~ /^[A-Za-z0-9_]*RUNNER[A-Za-z0-9_]*\+?=/ && v ~ ("^([^ \t]*/)?" NAME "$") && v !~ /helpers\/wine\/wine$/) return 1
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
    gsub(/(function|coproc)[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]+\{/, "\n", line)
    gsub(/[<>]&|&>/, ">", line); gsub(/[<>]+[ \t]+/, ">", line); gsub(/\$?\(|`|\)[^ \t;|&]*|;|\||&/, "\n", line)
    n = split(line, cmd, "\n")
    for (k = 1; k <= n; k++) if (starts(cmd[k]) || named(cmd[k])) hit = 1
    if (hit) print FILENAME ":" FNR
}

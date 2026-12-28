# Prints file:line of every `... | grep -q ...` that runs under pipefail, where
# it fails now and then on a correct output (pipe_has.sh). Row
# no_grep_q_under_pipefail; the spellings it must and must not report are in
# tests/fixtures/pipefail_grep_q.txt. Run it with shell_strip.awk before it.
#
# A filter over lines, not a shell parser. What it does not see:
#   - pipefail that comes from outside the file (a script that sources this one,
#     `bash -o pipefail`, `shell: bash` in a workflow), and pipefail ending with
#     a subshell or function: the last `set` above a line counts;
#   - a quoted -q, grep behind a variable, a function or xargs, behind another
#     command in a group or a compound command (`| { read a; grep -q x; }`,
#     `| while read a; do grep -q x; done`), behind a wrapper that is not in
#     PRE, and text in double quotes without a $( or ` (an eval, a
#     `bash -c "..."`);
#   - other readers that stop early: head, sed q, grep -m.
# False alarms: a case pattern `a|grep -q)` whose `case` it did not understand
# (the word holds nested parentheses). Heredocs and strings over several lines
# are read as code.
BEGIN {
    PRE = "([({][ \t]*|(if|while|until|!|time|timeout|command|builtin|exec|env|nice|stdbuf|nohup|setsid|[A-Za-z_][A-Za-z0-9_]*=[^ \t]*|-[^ \t]*|[0-9.]+[smhd]?|[A-Z]+[0-9]*)[ \t]+)*"
    GREPQ = "\\|[ \t]*" PRE "([^ \t|]*/)?[ef]?grep[ \t]+([^ \t|]+[ \t]+)*(-[A-Za-z0-9]*q|--quiet|--silent)"
    SET = "(^|\\(|(^|[ \t])(\\{|if|then|do|else|!|run:)[ \t])[ \t]*(set|shopt)[ \t].*pipefail"
    SETCMD = "(^|\\(|(^|[ \t])(\\{|if|then|do|else|!|run:)[ \t])[ \t]*set[ \t]"
    CASE = "(^|[ \t;|&({])case[ \t]+([^ \t]+|\\$\\([^()]*\\))[ \t]+in([ \t]|$)"
}
function no_patterns(l,   out) {   # l without the patterns of case
    out = ""
    if (cases) sub(/^[ \t]*\(?[^()]*\)/, "", l)
    while (match(l, CASE)) {
        out = out substr(l, 1, RSTART - 1) ";"; l = substr(l, RSTART + RLENGTH); cases++
        sub(/^[ \t]*\(?[^()]*\)/, "", l)
    }
    l = out l
    if (cases) gsub(/;;&?[ \t]*\(?[^();]*\)|;&[ \t]*\(?[^();]*\)/, ";", l)
    cases -= gsub(/(^|[ \t;])esac([ \t;)|&]|$)/, ";", l); if (cases < 0) cases = 0
    return l
}
# s up to its set command's options: from the first `--` or `-` word after the
# `set` that is a command (SETCMD, the anchor SET uses), the words are
# positional parameters, so `set -- bash -eo pipefail "$1"` and
# `set -- +o pipefail` neither turn pipefail on nor off. (#669)
function set_opts(s,   head, rest) {
    if (!match(s, SETCMD)) return s
    head = substr(s, 1, RSTART + RLENGTH - 1); rest = substr(s, RSTART + RLENGTH)
    if (match(rest, /(^|[ \t])--?([ \t]|$)/)) rest = substr(rest, 1, RSTART - 1)
    return head rest
}
function check(l,   n, i, part, p) {
    l = no_patterns(l)
    gsub(/\|\||&&/, ";", l); gsub(/\|&/, "|", l); gsub(/[<>]&|&>/, ">", l); gsub(/&/, ";", l)
    n = split(l, part, ";")
    for (i = 1; i <= n; i++) {
        p = set_opts(part[i])
        if (p ~ SET) on = (p !~ /\+[a-z]*o[ \t]+pipefail|shopt[ \t]+-[a-z]*u/)
        if (on && part[i] ~ GREPQ) print FILENAME ":" FNR
    }
}
FNR == 1 { if (held != "") check(held); held = ""; cases = 0; on = /^#!.*[ \t]-[a-z]*o[ \t]+pipefail/ }
/^[ \t]*(- )?run:/ { on = 0 }   # each step of a workflow is a shell of its own
{
    line = strip($0); sub(/[ \t]+$/, "", line)
    if (held != "" && line == "") next   # a comment or blank line inside a pipeline
    held = held line
    if (held ~ /(^|[^\\])\\$/) { held = substr(held, 1, length(held) - 1) " "; next }
    if (held ~ /\|&?$/) { held = held " "; next }
    check(held); held = ""
}
END { if (held != "") check(held) }

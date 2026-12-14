# Prints file:line of every `... | grep -q ...` that runs under pipefail, where
# it fails now and then on a correct output (pipe_has.sh). Row
# no_grep_q_under_pipefail; the spellings it must and must not report are in
# tests/fixtures/pipefail_grep_q.txt.
#
# A filter over lines, not a shell parser. What it does not see:
#   - pipefail that comes from outside the file (a script that sources this one,
#     `bash -o pipefail`, `shell: bash` in a workflow), and pipefail ending with
#     a subshell or function: the last `set` above a line counts;
#   - a quoted -q, grep behind a variable, a function, xargs or a path, and
#     text in double quotes without a $( or ` (an eval, a `bash -c "..."`);
#   - other readers that stop early: head, sed q, grep -m.
# Heredocs and strings over several lines are read as code.
function strip(s,   out, c, p, body) {   # s without comments and quoted text
    out = ""
    while (s != "") {
        if (!match(s, /[\\'"#]/)) return out s
        out = out substr(s, 1, RSTART - 1); c = substr(s, RSTART, 1); s = substr(s, RSTART + 1)
        if (c == "\\") { if (s == "") return out "\\"; out = out "_"; s = substr(s, 2) }
        else if (c == "#") { if (out == "" || out ~ /[ \t;&|()]$/) return out; out = out c }
        else if (c == "'") { p = index(s, "'"); out = out "_"; s = p ? substr(s, p + 1) : "" }
        else {
            p = 1
            while (p <= length(s) && substr(s, p, 1) != "\"") p += (substr(s, p, 1) == "\\") ? 2 : 1
            body = substr(s, 1, p - 1); s = substr(s, p + 1)
            out = out ((body ~ /\$\(|`/) ? body : "_")
        }
    }
    return out
}
function check(l,   n, i, part) {
    gsub(/\|\||&&/, ";", l)
    n = split(l, part, ";")
    for (i = 1; i <= n; i++) {
        if (part[i] ~ /(^|[ \t({])(set|shopt)[ \t].*pipefail/) on = (part[i] !~ /\+[a-z]*o[ \t]+pipefail|shopt[ \t]+-[a-z]*u/)
        if (on && part[i] ~ /\|&?[ \t]*([({][ \t]*)?(([A-Za-z_][A-Za-z0-9_]*=[^ \t]*|command|env)[ \t]+)*[ef]?grep[ \t]+([^ \t|]+[ \t]+)*(-[A-Za-z0-9]*q|--quiet|--silent)/) print FILENAME ":" FNR
    }
}
FNR == 1 { if (held != "") check(held); held = ""; on = 0 }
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

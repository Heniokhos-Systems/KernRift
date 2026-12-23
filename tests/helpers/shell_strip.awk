# For the awk filters over shell scripts (awk -f shell_strip.awk -f <filter>):
# strip(s) is the line s without its comment, with _ for quoted text, and with
# the commands in "... $(...) ..." and "... `...` ..." kept. \grep is grep.
function strip(s,   out, c, p, d, quoted, open, tick) {   # level d is a "string" or code that ends at its ) or `
    out = ""; d = 0; quoted[0] = 0; open[0] = 0; tick[0] = 0
    while (s != "") {
        if (!(quoted[d] ? match(s, /[\\"`$]/) : match(s, /[\\'"#()`]/))) return quoted[d] ? out "_" : out s
        if (!quoted[d]) out = out substr(s, 1, RSTART - 1)
        c = substr(s, RSTART, 1); s = substr(s, RSTART + 1)
        if (quoted[d]) {
            if (c == "\\") s = substr(s, 2)
            else if (c == "\"") { out = out "_"; d-- }
            else if (c == "`") { out = out "_`"; d++; quoted[d] = 0; open[d] = 0; tick[d] = 1 }
            else if (substr(s, 1, 1) == "(") { out = out "_$("; s = substr(s, 2); d++; quoted[d] = 0; open[d] = 0; tick[d] = 0 }
        }
        else if (c == "\\") { if (s == "") return out "\\"; if (s !~ /^[a-z]/) { out = out "_"; s = substr(s, 2) } }
        else if (c == "#") { if (out == "" || out ~ /[ \t;&|()]$/) return out; out = out c }
        else if (c == "'") { p = index(s, "'"); out = out "_"; s = p ? substr(s, p + 1) : "" }
        else if (c == "\"") { d++; quoted[d] = 1 }
        else {
            out = out c
            if (c == "(") open[d]++
            else if (c == ")" && open[d] > 0) open[d]--
            else if (d > 0 && c == (tick[d] ? "`" : ")")) d--
        }
    }
    return out
}

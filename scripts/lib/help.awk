# Renders a command's help text the same way for every Hydrix CLI. The text is plain and
# readable as written; this only adds emphasis and layout:
#
#   Usage: cmd <args>       "Usage:" underlined, the rest (and indented lines below) as written
#   Heading:                a line at column 0 ending in ':': bold and underlined
#   Any other text          at column 0: a paragraph, rewrapped
#     TERM  DESCRIPTION     indented, split at the first gap of two or more spaces: TERM in
#               more text   bold on its own line, then DESCRIPTION (with the lines below it
#                           that are indented deeper and have no gap) rewrapped, indented
#         -o, --opt  TEXT   a deeper line with a gap: an entry nested under the one above
#     - text                a bullet, rewrapped with a hanging indent (deeper lines join it)
#   (blank line)            kept, at most one in a row
#
# Variables: color (1 adds the ANSI attributes), width (terminal columns).
BEGIN {
    if (width + 0 < 40) width = 80
    if (width + 0 > 100) width = 100
    B = color ? "\033[1m" : ""
    U = color ? "\033[1;4m" : ""
    R = color ? "\033[0m" : ""
    blank = 1
    base = -1
}

# Prints text in lines of at most width columns: the first starts with first, the rest
# with indent.
function wrap(text, indent, first,    n, w, i, line, lead) {
    if (first == "") first = indent
    n = split(text, w, / +/)
    line = ""
    lead = first
    for (i = 1; i <= n; i++) {
        if (w[i] == "") continue
        if (line != "" && length(lead) + length(line) + 1 + length(w[i]) > width) {
            print lead line
            lead = indent
            line = w[i]
        } else {
            line = line == "" ? w[i] : line " " w[i]
        }
    }
    if (line != "") print lead line
}

function flush() {
    if (bullet != "") {
        wrap(bullet, "    ", "  - ")
    } else if (term != "") {
        print (level ? "      " : "  ") B term R
        if (desc != "") wrap(desc, level ? "              " : "          ")
    } else if (para != "") {
        wrap(para, "")
    }
    term = desc = para = bullet = ""
}

{ sub(/[ \t]+$/, "") }

/^$/ {
    flush()
    usage = 0
    base = -1
    if (!blank) print ""
    blank = 1
    next
}

{ blank = 0 }

/^Usage: / {
    flush()
    print U "Usage:" R substr($0, 7)
    usage = 1
    next
}

# More usage lines, aligned under the first.
usage && /^ / {
    print
    next
}

{ usage = 0 }

/^[^ ]/ {
    if ($0 ~ /:$/) {
        flush()
        base = -1
        print U $0 R
    } else {
        if (term != "") flush()
        para = para == "" ? $0 : para " " $0
    }
    next
}

{
    match($0, /^ +/)
    ind = RLENGTH
    s = substr($0, ind + 1)
    if (bullet != "" && ind > tind) {
        bullet = bullet " " s
        next
    }
    if (term != "" && ind > tind && s !~ /  /) {
        desc = desc == "" ? s : desc " " s
        next
    }
    flush()
    if (base < 0 || ind < base) base = ind
    level = ind > base
    tind = ind
    if (s ~ /^- /) {
        bullet = substr(s, 3)
        next
    }
    if (match(s, /  +/)) {
        term = substr(s, 1, RSTART - 1)
        desc = substr(s, RSTART + RLENGTH)
    } else {
        term = s
    }
}

END { flush() }

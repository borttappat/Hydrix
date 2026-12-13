# Render `nix store diff-closures` output as an nh-style package diff:
# CHANGED / ADDED / REMOVED blocks, then the closure size before and after.
# Size-only changes (same version) are left out, as nh does.
#
# Usage: nix store diff-closures OLD NEW |
#        awk -v color=1 -v old_size=BYTES -v new_size=BYTES -f closure-diff.awk
function c(code, s) { return color ? "\033[" code "m" s "\033[0m" : s }
function human(b,   u, i) {
    split("B KiB MiB GiB TiB", u, " ")
    for (i = 1; (b >= 1024 || b <= -1024) && i < 5; i++) b /= 1024
    return sprintf("%.1f %s", b, u[i])
}
function add(kind, name, text) {
    n[kind]++
    names[kind, n[kind]] = name
    texts[kind, n[kind]] = text
    if (length(name) > width) width = length(name)
}
function block(kind, title, code,   i) {
    if (!n[kind]) return
    print ""
    print c("1", title)
    for (i = 1; i <= n[kind]; i++)
        printf "[%s] %-*s  %s\n", c(code, kind), width, names[kind, i], texts[kind, i]
}
{
    gsub(/\033\[[0-9;]*m/, "")
    i = index($0, ": ")
    if (!i) next
    name = substr($0, 1, i - 1)
    rest = substr($0, i + 2)
    sub(/,? ?[+-][0-9.]+ [KMGTP]?i?B$/, "", rest)
    j = index(rest, " → ")
    if (!j) next
    from = substr(rest, 1, j - 1)
    to = substr(rest, j + length(" → "))
    if (from == "∅") add("A", name, to)
    else if (to == "∅") add("R", name, from)
    else add("U", name, from " -> " to)
}
END {
    block("U", "CHANGED", "33")
    block("A", "ADDED", "32")
    block("R", "REMOVED", "31")
    if (!n["U"] && !n["A"] && !n["R"]) { print ""; print "No version changes." }
    if (old_size != "" && new_size != "") {
        d = new_size - old_size
        print ""
        printf "%s %s -> %s\n", c("1", "SIZE:"), human(old_size), human(new_size)
        printf "%s %s%s\n", c("1", "DIFF:"), (d >= 0 ? "+" : ""), human(d)
    }
}

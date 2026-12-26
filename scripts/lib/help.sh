#!/usr/bin/env bash
# Formats help text from stdin with help.awk (the first argument, else the one next to this
# file): bold and underlined on a terminal (or CLICOLOR_FORCE), plain when piped or NO_COLOR.
awk_file="${1:-$(dirname "$0")/help.awk}"
color=0
if { [[ -t 1 ]] || [[ "${CLICOLOR_FORCE:-0}" != 0 ]]; } && [[ -z "${NO_COLOR:-}" ]]; then
    color=1
fi
width="${COLUMNS:-}"
if [[ -z "$width" ]]; then
    width=$({ stty size </dev/tty; } 2>/dev/null) && width="${width#* }" || width=80
fi
exec awk -v color="$color" -v width="$width" -f "$awk_file"

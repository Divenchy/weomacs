#!/usr/bin/env bash
# Navigate .org files without reading them whole.
#   org-nav.sh outline FILE [MAXLEVEL]  line numbers + headings (default all levels)
#   org-nav.sh section FILE REGEX       subtree of the first heading matching REGEX (awk ERE)
#   org-nav.sh todo FILE                headings with a TODO/DONE-style keyword
# Lines inside #+begin_X ... #+end_X blocks are never treated as headings.
set -euo pipefail

usage() { sed -n '2,6p' "$0" >&2; exit 2; }
[ $# -ge 2 ] || usage
cmd=$1 file=$2
[ -r "$file" ] || { echo "org-nav: cannot read $file" >&2; exit 1; }

# shortcut: TODO keywords are the defaults plus common extras, not read from #+TODO lines.
ARG="${3:-}" awk -v cmd="$cmd" '
  BEGIN { arg = ENVIRON["ARG"] }
  { low = tolower($0) }
  low ~ /^[ \t]*#\+begin_/ { inblk = 1 }
  low ~ /^[ \t]*#\+end_/   { inblk = 0; if (printing) print; next }
  {
    lvl = 0
    if (!inblk && match($0, /^\*+ /)) lvl = RLENGTH - 1
  }
  cmd == "outline" {
    if (lvl && (arg == "" || lvl <= arg + 0)) printf "%d:%s\n", NR, $0
    next
  }
  cmd == "todo" {
    if (lvl && $0 ~ /^\*+ (TODO|NEXT|WAITING|HOLD|DONE|CANCELL?ED) /) printf "%d:%s\n", NR, $0
    next
  }
  cmd == "section" {
    if (printing && lvl && lvl <= start) exit
    if (!printing && lvl && $0 ~ arg) { printing = 1; start = lvl }
    if (printing) print
    next
  }
  { print "org-nav: unknown command " cmd > "/dev/stderr"; exit 2 }
' "$file"

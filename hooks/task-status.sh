#!/bin/bash
# SessionStart hook: summarise docs/task.md of the project (open tasks, first open task's
# Handoff, pointer to docs/decisions.md). Silent when there is no docs/task.md.
KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$KIT_ROOT/hooks/lib.sh" 2>/dev/null || exit 0
input=$(cat 2>/dev/null || true)

dir=$(kit_json_get "$input" cwd)
[ -n "$dir" ] || dir="${CLAUDE_PROJECT_DIR:-$PWD}"
dir=$(kit_norm_path "$dir")

# Walk up to the nearest ancestor with docs/task.md; never accept $HOME or a parent above it.
root="$dir"
while [ "$root" != "/" ] && [ "$root" != "." ] && [ "$root" != "$HOME" ] && [ ! -f "$root/docs/task.md" ]; do
  p=$(dirname "$root"); [ "$p" = "$root" ] && break; root="$p"
done
[ "$root" != "$HOME" ] || exit 0
tasks="$root/docs/task.md"
[ -f "$tasks" ] || exit 0

# Open tasks, one "id<TAB>title<TAB>status<TAB>detail-file" line each. Two formats:
#   table rows   | 10 | Title | 🔄 | ref |    open unless the status cell has ✅ (id must be a number)
#   checklists   - [ ] WEB-03: Title ([detail](tasks/WEB-03.md))    open: [ ] or an in-progress marker
#                [~] [-] [>] [/]; done: [x] [X]. Top-level items only (nested sub-items are not tasks).
open=$(awk -F'|' '
  function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
  /^[-*+][[:space:]]+\[[^]]\]/ {
    mk = substr($0, match($0, /\[/) + 1, 1)
    if (mk == "x" || mk == "X") next
    rest = $0; sub(/^[-*+][[:space:]]+\[[^]]\][[:space:]]*/, "", rest)
    detail = ""
    if (match(rest, /\(\[[^]]*\]\([^)]*\)\)[[:space:]]*$/)) {
      d = substr(rest, RSTART, RLENGTH); rest = substr(rest, 1, RSTART - 1)
      if (match(d, /\]\([^)]*\)/)) detail = substr(d, RSTART + 2, RLENGTH - 3)
    }
    rest = trim(rest); id = ""
    if (match(rest, /^#?[A-Za-z]*-?[0-9]+[[:space:]]*[:.)-]/)) {
      id = substr(rest, 1, RLENGTH - 1); rest = trim(substr(rest, RLENGTH + 1)); sub(/^#/, "", id); id = trim(id)
    }
    print id "\t" rest "\t" (mk == " " ? "open" : "in progress") "\t" detail
    next
  }
  $2 ~ /^[[:space:]]*[0-9]+[[:space:]]*$/ && $4 !~ /✅/ {
    print trim($2) "\t" trim($3) "\t" trim($4) "\t"
  }' "$tasks")
open_count=$(printf '%s' "$open" | grep -c .)

body="# Project status (from docs/task.md, injected by SessionStart hook)
Project root: $root"
if [ "$open_count" -eq 0 ]; then
  body="$body
Open tasks: none."
else
  list=$(printf '%s\n' "$open" | head -5 | awk -F'\t' '{ if ($1 == "") printf "- %s [%s]\n", $2, $3; else printf "- #%s %s [%s]\n", $1, $2, $3 }')
  body="$body
Open tasks ($open_count, first 5):
$list"
  [ "$open_count" -gt 5 ] && body="$body
- ... $((open_count - 5)) more in docs/task.md"
  first=$(printf '%s\n' "$open" | head -1 | cut -f1)
  detail="$root/docs/tasks/task-$first.md"
  if [ -n "$first" ] && [ ! -f "$detail" ]; then
    [ -f "$root/docs/tasks/$first.md" ] && detail="$root/docs/tasks/$first.md"
    dl=$(printf '%s\n' "$open" | head -1 | cut -f4)
    case "$dl" in ''|*..*|/*) ;; *) [ -f "$root/docs/$dl" ] && detail="$root/docs/$dl" ;; esac
  fi
  if [ -f "$detail" ]; then
    handoff=$(awk '/^## Handoff/{f=1; next} /^## /{f=0} f' "$detail" | sed '/^[[:space:]]*$/d' | head -15)
    [ -n "$handoff" ] && body="$body

Handoff notes for task #$first (${detail#$root/}):
$handoff"
  fi
fi
body="$body

Before starting work: read the detail file of the task you are resuming."
if [ -f "$root/docs/decisions.md" ]; then
  body="$body
This project keeps a decision log: docs/decisions.md. Read it before designing or changing behavior.
Never silently reverse a recorded decision - raise it with the owner, then record the new decision."
fi
kit_emit SessionStart "$body" "task status"
exit 0

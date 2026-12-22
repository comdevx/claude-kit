#!/bin/bash
# task-status.sh: open-task parsing for every supported docs/task.md format (table rows and
# markdown checklists), done items excluded, first-5 list, handoff lookup. Regression: a checklist
# of "- [ ] WEB-03: Title ([detail](tasks/WEB-03.md))" items used to be reported as "Open tasks: none".
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
mk_kit; mk_projects
TS="$KIT/hooks/task-status.sh"
proj() { mkdir -p "$T/work/$1/docs/tasks" "$T/work/$1/.git"; printf '%s\n' "$2" > "$T/work/$1/docs/task.md"; PAYLOAD='{"cwd":"'"$T/work/$1"'"}'; }

for mode in $MODES; do
  proj chk '- [x] WEB-01: Login done ([detail](tasks/WEB-01.md))
- [ ] WEB-03: 3D golf gameplay ([detail](tasks/WEB-03.md))
- [X] WEB-04: Finished UI ([detail](tasks/WEB-04.md))
- [~] WEB-09: Shops ([detail](tasks/WEB-09.md))
- [x] Server fix (2026-12-16) with no id
- [ ] Plain open item
  - [ ] nested sub-item'
  printf '## Handoff\nresume-marker\n' > "$T/work/chk/docs/tasks/WEB-03.md"
  run_hook $mode "$TS"; C=$(ctx_of "$OUT")
  valid_json "$OUT" && pass "[$mode] checklist: valid JSON" || fail "[$mode] checklist: valid JSON" "$OUT"
  assert_has "[$mode] checklist: count 3" "$OUT" "Open tasks (3"
  assert_has "[$mode] checklist: [ ] item listed" "$OUT" "#WEB-03 3D golf gameplay [open]"
  assert_has "[$mode] checklist: [~] item listed as in progress" "$OUT" "#WEB-09 Shops [in progress]"
  assert_has "[$mode] checklist: id-less item listed" "$OUT" "- Plain open item [open]"
  assert_not_has "[$mode] checklist: [x] excluded" "$OUT" "WEB-01"
  assert_not_has "[$mode] checklist: [X] excluded" "$OUT" "WEB-04"
  assert_not_has "[$mode] checklist: done id-less excluded" "$OUT" "Server fix"
  assert_not_has "[$mode] checklist: nested item excluded" "$OUT" "nested sub-item"
  assert_not_has "[$mode] checklist: detail link stripped" "$OUT" "](tasks/"
  assert_has "[$mode] checklist: handoff from the detail link" "$OUT" "resume-marker"

  proj tbl '| # | Task | Status | Ref |
|---|---|---|---|
| 1 | Done row | ✅ | r |
| 7 | Open row | 🔄 | r |'
  run_hook $mode "$TS"
  assert_has "[$mode] table: open row" "$OUT" "#7 Open row [🔄]"
  assert_not_has "[$mode] table: done row excluded" "$OUT" "Done row"

  proj none '- [x] A-1: done'
  run_hook $mode "$TS"
  assert_has "[$mode] all done -> none" "$OUT" "Open tasks: none."

  b=""; for i in 1 2 3 4 5 6 7; do b="$b- [ ] T-$i: task $i
"; done
  proj many "$b"; run_hook $mode "$TS"
  assert_has "[$mode] first 5 + overflow line" "$OUT" "2 more in docs/task.md"
  assert_not_has "[$mode] sixth not listed" "$OUT" "task 6"
done
finish

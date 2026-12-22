#!/bin/bash
# code-detect.sh prompt reminder: injected only when source edits were logged since the last
# reminder (not on every prompt). Run against any kit tree:  KIT_TEST_REPO=~/.claude-kit bash <this file>
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
mk_kit; mk_projects
CD="$KIT/hooks/code-detect.sh"
pre() { printf '{"session_id":"%s","cwd":"/w","tool_name":"Edit","tool_input":{"file_path":"%s"}%s}' "$1" "$2" "${3:+,\"agent_id\":\"$3\"}"; }
prompt() { PAYLOAD='{"session_id":"'"$1"'","prompt":"go"}'; run_hook $mode "$CD" prompt; }
for mode in $MODES; do
  # code project at startup, no edits yet: no reminder
  PAYLOAD='{"session_id":"r1_'$mode'","cwd":"'"$T/work/gitnode"'","source":"startup"}'; run_hook $mode "$KIT/hooks/session-start.sh" code
  assert_has "[$mode] session-start put the session in code mode" "$OUT" CODE-RULES
  prompt r1_$mode; assert_empty "[$mode] code mode without edits: no reminder" "$OUT"
  # first edit -> one reminder, then silence until the next edit
  PAYLOAD=$(pre r1_$mode /w/a.ts); run_hook $mode "$CD" pretool
  prompt r1_$mode; assert_has "[$mode] reminder after a source edit" "$OUT" "regression test"
  valid_json "$OUT" && pass "[$mode] reminder valid JSON" || fail "[$mode] reminder valid JSON" "$OUT"
  prompt r1_$mode; assert_empty "[$mode] second prompt without new edits: silent" "$OUT"
  prompt r1_$mode; assert_empty "[$mode] third prompt without new edits: silent" "$OUT"
  PAYLOAD=$(pre r1_$mode /w/b.py); run_hook $mode "$CD" pretool
  PAYLOAD=$(pre r1_$mode /w/c.py); run_hook $mode "$CD" pretool
  prompt r1_$mode; assert_has "[$mode] reminder again after new edits" "$OUT" "regression test"
  prompt r1_$mode; assert_empty "[$mode] then silent again" "$OUT"
  # non-source edit does not re-arm
  PAYLOAD=$(pre r1_$mode /w/notes.md); run_hook $mode "$CD" pretool
  prompt r1_$mode; assert_empty "[$mode] non-source edit: still silent" "$OUT"
  # subagent edit counts as a session edit
  PAYLOAD=$(pre r1_$mode /w/d.ts agent-7); run_hook $mode "$CD" pretool
  prompt r1_$mode; assert_has "[$mode] subagent edit re-arms the reminder" "$OUT" "regression test"
  # edit log shrank (rotated/pruned) -> counts as new edits
  printf '1 main /w/z.ts\n' > "$STATE/sessions/r1_$mode.edits"
  prompt r1_$mode; assert_has "[$mode] shrunken edit log re-arms" "$OUT" "regression test"
  # code mode but no edit log at all: silent, nothing on stderr
  : > "$STATE/sessions/r2_$mode.code"
  ERR=$(printf '{"session_id":"r2_%s","prompt":"go"}' "$mode" | env HOME="$HOME_T" CLAUDE_KIT_STATE="$STATE" "$BASH_BIN" "$CD" prompt 2>&1 >/dev/null)
  prompt r2_$mode; assert_empty "[$mode] code mode, no edit log: silent" "$OUT"
  assert_empty "[$mode] no stderr without an edit log" "$ERR"
  # never in non-code sessions
  prompt never_$mode; assert_empty "[$mode] non-code session: silent" "$OUT"
done
finish

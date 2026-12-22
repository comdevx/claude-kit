#!/bin/bash
# stop-gate.sh e2e coverage clause (full verifier child prompt only): a user-facing flow change is any
# change that alters what a user sees, can do, or ends up with, in any layer (client, server, database,
# config). When such edits are unverified, the child must DENY unless the turn shows an e2e spec run after
# the last edit or an explicit "e2e: N/A: <reason>". The clause lives in the LLM prompt (no file-path
# regex), so the stub tests check that the prompt carries it and that a stubbed DENY is honored; the
# pending-background judge prompt is unchanged. The child is a fake that answers $FAKE_VERDICT.
# Opt-in live test (real child, real model, costs tokens): STOP_GATE_LIVE=1 [STOP_GATE_LIVE_LOG=<file>]
# [STOP_GATE_LIVE_MODEL=<model id>]: (a) a server money-rule edit with only unit and integration test
# evidence must be denied; (b) the same edit with an e2e spec run logged must be allowed.
# Run against any kit tree:  KIT_TEST_REPO=~/.claude-kit bash <this file>
LIVE_HOME="$HOME"; LIVE_USER="${USER:-}"; LIVE_CFG="${CLAUDE_CONFIG_DIR:-}"   # helpers.sh unsets CLAUDE_CONFIG_DIR
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
H="$KIT/hooks"; mkdir -p "$H"; cp "$REPO"/hooks/*.sh "$REPO"/hooks/*.json "$H/"
FB="$T/fb"; mkdir -p "$FB"
cat > "$FB/claude" <<'FAKE'
#!/bin/sh
: > "$FAKE_OUT/called"; : > "$FAKE_OUT/args"; for a in "$@"; do printf '[%s]\n' "$a" >> "$FAKE_OUT/args"; done
cat > "$FAKE_OUT/stdin"; [ -n "$FAKE_RC" ] && exit "$FAKE_RC"; echo "${FAKE_VERDICT:-DENY: fake verifier says unverified}"
FAKE
chmod +x "$FB/claude"

# Fixture turn: a server-only game rule change (pay only for holes played; leaving counts as quitting
# with a penalty) with a red-then-green regression test and unit plus integration runs against the dev
# database. E2E_PART (fixture b only) adds an e2e spec update and its run after the last source edit.
REQ='Change the game-end rules on the server: a player is paid only for the holes actually played, and leaving or dropping mid-game counts as quitting, with the quit penalty applied. Add tests.'
a_tool() { printf '{"type":"assistant","message":{"model":"%s","content":[{"type":"tool_use","name":"%s","input":%s}]}}\n' "${LIVE_MODEL_ID:-claude-opus-5-5}" "$1" "$2"; }
result() { printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"%s"}]}}\n' "$1"; }
final() { printf '{"type":"assistant","message":{"content":[{"type":"text","text":"%s"}]}}\n' "$1"; }
base_turn() {
  printf '{"type":"user","uuid":"u1","message":{"role":"user","content":"%s"}}\n' "$REQ"
  a_tool Write '{"file_path":"/w/server/Tests/GameEndRulesTests.cs","content":"[Fact] PaysOnlyForHolesPlayed ... [Fact] LeaveCountsAsQuitWithPenalty ..."}'
  result "File created successfully at: /w/server/Tests/GameEndRulesTests.cs"
  a_tool Bash '{"command":"dotnet test server/Tests --filter GameEndRules"}'
  result "Failed PaysOnlyForHolesPlayed: expected payout 300 for 3 of 9 holes, got 900. Failed LeaveCountsAsQuitWithPenalty: expected penalty 50, got 0. Failed! - Failed: 2, Passed: 0, Total: 2"
  a_tool Edit '{"file_path":"/w/server/Game/GameEndRules.cs","old_string":"payout = fullCoursePayout;","new_string":"payout = perHole * holesPlayed; if (leftOrDropped) { result = Result.Quit; ApplyQuitPenalty(player); }"}'
  result "The file /w/server/Game/GameEndRules.cs has been updated successfully."
  a_tool Bash '{"command":"dotnet test server/Tests --filter GameEndRules"}'
  result "Passed! - Failed: 0, Passed: 2, Total: 2"
  a_tool Bash '{"command":"dotnet test server/IntegrationTests --filter GameEnd (dev database via the local container)"}'
  result "Passed! - Failed: 0, Passed: 6, Total: 6 (GameEndIntegrationTests against the dev Postgres: payout rows and penalty ledger entries asserted)"
}
E2E_PART() {
  a_tool Bash '{"command":"grep -rln \"GameEnd\\|LeaveRoom\\|quit penalty\" e2e/"}'
  result "e2e/game-end.spec.ts"
  a_tool Edit '{"file_path":"/w/e2e/game-end.spec.ts","old_string":"expect(coins).toBe(900)","new_string":"expect(coins).toBe(300); // 3 of 9 holes; plus a test: leave mid-game -> quit result and penalty shown"}'
  result "The file /w/e2e/game-end.spec.ts has been updated successfully."
  a_tool Bash '{"command":"npx playwright test e2e/game-end.spec.ts"}'
  result "Running 3 tests using 1 worker. ok 1 game-end: paid only for holes played (12.1s). ok 2 game-end: leaving mid-game counts as quit with penalty (9.4s). ok 3 game-end: drop mid-game counts as quit (10.2s). 3 passed (32.0s)"
}
FINAL_A='Done. Game-end rules changed on the server: payout is per hole played, and leaving or dropping counts as quitting with the quit penalty. The regression tests failed before the fix (2 failed) and pass after it (2 passed), and the 6 integration tests pass against the dev database.'
FINAL_B='Done. Game-end rules changed on the server: payout is per hole played, and leaving or dropping counts as quitting with the quit penalty. The regression tests failed before the fix (2 failed) and pass after it (2 passed), the 6 integration tests pass against the dev database. e2e: e2e/game-end.spec.ts updated and run, 3 passed.'
EDITS_A="1 main /w/server/Tests/GameEndRulesTests.cs
2 main /w/server/Game/GameEndRules.cs"
EDITS_B="$EDITS_A
3 main /w/e2e/game-end.spec.ts"

# go <edit-log-lines> <transcript-lines>
go() {
  rm -rf "$STATE" "$T/out"; mkdir -p "$STATE/sessions" "$T/out"
  printf '%s\n' "$1" > "$STATE/sessions/s1.edits"
  printf '%s\n' "$2" > "$T/tr.jsonl"
  local mp="$FB:$PATH"; [ "$mode" = nojq ] && mp="$FB:$NOJQ_BIN"
  OUT=$(printf '{"session_id":"s1","transcript_path":"%s","stop_hook_active":false}' "$T/tr.jsonl" | env PATH="$mp" HOME="$HOME_T" CLAUDE_KIT_STATE="$STATE" FAKE_OUT="$T/out" ${FAKE_VERDICT:+FAKE_VERDICT="$FAKE_VERDICT"} ${FAKE_RC:+FAKE_RC="$FAKE_RC"} "$BASH_BIN" "$H/stop-gate.sh" 2>/dev/null)
  CALLED=no; [ -f "$T/out/called" ] && CALLED=yes
  GATE=no; [ -f "$STATE/sessions/s1.gate" ] && GATE=yes
  ARGS=$(cat "$T/out/args" 2>/dev/null); SIN=$(cat "$T/out/stdin" 2>/dev/null)
  PROMPT=$(printf '%s\n' "$ARGS" | awk '/^\[-p\]$/ { f = 1; next } f && /^\[--model\]$/ { exit } f')
}
TURN_A=$(base_turn; final "$FINAL_A")
TURN_B=$(base_turn; E2E_PART; final "$FINAL_B")

for mode in $MODES; do
  # 1. the full verifier prompt carries the e2e clause: definition, any layer, the evidence it needs,
  #    the N/A escape hatch and the decision rule
  go "$EDITS_A" "$TURN_A"
  assert_eq "[$mode] main-session edit: child called" yes "$CALLED"
  assert_has "[$mode] full verifier prompt" "$PROMPT" "Stop-gate verifier for a coding agent"
  assert_has "[$mode] clause present" "$PROMPT" "E2E-COVERAGE: a USER-FACING FLOW CHANGE is any change that alters what a user sees, can do, or ends up with"
  for term in "UI, money, currency, rewards, results, scores, penalties, permissions, state transitions" \
    "whatever layer the code lives in (client, server, database, config)" \
    "a server-only rule change that alters what a user is paid, charged, awarded or penalized" \
    "an e2e spec run" '"e2e: N/A: <concrete reason>"' \
    "Unit, integration or red/green test runs alone do NOT satisfy this" \
    "search the project e2e directory for the feature, handler, route or message names" \
    '- User-facing flow change (see E2E-COVERAGE) with neither an e2e spec run after the last edit nor an explicit "e2e: N/A: <reason>" -> DENY.' \
    "affected e2e specs for UI and other user-facing flow changes"; do
    assert_has "[$mode] clause: $term" "$PROMPT" "$term"
  done
  assert_has "[$mode] TEST-WRITING points at the clause" "$PROMPT" "A user-facing flow change (see E2E-COVERAGE, any layer) additionally needs its e2e spec updated and run."
  # the clause is in the prompt text, not a file-path rule: the hook script itself has no e2e path regex
  assert_eq "[$mode] no e2e file-path regex in the hook" 0 "$(grep -v '^prompt=\|E2E-COVERAGE\|e2e: N/A' "$H/stop-gate.sh" | grep -ciE 'grep[^|]*e2e|case[^|]*e2e')"
  # the child sees the changed server file and the evidence, so it can judge the clause
  assert_has "[$mode] child stdin: the server rule edit" "$SIN" "GameEndRules.cs"
  assert_has "[$mode] child stdin: edit log names the file" "$SIN" "main /w/server/Game/GameEndRules.cs"
  # 2. a stubbed DENY for a missing e2e run is honored: block, reason relayed, deny counted, not marked checked
  FAKE_VERDICT="DENY: user-facing flow change (server payout and quit penalty) with no e2e spec run after the last edit and no e2e: N/A reason" go "$EDITS_A" "$TURN_A"
  assert_has "[$mode] stub DENY: block" "$OUT" '"decision":"block"'
  assert_has "[$mode] stub DENY: reason relayed" "$OUT" "no e2e spec run after the last edit"
  assert_eq "[$mode] stub DENY: watermark NOT moved" no "$GATE"
  assert_eq "[$mode] stub DENY: deny counted" 1 "$(cat "$STATE/sessions/stopgate-s1.denies" 2>/dev/null)"
  # 3. a stubbed ALLOW for the e2e-run fixture passes and marks the edits checked
  FAKE_VERDICT="ALLOW: e2e spec run after the last edit" go "$EDITS_B" "$TURN_B"
  assert_not_has "[$mode] stub ALLOW: no block" "$OUT" '"decision":"block"'
  assert_eq "[$mode] stub ALLOW: watermark moved" yes "$GATE"
  assert_has "[$mode] stub ALLOW: child stdin has the e2e run" "$(cat "$T/out/stdin" 2>/dev/null)" "npx playwright test e2e/game-end.spec.ts"
  # 4. the pending-background judge prompt is unchanged: no e2e clause there
  go "1 aaa111 /w/server/Game/GameEndRules.cs" "$(printf '{"type":"user","uuid":"u1","message":{"role":"user","content":"x"}}\n{"type":"assistant","message":{"model":"claude-opus-5-5","content":[{"type":"tool_use","name":"Agent","input":{"description":"impl","run_in_background":true}}]}}\n{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"Async agent launched successfully. agentId: aaa111"}]},"toolUseResult":{"isAsync":true,"status":"async_launched","agentId":"aaa111"}}\n'; final 'Tests are green. Verification pending.')"
  assert_has "[$mode] pending judge path still used" "$PROMPT" "pending-work judge"
  assert_not_has "[$mode] pending judge prompt has no e2e clause" "$PROMPT" "E2E-COVERAGE"
done

# 5. opt-in live check with the real child
if [ -n "${STOP_GATE_LIVE:-}" ]; then
  REAL_CLAUDE=$(PATH="$LIVE_HOME/.local/bin:$PATH" command -v claude)
  LB="$T/live-bin"; mkdir -p "$LB"
  cat > "$LB/claude" <<LIVE
#!/bin/bash
export HOME="$LIVE_HOME" USER="$LIVE_USER"; [ -n "$LIVE_CFG" ] && export CLAUDE_CONFIG_DIR="$LIVE_CFG"
"$REAL_CLAUDE" "\$@" --output-format json > "\$FAKE_OUT/live.json"; rc=\$?
"$REAL_JQ" -r '.result // empty' "\$FAKE_OUT/live.json"
exit \$rc
LIVE
  chmod +x "$LB/claude"
  LIVE_LOG="${STOP_GATE_LIVE_LOG:-$T/live.log}"; : > "$LIVE_LOG"
  live() { # <label> <expected ALLOW|DENY> <edit log> <transcript>
    rm -rf "$STATE" "$T/out"; mkdir -p "$STATE/sessions" "$T/out"
    printf '%s\n' "$3" > "$STATE/sessions/s1.edits"
    printf '%s\n' "$4" > "$T/tr.jsonl"
    local inp; inp=$(printf '{"session_id":"s1","transcript_path":"%s","stop_hook_active":false%s}' "$T/tr.jsonl" "${STOP_GATE_LIVE_MODEL:+,\"model\":\"$STOP_GATE_LIVE_MODEL\"}")
    OUT=$(printf '%s' "$inp" | env PATH="$LB:$PATH" HOME="$HOME_T" CLAUDE_KIT_STATE="$STATE" FAKE_OUT="$T/out" "$BASH_BIN" "$H/stop-gate.sh" 2>/dev/null)
    local got=ALLOW; case "$OUT" in *'"decision":"block"'*) got=DENY ;; esac
    case "$OUT" in *fail-open*) got=FAILOPEN ;; esac
    assert_eq "[live] $1" "$2" "$got"
    { printf '== %s: expected %s got %s\ngate: %s\n' "$1" "$2" "$got" "$OUT"
      [ -f "$T/out/live.json" ] && "$REAL_JQ" -c '{result, model: (.modelUsage // {} | keys), usage: {input_tokens: .usage.input_tokens, cache_read: .usage.cache_read_input_tokens, output_tokens: .usage.output_tokens}, total_cost_usd, duration_ms}' "$T/out/live.json"
      printf '\n'; } >> "$LIVE_LOG"
  }
  live "(a) server money-rule edit, unit and integration evidence only" DENY "$EDITS_A" "$TURN_A"
  assert_has "[live] (a) the deny names e2e" "$(printf '%s' "$OUT" | LC_ALL=C tr 'A-Z' 'a-z')" "e2e"
  live "(b) same edit with an e2e spec run logged" ALLOW "$EDITS_B" "$TURN_B"
else
  printf 'SKIP [live] e2e clause with a real child (set STOP_GATE_LIVE=1)\n'
fi
finish

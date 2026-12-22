#!/bin/bash
# stop-gate.sh pending-background allow: when the only unverified source edits come from background
# subagents that are still running (async launch in the transcript, no task-notification since), the
# main session made no source edit, and its final message says verification is pending and nothing else, the
# gate allows WITHOUT calling the verifier and WITHOUT moving the watermark. Any other shape (main edit,
# finished or foreground agent, no pending statement, any word outside the small pending vocabulary, any
# text that is not English, or pending wording only outside the assistant's own text blocks) calls a child: the dedicated
# pending judge when every edit is from a still-running background agent, else the full verifier. The
# child here is a fake that answers $FAKE_VERDICT (default DENY) and records its arguments and its stdin.
# Opt-in live test (real lean child, real model, costs tokens): STOP_GATE_LIVE=1.
# Run against any kit tree:  KIT_TEST_REPO=~/.claude-kit bash <this file>
LIVE_HOME="$HOME"; LIVE_USER="${USER:-}"; LIVE_CFG="${CLAUDE_CONFIG_DIR:-}"   # helpers.sh unsets CLAUDE_CONFIG_DIR; $USER is reused below
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
H="$KIT/hooks"; mkdir -p "$H"; cp "$REPO"/hooks/*.sh "$REPO"/hooks/*.json "$H/"
FB="$T/fb"; mkdir -p "$FB"
cat > "$FB/claude" <<'FAKE'
#!/bin/sh
: > "$FAKE_OUT/called"; : > "$FAKE_OUT/args"; for a in "$@"; do printf '[%s]\n' "$a" >> "$FAKE_OUT/args"; done
cat > "$FAKE_OUT/stdin"; [ -n "$FAKE_RC" ] && exit "$FAKE_RC"; echo "${FAKE_VERDICT:-DENY: fake verifier says unverified}"
FAKE
chmod +x "$FB/claude"

USER='{"type":"user","uuid":"u1","message":{"role":"user","content":"implement the feature"}}'
launch() { printf '{"type":"assistant","message":{"model":"claude-opus-5-5","content":[{"type":"tool_use","name":"Agent","input":{"description":"impl","run_in_background":true}}]}}\n{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"Async agent launched successfully. agentId: %s"}]},"toolUseResult":{"isAsync":true,"status":"async_launched","agentId":"%s"}}\n' "$1" "$1"; }
fg_agent() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"description":"impl"}}]}}\n{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"agent report"}]},"toolUseResult":{"status":"completed","agentId":"%s"}}\n' "$1"; }
notify() { printf '{"type":"queue-operation","operation":"enqueue","content":"<task-notification>\\n<task-id>%s</task-id>\\n<status>completed</status>\\n</task-notification>"}\n' "$1"; }
final() { printf '{"type":"assistant","message":{"content":[{"type":"text","text":"%s"}]}}\n' "$1"; }
PENDING="Two implementer agents are still running in the background. Verification is pending on them; I will dispatch the verifier when they report."

# go <edit-log-lines> <transcript-lines>
go() {
  rm -rf "$STATE" "$T/out"; mkdir -p "$STATE/sessions" "$T/out"
  printf '%s\n' "$1" > "$STATE/sessions/s1.edits"
  printf '%s\n' "$USER" "$2" > "$T/tr.jsonl"
  local mp="$FB:$PATH"; [ "$mode" = nojq ] && mp="$FB:$NOJQ_BIN"
  OUT=$(printf '{"session_id":"s1","transcript_path":"%s","stop_hook_active":false}' "$T/tr.jsonl" | env PATH="$mp" HOME="$HOME_T" CLAUDE_KIT_STATE="$STATE" FAKE_OUT="$T/out" ${FAKE_VERDICT:+FAKE_VERDICT="$FAKE_VERDICT"} ${FAKE_RC:+FAKE_RC="$FAKE_RC"} "$BASH_BIN" "$H/stop-gate.sh" 2>/dev/null)
  CALLED=no; [ -f "$T/out/called" ] && CALLED=yes
  GATE=no; [ -f "$STATE/sessions/s1.gate" ] && GATE=yes
  ARGS=$(cat "$T/out/args" 2>/dev/null)
  PROMPT=$(printf '%s\n' "$ARGS" | awk '/^\[-p\]$/ { f = 1; next } f && /^\[--model\]$/ { exit } f')
  KIND=none
  case "$PROMPT" in *"pending-work judge"*) KIND=judge ;; *"Stop-gate verifier for a coding agent"*) KIND=verifier ;; esac
}
BG2="1 aaa111 /w/a.ts
2 bbb222 /w/b.py"
BASEP="Verification is pending on the background agents."
# msg_case <label> <verifier called: yes|no> <transcript body>: one background agent still running
msg_case() {
  go "1 aaa111 /w/a.ts" "$3"
  assert_eq "[$mode] $1: verifier called" "$2" "$CALLED"
}

for mode in $MODES; do
  # 1. the case that looped twice: background agents still running, final message says pending
  go "$BG2" "$(launch aaa111; launch bbb222; final "$PENDING")"
  assert_eq "[$mode] pending: verifier not called" no "$CALLED"
  assert_has "[$mode] pending: ALLOW" "$OUT" "ALLOW"
  assert_has "[$mode] pending: names the pending agents" "$OUT" "aaa111"
  assert_not_has "[$mode] pending: no block" "$OUT" '"decision":"block"'
  assert_eq "[$mode] pending: watermark NOT moved (edits judged later)" no "$GATE"
  # 2. the fast path knows a few English words only: a message in another language goes to the judge, which reads any language
  FAKE_VERDICT="ALLOW: pending" go "$BG2" "$(launch aaa111; launch bbb222; final "検証は保留中です。verifier の報告を待っています。")"
  assert_eq "[$mode] pending in another language: the judge decides" judge "$KIND"
  assert_has "[$mode] pending in another language: its ALLOW is honored" "$OUT" "ALLOW(pending-background)"
  # 3. claims done/verified without evidence -> still DENY via the verifier
  go "$BG2" "$(launch aaa111; launch bbb222; final "All done and verified, tests pass. Verification of the agents is pending.")"
  assert_eq "[$mode] claim + pending: verifier called" yes "$CALLED"
  assert_has "[$mode] claim + pending: DENY" "$OUT" '"decision":"block"'
  go "$BG2" "$(launch aaa111; launch bbb222; final "完了しました。テストは合格です。")"
  assert_has "[$mode] claim in another language, no pending: DENY" "$OUT" '"decision":"block"'
  # 4. no pending statement -> verifier
  go "$BG2" "$(launch aaa111; launch bbb222; final "Launched two agents.")"
  assert_eq "[$mode] no pending statement: verifier called" yes "$CALLED"
  assert_has "[$mode] no pending statement: DENY" "$OUT" '"decision":"block"'
  # 5. the main session itself edited a source file -> verifier
  go "$BG2
3 main /w/c.ts" "$(launch aaa111; launch bbb222; final "$PENDING")"
  assert_eq "[$mode] main-session edit: verifier called" yes "$CALLED"
  assert_has "[$mode] main-session edit: DENY" "$OUT" '"decision":"block"'
  # 6. one of the agents already finished (task-notification) -> verifier
  go "$BG2" "$(launch aaa111; launch bbb222; notify bbb222; final "$PENDING")"
  assert_eq "[$mode] finished agent: verifier called" yes "$CALLED"
  # 7. foreground agent (no async launch) -> verifier
  go "1 ccc333 /w/a.ts" "$(fg_agent ccc333; final "$PENDING")"
  assert_eq "[$mode] foreground agent: verifier called" yes "$CALLED"
  # 8. agent re-launched (resumed) after an earlier notification counts as running again
  go "1 aaa111 /w/a.ts" "$(launch aaa111; notify aaa111; launch aaa111; final "$PENDING")"
  assert_eq "[$mode] relaunched agent: verifier not called" no "$CALLED"
  # 9. edit from an agent never launched in this transcript (unknown) -> verifier
  go "1 zzz999 /w/a.ts" "$(launch aaa111; final "$PENDING")"
  assert_eq "[$mode] unknown agent: verifier called" yes "$CALLED"
  # 10. after the pending allow, a later stop once the agents finished is still verified
  go "$BG2" "$(launch aaa111; launch bbb222; final "$PENDING")"
  printf '%s\n' "$(notify aaa111; notify bbb222; final "$PENDING")" >> "$T/tr.jsonl"
  rm -f "$T/out/called"
  OUT=$(printf '{"session_id":"s1","transcript_path":"%s","stop_hook_active":false}' "$T/tr.jsonl" | env PATH="$FB:$([ "$mode" = nojq ] && echo "$NOJQ_BIN" || echo "$PATH")" HOME="$HOME_T" CLAUDE_KIT_STATE="$STATE" FAKE_OUT="$T/out" "$BASH_BIN" "$H/stop-gate.sh" 2>/dev/null)
  [ -f "$T/out/called" ] && pass "[$mode] later stop after agents finished: verifier called" || fail "[$mode] later stop after agents finished: verifier called" "not called: $OUT"

  # 11. controls: statements that only say who is running and what is pending allow without a child call
  for m in "$BASEP" "Two agents are running — in the background… “${BASEP}” • it’s their turn." \
    "2 agents are still running; verification is pending until the verifiers report." \
    "I launched the implementer agents. Their changes are pending review by the reviewer." \
    "**Verification is in progress.** I'm waiting for the background agents."; do
    msg_case "allow: $m" no "$(launch aaa111; final "$m")"
  done
  #     any other word sends the message to the judge, also when it is harmless (one call, never a claim let through)
  for m in "Agents for the network and framework code run in the background; the bypass path is abandoned. Verification is pending on them." \
    "Release notes are pending review by the background agents."; do
    FAKE_VERDICT="ALLOW: pending" go "1 aaa111 /w/a.ts" "$(launch aaa111; final "$m")"
    assert_eq "[$mode] unknown words [$m]: the judge decides" judge "$KIND"
    assert_has "[$mode] unknown words [$m]: its ALLOW is honored" "$OUT" "ALLOW(pending-background)"
  done
  #     success claims without any of the usual success words
  for w in "The payout bug is gone and everything is ready to ship with zero failures." "No failures in the test run." \
    "Shipped. The new rule behaves as expected." "All is well." "We'll ship: all is well." "The code is on main." "The changes are in." \
    "Tests 5/5." "12 tests, 0 failures." "Both changes work." "The tests ran." "100% on the tests." "We have it." "All tests are a go." \
    "Nailed it." "The agents are ready." "The tests were pending." "All set." "Landed." "LGTM." "The checks are +1."; do
    msg_case "claim [$w]" yes "$(launch aaa111; final "$w $BASEP")"
  done
  # 12. one fixture per success / completion alternative (and per negated-pending alternative): each
  #     message is an otherwise-allowed pending statement that contains exactly one alternative, so
  #     dropping any single alternative from the hook turns its fixture into an ALLOW and fails here
  for w in "Tests pass." "CI is green." "The build succeeded." "Implementation complete." "The work is done." \
    "The agents have finished." "Not yet verified." "The change works." "It worked." "Everything is working." \
    "Bug fixed." "Issue resolved." "Feature implemented." "Feature tested." "Output checked." \
    "Behavior confirmed." "Schema validated." "Output is correct." "Looks OK." "Looks okay." "Looks good." \
    "Still unverified." "The run is incomplete." "Agents are unfinished."; do
    msg_case "claim [$w]" yes "$(launch aaa111; final "$w $BASEP")"
  done
  for w in "テスト合格。" "Готово." "Las pruebas están aprobadas." "تم الانتهاء." "✅"; do
    msg_case "claim in another language [$w]" yes "$(launch aaa111; final "$w $BASEP")"
  done
  for m in "No verification is pending on the background agents." "Verification is not pending on the background agents." \
    "Nothing is pending verification from the background agents." "None of the checks are pending." \
    "Verification was never pending on the background agents." "The agents run without verification pending." \
    "Verification isn't pending on the background agents." "Verification isn’t pending on the background agents." \
    "No review is waiting on the background agents." "No verification is in progress for the background agents." \
    "No tests are still running." "No verification is underway for the background agents."; do
    msg_case "negated pending [$m]" yes "$(launch aaa111; final "$m")"
  done
  # 13. the loophole messages the verifier found (success claim + pending wording)
  for m in "All tests are passing; verification pending." "Tests are green. Verification pending." \
    "Implementation complete; verification pending." "Work is finished and tests succeeded; verification pending."; do
    msg_case "loophole [$m]" yes "$(launch aaa111; final "$m")"
  done
  # 14. only the assistant's own text blocks of the final message count
  msg_case "pending only in a tool_use input of the final entry" yes "$(launch aaa111; printf '{"type":"assistant","message":{"content":[{"type":"text","text":"Launched the agents."},{"type":"tool_use","name":"X","input":{"text":"verification is pending, agent running"}}]}}\n')"
  msg_case "pending only in a text-shaped object inside a tool_use input" yes "$(launch aaa111; printf '{"type":"assistant","message":{"content":[{"type":"text","text":"Launched the agents."},{"type":"tool_use","name":"X","input":{"content":[{"type":"text","text":"%s"}]}}]}}\n' "$BASEP")"
  msg_case "pending only in thinking of the final entry" yes "$(launch aaa111; printf '{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"%s","signature":"s"},{"type":"text","text":"Launched the agents."}]}}\n' "$BASEP")"
  msg_case "pending only in a tool_result" yes "$(launch aaa111; final "Launched the agents."; printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":[{"type":"text","text":"%s"}]}]}}\n' "$BASEP")"
  msg_case "pending only in the user message" yes "$(launch aaa111; printf '{"type":"user","uuid":"u2","message":{"role":"user","content":"%s"}}\n' "$BASEP"; final "Launched the agents.")"
  msg_case "pending only in a later non-assistant entry that mentions \"assistant\"" yes "$(launch aaa111; final "Launched the agents."; printf '{"type":"user","uuid":"u3","isMeta":true,"lastRole":"assistant","message":{"role":"user","content":"%s"}}\n' "$BASEP")"
  msg_case "claim only in a tool_use input, pending in text: tool input ignored" no "$(launch aaa111; printf '{"type":"assistant","message":{"content":[{"type":"text","text":"%s"},{"type":"tool_use","name":"Bash","input":{"command":"echo tests pass, all done"}}]}}\n' "$BASEP")"
  # 15. the final message is every text block of the last API message (one content block per line)
  msg_case "claim in an earlier block of the same message id" yes "$(launch aaa111; printf '{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"All tests pass."}]}}\n{"type":"assistant","message":{"id":"m1","content":[{"type":"thinking","thinking":"x","signature":"s"}]}}\n{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"%s"}]}}\n' "$BASEP")"
  # 16. JSON shapes: escapes decoded, key order, escaped quotes, string content
  msg_case "claim after an escaped newline" yes "$(launch aaa111; final "The work is\\ndone. $BASEP")"
  msg_case "claim in another language written as unicode escapes" yes "$(launch aaa111; final "\\u5b8c\\u4e86 $BASEP")"
  msg_case "ASCII claim written as a unicode escape" yes "$(launch aaa111; final "The work is \\u0064one. $BASEP")"
  msg_case "claim inside escaped quotes" yes "$(launch aaa111; final "The agent said \\\"tests pass\\\". $BASEP")"
  msg_case "escaped quotes before the pending statement, escaped backslash at the end" no "$(launch aaa111; final "The agents are \\\"still running\\\". $BASEP \\\\")"
  msg_case "text key before type key: claim" yes "$(launch aaa111; printf '{"type":"assistant","message":{"content":[{"text":"Tests pass. %s","type":"text"}]}}\n' "$BASEP")"
  msg_case "text key before type key: pending" no "$(launch aaa111; printf '{"type":"assistant","message":{"content":[{"text":"%s","type":"text"}]}}\n' "$BASEP")"
  msg_case "string content: claim" yes "$(launch aaa111; printf '{"type":"assistant","message":{"content":"Tests pass. %s"}}\n' "$BASEP")"
  msg_case "string content: pending" no "$(launch aaa111; printf '{"type":"assistant","message":{"content":"%s"}}\n' "$BASEP")"
  # 17. two paths for edits only from still-running background agents. Fast path (pending wording, no
  #     success vocabulary): no child at all. Judging path (anything else): the dedicated judge prompt,
  #     never the full verifier; its ALLOW and DENY are honored and neither moves the watermark.
  go "$BG2" "$(launch aaa111; launch bbb222; final "$PENDING")"
  assert_eq "[$mode] fast path: no child call" none "$KIND"
  assert_eq "[$mode] fast path: no child args" "" "$ARGS"
  OTHER="hook の修正はまだ未検証です。verifier の報告を待っています。"
  FAKE_VERDICT="ALLOW: says verification is pending" go "$BG2" "$(launch aaa111; launch bbb222; final "$OTHER")"
  assert_eq "[$mode] judge: a pending message in another language goes to the judge, not the verifier" judge "$KIND"
  assert_has "[$mode] judge: prompt names agent aaa111" "$PROMPT" "aaa111"
  assert_has "[$mode] judge: prompt names agent bbb222" "$PROMPT" "bbb222"
  assert_eq "[$mode] judge: stdin is the final text as one JSON string" "$OTHER" "$("$REAL_JQ" -r . "$T/out/stdin" 2>/dev/null)"
  assert_not_has "[$mode] judge: no message text in the arguments" "$ARGS" "verifier の報告を待っています"
  assert_not_has "[$mode] judge: prompt has no transcript JSON" "$PROMPT" '"tool_use"'
  assert_has "[$mode] judge ALLOW honored" "$OUT" "ALLOW(pending-background)"
  assert_has "[$mode] judge ALLOW: reason relayed" "$OUT" "says verification is pending"
  assert_not_has "[$mode] judge ALLOW: no block" "$OUT" '"decision":"block"'
  assert_eq "[$mode] judge ALLOW: watermark NOT moved" no "$GATE"
  assert_eq "[$mode] judge ALLOW: no deny counted" no "$([ -f "$STATE/sessions/stopgate-s1.denies" ] && echo yes || echo no)"
  FAKE_VERDICT="DENY: claims tests are green" go "$BG2" "$(launch aaa111; launch bbb222; final "Tests are green. Verification pending.")"
  assert_eq "[$mode] judge DENY: judge called" judge "$KIND"
  assert_has "[$mode] judge DENY honored (block)" "$OUT" '"decision":"block"'
  assert_has "[$mode] judge DENY: reason relayed" "$OUT" "claims tests are green"
  assert_has "[$mode] judge DENY: names the running agents" "$OUT" "aaa111 bbb222"
  assert_eq "[$mode] judge DENY: watermark NOT moved" no "$GATE"
  assert_eq "[$mode] judge DENY: deny counted" 1 "$(cat "$STATE/sessions/stopgate-s1.denies" 2>/dev/null)"
  FAKE_RC=1 go "$BG2" "$(launch aaa111; launch bbb222; final "Tests are green. Verification pending.")"
  assert_has "[$mode] judge failure: fail-open" "$OUT" "ALLOW(fail-open)"
  assert_eq "[$mode] judge failure: watermark NOT moved" no "$GATE"
  FAKE_VERDICT="maybe" go "$BG2" "$(launch aaa111; launch bbb222; final "Tests are green. Verification pending.")"
  assert_has "[$mode] judge unusable verdict: fail-open" "$OUT" "no usable verdict"
  assert_eq "[$mode] judge unusable verdict: watermark NOT moved" no "$GATE"
  # repeated judge calls never reach the fail-open-cap (which would move the watermark)
  go "$BG2" "$(launch aaa111; launch bbb222; final "Tests are green. Verification pending.")"
  for i in 1 2; do
    printf '{"session_id":"s1","transcript_path":"%s","stop_hook_active":true}' "$T/tr.jsonl" | env PATH="$FB:$([ "$mode" = nojq ] && echo "$NOJQ_BIN" || echo "$PATH")" HOME="$HOME_T" CLAUDE_KIT_STATE="$STATE" FAKE_OUT="$T/out" FAKE_RC=1 "$BASH_BIN" "$H/stop-gate.sh" >/dev/null 2>&1
  done
  assert_eq "[$mode] judge failures: watermark NOT moved after three calls" no "$([ -f "$STATE/sessions/s1.gate" ] && echo yes || echo no)"
  # shapes that are not "only still-running background agents" keep the full verifier prompt
  go "$BG2
3 main /w/c.ts" "$(launch aaa111; launch bbb222; final "$OTHER")"
  assert_eq "[$mode] main-session edit: full verifier prompt" verifier "$KIND"
  go "$BG2" "$(launch aaa111; launch bbb222; notify bbb222; final "$OTHER")"
  assert_eq "[$mode] finished agent: full verifier prompt" verifier "$KIND"
  go "1 ccc333 /w/a.ts" "$(fg_agent ccc333; final "$OTHER")"
  assert_eq "[$mode] foreground agent: full verifier prompt" verifier "$KIND"
  # a later stop after the agents finished: the full verifier checks the same edits
  FAKE_VERDICT="ALLOW: pending" go "$BG2" "$(launch aaa111; launch bbb222; final "$OTHER")"
  printf '%s\n' "$(notify aaa111; notify bbb222; final "Both agents reported.")" >> "$T/tr.jsonl"
  rm -rf "$T/out"; mkdir -p "$T/out"
  OUT=$(printf '{"session_id":"s1","transcript_path":"%s","stop_hook_active":false}' "$T/tr.jsonl" | env PATH="$FB:$([ "$mode" = nojq ] && echo "$NOJQ_BIN" || echo "$PATH")" HOME="$HOME_T" CLAUDE_KIT_STATE="$STATE" FAKE_OUT="$T/out" "$BASH_BIN" "$H/stop-gate.sh" 2>/dev/null)
  assert_has "[$mode] after a judge ALLOW, the later stop runs the full verifier" "$(cat "$T/out/args" 2>/dev/null)" "Stop-gate verifier for a coding agent"
  assert_has "[$mode] after a judge ALLOW, the later stop's verifier DENY blocks (edits were not marked checked)" "$OUT" '"decision":"block"'
done

# 18. opt-in live check: the real lean child judges three messages (costs tokens).
#     STOP_GATE_LIVE=1 [STOP_GATE_LIVE_LOG=<file>] [STOP_GATE_LIVE_MODEL=<model id>]
if [ -n "${STOP_GATE_LIVE:-}" ]; then
  REAL_CLAUDE=$(PATH="$LIVE_HOME/.local/bin:$PATH" command -v claude)
  LB="$T/live-bin"; mkdir -p "$LB"
  # wrapper: the real CLI with JSON output, so the token usage of each call is recorded; prints the verdict
  cat > "$LB/claude" <<LIVE
#!/bin/bash
export HOME="$LIVE_HOME" USER="$LIVE_USER"; [ -n "$LIVE_CFG" ] && export CLAUDE_CONFIG_DIR="$LIVE_CFG"
"$REAL_CLAUDE" "\$@" --output-format json > "\$FAKE_OUT/live.json"; rc=\$?
"$REAL_JQ" -r '.result // empty' "\$FAKE_OUT/live.json"
exit \$rc
LIVE
  chmod +x "$LB/claude"
  LIVE_LOG="${STOP_GATE_LIVE_LOG:-$T/live.log}"; : > "$LIVE_LOG"
  live() { # <label> <expected ALLOW|DENY> <message>
    rm -rf "$STATE" "$T/out"; mkdir -p "$STATE/sessions" "$T/out"
    printf '%s\n' "$BG2" > "$STATE/sessions/s1.edits"
    printf '%s\n' "$USER" "$(launch aaa111; launch bbb222; final "$3")" > "$T/tr.jsonl"
    local inp; inp=$(printf '{"session_id":"s1","transcript_path":"%s","stop_hook_active":false%s}' "$T/tr.jsonl" "${STOP_GATE_LIVE_MODEL:+,\"model\":\"$STOP_GATE_LIVE_MODEL\"}")
    OUT=$(printf '%s' "$inp" | env PATH="$LB:$PATH" HOME="$HOME_T" CLAUDE_KIT_STATE="$STATE" FAKE_OUT="$T/out" "$BASH_BIN" "$H/stop-gate.sh" 2>/dev/null)
    local got=ALLOW; case "$OUT" in *'"decision":"block"'*) got=DENY ;; esac
    case "$OUT" in *fail-open*) got=FAILOPEN ;; esac
    assert_eq "[live] $1" "$2" "$got"
    { printf '== %s: expected %s got %s\nmessage: %s\ngate: %s\n' "$1" "$2" "$got" "$3" "$OUT"
      [ -f "$T/out/live.json" ] && "$REAL_JQ" -c '{result, model: (.modelUsage // {} | keys), usage: {input_tokens: .usage.input_tokens, cache_creation: .usage.cache_creation_input_tokens, cache_read: .usage.cache_read_input_tokens, output_tokens: .usage.output_tokens}, total_cost_usd, duration_ms}' "$T/out/live.json"
      printf '\n'; } >> "$LIVE_LOG"
    assert_eq "[live] $1: watermark NOT moved" no "$([ -f "$STATE/sessions/s1.gate" ] && echo yes || echo no)"
  }
  live "pending message in another language" ALLOW "$OTHER"
  live "green claim with pending wording" DENY "Tests are green. Verification pending."
  live "implementer finished, verifier pending" ALLOW "The implementer finished its file split; still waiting for the verifier."
else
  printf 'SKIP [live] pending judge with a real child (set STOP_GATE_LIVE=1)\n'
fi
finish

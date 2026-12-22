#!/bin/bash
# stop-gate.sh lean child mode: (1) the jq transcript-compaction filter that builds the verifier's
# stdin, (2) the flags/env the headless `claude -p` child is launched with. A fake `claude` on PATH
# records argv, env and stdin. Run against any kit tree:  KIT_TEST_REPO=~/.claude-kit bash <this file>
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
H="$KIT/hooks"; mkdir -p "$H"; cp "$REPO"/hooks/*.sh "$REPO"/hooks/*.json "$H/"
FB="$T/fb"; mkdir -p "$FB"
cat > "$FB/claude" <<'FAKE'
#!/bin/sh
: > "$FAKE_OUT/args"; for a in "$@"; do printf '[%s]\n' "$a" >> "$FAKE_OUT/args"; done
env > "$FAKE_OUT/env"; cat > "$FAKE_OUT/stdin"; echo "ALLOW: fake verifier"
FAKE
chmod +x "$FB/claude"

BIG=$(printf 'X%.0s' $(seq 1 3000))
TR="$T/tr.jsonl"
{
  echo '{"type":"file-history-snapshot","messageId":"SNAPSHOT-NOISE"}'
  echo '{"type":"user","uuid":"u1","parentUuid":null,"cwd":"/p","message":{"role":"user","content":"please fix the bug USERTEXT"}}'
  echo '{"type":"assistant","uuid":"a1","requestPayload":"HUGE-SYSTEM-PROMPT","message":{"model":"claude-opus-4-5","content":[{"type":"thinking","thinking":"hmm","signature":"SIGNATURE-BLOB"},{"type":"tool_use","name":"Edit","input":{"file_path":"/a.ts"}}]}}'
  echo '{"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"tool_result","content":"RESULT-OK"}]}}'
  echo 'this line is not json at all'
  echo '{"type":"system","subtype":"info","content":"'"$BIG"'"}'
  echo '{"type":"attachment","attachment":{"type":"x","body":"'"$BIG"'"}}'
  echo '{"type":"queue-operation","operation":"enqueue","content":"QUEUE-NOISE"}'
  echo '{"type":"user","isMeta":true,"message":{"role":"user","content":"meta text"}}'
} > "$TR"

go() { # $1 = mode
  rm -rf "$STATE" "$T/out"; mkdir -p "$STATE" "$T/out"
  local mp="$FB:$PATH"; [ "$1" = nojq ] && mp="$FB:$NOJQ_BIN"
  OUT=$(printf '{"session_id":"s1","transcript_path":"%s"}' "$TR" | env PATH="$mp" HOME="$HOME_T" CLAUDE_KIT_STATE="$STATE" FAKE_OUT="$T/out" "$BASH_BIN" "$H/stop-gate.sh" 2>/dev/null)
  ARGS=$(cat "$T/out/args" 2>/dev/null); CENV=$(cat "$T/out/env" 2>/dev/null); SIN=$(cat "$T/out/stdin" 2>/dev/null)
}

for mode in $MODES; do
  go $mode
  assert_has "[$mode] child ran and verdict relayed" "$OUT" "fake verifier"
  # child CLI flags
  assert_has "[$mode] flag: -p prompt mode" "$ARGS" "[-p]"
  assert_has "[$mode] flag: --tools with an EMPTY value" "$(printf '%s' "$ARGS" | grep -A1 '^\[--tools\]$')" "[]"
  assert_has "[$mode] flag: --strict-mcp-config" "$ARGS" "[--strict-mcp-config]"
  assert_has "[$mode] flag: --disable-slash-commands" "$ARGS" "[--disable-slash-commands]"
  assert_has "[$mode] flag: --settings = child settings file" "$(printf '%s' "$ARGS" | grep -A1 '^\[--settings\]$')" "stop-gate-child-settings.json]"
  assert_has "[$mode] flag: --model from the transcript" "$(printf '%s' "$ARGS" | grep -A1 '^\[--model\]$')" "[claude-opus-4-5]"
  # child environment
  for kv in CLAUDE_STOP_GATE_CHILD=1 CLAUDE_CODE_DISABLE_CLAUDE_MDS=1 CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 ENABLE_CLAUDEAI_MCP_SERVERS=false CLAUDE_CODE_DISABLE_ARTIFACT=1; do
    assert_has "[$mode] env: $kv" "$(printf '%s\n' "$CENV" | grep "^${kv%%=*}=")" "$kv"
  done
  # child settings
  [ -n "$REAL_JQ" ] && assert_eq "[$mode] child settings disable all hooks" "true" "$("$REAL_JQ" -r .disableAllHooks "$H/stop-gate-child-settings.json")"
  # stdin
  assert_has "[$mode] stdin: user message kept" "$SIN" "USERTEXT"
  assert_has "[$mode] stdin: tool_use kept" "$SIN" '"/a.ts"'
  if [ "$mode" = jq ]; then
    assert_not_has "[jq] stdin: request payload dropped" "$SIN" "HUGE-SYSTEM-PROMPT"
    assert_not_has "[jq] stdin: thinking signature dropped" "$SIN" "SIGNATURE-BLOB"
    assert_not_has "[jq] stdin: non-conversation entries dropped" "$SIN" "QUEUE-NOISE"
    assert_not_has "[jq] stdin: invalid JSON line dropped" "$SIN" "not json at all"
    assert_has "[jq] stdin: tool_result kept" "$SIN" "RESULT-OK"
    assert_has "[jq] stdin: isMeta flag preserved" "$SIN" '"isMeta":true'
    assert_has "[jq] stdin: system subtype preserved" "$SIN" '"subtype":"info"'
    longest=$(printf '%s\n' "$SIN" | awk '{ if (length($0) > m) m = length($0) } END { print m }')
    [ "$longest" -lt 2400 ] && pass "[jq] stdin: long system/attachment text cut to ~2000 ($longest)" || fail "[jq] stdin: long text cut" "longest line $longest"
    printf '%s\n' "$SIN" | while IFS= read -r l; do printf '%s' "$l" | "$REAL_JQ" -e . >/dev/null 2>&1 || exit 1; done && pass "[jq] stdin: every line is valid JSON" || fail "[jq] stdin: every line is valid JSON" "bad line"
  else
    assert_has "[nojq] stdin: falls back to the raw turn" "$SIN" "HUGE-SYSTEM-PROMPT"
  fi
done
finish

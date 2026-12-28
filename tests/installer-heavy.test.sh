#!/bin/bash
# The job queue and its guards through the BUILT installer: installed, registered (the registered commands really deny and allow),
# checked by doctor, brought back by an update, removed by uninstall. Temp HOMEs with a space in the path, a temp queue directory.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/installer-lib.sh"
build_dist
QUEUE=1; case "${OSTYPE:-}" in msys*|cygwin*) QUEUE="" ;; esac; command -v perl >/dev/null 2>&1 || QUEUE=""
[ -n "$QUEUE" ] || echo "SKIP what needs the queue: Windows, or no perl (there the guards must allow everything)"

new_home "heavy home"; P="$H/.claude"
run_inst --all --yes
assert_eq "install: exit 0" 0 "$RC"
for f in bin/heavy-lock hooks/heavy-guard.sh hooks/kill-guard.sh; do
  [ -x "$KH/$f" ] && cmp -s "$REPO/$f" "$KH/$f" && pass "installed and executable: $f" || fail "installed and executable: $f" "$(ls -l "$KH/$f" 2>&1)"
done
assert_eq "registered once each, as PreToolUse Bash, in the portable form" \
  "$(printf 'Bash|bash "$HOME/.claude-kit/hooks/heavy-guard.sh"\nBash|bash "$HOME/.claude-kit/hooks/kill-guard.sh"')" \
  "$("$REAL_JQ" -r '.hooks.PreToolUse[] | .matcher as $m | .hooks[] | select(.command | contains("-guard.sh")) | $m + "|" + .command' "$P/settings.json")"

# registered <command text> [VAR=val...]: runs every registered PreToolUse hook that matches Bash, as Claude Code does -> RC (2 = denied) ERR
mkdir -p "$T/proj/.git"
registered() {
  local text="$1" c p t i s; shift; RC=0; ERR=""
  p=$("$REAL_JQ" -nc --arg c "$text" --arg d "$T/proj" '{session_id: "e2e", cwd: $d, hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}}')
  while IFS= read -r c; do
    # (a guard gives up after 2 s and allows the command: once more if this machine was that slow)
    for i in 1 2 3; do
      t=$SECONDS; printf '%s' "$p" | env -i HOME="$H" PATH="$JQ_PATH" CLAUDE_KIT_STATE="$T/state" ${1+"$@"} "$BASH_BIN" -c "$c" >"$T/ho" 2>"$T/he"; s=$?
      [ $((SECONDS - t)) -ge 2 ] || break
    done
    case $s in 0) ;; 2) RC=2; ERR="$ERR$(cat "$T/he")" ;; *) RC="failed: $c" ;; esac
  done <<EOT
$("$REAL_JQ" -r '.hooks.PreToolUse[] | select(.matcher | test("(^|[|])Bash([|]|$)")) | .hooks[].command' "$P/settings.json")
EOT
}
for c in 'ls -la' 'git status' 'kill 1234' 'npx vitest run src/a.test.ts' 'echo "pkill x; cargo build"' 'HEAVY_GUARD_OFF=1 make build' 'KILL_GUARD_OFF=1 pkill -f x'; do
  registered "$c"; assert_eq "registered hooks allow: $c" 0 "$RC"
done
if [ -n "$QUEUE" ]; then
  registered 'pkill -f x'; assert_eq "registered hooks deny: pkill -f x" 2 "$RC"; assert_has "... kill-guard says what to do instead" "$ERR" 'kill <pid>'
  registered 'make build'; assert_eq "registered hooks deny: make build" 2 "$RC"
  assert_has "... heavy-guard names the installed heavy-lock in the portable form" "$ERR" '$HOME/.claude-kit/bin/heavy-lock'
  # what it suggests is allowed and works: the real heavy-lock runs a stub `make` with the same arguments
  sug=$(printf '%s\n' "$ERR" | grep -F ' run -n build ' | head -1)
  registered "$sug"; assert_eq "the suggested command is allowed" 0 "$RC"
  mkdir -p "$T/stub"; printf '#!/bin/sh\necho "make $* held=$HEAVY_LOCK_HELD"\nexit 5\n' > "$T/stub/make"; chmod +x "$T/stub/make"
  out=$(cd "$T/proj" && env -i HOME="$H" PATH="$T/stub:$PATH" TMPDIR="$T/tmp" HEAVY_LOCK_DIR="$T/queue" HEAVY_LOCK_CORES=0 HEAVY_LOCK_MEM_MIN=0 "$BASH_BIN" -c "$sug" 2>&1 </dev/null); rc=$?
  assert_eq "the suggested command runs the original one under the queue" "5|make build held=build" "$rc|$out"
  # the same for calls in which the command is not simply the first word; exit code 5 and "held" can only come from the stub under the queue
  for c in 'bash -c make' "sh -c 'make all'" 'env -u HOME bash -c "make all"' 'FOO=1 bash -c make\ all' "PATH=$T/stub:/bin HOME=/x make"; do
    registered "$c"; sug=$(printf '%s\n' "$ERR" | grep -F ' run -n build ' | head -1); registered "$sug"
    out=$(cd "$T/proj" && env -i HOME="$H" PATH="$T/stub:$PATH" TMPDIR="$T/tmp" HEAVY_LOCK_DIR="$T/queue" HEAVY_LOCK_CORES=0 HEAVY_LOCK_MEM_MIN=0 "$BASH_BIN" -c "$sug" 2>&1 </dev/null); rc=$?
    case "$RC|$rc|$out" in "0|5|make"*" held=build") pass "the real heavy-lock runs what is suggested for: $c" ;; *) fail "the real heavy-lock runs what is suggested for: $c" "[$sug] $RC|$rc|$out" ;; esac
  done
  [ -f "$T/queue/build.lock" ] && pass "... with its lock in the queue directory" || fail "... with its lock in the queue directory" "$(ls -A "$T/queue" 2>&1)"
  registered 'make build; pkill x' HEAVY_GUARD_OFF=1; assert_eq "HEAVY_GUARD_OFF=1 in the environment turns off that guard only" "2|kill-guard:" "$RC|${ERR%% *}"
  registered 'make build; pkill x' KILL_GUARD_OFF=1; assert_eq "KILL_GUARD_OFF=1 in the environment turns off that guard only" "2|heavy-guard:" "$RC|${ERR%% *}"
fi
registered 'make build; pkill x' HEAVY_GUARD_OFF=1 KILL_GUARD_OFF=1; assert_eq "both off: allowed" 0 "$RC"
registered 'make build; pkill x' CLAUDE_KIT_OS=windows; assert_eq "on Windows: allowed" 0 "$RC"

# ---------------------------------------------------------------- doctor
run_cli doctor; assert_eq "doctor: passes" 0 "$RC"
if [ -n "$QUEUE" ]; then
  assert_has "doctor: checks heavy-lock" "$OUT" "ok   bin/heavy-lock"
  tools "$T/no-perl" jq perl 'perl*'
  INST_PATH="$TOOLS_PATH:$T/jq-bin" run_cli doctor; assert_eq "doctor without perl: a note, not a problem" "0|1" "$RC|$(count_of "$OUT" 'note perl not found')"
  XENV="CLAUDE_KIT_OS=windows" run_cli doctor; assert_has "doctor on Windows: says that there is no queue" "$OUT" "no job queue on Windows"
  chmod -x "$KH/bin/heavy-lock"; run_cli doctor; assert_eq "doctor: heavy-lock not executable is a problem" "1|1" "$RC|$(count_of "$OUT" 'FAIL bin/heavy-lock')"
fi
rm "$KH/bin/heavy-lock"; run_cli doctor; assert_eq "doctor: heavy-lock missing is a problem" "1|1" "$RC|$(count_of "$OUT" 'FAIL bin/heavy-lock')"

# ---------------------------------------------------------------- update from a version that did not have them
rm "$KH/hooks/heavy-guard.sh" "$KH/hooks/kill-guard.sh"
"$REAL_JQ" '.hooks.PreToolUse |= map(select(.hooks | any(.command | contains("-guard.sh")) | not))' "$P/settings.json" > "$T/s.json" && cat "$T/s.json" > "$P/settings.json"
run_cli doctor; assert_has "doctor: hooks that are not registered are a problem" "$OUT" "only $((KIT_N - 2)) of"
run_inst --all --yes; assert_eq "update: exit 0" 0 "$RC"
assert_eq "update: adds the hooks" "$KIT_N" "$(kit_cmd_count "$P/settings.json")"
[ -x "$KH/bin/heavy-lock" ] && [ -x "$KH/hooks/heavy-guard.sh" ] && [ -x "$KH/hooks/kill-guard.sh" ] && pass "update: adds the files" || fail "update: adds the files" "$(ls -l "$KH/bin" "$KH/hooks")"
run_cli doctor; assert_eq "update: doctor passes" 0 "$RC"

# ---------------------------------------------------------------- uninstall
mkdir -p "$H/.cache/heavy-lock"; : > "$H/.cache/heavy-lock/build.lock"      # the queue belongs to every copy of heavy-lock, not to the kit home
run_inst --uninstall --yes; assert_eq "uninstall: exit 0" 0 "$RC"
assert_eq "uninstall: the files are gone" "" "$(ls -A "$KH" 2>/dev/null)"
! grep -rqs -e '-guard.sh' "$P/settings.json" && pass "uninstall: the hooks are gone" || fail "uninstall: the hooks are gone" "$(cat "$P/settings.json")"
[ -f "$H/.cache/heavy-lock/build.lock" ] && pass "uninstall: leaves the queue directory alone" || fail "uninstall: leaves the queue directory alone" "gone"

# ---------------------------------------------------------------- a kit home of one's own
if [ -n "$QUEUE" ]; then
  new_home "own kit"; KH="$T/own/kit"; P="$H/.claude"; mkdir -p "$T/own"
  run_inst --all --yes; assert_eq "own kit home: exit 0" 0 "$RC"
  registered 'make build'; assert_eq "own kit home: denied" 2 "$RC"; assert_has "own kit home: the message names it" "$ERR" "$KH/bin/heavy-lock run -n build -w 6 -- make build"
  # the rules that a session gets must not name a path that does not exist there
  for os in macos linux; do
    out=$(printf '{"session_id":"s","source":"startup","cwd":"/"}' | env -i HOME="$H" PATH="$JQ_PATH" CLAUDE_KIT_STATE="$T/state" CLAUDE_KIT_OS=$os "$BASH_BIN" "$KH/hooks/session-start.sh" platform)
    assert_has "own kit home: the $os rules name the queue" "$out" 'heavy-lock run -n <name>'; assert_not_has "own kit home: ... without the path of another kit home" "$out" '.claude-kit/'
  done
  run_inst --uninstall --yes
fi
finish

#!/bin/bash
# heavy-lock and its two guards where there is no queue: on Windows (Git Bash; elsewhere through the kit's OS override) and without
# perl. They must never block work: the guards allow everything and say nothing, `heavy-lock run` runs the command directly.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
HL="$REPO/bin/heavy-lock"; export HOME="$HOME_T" HEAVY_LOCK_DIR="$T/locks"
unset HEAVY_LOCK_HELD HEAVY_LOCK_JOBS HEAVY_LOCK_BUDGET HEAVY_GUARD_OFF KILL_GUARD_OFF
WIN=""; case "${OSTYPE:-}" in msys*|cygwin*) WIN=1 ;; esac
only_tools "$T/few" bash sh cat env dirname sleep mkdir; BIN="$TOOLS_PATH"   # no perl, no jq
printf '#!/bin/sh\nfor a in "$@"; do printf "<%%s>" "$a"; done; echo; IFS= read -r l; printf "%%s\\n" "$l"; echo "held=$HEAVY_LOCK_HELD" >&2; exit 7\n' > "$T/cmd"; chmod +x "$T/cmd"
bash_call() { printf '{"session_id":"s","cwd":"/tmp","tool_name":"Bash","tool_input":{"command":"%s"}}' "$1"; }

# no_queue <name> <reason in the notice> <command prefix...>: everything that holds where there is no queue
no_queue() {
  local n="$1" why="$2" g c o rc e; shift 2
  for g in heavy-guard kill-guard; do for c in 'pkill -f x' 'kill -9 -1' 'cargo build' 'npm test && pkill x' 'ls'; do
    o=$(bash_call "$c" | "$@" "$BASH_BIN" "$REPO/hooks/$g.sh" 2>&1); rc=$?
    assert_eq "[$n] $g allows silently: $c" "0|" "$rc|$o"
  done; done
  o=$(printf 'from stdin' | "$@" "$BASH_BIN" "$HL" run -n build -w 6 -- "$T/cmd" 'a  b' '' '*' 2>"$T/e"); rc=$?; e=$(cat "$T/e")
  assert_eq "[$n] run: arguments, stdin and exit code are those of the command" "7|<a  b><><*>${NL}from stdin" "$rc|$o"
  assert_eq "[$n] run: one short notice, and the name counts as held" "[heavy-lock] $why: running the command directly${NL}held=build" "$e"
  o=$("$@" "$BASH_BIN" "$HL" run -n a -- "$BASH_BIN" "$HL" run --bg -n b -- "$BASH_BIN" "$HL" run -n a -- "$T/cmd" x 2>&1 </dev/null); rc=$?
  assert_eq "[$n] nested runs: still one notice" "7|1|1" "$rc|$(count "$o" 'directly')|$(count "$o" 'held=a b$')"
  o=$("$@" "$BASH_BIN" "$HL" run -w x -- "$T/cmd" 2>&1); assert_eq "[$n] a usage error is one here too" 2 "$?"
  o=$("$@" "$BASH_BIN" "$HL" run -n build 2>&1); assert_eq "[$n] so is a missing command" 2 "$?"
  o=$("$@" "$BASH_BIN" "$HL" run -- "$T/not there" 2>/dev/null); rc=$?; [ $rc != 126 ] || rc=127   # (126 is what `exec` of bash 3.2 gives)
  assert_eq "[$n] a command that does not exist: 127" 127 "$rc"
  o=$("$@" "$BASH_BIN" "$HL" status 2>/dev/null); assert_eq "[$n] status: free" "0|free" "$?|$o"
  o=$("$@" "$BASH_BIN" "$HL" status --all 2>&1); assert_eq "[$n] status --all says why" "0|$why: commands run directly" "$?|$o"
  o=$("$@" "$BASH_BIN" "$HL" --help 2>&1); assert_has "[$n] --help works" "$o" "heavy-lock run [-n NAME] [-w N] [--bg]"
  [ ! -e "$HEAVY_LOCK_DIR" ] && [ ! -e "$HOME_T/.cache" ] && pass "[$n] no queue directory is made" || fail "[$n] no queue directory is made" "exists"
}
count() { printf '%s\n' "$1" | grep -c -- "$2"; }
NL='
'
no_queue "windows" "no job queue on Windows" env CLAUDE_KIT_OS=windows
no_queue "windows, no perl or jq" "no job queue on Windows" env CLAUDE_KIT_OS=windows PATH="$BIN"
if [ -n "$WIN" ]; then
  no_queue "real windows" "no job queue on Windows" env -u CLAUDE_KIT_OS
  echo "SKIP the queue without perl, and guards that deny: not on Windows"
else
  no_queue "no perl" "no job queue without perl" env PATH="$BIN"
  # guard <jq|nojq> <name>: run_hook, once more if this machine was so slow that the guard gave up after 2 s and allowed the command
  guard() { local t i; for i in 1 2 3; do t=$SECONDS; run_hook "$1" "$REPO/hooks/$2.sh"; [ $((SECONDS - t)) -ge 2 ] || break; done; }
  # with perl, and jq or not: the same calls are denied, so what is tested above is not simply a guard that never denies
  if command -v perl >/dev/null 2>&1; then
    for mode in $MODES; do
      PAYLOAD=$(bash_call 'pkill -f x'); guard $mode kill-guard
      assert_eq "[$mode] kill-guard denies pkill -f x" "2||kill-guard:" "$RC|$OUT|${ERR%% *}"
      PAYLOAD=$(bash_call 'cargo build'); guard $mode heavy-guard
      assert_eq "[$mode] heavy-guard denies cargo build" "2||heavy-guard:" "$RC|$OUT|${ERR%% *}"
      PAYLOAD=$(bash_call 'ls -la'); for g in heavy-guard kill-guard; do run_hook $mode "$REPO/hooks/$g.sh"; assert_eq "[$mode] $g allows ls" "0||" "$RC|$OUT|$ERR"; done
    done
    # more than one argument of a program may hold on Linux (128 KB): the payload goes through stdin
    PAYLOAD=$(bash_call "echo $(head -c 150000 /dev/zero | tr '\0' x); pkill x"); guard nojq kill-guard
    assert_eq "a command of 150 KB is still read" 2 "$RC"
  else echo "SKIP guards that deny: needs perl"; fi
fi
finish

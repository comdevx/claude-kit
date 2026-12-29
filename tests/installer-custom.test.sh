#!/bin/bash
# Recorded customisations (claude-kit custom): what the user removed or replaced on purpose and recorded is no
# problem for doctor and is kept by an update; everything that is not recorded still fails and comes back.
# Temp HOMEs with a space in the path. The cases run side by side, each with a directory of its own as $T.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/installer-lib.sh"
build_dist 1.0.0-test

NEXT="$T/next"   # the next release, with a hook and a skill that this one does not have
mkdir -p "$NEXT/skills/brand-new"
for d in installer hooks rules bin commands agents skills; do cp -R "$REPO/$d" "$NEXT/"; done
echo 2.0.0-test > "$NEXT/VERSION"; echo new > "$NEXT/skills/brand-new/SKILL.md"; echo changed >> "$NEXT/skills/recheck/SKILL.md"; cp "$REPO/hooks/task-status.sh" "$NEXT/hooks/brand-new.sh"
"$REAL_JQ" '.Stop[0].hooks += [{type: "command", command: "bash \"__KIT_HOME__/hooks/brand-new.sh\"", timeout: 5}]' "$REPO/hooks/settings.fragment.json" > "$NEXT/hooks/settings.fragment.json"
next() { XENV="CLAUDE_KIT_PAYLOAD_DIR=$NEXT ${X:-}" run_in "$BASH_BIN" "$NEXT/installer/setup-core.sh" "$@"; }

check() { local n="$1"; shift; if "$@"; then pass "$n"; else fail "$n" "$* -- $(printf '%s' "$OUT" | tail -n 4)"; fi; }
not() { ! "$@"; }
custom() { XENV="${X:-}" run_cli custom "$@"; }
doctor() { XENV="${X:-}" run_cli doctor; }
healthy() { doctor; assert_eq "$1: doctor has 0 problems" "0|0" "$RC|$(count_of "$OUT" FAIL)"; }
problems() { doctor; assert_eq "$1: doctor has $2 problem(s)" "1|$2" "$RC|$(count_of "$OUT" '  FAIL ')"; }
records() { "$REAL_JQ" -r '(.customs // []) | length' "$KH/state/install.json"; }
unhook() { # settings file, text of the command...: removes those hooks
  local f="$1" h; shift
  for h in "$@"; do "$REAL_JQ" --arg h "$h" '.hooks |= map_values(map(.hooks |= map(select(.command | contains($h) | not))) | map(select(.hooks | length > 0)))' "$f" > "$T/s.json" && cat "$T/s.json" > "$f"; done
}
rehook() { "$REAL_JQ" --arg a "$2" --arg b "$3" '(.. | objects | select(.command? == $a) | .command) = $b' "$1" > "$T/s.json" && cat "$T/s.json" > "$1"; }
has_hook() { grep -qF "hooks/$2" "$1"; }
unblock() { printf '# mine\n@~/.claude/rules/core.md\n' > "$1"; }
two() { # two independent profiles A and B
  new_home "$1"; A="$H/.claude"; B="$H/.claude-b x"; mkdir -p "$A" "$B"; args=(--profile "$A" --profile "$B" --yes)
  echo '{"theme":"a"}' > "$A/settings.json"; echo '{"theme":"b"}' > "$B/settings.json"; echo mine > "$A/CLAUDE.md"
  before=$(tree "$H"); XENV="${X:-}" run_inst "${args[@]}"; assert_eq "$1: install exit 0" 0 "$RC"
}
case "${OSTYPE:-}" in msys*|cygwin*) POSIX=0 ;; *) POSIX=1 ;; esac
mk_killer() { # the commands in $T/ck end the installer (SIG, default KILL) right after the command that matches $T/ck/at
  mkdir -p "$T/ck"
  for c in mv cp mkdir rm; do
    printf '#!/bin/bash\n/bin/%s "$@"; rc=$?\ncase "%s $*" in $(/bin/cat "%s/at")) [ -f "%s/hit" ] || { : > "%s/hit"; kill -$(/bin/cat "%s/sig") "$(/bin/cat "%s/pid")"; } ;; esac\nexit $rc\n' "$c" "$c" "$T/ck" "$T/ck" "$T/ck" "$T/ck" "$T/ck" > "$T/ck/$c"; chmod +x "$T/ck/$c"
  done
  echo KILL > "$T/ck/sig"
}
kill_at() { # command pattern: the next release's installer with args, ended there
  printf '%s\n' "$1" > "$T/ck/at"; echo "${SIG:-KILL}" > "$T/ck/sig"; rm -f "$T/ck/hit"
  XENV="CLAUDE_KIT_PAYLOAD_DIR=$NEXT" INST_PATH="$T/ck:$JQ_PATH" run_in "$BASH_BIN" -c 'echo $$ > "$1"; shift; exec "$BASH" "$@"' _ "$T/ck/pid" "$NEXT/installer/setup-core.sh" "${args[@]}" 2>/dev/null
}
alone() { T="$1"; mkdir -p "$T/tmp"; }

# ---------------------------------------------------------------- three profiles that share one CLAUDE.md and settings.json
three() {
  new_home "three home"; A="$H/.claude"; args=(--profile "$A" --profile "$H/.claude-b x" --profile "$H/.claude-c" --mode shared --share config+history --yes)
  mkdir -p "$A/skills" "$A/commands" "$A/agents" "$H/.claude-b x" "$H/.claude-c"; echo '{"theme":"a"}' > "$A/settings.json"; echo '# mine' > "$A/CLAUDE.md"
  links="CLAUDE.md settings.json skills agents"; [ "$POSIX" = 1 ] || links=""
  for p in "$H/.claude-b x" "$H/.claude-c"; do for i in $links; do ln -s "../.claude/$i" "$p/$i"; done; done
  run_inst "${args[@]}"; assert_eq "three: install exit 0" 0 "$RC"; healthy "three, as installed"
  if [ -n "$links" ]; then
    unhook "$A/settings.json" 'session-start.sh" discipline' lessons-index.sh
    rehook "$A/settings.json" 'bash "$HOME/.claude-kit/hooks/task-status.sh"' 'bash "$HOME/.claude/hooks/task-status-capped.sh"'
    unblock "$A/CLAUDE.md"; s0=$(cksum < "$A/settings.json"); c0=$(cksum < "$A/CLAUDE.md")
    problems "three, not recorded" 2
    assert_has "three: doctor names the hooks" "$OUT" "hooks/session-start:discipline"
    assert_has "three: doctor says how many are left" "$OUT" "only $((KIT_N - 3)) of $KIT_N"
    assert_has "three: doctor says how to record them" "$OUT" "claude-kit custom add"
    custom add hooks/session-start:discipline hooks/lessons-index; assert_eq "three: add two hooks" "0|2" "$RC|$(records)"
    problems "three, two of four recorded" 2
    assert_not_has "three: a recorded hook is not in the problem" "$(printf '%s\n' "$OUT" | grep FAIL)" "lessons-index"
    assert_has "three: the other one still is" "$(printf '%s\n' "$OUT" | grep FAIL)" "hooks/task-status"
    custom add hooks/task-status CLAUDE.md; assert_eq "three: add the others: one record each" "0|4" "$RC|$(records)"
    healthy "three, recorded"
    assert_eq "three: each is reported once, as intentional" 4 "$(count_of "$OUT" 'on purpose')"
    custom; assert_eq "three: custom lists them" "0|4" "$RC|$(count_of "$OUT" 'on purpose')"
    assert_eq "three: doctor and custom list change nothing" "$s0|$c0" "$(cksum < "$A/settings.json")|$(cksum < "$A/CLAUDE.md")"
    cmds() { "$REAL_JQ" -c '[.. | objects | .command? | strings] | sort' "$A/settings.json"; }
    h0=$(cmds); run_inst "${args[@]}"; assert_eq "three: re-install exit 0, the same hooks, CLAUDE.md unchanged" "0|$h0|$c0" "$RC|$(cmds)|$(cksum < "$A/CLAUDE.md")"
    s0=$(cksum < "$A/settings.json"); run_inst "${args[@]}"; assert_eq "three: once more, settings.json unchanged" "0|$s0" "$RC|$(cksum < "$A/settings.json")"
    healthy "three, re-installed"
    next "${args[@]}"; assert_eq "three: update exit 0" 0 "$RC"
    assert_eq "three: update leaves CLAUDE.md alone" "$c0" "$(cksum < "$A/CLAUDE.md")"
    check "three: update does not add a recorded hook" not has_hook "$A/settings.json" lessons-index.sh
    check "three: update keeps the wrapper" has_hook "$A/settings.json" task-status-capped.sh
    check "three: update does not add the wrapped hook next to it" not grep -qF '.claude-kit/hooks/task-status.sh' "$A/settings.json"
    check "three: update adds the hook that is new in the release" has_hook "$A/settings.json" brand-new.sh
    check "three: update adds the skill that is new in the release" test -e "$A/skills/brand-new/SKILL.md"
    healthy "three, updated"; assert_eq "three: records survive the update" 4 "$(records)"
    custom undo hooks/lessons-index CLAUDE.md; assert_eq "three: undo two" "0|2" "$RC|$(records)"
    problems "three, two undone" 2
    next "${args[@]}"; check "three: undo and update bring the hook back" has_hook "$A/settings.json" lessons-index.sh
    assert_has "three: undo and update bring the block back" "$(cat "$A/CLAUDE.md")" "claude-kit:begin"
    check "three: the one still recorded stays out" not grep -qF 'session-start.sh\" discipline' "$A/settings.json"
    healthy "three, two undone and updated"
  else echo "SKIP three profiles linked by the user (needs symlinks)"; fi
}

# ---------------------------------------------------------------- two profiles, each with files of its own
independent() {
  two "two home"
  unhook "$A/settings.json" lessons-index.sh; unhook "$B/settings.json" lessons-index.sh stop-gate.sh
  problems "two, not recorded" 2
  custom add --profile "$A" hooks/lessons-index; assert_eq "two: --profile records for that profile" "0|1" "$RC|$(records)"
  problems "two, one profile recorded" 1
  custom add hooks/lessons-index; assert_eq "two: without --profile for every profile that lacks it" "0|2" "$RC|$(records)"
  custom add hooks/lessons-index; assert_eq "two: twice is no error and no second record" "0|2" "$RC|$(records)"; assert_has "two: and says so" "$OUT" "already recorded"
  custom add hooks/stop-gate; assert_eq "two: only where it is missing" "0|3" "$RC|$(records)"
  healthy "two, recorded"
  next "${args[@]}"; check "two: update keeps stop-gate in the profile that has it" has_hook "$A/settings.json" stop-gate.sh
  check "two: and out of the one that has not" not has_hook "$B/settings.json" stop-gate.sh; healthy "two, updated"
  custom undo --profile "$B" hooks/lessons-index; assert_eq "two: undo --profile" "0|2" "$RC|$(records)"; problems "two, one undone" 1
}

# a hook that still calls the kit's script, but not the way the kit does
changed_hook() {
  two "changed home"
  plain='bash "$HOME/.claude-kit/hooks/task-status.sh"'; mine="$plain | head -c 3000"
  rehook "$A/settings.json" "$plain" "$mine"; problems "changed hook, not recorded" 1; assert_has "changed hook: doctor names it" "$OUT" "hooks/task-status"
  custom add hooks/task-status; healthy "changed hook, recorded"
  next "${args[@]}"; assert_eq "changed hook: update keeps it, once" "1|0" "$("$REAL_JQ" --arg c "$mine" '[.. | objects | select(.command? == $c)] | length' "$A/settings.json")|$("$REAL_JQ" --arg c "$plain" '[.. | objects | select(.command? == $c)] | length' "$A/settings.json")"
  s0=$(cksum < "$A/settings.json"); next "${args[@]}"; assert_eq "changed hook: the next update changes nothing" "$s0" "$(cksum < "$A/settings.json")"; healthy "changed hook, updated"
  custom undo hooks/task-status; next "${args[@]}"; assert_eq "changed hook: undo and update restore the kit's" 0 "$(grep -c 'head -c 3000' "$A/settings.json")"; healthy "changed hook, undone"
  rehook "$A/settings.json" 'bash "$HOME/.claude-kit/hooks/session-start.sh" code' 'bash "$HOME/.claude-kit/hooks/session-start.sh" code | cat'
  custom add hooks/session-start:code; next "${args[@]}"
  assert_eq "changed hook with an argument: only that one is kept back" 3 "$(grep -c 'session-start.sh' "$A/settings.json")"; healthy "changed hook with an argument"
}

# ---------------------------------------------------------------- skills, commands, agents: links and copies
items() {
  X="${1:-}"; m="items${X:+, copies}"; two "$m home"
    rm -rf "$A/skills/recheck" "$A/commands/test-audit.md" "$A/agents/verifier.md"; mkdir "$A/skills/recheck"; echo own > "$A/skills/recheck/SKILL.md"
    doctor; assert_eq "$m: not recorded, doctor fails" 1 "$RC"; assert_has "$m: doctor names the agent" "$OUT" "agents/verifier.md"
    custom add skills/recheck commands/test-audit agents/verifier.md; assert_eq "$m: recorded" "0|3" "$RC|$(records)"; healthy "$m, recorded"
    rm -rf "$A/commands/fable-rules.md"; problems "$m, one more missing" 1
    next "${args[@]}"; assert_eq "$m: update leaves the user's own skill" "own" "$(cat "$A/skills/recheck/SKILL.md")"
    check "$m: update does not bring back the command and the agent" not test -e "$A/commands/test-audit.md" -o -e "$A/agents/verifier.md"
    check "$m: update brings back what was not recorded" test -e "$A/commands/fable-rules.md"; healthy "$m, updated"
    check "$m: the other profile has all of them" test -e "$B/skills/recheck/SKILL.md" -a -e "$B/agents/verifier.md"
    custom undo agents/verifier; next "${args[@]}"; check "$m: undo and update bring the agent back" test -e "$A/agents/verifier.md"; healthy "$m, undone"
    XENV="${X:-}" run_cli uninstall --yes; assert_eq "$m: uninstall exit 0" 0 "$RC"
    assert_eq "$m: uninstall leaves the user's own skill in place" "own" "$(cat "$A/skills/recheck/SKILL.md" 2>&1)"
    rm -r "$A/skills/recheck"; rmdir "$A/skills" 2>/dev/null
    assert_tree_same "$m: uninstall leaves nothing else, records included" "$before" "$(tree "$H" skip)"
}

# a link that leads elsewhere, a link that is broken
relinked() {
  if [ "$POSIX" = 0 ]; then echo "SKIP links that lead elsewhere (needs symlinks)"; else
    two "link home"; mkdir "$H/own"; ln -sfn "$H/own" "$A/skills/recheck"; problems "a kit link that now leads elsewhere" 1
    custom add skills/recheck; healthy "a kit link that now leads elsewhere, recorded"
    next "${args[@]}"; assert_eq "a kit link that now leads elsewhere: kept" "$H/own" "$(readlink "$A/skills/recheck")"
    mv "$KH/skills/fable-loop" "$T/gone"; doctor; assert_has "a broken kit link is still a problem" "$OUT" "is a broken link"
    custom add skills/fable-loop; assert_eq "a broken kit link cannot be recorded" "2|1" "$RC|$(records)"
  fi
}

# ---------------------------------------------------------------- a record whose item is there again
stale() {
  two "stale home"
  unhook "$A/settings.json" lessons-index.sh; l="$A/agents/verifier.md"; cp -RP "$l" "$T/keep.md"; rm "$l"; c0=$(cat "$A/CLAUDE.md"); unblock "$A/CLAUDE.md"
  custom add --all; assert_eq "stale: three records" 3 "$(records)"
  cp -RP "$T/keep.md" "$l"; printf '%s\n' "$c0" > "$A/CLAUDE.md"; cp "$B/settings.json" "$A/settings.json"
  healthy "stale"; assert_eq "stale: doctor says so for each" 3 "$(count_of "$OUT" 'stale')"
  next "${args[@]}"; assert_eq "stale: an update keeps what is there" "$((KIT_N + 1))|0" "$(kit_cmd_count "$A/settings.json")|$( [ -e "$l" ]; echo $?)"
  healthy "stale, updated"
}

# ---------------------------------------------------------------- --all, and what it cannot record
all() {
  two "all home"
  custom add --all; assert_eq "all: nothing to record" "0|0" "$RC|$(records)"
  unhook "$A/settings.json" lessons-index.sh stop-gate.sh; unblock "$B/CLAUDE.md"; rm -f "$B/commands/fable-rules.md"; chmod -x "$KH/bin/heavy-lock"; rm "$KH/hooks/kill-guard.sh"
  t0=$(tree "$H"); custom add --all --dry-run; assert_tree_same "all: --dry-run changes nothing" "$t0" "$(tree "$H")"; assert_eq "all: --dry-run prints each" "0|4" "$RC|$(count_of "$OUT" 'would record')"
  custom add --all; assert_eq "all: each is recorded and printed" "0|4|4" "$RC|$(records)|$(count_of "$OUT" '^  record ')"
  assert_has "all: says that something else is wrong" "$OUT" "claude-kit doctor"
  doctor; assert_eq "all: a kit file that is gone stays a problem" "1|0" "$RC|$(count_of "$OUT" 'FAIL only\|FAIL CLAUDE.md\|FAIL .*fable-rules')"
  assert_has "all: hook path" "$OUT" "hook path does not resolve"
}

# ---------------------------------------------------------------- names
names() {
  two "names home"; unhook "$A/settings.json" lessons-index.sh; rm "$A/agents/verifier.md"; t0=$(tree "$H")
  for n in nonsense hooks/nonsense skills/nonsense skills/../hooks skills/ hooks/ agents/verifier.md/x settings.json skills $'hooks/lessons-index\nhooks/stop-gate' 'hooks/.*' skills/MANIFEST.md hooks/lib; do
    custom add hooks/lessons-index "$n"; assert_eq "names: [$(printf '%s' "$n" | tr '\n' ' ')] is refused" 2 "$RC"
  done
  assert_has "names: the reason" "$OUT" "is not a kit item"
  custom add hooks/session-start; assert_eq "names: a script with several hooks is refused" 2 "$RC"; assert_has "names: and they are listed" "$OUT" "hooks/session-start:platform"
  custom add hooks/stop-gate; assert_eq "names: a hook that is in place is refused" 2 "$RC"; assert_has "names: in place, and why" "$OUT" "as the kit installed it"
  custom add; assert_eq "names: add without a name" 2 "$RC"
  custom undo; assert_eq "names: undo without a name" 2 "$RC"
  custom undo hooks/lessons-index; assert_eq "names: undo without a record" 2 "$RC"
  custom frobnicate; assert_eq "names: unknown subcommand" 2 "$RC"
  custom add --profile "$H/nowhere" hooks/lessons-index; assert_eq "names: a profile that is not installed" 2 "$RC"
  assert_tree_same "names: nothing was recorded or changed" "$t0" "$(tree "$H")"
  custom add hooks/lessons-index.sh agents/verifier; assert_eq "names: with and without the extension" "0|2" "$RC|$(records)"
  t0=$(tree "$H"); custom undo --dry-run hooks/lessons-index; assert_tree_same "undo --dry-run changes nothing" "$t0" "$(tree "$H")"
  custom --help; assert_eq "custom --help" 0 "$RC"; assert_has "custom --help: the syntax" "$OUT" "custom add"
  run_cli status; assert_has "status counts the records" "$OUT" "customisations: 2"
  echo '{broken' > "$KH/state/install.json"; custom add hooks/lessons-index; assert_eq "a manifest that is not JSON is not touched" "1|{broken" "$RC|$(cat "$KH/state/install.json")"
  new_home "none home"; run_inst --custom add CLAUDE.md; assert_eq "not installed: refused" 1 "$RC"; assert_empty "not installed: nothing made" "$(ls -A "$H")"
}

# ---------------------------------------------------------------- CLAUDE.md: CRLF, changed inside the markers, broken markers, gone
claude_md() {
  two "crlf home"
  printf '# mine\r\n@~/.claude/rules/core.md\r\n' > "$A/CLAUDE.md"; c0=$(cksum < "$A/CLAUDE.md")
  sed 's/$/\r/' "$A/settings.json" > "$T/crlf.json"; cat "$T/crlf.json" > "$A/settings.json"; unhook "$A/settings.json" lessons-index.sh; sed 's/$/\r/' "$A/settings.json" > "$T/crlf.json"; cat "$T/crlf.json" > "$A/settings.json"
  problems "crlf" 2; custom add --all; assert_eq "crlf: recorded" 2 "$(records)"; healthy "crlf, recorded"
  next "${args[@]}"; assert_eq "crlf: update leaves CLAUDE.md byte-identical" "$c0" "$(cksum < "$A/CLAUDE.md")"; check "crlf: and the hook out" not has_hook "$A/settings.json" lessons-index.sh; healthy "crlf, updated"
  printf 'x\r\n<!-- claude-kit:begin -->\r\n@~/my-core.md\r\n<!-- claude-kit:end -->\r\n' > "$A/CLAUDE.md"; c0=$(cksum < "$A/CLAUDE.md")
  healthy "changed inside the markers, recorded"; next "${args[@]}"; assert_eq "changed inside the markers: kept" "$c0" "$(cksum < "$A/CLAUDE.md")"
  custom undo CLAUDE.md; problems "changed inside the markers, undone" 1; custom add CLAUDE.md; assert_eq "changed inside the markers: recorded again" 0 "$RC"
  printf '<!-- claude-kit:begin -->\n' > "$A/CLAUDE.md"; problems "broken markers, recorded" 1
  custom undo CLAUDE.md; custom add CLAUDE.md; assert_eq "broken markers cannot be recorded" "1|1" "$RC|$(records)"
  rm "$A/CLAUDE.md"; custom add CLAUDE.md; next "${args[@]}"; check "a CLAUDE.md that was removed on purpose is not made again" not test -e "$A/CLAUDE.md"; healthy "removed CLAUDE.md"
  rm "$A/settings.json"; doctor; assert_has "no settings.json at all is still a problem" "$OUT" "FAIL settings.json missing"
  custom add hooks/stop-gate; assert_eq "no settings.json: hooks cannot be recorded" 1 "$RC"
}

# ---------------------------------------------------------------- shared mode without symlinks: an import file and a second settings.json
import_file() {
  X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"; two "import home"; args+=(--mode shared --primary "$A"); XENV="$X" run_inst "${args[@]}"; healthy "import file"
  unblock "$A/CLAUDE.md"; custom add CLAUDE.md; assert_eq "import file: only the primary's block is recorded" "0|1" "$RC|$(records)"
  unhook "$A/settings.json" lessons-index.sh; custom add hooks/lessons-index; healthy "import file, recorded"
  next "${args[@]}"; healthy "import file, updated"; check "import file: the hook is out of one and in the other" not has_hook "$A/settings.json" lessons-index.sh
  check "import file: in the other" has_hook "$B/settings.json" lessons-index.sh; X=""
}

# ---------------------------------------------------------------- installs without records; recording before the update
old_manifest() {
  two "old home"
  "$REAL_JQ" 'del(.customs)' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"
  healthy "old manifest"; custom; assert_eq "old manifest: custom list" 0 "$RC"
  unhook "$A/settings.json" lessons-index.sh; cp "$KH/state/install.json" "$T/m.json"
  next --custom add hooks/lessons-index; assert_eq "old manifest: the new installer records before the update" "0|1" "$RC|$(records)"
  next "${args[@]}"; check "old manifest: and its update keeps it" not has_hook "$A/settings.json" lessons-index.sh; check "old manifest: and adds the new hook" has_hook "$A/settings.json" brand-new.sh; healthy "old manifest, updated"
  # a later release drops the item: the record is stale, and can be undone
  rm -rf "$A/skills/brand-new"; custom add skills/brand-new; assert_eq "dropped item: recorded" "0|2" "$RC|$(records)"
  run_inst "${args[@]}"; healthy "dropped item"; assert_has "dropped item: doctor says that it is stale" "$(printf '%s\n' "$OUT" | grep brand-new)" "stale"
  custom undo skills/brand-new; assert_eq "dropped item: undo" "0|1" "$RC|$(records)"
  # dry run of an update, and the uninstall
  t0=$(tree "$H"); next "${args[@]}" --dry-run; assert_tree_same "update --dry-run changes nothing" "$t0" "$(tree "$H")"; assert_has "update --dry-run says what stays out" "$OUT" "hooks/lessons-index"
  unblock "$A/CLAUDE.md"; custom add CLAUDE.md; run_cli uninstall --yes
  assert_eq "uninstall: exit 0, kit home and records gone, own CLAUDE.md left" "0|gone|# mine" "$RC|$( [ -e "$KH" ] || echo gone)|$(head -n 1 "$A/CLAUDE.md")"
  assert_eq "uninstall: settings as before the kit" '{"theme":"a"}' "$(cat "$A/settings.json")"
}

# a copy that is there again although it is recorded gets the new version like any other
stale_copy() {
  X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"; two "stale copy home"; mv "$A/skills/recheck" "$T/recheck"; custom add skills/recheck; mv "$T/recheck" "$A/skills/recheck"
  healthy "stale copy"; assert_has "stale copy: doctor says so" "$OUT" "stale"
  next "${args[@]}"; assert_eq "stale copy: the update refreshes it" "0|changed" "$RC|$(tail -n 1 "$A/skills/recheck/SKILL.md")"; healthy "stale copy, updated"
}

# a copy that the user replaced, of an item that a later release drops
dropped_copy() {
  X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"; two "dropped home"; next "${args[@]}"
  echo own > "$A/skills/brand-new/SKILL.md"; echo own > "$B/skills/brand-new/SKILL.md"; custom add --profile "$A" skills/brand-new; assert_eq "dropped copy: recorded in one profile" "0|1" "$RC|$(records)"
  XENV="$X" run_inst "${args[@]}"; assert_eq "dropped copy: the recorded one stays in place" "0|own" "$RC|$(cat "$A/skills/brand-new/SKILL.md" 2>&1)"
  check "dropped copy: the other one is moved to the backups" not test -e "$B/skills/brand-new"; healthy "dropped copy"
}

# ---------------------------------------------------------------- what the user wrote between the markers
own_text() {
  local b='<!-- claude-kit:begin -->' e='<!-- claude-kit:end -->' how
  for how in recorded "not recorded"; do
    two "own $how home"        # A had a CLAUDE.md before the kit, in B the kit made it
    printf '%s\nmy rule one\n@~/.claude/rules/core.md\n%s\n' "$b" "$e" > "$B/CLAUDE.md"
    printf 'mine\r\n\r\n%s\r\n@~/.claude-kit/rules/core.md\r\nmy rule two\r\n%s\r\n' "$b" "$e" > "$A/CLAUDE.md"
    problems "own text, $how" 2
    if [ "$how" = recorded ]; then
      custom add CLAUDE.md; assert_eq "own text: both recorded" "0|2" "$RC|$(records)"; healthy "own text, recorded"
      c0=$(cat "$A/CLAUDE.md" "$B/CLAUDE.md" | cksum); next "${args[@]}"; assert_eq "own text: update leaves both alone" "$c0" "$(cat "$A/CLAUDE.md" "$B/CLAUDE.md" | cksum)"
    fi
    run_cli uninstall --yes; assert_eq "own text, $how: uninstall exit 0" 0 "$RC"
    assert_eq "own text, $how: uninstall keeps it in the file that the kit made" "$(printf 'my rule one\n@~/.claude/rules/core.md\n')" "$(cat "$B/CLAUDE.md" 2>&1)"
    assert_eq "own text, $how: and in the user's file, with its line ends" "$(printf 'mine\r\n\r\nmy rule two\r\n' | cksum)" "$(cksum < "$A/CLAUDE.md")"
    assert_eq "own text, $how: uninstall says so for each" 2 "$(count_of "$OUT" 'your own text from between')"
  done
  two "own command home"; rehook "$A/settings.json" 'bash "$HOME/.claude-kit/hooks/task-status.sh"' 'bash "$HOME/.claude-kit/hooks/task-status.sh" | head -c 3000'
  run_cli uninstall --yes; assert_has "own command that runs a kit script: uninstall names it" "$OUT" "head -c 3000"
}

# ---------------------------------------------------------------- --all: only what the kit had installed there
all_installed() {
  local how
  for how in "" " (manifest of 0.2.0)"; do
    two "installed$how home"
    [ -z "$how" ] || { "$REAL_JQ" 'del(.customs, .installed_hooks)' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"; }
    unhook "$A/settings.json" lessons-index.sh
    next --custom add --all; assert_eq "new hook$how: --all records only the removed one" "0|1" "$RC|$(records)"
    assert_has "new hook$how: and says what it left" "$OUT" "not recorded: hooks/brand-new"
    next "${args[@]}"; check "new hook$how: the update installs it" has_hook "$A/settings.json" brand-new.sh; check "new hook$how: and keeps the other out" not has_hook "$A/settings.json" lessons-index.sh
    healthy "new hook$how"
  done
  two "declined home"; next --custom add hooks/brand-new; assert_eq "a new hook can be declined by name" "0|2" "$RC|$(records)"
  next "${args[@]}"; check "a declined hook is not installed" not has_hook "$A/settings.json" brand-new.sh; healthy "declined hook"
  # a CLAUDE.md that the kit never merged into
  two "unmerged home"; "$REAL_JQ" --arg f ".claude-b x/CLAUDE.md" '.originals |= map(select(.path | endswith($f) | not))' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"
  rm "$B/CLAUDE.md"; custom add --all; assert_eq "a block that was never installed is not recorded" "0|0" "$RC|$(records)"; assert_has "a block that was never installed: it says so" "$OUT" "not recorded: CLAUDE.md"
}
stopped() { # --all after a run that did not finish
  local sig
  [ "$POSIX" = 1 ] || { echo "SKIP interruption tests need POSIX signals"; return; }
  mk_killer
  for sig in KILL TERM; do
    two "stopped $sig home"; unhook "$A/settings.json" lessons-index.sh; SIG=$sig kill_at "mv */.claude-kit.new.* */.claude-kit"; check "stopped by $sig: reached" test -f "$T/ck/hit"
    t0=$(tree "$H"); custom add --all; assert_eq "stopped by $sig: --all is refused" 1 "$RC"; assert_has "stopped by $sig: with the command to finish it" "$OUT" "claude-kit update"
    assert_tree_same "stopped by $sig: and nothing is recorded" "$t0" "$(tree "$H")"
    doctor; assert_has "stopped by $sig: doctor says so" "$OUT" "did not finish"
    custom add hooks/lessons-index; assert_eq "stopped by $sig: by name it works" "0|1" "$RC|$(records)"
    next "${args[@]}"; healthy "stopped by $sig, finished"; check "stopped by $sig: the new hook is there" has_hook "$A/settings.json" brand-new.sh
    custom add --all; assert_eq "stopped by $sig, finished: --all works again" "0|1" "$RC|$(records)"
  done
  # a first install that stops after its first file
  new_home "first home"; A="$H/.claude"; B="$H/.claude-b x"; mkdir -p "$A" "$B"; echo '{}' > "$A/settings.json"; echo '{}' > "$B/settings.json"; args=(--profile "$A" --profile "$B" --yes)
  SIG=TERM kill_at "mv -f */CLAUDE.md"; check "stopped first install: reached" test -f "$T/ck/hit"
  custom add --all; assert_eq "stopped first install: --all is refused" 1 "$RC"
  next "${args[@]}"; healthy "stopped first install, finished"; assert_eq "stopped first install, finished: every hook" "$((KIT_N + 1))|$((KIT_N + 1))" "$(kit_cmd_count "$A/settings.json")|$(kit_cmd_count "$B/settings.json")"
  # an uninstall that stops
  two "half home"; printf 'rm -f */skills/recheck\n' > "$T/ck/at"; rm -f "$T/ck/hit"
  INST_PATH="$T/ck:$JQ_PATH" run_in "$BASH_BIN" -c 'echo $$ > "$1"; shift; exec "$BASH" "$@"' _ "$T/ck/pid" "$KH/installer/setup-core.sh" --uninstall --yes 2>/dev/null
  check "stopped uninstall: reached" test -f "$T/ck/hit"; custom add --all; assert_eq "stopped uninstall: --all is refused" 1 "$RC"; assert_has "stopped uninstall: how to finish it" "$OUT" "claude-kit uninstall"
}

# ---------------------------------------------------------------- Shared mode: a secondary's own file in place of the link
shared_own() {
  for X in "" "CLAUDE_KIT_FORCE_NO_SYMLINK=1"; do
    m="shared own${X:+, no symlinks}"; two "$m home"; args+=(--mode shared --primary "$A"); XENV="$X" run_inst "${args[@]}"; healthy "$m"
    rm "$B/CLAUDE.md"; echo own > "$B/CLAUDE.md"; rm -f "$B/skills"; mkdir "$B/skills"
    [ -n "$X" ] || { rm "$B/settings.json"; echo '{"theme":"b"}' > "$B/settings.json"; }
    t0=$(tree "$H"); custom add CLAUDE.md; assert_eq "$m: CLAUDE.md is refused" 2 "$RC"; assert_has "$m: and points to the primary" "$OUT" "primary ~/.claude"
    custom add skills/recheck --profile "$B"; assert_eq "$m: a skill is refused" 2 "$RC"
    [ -n "$X" ] || { custom add hooks/stop-gate; assert_eq "$m: a hook is refused" 2 "$RC"; }
    custom add --all; assert_eq "$m: --all records nothing" "0|0" "$RC|$(records)"; assert_has "$m: --all says why" "$OUT" "in Shared mode"
    assert_tree_same "$m: nothing was recorded" "$t0" "$(tree "$H")"
    doctor; assert_not_has "$m: doctor does not suggest it either" "$OUT" "custom add CLAUDE.md"
    unblock "$A/CLAUDE.md"; custom add CLAUDE.md; assert_eq "$m: on the primary it works" "0|1" "$RC|$(records)"; assert_has "$m: and the secondary's is named" "$OUT" "is not recorded"
    next "${args[@]}"; healthy "$m, updated"
  done; X=""
  # other identity keys: the update leaves this profile independent, so its own file can be recorded
  two "shared identity home"; args+=(--mode shared --primary "$A"); run_inst "${args[@]}"
  rm "$B/settings.json" "$B/CLAUDE.md"; echo '{"model":"x"}' > "$B/settings.json"; run_inst "${args[@]}"; unhook "$B/settings.json" stop-gate.sh
  custom add hooks/stop-gate; assert_eq "shared, own identity: recorded" "0|1" "$RC|$(records)"; next "${args[@]}"; check "shared, own identity: kept" not has_hook "$B/settings.json" stop-gate.sh
}

# ---------------------------------------------------------------- the same directory under two names
two_names() {
  [ "$POSIX" = 1 ] || { echo "SKIP a symlinked HOME (needs symlinks)"; return; }
  new_home "real home"; R="$H"; ln -s "$R" "$T/link home"
  H="$T/link home"; KH="$H/.claude-kit"; mkdir "$H/.claude"; echo '{}' > "$H/.claude/settings.json"; run_inst --all --yes; assert_eq "two names: install through the link" 0 "$RC"
  for H in "$R" "$T/link home"; do
    KH="$H/.claude-kit"; healthy "two names, HOME=${H##*/}"; custom add --all --dry-run; assert_eq "two names, HOME=${H##*/}: nothing to record" "0|0" "$RC|$(count_of "$OUT" 'would record')"
  done
  H="$R"; KH="$R/.claude-kit"; rm "$H/.claude/skills/recheck"; custom add --profile "$T/link home/.claude" skills/recheck; assert_eq "two names: --profile by the other name" "0|1" "$RC|$(records)"
  H="$T/link home"; KH="$H/.claude-kit"; healthy "two names, recorded under the other"; next --profile "$H/.claude" --yes; check "two names: the update keeps it out" not test -e "$H/.claude/skills/recheck"
  # a kit home outside HOME
  new_home "kh home"; mkdir "$H/.claude" "$T/kits"; echo '{}' > "$H/.claude/settings.json"; ln -s "$T/kits" "$T/kits link"; KH="$T/kits link/my kit"; run_inst --all --yes; healthy "kit home through a link"
  KH="$T/kits/my kit"; healthy "kit home by its real path"
  mkdir "$T/lib"; ln -s "$KH/skills/recheck" "$T/lib/recheck"; ln -sfn "$T/lib/recheck" "$H/.claude/skills/recheck"; problems "a link of the user's own that ends in the kit home" 1
}

# ---------------------------------------------------------------- a real copy in place of a link
real_copy() {
  [ "$POSIX" = 1 ] || { echo "SKIP a real copy in place of a link (needs symlinks)"; return; }
  two "copy home"; rm "$A/skills/recheck"; cp -R "$KH/skills/recheck" "$A/skills/recheck"
  healthy "real copy"; custom add skills/recheck; assert_eq "real copy: add refuses it, as doctor has nothing against it" 2 "$RC"
  custom add --all; assert_eq "real copy: --all has nothing to record" "0|0" "$RC|$(records)"
  echo more >> "$A/skills/recheck/SKILL.md"; problems "real copy, edited" 1; custom add --all; assert_eq "real copy, edited: --all records it" "0|1" "$RC|$(records)"; healthy "real copy, edited and recorded"
  custom undo skills/recheck; custom add skills/recheck; assert_eq "real copy, edited: and so does its name" "0|1" "$RC|$(records)"
}

# ---------------------------------------------------------------- doctor without information about the hooks
no_information() {
  two "blind home"; f="$KH/hooks/settings.fragment.json"; cp "$f" "$T/fragment"
  for how in missing broken empty "without hooks"; do
    case "$how" in missing) rm "$f" ;; broken) echo '{x' > "$f" ;; empty) : > "$f" ;; *) echo '{}' > "$f" ;; esac
    doctor; assert_eq "list of hooks $how: doctor fails" 1 "$RC"; assert_not_has "list of hooks $how: and does not call the hooks fine" "$OUT" "kit hooks registered and resolving"
    assert_has "list of hooks $how: and says what is wrong" "$OUT" "list of hooks"
    mv "$KH/hooks/heavy-guard.sh" "$T/hg"; doctor; assert_has "list of hooks $how: a script that is gone is still found" "$OUT" "hook path does not resolve"; mv "$T/hg" "$KH/hooks/heavy-guard.sh"
    s0=$(cksum < "$A/settings.json"); run_cli profiles "${args[@]}"; assert_eq "list of hooks $how: nothing is installed from it" "1|$s0" "$RC|$(cksum < "$A/settings.json")"
    cp "$T/fragment" "$f"
  done
  unhook "$A/settings.json" lessons-index.sh; custom add hooks/lessons-index; rm "$f"; custom; assert_not_has "no list of hooks: a record is not called stale" "$OUT" "stale"; cp "$T/fragment" "$f"
  # an empty settings.json, also with a jq whose -e accepts it (1.6)
  mkdir "$T/jq16"; printf '#!/bin/sh\n"%s" "$@"; rc=$?; [ $rc = 4 ] && exit 0; exit $rc\n' "$JQ_EXE" > "$T/jq16/jq"; chmod +x "$T/jq16/jq"
  for c in '' '\n \n'; do
    printf "$c" > "$B/settings.json"
    for INST_PATH in "$JQ_PATH" "$T/jq16:$JQ_PATH"; do doctor; assert_eq "settings.json empty [$c]: doctor fails" "1|1" "$RC|$(count_of "$OUT" 'FAIL settings.json')"; done
    custom add hooks/stop-gate --profile "$B"; assert_eq "settings.json empty [$c]: nothing can be recorded" 1 "$RC"; unset INST_PATH
  done
}

# ---------------------------------------------------------------- commands of the user's own that run kit scripts
own_commands() {
  local kit='$HOME/.claude-kit/hooks' c
  two "own commands home"; mv "$KH/hooks/heavy-guard.sh" "$T/hg"; unhook "$B/settings.json" heavy-guard.sh; custom add --profile "$B" hooks/heavy-guard; cp "$A/settings.json" "$T/a.json"
  for c in "bash \"$kit/heavy-guard.sh\" 2>/dev/null" "bash \"\$HOME\"/.claude-kit/hooks/heavy-guard.sh || true" "X=1 bash $kit/heavy-guard.sh" "bash -c 'cd /; bash \"$kit/heavy-guard.sh\" | cat'" "bash -c 'cd /; bash $kit/heavy-guard.sh'"; do
    cp "$T/a.json" "$A/settings.json"; rehook "$A/settings.json" "bash \"$kit/heavy-guard.sh\"" "$c"; custom add hooks/heavy-guard; assert_eq "own command [$c]: recorded" 0 "$RC"
    doctor; assert_eq "own command [$c]: the script it runs is gone, doctor fails" "1|1" "$RC|$(count_of "$OUT" 'FAIL hook path does not resolve')"
    mv "$T/hg" "$KH/hooks/heavy-guard.sh"; healthy "own command [$c], script there"; mv "$KH/hooks/heavy-guard.sh" "$T/hg"
  done
  # one command for two hooks, one of them recorded
  two "one for two home"; both="bash \"$kit/lessons-index.sh\"; bash \"$kit/task-status.sh\""
  rehook "$A/settings.json" "bash \"$kit/lessons-index.sh\"" "$both"; unhook "$A/settings.json" 'task-status.sh"' ; "$REAL_JQ" --arg c "$both" '.hooks.SessionStart += [{hooks: [{type: "command", command: $c}]}]' "$A/settings.json" > "$T/s.json"; cat "$T/s.json" > "$A/settings.json"
  custom add hooks/lessons-index; next "${args[@]}"; assert_eq "one command for two hooks: neither script is registered twice" "1|1" "$(grep -c 'task-status.sh' "$A/settings.json")|$(grep -c 'lessons-index.sh' "$A/settings.json")"
  assert_has "one command for two hooks: the update says so" "$OUT" "hooks/task-status is not added"
  problems "one command for two hooks, one recorded" 1; custom add hooks/task-status; healthy "one command for two hooks, both recorded"
  # a kit command as the last line of a longer one of the user's
  two "lines home"; c=$(printf 'true\nbash "%s/stop-gate.sh"' "$kit"); rehook "$A/settings.json" "bash \"$kit/stop-gate.sh\"" "$c"; problems "a command of two lines" 1
  custom add hooks/stop-gate; next "${args[@]}"; assert_eq "a command of two lines: the update keeps it" 1 "$("$REAL_JQ" --arg c "$c" '[.. | objects | select(.command? == $c)] | length' "$A/settings.json")"
}

# ---------------------------------------------------------------- what an update prints
printed() {
  two "printed home"; unhook "$A/settings.json" lessons-index.sh stop-gate.sh; unblock "$A/CLAUDE.md"; rm -f "$A/agents/verifier.md"; custom add --all
  for how in "as it is" empty missing; do
    case "$how" in empty) : > "$A/settings.json" ;; missing) rm "$A/settings.json" ;; *) "$REAL_JQ" '.theme = "z"' "$A/settings.json" > "$T/s.json"; unhook "$A/settings.json" kill-guard.sh ;; esac
    next "${args[@]}"; assert_eq "settings.json $how: update exit 0" 0 "$RC"
    assert_has "settings.json $how: the update lists the hooks it left out" "$OUT" "customisations): hooks/lessons-index hooks/stop-gate"
    assert_has "settings.json $how: the count is what is in the file" "$OUT" "merge $((KIT_N - 1)) kit hook entries into ~/.claude/settings.json"; assert_eq "settings.json $how: which is" $((KIT_N - 1)) "$(kit_cmd_count "$A/settings.json")"
    assert_has "settings.json $how: the block" "$OUT" "left out CLAUDE.md"; assert_has "settings.json $how: the agent" "$OUT" "left out agents/verifier.md"
  done
}

# ---------------------------------------------------------------- empty values and damaged records
empty_values() {
  two "empty home"; unhook "$A/settings.json" lessons-index.sh; custom add hooks/lessons-index; unhook "$B/settings.json" lessons-index.sh; t0=$(tree "$H")
  for o in "add hooks/lessons-index" "undo hooks/lessons-index" "add --all"; do
    custom $o --profile ""; assert_eq "custom $o --profile '': refused" 2 "$RC"; custom $o --profile=; assert_eq "custom $o --profile=: refused" 2 "$RC"
  done
  for o in --profile --primary --kit-home --bin-dir; do run_inst --all --yes "$o" ""; assert_eq "install $o '': refused" 2 "$RC"; run_inst --all --yes "$o="; assert_eq "install $o=: refused" 2 "$RC"; done
  assert_tree_same "empty values: nothing was changed" "$t0" "$(tree "$H")"
}
damaged() {
  two "damaged home"; unhook "$A/settings.json" lessons-index.sh; unblock "$A/CLAUDE.md"; custom add --all; cp "$KH/state/install.json" "$T/good.json"
  for v in '"x"' '{}' 'false' '[1]' '[{"item":"x"}]' '[{"item":"a b; c","file":"/x"}]' '[{"item":"x","file":"/a\nb"}]'; do
    "$REAL_JQ" ".customs = $v" "$T/good.json" > "$KH/state/install.json"; t0=$(tree "$H")
    next "${args[@]}"; assert_eq "customs $v: the update stops" 1 "$RC"; assert_has "customs $v: it names the field" "$OUT" 'customs'; assert_has "customs $v: and a way out" "$OUT" "del(.customs)"
    custom add hooks/lessons-index; assert_eq "customs $v: custom stops" 1 "$RC"; run_cli uninstall --yes; assert_eq "customs $v: uninstall stops" 1 "$RC"
    assert_tree_same "customs $v: nothing was changed" "$t0" "$(tree "$H")"; doctor; assert_has "customs $v: doctor reports it" "$OUT" "FAIL the recorded customisations"
  done
  way=$(printf '%s\n' "$OUT" | grep -m1 'jq .del') ; run_in "$BASH_BIN" -c "$way"; assert_eq "damaged: the printed command works" "0|null" "$RC|$("$REAL_JQ" -c .customs "$KH/state/install.json")"
  custom add --all; next "${args[@]}"; healthy "damaged, repaired and recorded again"; assert_eq "damaged, repaired: the block is still the user's" "# mine" "$(head -n 1 "$A/CLAUDE.md")"
}
control_characters() {
  two "control home"; esc=$(printf '\033'); c1=$(printf '\302\233')
  "$REAL_JQ" '.customs = [{item: "hooks/stop-gate", file: "/tmp/\u001b[4A\u001b[J/x"}, {item: "zzz", file: "/tmp/\u009b4A"}] | .profiles += ["/tmp/\u001b[2J"] | .created += [{type: "link", path: "/tmp/\u001b[3J", target: "/x"}]' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"
  for c in "custom" "doctor" "status" "uninstall --yes"; do run_cli $c; assert_not_has "control characters: $c prints none" "$OUT" "$esc"; assert_not_has "control characters: $c, C1" "$OUT" "$c1"; [ "$c" != custom ] || assert_has "control characters: $c shows them" "$OUT" '^[[4A'; done
}

# ---------------------------------------------------------------- a profile that is not there for now; two kills in a row
away() {
  two "away home"; unhook "$B/settings.json" lessons-index.sh; custom add --all; mv "$B" "$T/unmounted"
  custom; assert_not_has "profile not there: its record is not called stale" "$OUT" "stale"; assert_not_has "profile not there: and undo is not suggested" "$OUT" "undo"; assert_has "profile not there: it is named" "$OUT" ".claude-b x"
  next --profile "$A" --yes; mv "$T/unmounted" "$B"; assert_eq "profile there again: its record too" 1 "$(records)"; next "${args[@]}"; healthy "profile there again"; check "profile there again: hook still out" not has_hook "$B/settings.json" lessons-index.sh
}
two_kills() {
  [ "$POSIX" = 1 ] || { echo "SKIP interruption tests need POSIX signals"; return; }
  mk_killer; two "two kills home"; unhook "$A/settings.json" lessons-index.sh; custom add --all
  kill_at "mv */.claude-kit */.claude-kit.old.*"; check "two kills: the first" test -f "$T/ck/hit"
  args=(--profile "$A" --profile "$B"); kill_at "mv */.claude-kit.new.* */.claude-kit"; check "two kills: the second, the old kit home not restored" test -f "$T/ck/hit"
  next "${args[@]}"; assert_eq "two kills: the record is still there" "0|1" "$RC|$(records)"; check "two kills: the hook stays out" not has_hook "$A/settings.json" lessons-index.sh; healthy "two kills"
  next --uninstall --yes; assert_eq "two kills: uninstall restores the originals" '{"theme":"b"}|mine' "$(cat "$B/settings.json")|$(cat "$A/CLAUDE.md")"
}

# ---------------------------------------------------------------- an update that is killed on the way
POINTS=("" "cp -R */next/. */.claude-kit.new.*" "mv */.claude-kit */.claude-kit.old.*" "mv */.claude-kit.new.* */.claude-kit" "mv -f */settings.json" "mv -f */state/.claude-kit.tmp.* */state/install.json")
killed() { # number of a kill point, or nothing for the last case
  [ "$POSIX" = 1 ] || { echo "SKIP interruption tests need POSIX signals"; return; }
  mk_killer
  two "killed home"
  unhook "$A/settings.json" lessons-index.sh; unblock "$A/CLAUDE.md"; rm "$A/agents/verifier.md"; custom add --all; assert_eq "killed: three records" 3 "$(records)"
  rm -rf "$T/saved"; cp -RPp "$H" "$T/saved"
  if [ -n "${1:-}" ]; then
    at="${POINTS[$1]}"
    for fin in "re-run" "undo and re-run"; do
      rm -rf "$H"; cp -RPp "$T/saved" "$H"; kill_at "$at"; check "killed after [$at]: reached" test -f "$T/ck/hit"
      if [ "$fin" != re-run ]; then [ -d "$KH/bin" ] || continue; custom undo hooks/lessons-index; fi
      next "${args[@]}"; assert_eq "killed after [$at], $fin: exit 0" 0 "$RC"
      if [ "$fin" = re-run ]; then check "killed after [$at]: the hook stays out" not has_hook "$A/settings.json" lessons-index.sh; assert_eq "killed after [$at]: the records are all there" 3 "$(records)"
      else check "killed after [$at], undo: the hook is back" has_hook "$A/settings.json" lessons-index.sh; assert_eq "killed after [$at], undo: two records" 2 "$(records)"; fi
      assert_eq "killed after [$at], $fin: CLAUDE.md is the user's, the agent stays out" "# mine|1" "$(head -n 1 "$A/CLAUDE.md")|$( [ -e "$A/agents/verifier.md" ]; echo $?)"
      healthy "killed after [$at], $fin"
    done
    return
  fi
  # the previous kit home is not restored: its records move into the new manifest
  rm -rf "$H"; cp -RPp "$T/saved" "$H"; kill_at "mv */.claude-kit */.claude-kit.old.*"
  printf 'y\nn\n' > "$T/answers"; args=(--profile "$A" --profile "$B"); TTYF="$T/answers" next "${args[@]}"
  assert_has "killed, restoring declined: it was" "$OUT" "not restoring it"; assert_eq "killed, restoring declined: the records are kept" "0|3" "$RC|$(records)"; healthy "killed, restoring declined"
}

# copies (no symlinks): what the user changed in one is a problem until it is recorded, whatever the kind of item and
# the kind of change; doctor, add, --all and the update agree
content() { if [ -d "$1" ]; then tree "$1"; else cksum < "$1"; fi; }
edited_copy() { # what is done to which item
  local how="$*" i f; X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"
  two "$how home"
  case "$how" in command*) i=commands/test-audit.md ;; agent*) i=agents/verifier.md ;; *) i=skills/mockup-design ;; esac
  f="$A/$i"
  case "$how" in
    "skill replaced") rm -rf "$f"; mkdir "$f"; echo own > "$f/SKILL.md" ;;
    "skill edited") echo own >> "$f/SKILL.md" ;;
    "file added to a skill") mkdir "$f/more"; echo own > "$f/more/notes.md" ;;
    "file removed from a skill") rm "$(find "$f" -type f ! -name SKILL.md | head -1)" ;;
    *) printf -- '---\nname: %s\n---\nown\n' "$(basename "$i" .md)" > "$f" ;;
  esac
  t0=$(content "$f"); problems "$how" 1; assert_has "$how: doctor names it" "$(printf '%s\n' "$OUT" | grep FAIL)" "$i"; assert_has "$how: and how to record it" "$OUT" "claude-kit custom add $i"
  cp -RPp "$H" "$T/before.$$"
  next "${args[@]}"; assert_has "$how, not recorded: the update puts the kit's back and keeps the user's" "$OUT" "keep your edited copy of $i"; healthy "$how, not recorded and updated"
  assert_eq "$how, not recorded: it is in the backups" "$t0" "$(content "$(find "$A/.claude-kit-backups" -path "*/$i" | head -1)")"
  rm -rf "$H"; mv "$T/before.$$" "$H"
  custom add "$i" --dry-run; assert_has "$how: add would record it" "$OUT" "record $i"
  custom add --all; assert_eq "$how: --all records it" "0|1" "$RC|$(records)"; healthy "$how, recorded"
  next "${args[@]}"; assert_eq "$how: the update keeps it" "0|$t0" "$RC|$(content "$f")"; assert_has "$how: and says so" "$OUT" "left out $i"; healthy "$how, updated"
  custom add --all; assert_eq "$how, updated: --all has nothing more" "0|1" "$RC|$(records)"
}
# copies that are not a change by the user
same_copy() {
  X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"; two "same copy home"
  # what the installer of another version has put there
  i=skills/recheck; f="$A/$i"; echo older >> "$f/SKILL.md"; h=$( (cd "$f" && find . -type f | LC_ALL=C sort | while IFS= read -r x; do printf '%s %s\n' "$x" "$(cksum < "$x")"; done) | cksum | awk '{print $1 "-" $2}')
  problems "copy of another version, no record of it" 1
  "$REAL_JQ" --arg h "$h" --arg p "/.claude/$i" '(.created[] | select(.path | endswith($p)) | .hash) = $h' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"
  healthy "unchanged copy of an older version"; custom add --all; assert_eq "unchanged copy of an older version: not recorded" "0|0" "$RC|$(records)"
  custom add $i; assert_eq "unchanged copy of an older version: not by name either" "2|0" "$RC|$(records)"
  next "${args[@]}"; assert_not_has "unchanged copy of an older version: the update does not call it edited" "$OUT" "your edited"; healthy "unchanged copy of an older version, updated"
  # the user was first to bring the content of the next release
  rm -rf "$f"; cp -R "$KH/$i" "$f"; echo x > "$f/.DS_Store"; healthy "a .DS_Store is no change"; next "${args[@]}"; assert_not_has "a .DS_Store is no change: update" "$OUT" "your edited"
  XENV="$X" run_inst "${args[@]}"; rm -rf "$f"; cp -R "$NEXT/$i" "$f"; problems "copy of the next release" 1
  next --custom add --all; assert_eq "copy of the next release: its own installer does not record it" "0|0" "$RC|$(records)"; next "${args[@]}"; assert_not_has "copy of the next release: nothing to keep" "$OUT" "your edited"; healthy "copy of the next release, updated"
  # with one profile (another one has a record of the same content): the update has to write down that this copy is now the kit's
  new_home "one copy home"; A="$H/.claude"; mkdir -p "$A"; args=(--profile "$A" --yes); XENV="$X" run_inst "${args[@]}"; f="$A/$i"; rm -rf "$f"; cp -R "$NEXT/$i" "$f"; next "${args[@]}"
  XENV="$X" run_inst "${args[@]}"; assert_not_has "copy of the next release: its record is right, the kit's own copy is refreshed" "$OUT" "your edited"; healthy "copy of the next release, back"
  assert_empty "copy of the next release: no backup of it" "$(find "$A/.claude-kit-backups" -path "*/$i" 2>/dev/null)"
}
# an install of this version notes everything, so nothing is guessed there: neither that it stopped early nor that something may not have been installed
this_version() {
  new_home "this version home"; A="$H/.claude"; B="$H/.claude-b x"; mkdir -p "$A/agents" "$B"; args=(--profile "$A" --profile "$B" --yes)
  printf -- '---\nname: verifier\ndescription: x\n---\nOWN\n' > "$A/agents/verifier.md"; run_inst "${args[@]}"; assert_eq "this version: installed" 0 "$RC"; healthy "this version, an agent of the user's own"
  rm "$A/agents/verifier.md"; healthy "this version, that agent deleted"; custom add --all; assert_eq "this version, that agent deleted: --all is not refused" "0|0" "$RC|$(records)"
  assert_eq "this version: the last one it noted" "$B/agents/verifier.md" "$("$REAL_JQ" -r '[.created[] | select(.type != "dir")][-1].path' "$KH/state/install.json" | sed "s#.*/.claude-b x#$B#")"
  rm "$B/agents/verifier.md"; custom add --all; assert_eq "this version: the last one it noted was there, --all records it" "0|1" "$RC|$(records)"
  run_inst "${args[@]}"; check "this version, updated: the other profile gets the kit's agent" test -e "$A/agents/verifier.md" -a ! -e "$B/agents/verifier.md"; healthy "this version, updated"
}
# 0.2.0, told to stop between CLAUDE.md and settings.json of a profile, left a manifest that looks complete
stopped_old() { # which profiles it had not done, or how it was stopped
  local how="$*" j p
  two "$how home"; j="$KH/state/install.json"; unhook "$A/settings.json" lessons-index.sh
  [ "$how" = "the second profile" ] && set -- "$B" || set -- "$A" "$B"
  for p in "$@"; do
    unhook "$p/settings.json" heavy-guard.sh kill-guard.sh; rm -rf "$p/agents"
    [ "$how" != "an agent of the user's own" ] || { mkdir "$p/agents"; echo own > "$p/agents/verifier.md"; }
    "$REAL_JQ" --arg p "$p/agents" '.created |= map(select(.path | startswith($p) | not))' "$j" > "$T/m.json"; cat "$T/m.json" > "$j"
  done
  "$REAL_JQ" 'del(.customs, .installed_hooks)' "$j" > "$T/m.json"; cat "$T/m.json" > "$j"
  [ "$how" != killed ] || "$REAL_JQ" -c '{rec: "run", version, kit_home, mode, profiles}' "$j" > "$KH/state/journal.jsonl"
  custom add --all; assert_eq "old version stopped, $how: --all is refused" "1|0" "$RC|$(records)"; assert_has "old version stopped, $how: with the command to finish it" "$OUT" "claude-kit update"
  [ "$how" = killed ] || assert_has "old version stopped, $how: and what is not there" "$OUT" "agents/bug-hunter.md is not in ~/.claude"
  doctor; assert_has "old version stopped, $how: doctor says so" "$OUT" "did not finish"
  assert_not_has "old version stopped, $how: and does not take the new hooks for removed ones" "$OUT" "on purpose: claude-kit custom add hooks/heavy-guard"
  custom add hooks/lessons-index; assert_eq "old version stopped, $how: by name it works" "0|1" "$RC|$(records)"
  custom add --all; assert_eq "old version stopped, $how: after that, --all is still refused" "1|1" "$RC|$(records)"
  next "${args[@]}"; healthy "old version stopped, $how, finished"; check "old version stopped, $how: the hooks are there" has_hook "$B/settings.json" heavy-guard.sh
  custom add --all; assert_eq "old version stopped, $how, finished: --all works" "0|1" "$RC|$(records)"
}
finished_old() {
  local n f
  # the same version, finished: the user removed all agents, or has agents of their own by those names
  two "finished home"; "$REAL_JQ" 'del(.customs, .installed_hooks)' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"
  n=$(ls "$KH/agents" | grep -c .); rm -rf "$A/agents"; custom add --all; assert_eq "old version, finished, agents removed: --all records them" "0|$n" "$RC|$(records)"
  two "own agents home"; "$REAL_JQ" --arg p "$A/agents" 'del(.customs, .installed_hooks) | .created |= map(select(.path | startswith($p) | not))' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"
  for f in "$KH/agents"/*; do rm -rf "$A/agents/${f##*/}"; echo own > "$A/agents/${f##*/}"; done
  unhook "$A/settings.json" lessons-index.sh; custom add --all; assert_eq "old version, finished, own agents: --all works" "0|1" "$RC|$(records)"
}
old() { "$REAL_JQ" 'del(.customs, .installed_hooks)' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"; }   # the manifest as 0.2.0 leaves it
items_of() { "$REAL_JQ" -r '.customs[].item' "$KH/state/install.json" | LC_ALL=C sort | tr '\n' ' '; }
GUARDS="hooks/heavy-guard hooks/kill-guard"
# both guards of 0.2.0 are not there, and nothing else is missing: the user removed them, or the update to 0.2.0 was stopped before it added them.
# --all must not decide that. It records the rest and names the guards, and the command it prints records them.
two_guards() { # finished: the user removed them; stopped: the user has everything of his own that 0.2.0 would have added after them
  local i p; two "guards $1 home"
  if [ "$1" = stopped ]; then
    for p in "$A" "$B"; do for i in skills/jobs-review skills/ui-verification agents/bug-hunter.md agents/security-auditor.md agents/verifier.md; do
      rm -rf "$p/$i"; case "$i" in skills/*) mkdir "$p/$i"; echo own > "$p/$i/SKILL.md" ;; *) echo own > "$p/$i" ;; esac
    done; done
    "$REAL_JQ" '.created |= map(select(.path | test("/(skills/(jobs-review|ui-verification)|agents/[^/]*)$") | not))' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"
  fi
  old; unhook "$A/settings.json" heavy-guard.sh kill-guard.sh lessons-index.sh; unhook "$B/settings.json" heavy-guard.sh
  doctor; assert_not_has "both guards missing, $1: doctor does not say that nothing was finished" "$OUT" "did not finish"; assert_has "both guards missing, $1: doctor names a way to go without them" "$OUT" "claude-kit custom add $GUARDS"
  custom add --all; assert_eq "both guards missing, $1: --all records what is certain, heavy-guard only where kill-guard shows that it was there" "0|~/.claude/settings.json|~/.claude-b x/settings.json" \
    "$RC|$(printf '%s\n' "$OUT" | sed -n 's/^  record hooks.lessons-index (\(.*\)): .*/\1/p')|$(printf '%s\n' "$OUT" | sed -n 's/^  record hooks.heavy-guard (\(.*\)): .*/\1/p')"
  assert_eq "both guards missing, $1: and nothing else" "hooks/heavy-guard hooks/lessons-index " "$(items_of)"
  assert_has "both guards missing, $1: it names them" "$OUT" "not recorded: $GUARDS (~/.claude/settings.json)"; assert_has "both guards missing, $1: and the command for them" "$OUT" "claude-kit custom add $GUARDS"
  cp -RPp "$H" "$T/saved"
  custom add $GUARDS; assert_eq "both guards missing, $1: that command works" "0|4" "$RC|$(records)"
  next "${args[@]}"; assert_eq "both guards missing, $1, recorded: the update leaves them out" "0|0" "$RC|$(grep -c 'heavy-guard\|kill-guard' "$A/settings.json")"; healthy "both guards missing, $1, recorded"
  rm -rf "$H"; mv "$T/saved" "$H"
  next "${args[@]}"; assert_eq "both guards missing, $1, not recorded: the update adds them" "0|2" "$RC|$(grep -c 'heavy-guard\|kill-guard' "$A/settings.json")"; healthy "both guards missing, $1, not recorded"
  unhook "$A/settings.json" heavy-guard.sh kill-guard.sh; custom add --all; assert_eq "both guards missing, $1: from then on --all records them" "0|4" "$RC|$(records)"
}
# the same for all hooks, for the block, and for the last thing that an old install noted: it may have been stopped right before it made that
last_note() {
  local i; two "last note home"; old
  unhook "$A/settings.json" "/.claude-kit/hooks/"; custom add --all; assert_eq "old version, no kit hook left: not recorded" "0|0" "$RC|$(records)"; assert_has "old version, no kit hook left: they are named" "$OUT" "not recorded: hooks/session-start:discipline"
  i=$(printf '%s\n' "$OUT" | sed -n 's/^  not recorded: .*claude-kit custom add //p'); custom add $i; assert_eq "old version, no kit hook left: the command it prints works" "0|$KIT_N" "$RC|$(records)"
  two "last item home"; old; i=$("$REAL_JQ" -r '.created[-1].path' "$KH/state/install.json"); assert_eq "the last note is of the last agent" "$B/agents/verifier.md" "$i"
  rm -f "$i" "$A/agents/verifier.md"; custom add --all; assert_eq "old version, last item missing: only the other one is recorded" "0|1" "$RC|$(records)"; assert_has "old version, last item missing: it is named" "$OUT" "not recorded: agents/verifier.md (~/.claude-b x/agents/verifier.md)"
  assert_has "old version, last item missing: with the command" "$OUT" "claude-kit custom add agents/verifier.md"; custom add agents/verifier.md; assert_eq "old version, last item missing: the command works" "0|2" "$RC|$(records)"
  two "last block home"; "$REAL_JQ" '.originals |= .[:3]' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"; old; unblock "$A/CLAUDE.md"; unblock "$B/CLAUDE.md"
  custom add --all; assert_eq "old version, the last block missing: only the other one is recorded" "0|1" "$RC|$(records)"; assert_has "old version, the last block missing: it is named" "$OUT" "not recorded: CLAUDE.md (~/.claude-b x/CLAUDE.md)"
  X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"; two "missing copy home"; old; rm -rf "$A/skills/recheck"; echo own >> "$A/skills/mockup-design/SKILL.md"
  custom add --all; assert_eq "old version, copies: an edited one is recorded, a missing one is not" "0|skills/mockup-design " "$RC|$(items_of)"; assert_has "old version, copies: the missing one is named" "$OUT" "claude-kit custom add skills/recheck"
}
# items of the new version that were declined by name before the update, and what else explains that an item is not there
declined() {
  local p="$T/before" d f
  mkdir -p "$p"; for d in installer hooks rules bin commands skills; do cp -R "$REPO/$d" "$p/"; done; echo 0.9.0-test > "$p/VERSION"     # a version without agents
  new_home "declined home"; A="$H/.claude"; args=(--profile "$A" --yes); mkdir -p "$A/agents"; echo '{}' > "$A/settings.json"; echo mine > "$A/agents/mine.md"
  XENV="CLAUDE_KIT_PAYLOAD_DIR=$p" run_in "$BASH_BIN" "$p/installer/setup-core.sh" "${args[@]}"; old
  run_inst --custom add agents/bug-hunter agents/security-auditor agents/verifier; assert_eq "three new agents declined by name before the update" "0|3" "$RC|$(records)"
  run_inst "${args[@]}"; assert_eq "declined: update exit 0" 0 "$RC"; healthy "declined, updated"; check "declined: they stay out" not test -e "$A/agents/verifier.md"
  unhook "$A/settings.json" stop-gate.sh; custom add --all; assert_eq "declined: --all works" "0|4" "$RC|$(records)"
  # an old install that is finished: own agents by those names in other files; in the other profile the directory is a file
  two "own names home"; "$REAL_JQ" '.created |= map(select(.path | test("/agents/") | not))' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"; old
  for f in "$KH/agents"/*; do f=${f##*/}; rm -rf "$A/agents/$f" "$B/agents"; printf -- '---\nname: %s\n---\nown\n' "${f%.md}" > "$A/agents/my-$f"; done; echo x > "$B/agents"
  healthy "old version, own agents in other files, and agents is a file"; unhook "$A/settings.json" lessons-index.sh; custom add --all; assert_eq "old version, own agents in other files: --all works" "0|1" "$RC|$(records)"
  # one agent that nothing explains: doctor says which, and by name it can be declined
  rm -f "$A/agents/my-verifier.md"; doctor; assert_has "old version, an agent that nothing explains: doctor says which" "$OUT" "agents/verifier.md is not in ~/.claude"
  custom add agents/verifier --profile "$A"; healthy "old version, that agent declined by name"
}
# README: an edit made through a link is in the kit home; to keep it, replace the link by a copy of it and record that
edited_link() {
  [ "$POSIX" = 1 ] || { echo "SKIP an edit through a link (needs symlinks)"; return; }
  local i f how
  for how in "edited skills/mockup-design" "edited commands/test-audit.md" "without a file skills/mockup-design"; do
    i="${how##* }"; two "through a link home"; f="$A/$i"
    case "$how" in "edited skills"*) echo my-own-edit >> "$f/SKILL.md" ;; edited*) echo my-own-edit >> "$f" ;; *) rm -f "$(find "$f/" -type f ! -name SKILL.md | head -1)" ;; esac
    healthy "$how, through its link"; custom add "$i"; assert_eq "$how, through its link: the link is not recorded" "2|0" "$RC|$(records)"
    cp -RL "$f" "$T/mine"; rm -f "$f"; mv "$T/mine" "$f"; t0=$(content "$f"); cp -RPp "$H" "$T/saved"
    problems "$how, a copy in place of the link" 1; custom add "$i"; assert_eq "$how, a copy in place of the link: it can be recorded" "0|1" "$RC|$(records)"; healthy "$how, recorded"
    next "${args[@]}"; assert_eq "$how, recorded: the update keeps it" "0|$t0" "$RC|$(content "$f")"; healthy "$how, updated"
    assert_empty "$how: the kit home has the kit's own again" "$(diff -r "$KH/$i" "$NEXT/$i")"
    assert_eq "$how: and the edited one is in the backups too" "$t0" "$(content "$(find "$A/.claude-kit-backups" "$B/.claude-kit-backups" -path "*/$i" 2>/dev/null | head -1)")"
    rm -rf "$H"; mv "$T/saved" "$H"; next --custom add --all; assert_eq "$how, a copy in place of the link: --all of the next installer records it too" "0|1" "$RC|$(records)"
  done
  # the commands of the README, as they are written there
  two "readme home"; echo my-own-edit >> "$A/skills/recheck/SKILL.md"; f=$(sed -n '/^  cd .*cp -RL /,/^  claude-kit custom add /p' "$REPO/README.md"); assert_eq "README, edit through a link: two commands" 2 "$(printf '%s\n' "$f" | grep -c .)"
  run_in "$BASH_BIN" -c "claude-kit() { \"\$BASH\" \"$KH/bin/claude-kit\" \"\$@\"; }; $f"; assert_eq "README, edit through a link: they record it" "0|1" "$RC|$(records)"; healthy "README, edit through a link"
  next "${args[@]}"; assert_eq "README, edit through a link: the update keeps it" "0|my-own-edit" "$RC|$(tail -n 1 "$A/skills/recheck/SKILL.md")"
}

# the advice of doctor for an empty settings.json works, also with a jq whose -e accepts one (1.6)
empty_settings() { # number of the content, jq
  local c q="$JQ_PATH"
  case "$1" in 1) c='' ;; 2) c=' ' ;; *) c='\n \t\r\n' ;; esac
  if [ "$2" = 1.6 ]; then mkdir "$T/jq16"; printf '#!/bin/sh\n"%s" "$@"; rc=$?; [ $rc = 4 ] && exit 0; exit $rc\n' "$JQ_EXE" > "$T/jq16/jq"; chmod +x "$T/jq16/jq"; q="$T/jq16:$JQ_PATH"; fi
  two "empty $1 home"; printf "$c" > "$B/settings.json"; INST_PATH="$q"
  doctor; assert_has "empty settings.json [$c], jq $2: doctor says what to do" "$OUT" "re-run the installer (claude-kit update)"
  next "${args[@]}"; assert_eq "empty settings.json [$c], jq $2: that works" "0|$((KIT_N + 1))" "$RC|$(kit_cmd_count "$B/settings.json")"; healthy "empty settings.json [$c], jq $2, updated"
  # empty before the kit: installed over, and the same bytes after an uninstall
  new_home "blank $1 home"; A="$H/.claude"; mkdir -p "$A"; printf "$c" > "$A/settings.json"; s0=$(cksum < "$A/settings.json")
  run_inst --profile "$A" --yes; assert_eq "settings.json [$c] before the kit, jq $2: installed" "0|$KIT_N" "$RC|$(kit_cmd_count "$A/settings.json")"
  run_cli uninstall --yes; assert_eq "settings.json [$c] before the kit, jq $2: the same after the uninstall" "0|$s0" "$RC|$(cksum < "$A/settings.json")"
  assert_not_has "settings.json [$c] before the kit, jq $2: no false alarm" "$OUT" "not valid JSON"
}

side \
  three independent changed_hook items "items CLAUDE_KIT_FORCE_NO_SYMLINK=1" relinked stale all names claude_md import_file old_manifest stale_copy same_copy this_version "edited_copy skill replaced" "edited_copy skill edited" "edited_copy file added to a skill" "edited_copy file removed from a skill" "edited_copy command replaced" "edited_copy agent replaced" "stopped_old both profiles" "stopped_old the second profile" "stopped_old an agent of the user's own" "stopped_old killed" "two_guards finished" "two_guards stopped" last_note declined edited_link finished_old "empty_settings 1 1.7" "empty_settings 2 1.7" "empty_settings 3 1.7" "empty_settings 1 1.6" "empty_settings 2 1.6" "empty_settings 3 1.6" dropped_copy own_text all_installed stopped shared_own two_names real_copy no_information own_commands printed empty_values damaged control_characters away two_kills "killed 1" "killed 2" "killed 3" "killed 4" "killed 5" killed
finish

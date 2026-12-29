#!/bin/bash
# An install, update or uninstall that is stopped (TERM or KILL) must never look finished: then "custom add --all" would take what is not there (yet, or
# any more) for something that the user removed, and record it. So for every way that a run can stop: doctor says so, --all records nothing, a new
# install brings everything, and an uninstall gives the HOME back as it was before the kit.
# Here: every stop point in the removal of the kit home, also in the middle of an rm, and the moments in which the evidence of an earlier run is
# replaced. KIT_TEST_SWEEP=1 stops install, update and uninstall at every command (slow). The real old versions: installer-old.test.sh.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/installer-lib.sh"
case "${OSTYPE:-}" in msys*|cygwin*) echo "SKIP runs that are stopped need POSIX signals"; finish; exit $? ;; esac

# the kit with two skills, so that a run has few commands
PAY="$T/pay"; mkdir -p "$PAY/skills"; for d in installer hooks rules bin commands agents skills/recheck skills/jobs-review; do cp -R "$REPO/$d" "$PAY/$d"; done; echo 9.9.9-test > "$PAY/VERSION"
core() { XENV="CLAUDE_KIT_PAYLOAD_DIR=$PAY ${ENVX:-}" run_in "$BASH_BIN" "$PAY/installer/setup-core.sh" "$@"; }
check() { local n="$1"; shift; if "$@"; then pass "$n"; else fail "$n" "$* -- $(printf '%s' "$OUT" | tail -n 4)"; fi; }
records() { "$REAL_JQ" -r '(.customs // [])[] | .item' "$KH/state/install.json" 2>/dev/null | LC_ALL=C sort | tr '\n' ' '; }

# The commands that change files, each with a number. The one that is chosen ends the installer: before or after it, or (rm) in the middle, when it has
# removed so many of its operands, or of the content of the one directory that it was given; "back" from the last one on.
alone() {
  local c; T="$1"; mkdir -p "$T/tmp" "$T/ck"
  for c in mv cp ln rm mkdir rmdir; do cat > "$T/ck/$c" <<SH
#!/bin/bash
echo "$c \$*" >> "$T/log"; n=\$(/usr/bin/grep -c '' "$T/log"); read -r at when some < "$T/at"
end() { kill -"\$(/bin/cat "$T/sig")" "\$(/bin/cat "$T/pid")"; }
[ "\$n" = "\$at" ] || exec /bin/$c "\$@"
case "\$when" in
  before) end; exit 1 ;;
  after) /bin/$c "\$@"; rc=\$?; end; exit \$rc ;;
esac
ops=(); for a in "\$@"; do case "\$a" in -*) ;; *) ops=("\${ops[@]}" "\$a") ;; esac; done
[ "\${#ops[@]}" -gt 1 ] || { shopt -s nullglob dotglob; ops=("\${ops[0]}"/*); }
[ "\$when" != back ] || { r=(); for a in "\${ops[@]}"; do r=("\$a" "\${r[@]}"); done; ops=("\${r[@]}"); }
echo "\${#ops[@]}" > "$T/ops"; for a in "\${ops[@]}"; do [ "\$some" -gt 0 ] || break; some=\$((some - 1)); /bin/rm -rf "\$a"; done; end; exit 1
SH
  chmod +x "$T/ck/$c"; done
}
# stop <signal> <number> <before|after|part|back> <how many> <args...>: the installer with args, stopped there
stop() {
  printf '%s\n' "$1" > "$T/sig"; echo "$2 $3 $4" > "$T/at"; : > "$T/log"; echo 0 > "$T/ops"; shift 4
  XENV="CLAUDE_KIT_PAYLOAD_DIR=$PAY" INST_PATH="$T/ck:$JQ_PATH" run_in "$BASH_BIN" -c 'echo $$ > "$1"; shift; exec "$BASH" "$@"' _ "$T/pid" "$PAY/installer/setup-core.sh" "$@" 2>/dev/null
}
# start: two profiles with the kit, one hook removed by the user. It is kept as $T/installed, and "again" puts it back
start() {
  new_home home; A="$H/.claude"; B="$H/.claude-b x"; mkdir -p "$A" "$B"; args=(--profile "$A" --profile "$B" --yes "$@")
  echo '{"theme":"a"}' > "$A/settings.json"; echo '{"theme":"b"}' > "$B/settings.json"; echo mine > "$A/CLAUDE.md"; before=$(tree "$H"); cp -RPp "$H" "$T/fresh"
  core "${args[@]}"; assert_eq "setup: installed" 0 "$RC"; mkdir -p "$KH/state/sessions"; echo x > "$KH/state/sessions/some-session.edits"
  "$REAL_JQ" '.hooks |= map_values(map(.hooks |= map(select(.command | contains("lessons-index.sh") | not))) | map(select(.hooks | length > 0)))' "$A/settings.json" > "$T/s.json" && cat "$T/s.json" > "$A/settings.json"
  cp -RPp "$H" "$T/installed"; now=$(tree "$H"); seen="|"; stops=0; states=0; mine=$(profiles); finished=none; advice=""
}
names() { tree "$H" skip | sed -E '/^F \.\/\.claude-kit/s/ [0-9]+ [0-9]+$//; s/\.(old|new|tmp)\.[0-9]+/.\1/g'; }   # the state, without what differs from run to run
profiles() { tree "$A" skip; tree "$B" skip; }
again() { rm -rf "$H"; cp -RPp "$T/${1:-installed}" "$H"; }
again_state() { rm -rf "$H"; cp -RPp "$T/state" "$H"; }
# looked_at <label>: what must be true of any state that a stopped run leaves. The same state is looked at only once
bad() { wrong="$wrong, $1"; }
looked_at() {
  local t rec wrong="" all="refused, "
  stops=$((stops + 1)); t=$(names); [ "$(tree "$H")" != "$now" ] && [ "$t" != "$finished" ] || return 0      # (nothing has changed yet, or all is done)
  case "$seen" in *"|$(printf '%s' "$t" | cksum)|"*) return 0 ;; esac; seen="$seen$(printf '%s' "$t" | cksum)|"; states=$((states + 1)); cp -RPp "$H" "$T/state"
  # stopped before it changed anything in a profile, with the kit home in place: --all may also do its work, which is this one hook
  if [ -f "$KH/state/install.json" ] && [ "$(profiles)" = "$mine" ]; then all="0, hooks/lessons-index "
  elif [ -d "$KH" ] || ls -d "$KH".old.* "$KH".new.* >/dev/null 2>&1; then
    core --doctor; case "$RC|$OUT" in "1|"*"did not finish"*) ;; *) bad "doctor does not say so: $(printf '%s' "$OUT" | grep -A1 FAIL | head -n 4 | cut -c1-160)" ;; esac
    rec=$(printf '%s\n' "$OUT" | grep -A1 'did not finish' | sed -n 's/^       fix: //p'); [ -n "$rec" ] || bad "doctor names no way out"
    case "$advice|$rec" in "|"*|*"|"*"$advice"*) ;; *) bad "doctor does not name $advice: $rec" ;; esac
    [ -f "$KH/bin/claude-kit" ] && [ -f "$KH/installer/setup-core.sh" ] && [ -f "$KH/state/install.json" ] || case "$rec" in *"claude-kit u"*) bad "doctor names a command that is gone: $rec" ;; esac
  fi
  core --custom add --all; [ "$RC" = 0 ] || RC=refused; case "$RC, $(records)" in "refused, "|"$all") ;; *) bad "--all: $RC, records $(records)" ;; esac; again_state
  core "${args[@]}"; [ "$RC|$(kit_cmd_count "$A/settings.json")|$(kit_cmd_count "$B/settings.json")" = "0|$KIT_N|$KIT_N" ] || bad "a new install does not bring everything: $RC, $(printf '%s' "$OUT" | tail -n 2)"
  core --doctor; [ "$RC" = 0 ] || bad "after a new install: $(printf '%s' "$OUT" | grep FAIL)"
  again_state; core "${args[@]}" --uninstall; rm -rf "$T/state"
  case "$RC|$OUT" in "0|"*|"1|"*"no claude-kit install found"*) ;; *) bad "uninstall: $RC, $(printf '%s' "$OUT" | tail -n 2)" ;; esac
  [ "$(tree "$H" skip)" = "$before" ] || bad "an uninstall does not give the HOME back: $(diff <(printf '%s\n' "$before") <(tree "$H" skip) | head -n 4 | tr '\n' ' ')"
  if [ -z "$wrong" ]; then pass "$1"; else fail "$1" "${wrong#, }"; fi
}
total() { if [ "$states" -gt "$2" ]; then pass "$1: $stops stops, $states different states"; else fail "$1" "only $states different states of $stops stops"; fi; }

# ---------------------------------------------------------------- uninstall, from the first command that removes a part of the kit home to the last
removal() { # signal
  local n w k ops first last; start; advice=uninstall
  stop "$1" 0 none 0 --uninstall --yes; assert_eq "uninstall, not stopped: exit 0" 0 "$RC"; last=$(grep -c '' "$T/log"); first=$(grep -n "^rm .*$KH/hooks" "$T/log" | head -n 1 | cut -d: -f1); check "the removal of the kit home is there: ${first:-none} of $last" test "${first:-0}" -gt 0
  n=$first; while [ "$n" -le "$last" ]; do
    for w in before after; do again; stop "$1" "$n" $w 0 --uninstall --yes; looked_at "uninstall, $1 $w command $((n - first + 1)) of the removal"; done
    for w in part back; do k=1; ops=99; while [ "$k" -lt "$ops" ]; do
      again; stop "$1" "$n" $w $k --uninstall --yes; ops=$(cat "$T/ops"); [ "$k" -lt "$ops" ] || break; looked_at "uninstall, $1 in the middle of command $((n - first + 1)) of the removal ($w $k of $ops)"; k=$((k + 1))
    done; done
    n=$((n + 1))
  done; total "uninstall, $1: every stop in the removal of the kit home shows" 12
}
# doctor and --all when the uninstall cannot write down that it has begun
unwritable() {
  [ "$(id -u)" != 0 ] || { echo "SKIP a kit home that cannot be written: this is root"; return; }
  start; chmod a-w "$KH"; core --uninstall --yes; chmod u+w "$KH"; check "uninstall, the kit home cannot be written: it stops" test "$RC" != 0; assert_eq "... before it has removed anything" "$now" "$(tree "$H")"
}

# ---------------------------------------------------------------- a full disk: the file is made, and nothing can be written to it. (A limit on the size of files does the same.)
# full <once|rest|bare> <pattern> <args...>: the installer, with no room for the first command that matches, or from there on (UNTIL: to the first one that
# matches that). bare: from there on, and in that shell the test does nothing more. LATE=1: the first one after it has written down that it has begun.
# SHIM: more for the shell of the installer
full() {
  local how="$1" at="$2"; shift 2; rm -f "$T/hit"
  cat > "$T/full.sh" <<SH
set -T
trap 'case "\$BASH_COMMAND" in $at) [ -e "$T/hit" ] || { [ -n "${LATE:-}" ] && [ ! -e "$KH/.claude-kit-unfinished" ]; } || { : > "$T/hit"; D=\${#FUNCNAME[@]}; S=\$BASH_SUBSHELL; ulimit -S -f 0; [ $how != bare ] || trap - DEBUG; } ;; ${UNTIL:-no-end}) ulimit -S -f unlimited ;; *) [ $how != once ] || [ \${#FUNCNAME[@]} -gt "\${D:-0}" ] || [ \$BASH_SUBSHELL -gt "\${S:-0}" ] || ulimit -S -f unlimited ;; esac' DEBUG
${SHIM:-}
SH
  XENV="BASH_ENV=$T/full.sh CLAUDE_KIT_PAYLOAD_DIR=${FROM:-$PAY} ${ENVX:-}" run_in "$BASH_BIN" "${PROG:-${FROM:-$PAY}/installer/setup-core.sh}" "$@"; [ -e "$T/hit" ] || RC="$RC, never full"
}
# A run that cannot write down that it has begun leaves nothing that says so, and what an earlier one left stays as it was
no_room() { # uninstall | install (in place: of an update the new kit home already has it)
  local was do=(--uninstall --yes) FROM=""; start; [ "$1" = uninstall ] || { do=("${args[@]}"); FROM="$KH"; }
  for was in uninstall install ""; do
    again; [ -z "$was" ] || echo "$was" > "$KH/.claude-kit-unfinished"; now=$(tree "$H"); full rest "*echo\ $1*|mark_unfinished\ $1*" "${do[@]}"
    assert_eq "$1, no room${was:+, an earlier $was did not finish}: it stops" 1 "$RC"; assert_tree_same "... and has changed nothing" "$now" "$(tree "$H")"
  done
  case "$OUT" in *"cannot write ~/.claude-kit/.claude-kit-unfinished (File too large)"*disk*permissions*) pass "$1, no room: it names the cause" ;; *) fail "$1, no room: it names the cause" "$OUT" ;; esac
  [ "$1" != uninstall ] || assert_has "$1, no room: it says that nothing was changed" "$OUT" "Nothing was changed."; assert_eq "$1, no room: what it could not write is not in its output" 0 "$(printf '%s\n' "$OUT" | grep -c "^$1")"
  core --doctor; assert_not_has "$1, no room: doctor does not say that it did not finish" "$OUT" "did not finish"; core --custom add --all; assert_eq "$1, no room: --all works" "0|hooks/lessons-index " "$RC|$(records)"
}
no_room_elsewhere() {
  local at
  # the new kit home: one that is not whole must not take the place of the old one
  start; for at in "*incomplete*" "*new/VERSION*" "*new/*UNFINISHED*" "*new/*SHIPPED*" "*SENTINEL*managed*"; do again; full once "$at" "${args[@]}"; assert_eq "update, no room for $at: it stops" 1 "$RC"; assert_tree_same "... and has changed nothing" "$now" "$(tree "$H")"; done
  # a record that cannot be read back must not be taken for an empty one
  again; full rest "cp*old.json*" --custom add hooks/lessons-index; check "custom add, no room to fold the journal: it says so" test "$RC" = 1; core --custom add hooks/lessons-index; assert_eq "... and the record of the install is still whole" "0|2|hooks/lessons-index " "$RC|$("$REAL_JQ" '.profiles | length' "$KH/state/install.json")|$(records)"
  # a journal that ends in the middle of a line, as a full disk leaves it
  again; printf '{"rec":"created","type":"li' > "$KH/state/journal.jsonl"; core --custom add hooks/lessons-index; assert_eq "custom add after a half line in the journal: recorded" "0|hooks/lessons-index " "$RC|$(records)"
  again; full once "cp*-p*dst*" --uninstall --yes; assert_has "uninstall, no room for the user's files: it says so" "$OUT" "not everything could be undone"; assert_eq "... and leaves no half copy of them" "" "$(find "$H" -name '.claude-kit.tmp.*')"
  core --uninstall --yes; assert_eq "... with room again it gives the HOME back" "0|$before" "$RC|$(tree "$H" skip)"
  again fresh; full once "cp*-p*dst*" "${args[@]}"; assert_eq "install, no room for the user's files: it stops" 1 "$RC"; assert_eq "... and leaves no half copy of them" "" "$(find "$H" -name '.claude-kit.tmp.*')"
  again; LATE=1; full once "p*JOURNAL*" "${args[@]}"; LATE=""; assert_eq "update, no room for the journal: it stops" 1 "$RC"; assert_eq "... what it could not write is not in its output" 0 "$(printf '%s\n' "$OUT" | grep -c '{"rec"')"
  assert_has "... and it says what the state is" "$OUT" "journal.jsonl. It did not finish. What was done is recorded."
  again; full once "cp*-Rp*1/.*" "${args[@]}"; assert_eq "update, no room for the record in the new kit home: it stops" 1 "$RC"; assert_tree_same "... and has changed nothing" "$now" "$(tree "$H")"
  case "$OUT" in *"cannot copy the install record ~/.claude-kit/state "*"(File too large)"*"Make room"*"run this again"*"not replaced"*) pass "... and says why, and what to do" ;; *) fail "... and says why, and what to do" "$OUT" ;; esac
  # what 0.2.0 left in the journal shows until it is folded, and that waits for room
  killed_020 "0.2.0 killed, no room"; full rest "*echo\ install*|mark_unfinished\ install*" "${args[@]}"; assert_eq "0.2.0 killed, no room to fold the journal: it stops" 1 "$RC"; assert_tree_same "... and has changed nothing" "$now" "$(tree "$H")"
}

# ---------------------------------------------------------------- the temp directory. The run works through lists that it writes there. One that is short or empty must end the
# run, not look like "nothing to do": before the first change, or so that the next run finishes it
no_temp() { # <label> <changed|unchanged>: what a run that could not write there says and leaves
  [ -n "${SHIM:-}" ] && [ "$RC" = 143 ] || assert_eq "$1: it stops" 1 "$RC"; case "$OUT" in *"File too large"*) ;; *) fail "$1: with the real error" "$OUT" ;; esac
  case "$OUT" in *"cannot write to the temp directory $T/tmp"[.\ ]*"Make room there"*"set TMPDIR"*"run this again"*) pass "$1: it says what to do" ;; *) fail "$1: it says what to do" "$OUT" ;; esac
  assert_eq "$1: what it could not write is not in its output" 0 "$(printf '%s\n' "$OUT" | grep -cxF -e "$A" -e "$B")"
  if [ "$2" = unchanged ]; then assert_has "$1: that nothing was changed" "$OUT" "Nothing was changed."; assert_tree_same "$1: ... which is so" "$now" "$(tree "$H")"
  else assert_not_has "$1: not that nothing was changed" "$OUT" "Nothing was changed"; check "$1: the record is still there" test "(" -f "$KH/state/install.json" -o -f "$KH/state/journal.jsonl" ")" -a -f "$KH/.claude-kit-unfinished"; core --doctor; assert_has "$1: doctor says that it did not finish" "$OUT" "did not finish"; fi
}
# lists <what> <state> <changed|unchanged> <args...> -- <pattern>...: the run with no room for each of these, then with room. In the end the HOME is as after a run
# that always had room (install, update: and an uninstall)
lists() {
  local what="$1" from="$2" then="$3" at l gone do=(); shift 3; while [ "$1" != -- ]; do do=("${do[@]}" "$1"); shift; done; shift
  again "$from"; now=$(tree "$H"); core "${do[@]}"; assert_eq "$what: with room it works" 0 "$RC"; ended "${do[@]}"; gone=$(tree "$H" skip)
  for at in "$@"; do l="$what, no room for $at"; again "$from"; [ "$then" = unchanged ] || LATE=1; full once "$at" "${do[@]}"; LATE=""; no_temp "$l" "$then"
    core "${do[@]}"; assert_eq "$l: with room again it works" 0 "$RC"; ended "${do[@]}"; assert_tree_same "$l: ... and does all of it" "$gone" "$(tree "$H" skip)"; done
}
ended() { case "$*" in *--uninstall*) ;; *) core --doctor; assert_not_has "... and is finished" "$OUT" "did not finish"; core --uninstall --yes ;; esac; }
own_things() { # installed, with an edited skill, a line of mine in the block, and an earlier original
  start; echo edited >> "$KH/skills/recheck/SKILL.md"; sed 's/^<!-- claude-kit:end -->/my own line\
&/' "$A/CLAUDE.md" > "$T/c.md"; cat "$T/c.md" > "$A/CLAUDE.md"; "$REAL_JQ" --arg b "$A/x.backup" '.backups += [$b]' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"; rm -rf "$T/installed"; cp -RPp "$H" "$T/installed"
}
temp_uninstall() {
  own_things
  lists uninstall installed unchanged --uninstall --yes -- "*profiles.txt*" "p*profiles.ok*" "*created.tsv*" "*orig.tsv*" "*dirs.txt*" "*kept.txt*"
  lists uninstall installed changed --uninstall --yes -- "*edited.txt*" "p*kit.imports*" 'save\ \"\$2\"' "save*u.orig*|cp*ofile*" "*u.json*"; assert_has "uninstall: my own line is still there" "$(cat "$A/CLAUDE.md")" "my own line"
  ! here_files || lists uninstall installed changed --uninstall --yes -- "case*general*"
  again; awk -v l="@$KH/rules/core.md" '/^my own line/ { print l } { print }' "$A/CLAUDE.md" > "$T/c.md"; cat "$T/c.md" > "$A/CLAUDE.md"; assert_eq "setup: the import in two spellings" 2 "$(grep -c '^@.*rules/core.md' "$A/CLAUDE.md")"
  full bare "p*kit.imports*" --uninstall --yes; no_temp "uninstall, no room for an import line" changed; core --uninstall --yes; assert_eq "... with room again only my own text is left" "0|mine|my own line" "$RC|$(tr '\n' '|' < "$A/CLAUDE.md" | sed 's/||*/|/g; s/|$//')"
  # a record that cannot be read is not a short list either
  again; "$REAL_JQ" '.created = "x"' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"; now=$(tree "$H"); core --uninstall --yes; assert_eq "uninstall, a damaged record: it stops" 1 "$RC"; assert_tree_same "... before any change" "$now" "$(tree "$H")"
  case "$OUT" in *"cannot read the install record ~/.claude-kit/state/install.json ("*"Repair it"*"Nothing was changed."*) pass "... and says so" ;; *) fail "... and says so" "$OUT" ;; esac
}
# A subshell that cannot write ends the run with a signal. It does not arrive when the parent process ignores that signal: the run must stop all the same
temp_ignored() {
  local here=() code='. "$1"; setup_paths; x=$(no_temp); echo reached; exit 0'; own_things
  XENV=CLAUDE_KIT_LIB_ONLY=1 run_in "$BASH_BIN" -c "$code" _ "$PAY/installer/setup-core.sh"; assert_eq "a subshell that cannot write: the run ends at once" "1|0" "$RC|$(count_of "$OUT" reached)"; trap '' USR1
  XENV=CLAUDE_KIT_LIB_ONLY=1 run_in "$BASH_BIN" -c "$code" _ "$PAY/installer/setup-core.sh"; assert_eq "... and never with exit 0, also when USR1 is ignored" "1|1" "$RC|$(count_of "$OUT" reached)"; ! here_files || here=(":*kit.imports*")
  lists "uninstall, USR1 ignored" installed changed --uninstall --yes -- "${here[@]+"${here[@]}"}" "p*kit.imports*" "*edited.txt*" 'save\ \"\$2\"' "save*u.orig*|cp*ofile*" "*u.json*"; assert_has "uninstall, USR1 ignored: my own line is still there" "$(cat "$A/CLAUDE.md")" "my own line"
  SHIM='mv() { case "$*" in */told) return 1 ;; esac; command mv "$@"; }; mkdir() { case "$*" in */told) return 1 ;; esac; command mkdir "$@"; }'; lists "uninstall, USR1 ignored and it cannot leave a mark" installed changed --uninstall --yes -- "p*kit.imports*"; SHIM=""
  lists "install, USR1 ignored" fresh unchanged "${args[@]}" -- "*settings.src*" 'save\ \"\$2\"'; lists "install, USR1 ignored" fresh changed "${args[@]}" -- "*settings.src*" "save\ block|block_text*WORK*"
  here=(); ! here_files || here=("local*kind*m*t*p*h*name"); lists "update, USR1 ignored" installed changed "${args[@]}" -- "*prune.tsv*" "${here[@]+"${here[@]}"}"
}
temp_install() {
  local ENVX="" shared; start; shared=(--profile "$B" --profile "$A" --yes --mode shared --primary "$A")      # (B first: only B has share records)
  lists install fresh unchanged "${args[@]}" -- "*settings.src*" 'save\ \"\$2\"'
  lists install fresh changed "${args[@]}" -- "*settings.src*" "save\ block|block_text*WORK*" 'save\ \"\$out\"'
  lists update installed changed "${args[@]}" -- "*prune.tsv*"
  ENVX="CLAUDE_KIT_FORCE_NO_SYMLINK=1"; again fresh; core "${shared[@]}"; assert_eq "setup: shared, with copies" 0 "$RC"; rm -rf "$T/shared"; cp -RPp "$H" "$T/shared"
  lists "update, shared" shared changed "${shared[@]}" -- "*resume.tsv*"; lists "from shared to independent" shared changed --profile "$B" --profile "$A" --yes -- "*import.tsv*"; ENVX=""
  again fresh; core "${shared[@]}"; rm "$B/settings.json"; echo '{"theme":"new"}' > "$B/settings.json"; rm -rf "$T/shared"; cp -RPp "$H" "$T/shared"; lists "update, shared, a file of my own" shared changed "${shared[@]}" -- "*aside.tsv*"
  here_files || return 0
  lists install fresh changed "${args[@]}" -- "*MODE*=*shared*"; lists install fresh unchanged "${args[@]}" -- ":*leftover.custom*"; lists update installed changed "${args[@]}" -- "local*kind*m*t*p*h*name"
}
temp_custom() {
  local at op st want; start; core --custom add hooks/lessons-index --profile "$A"; assert_eq "setup: recorded" "0|hooks/lessons-index " "$RC|$(records)"; rm -rf "$T/recorded"; cp -RPp "$H" "$T/recorded"
  # recorded in the journal, and the manifest cannot be written: it says what is recorded and what is left to do
  for op in add undo; do
    if [ $op = add ]; then st=installed; want="hooks/lessons-index "; else st=recorded; want=""; fi
    again $st; full once "write_atomic*manifest.json*" --custom $op hooks/lessons-index; assert_eq "custom $op, no room for the manifest at first: it is recorded" "0|$want" "$RC|$(records)"; assert_has "... and it says that nothing is left to do" "$OUT" "Nothing is left to do"
    again $st; full rest "write_atomic*manifest.json*" --custom $op hooks/lessons-index; assert_eq "custom $op, no room for the manifest: it stops" 1 "$RC"
    case "$OUT" in *"File too large"*"recorded, but only in ~/.claude-kit/state/journal.jsonl: hooks/lessons-index (~/.claude/settings.json)"*"Left to do: "*"run the same command again."*) pass "... and says what is recorded and what is left to do" ;; *) fail "... and says what is recorded and what is left to do" "$OUT" ;; esac
    check "... which is so" test -s "$KH/state/journal.jsonl"
    again $st; now=$(records); UNTIL="die*"; full rest "write_atomic*manifest.json*" --custom $op hooks/lessons-index; UNTIL=""; assert_has "custom $op, room again when it ends: it says that only the journal has it" "$OUT" "recorded, but only in ~/.claude-kit/state/journal.jsonl"
    assert_eq "... which is still so after the run" "1|$now|journal" "$RC|$(records)|$( [ ! -s "$KH/state/journal.jsonl" ] || echo journal)"; core --custom $op hooks/lessons-index; assert_eq "... the same command again finishes it" "0|$want|no journal" "$RC|$(records)|$( [ -e "$KH/state/journal.jsonl" ] || echo no journal)"
  done
  for at in "*dp.txt*" "*dc.tsv*"; do again; now=$(tree "$H"); full once "$at" --custom add --all; no_temp "custom add --all, no room for $at" unchanged; core --custom add --all; assert_eq "custom add --all, no room for $at: with room again it works" "0|hooks/lessons-index " "$RC|$(records)"; done
  # the second of two records
  again; "$REAL_JQ" '.hooks |= map_values(map(.hooks |= map(select(.command | contains("lessons-index.sh") | not))) | map(select(.hooks | length > 0)))' "$B/settings.json" > "$T/s.json" && cat "$T/s.json" > "$B/settings.json"; rm -rf "$T/installed"; cp -RPp "$H" "$T/installed"
  core --custom add hooks/lessons-index; full rest "did=*" --custom undo hooks/lessons-index; assert_eq "custom undo, no room for the second record: it stops" 1 "$RC"
  assert_has "... and says what is recorded and what is not" "$OUT" "It did not finish. Recorded: hooks/lessons-index (~/.claude/settings.json). Any others are left to do."; core --custom undo hooks/lessons-index; assert_eq "... the same command again finishes it" "0|" "$RC|$(records)"
  here_files || return 0
  again recorded; now=$(tree "$H"); full once "*used_files*" --custom undo hooks/lessons-index; no_temp "custom undo, no room for a here-document" unchanged; core --custom undo hooks/lessons-index; assert_eq "custom undo: with room again it works" "0|" "$RC|$(records)"
  again; now=$(tree "$H"); full once "recorded=*" --custom add hooks/lessons-index --profile "$A"; no_temp "custom add for one profile, no room for the list of them" unchanged; core --custom add hooks/lessons-index --profile "$A"; assert_eq "custom add for one profile: with room again it works" "0|hooks/lessons-index " "$RC|$(records)"
}
temp_cli() { # claude-kit copies itself to the temp directory, and there it also lists the profiles for an update
  local a PROG="$T/home/.claude-kit/bin/claude-kit" ENVX; start; mkdir "$T/rel"; echo 'echo "RAN $*"' > "$T/rel/install.sh"; (cd "$T/rel" && { sha256sum install.sh 2>/dev/null || shasum -a 256 install.sh; } > SHA256SUMS); ENVX="CLAUDE_KIT_RELEASE_URL=$(file_url "$T/rel")"
  for a in "uninstall --yes" update; do full once "cp*claude-kit*" $a; no_temp "claude-kit $a, no room for its copy" unchanged; assert_eq "... and it leaves nothing there" "" "$(ls "$T/tmp")"; done
  if here_files; then full once "kept=0" update; no_temp "claude-kit update, no room for the list of profiles" unchanged; assert_not_has "... and it runs no installer" "$OUT" RAN; fi
  XENV="$ENVX" run_in "$BASH_BIN" "$PROG" update; assert_has "claude-kit update, with room: it runs the installer for both profiles" "$OUT" "--profile $A --profile $B"
}
temp_unwritable() {
  local a; [ "$(id -u)" != 0 ] || { echo "SKIP a temp directory that cannot be written: this is root"; return; }
  start; chmod a-w "$T/tmp"; run_in "$BASH_BIN" "$KH/bin/claude-kit" uninstall --yes; chmod u+w "$T/tmp"; assert_has "claude-kit uninstall, the temp directory cannot be written: it says so" "$OUT" "cannot write to the temp directory"; assert_tree_same "... before any change" "$now" "$(tree "$H")"
  for a in "--uninstall --yes" "--custom add --all" "--custom add hooks/lessons-index" "--profile $A --yes"; do
    again; chmod a-w "$T/tmp"; core $a; chmod u+w "$T/tmp"; assert_eq "$a, the temp directory cannot be written: it stops" 1 "$RC"; assert_tree_same "... before any change" "$now" "$(tree "$H")"
    case "$OUT" in *"cannot write to the temp directory"*"Permission denied"*"set TMPDIR"*"Nothing was changed"*) pass "... and says why, and what to do" ;; *) fail "... and says why, and what to do" "$OUT" ;; esac
    core $a; assert_eq "$a: with a good temp directory it works" 0 "$RC"
  done
}
here_files() { [ -n "${HF:-}" ] || HF=$("$BASH_BIN" -c 'trap "" XFSZ; ulimit -S -f 0; { cat > /dev/null; :; } <<EOF || echo yes
x
EOF' 2>/dev/null | cat); [ "$HF" = yes ]; }      # (newer versions of bash send them through a pipe)

# ---------------------------------------------------------------- the work directory goes away during a run (something cleans the temp directory): one message that
# is true and says what to do, nothing of the user's is lost, and the next run finishes
# gone <command> <args...>: the installer, and its work directory is removed just before that command (WHAT=mark: only the mark in it; WHAT=temp: the whole temp directory). Without a command: $T/cmds lists them
gone() {
  printf '%s\n' "$1" > "$T/at.txt"; shift; rm -f "$T/hit" "$T/cmds"
  local gone='$WORK'; case "${WHAT:-}" in mark) gone='$WORK/going' ;; temp) gone="$T/tmp" ;; esac
  cat > "$T/gone.sh" <<SH
set -T; C_AT=\$(cat "$T/at.txt"); C_NL='
'
trap 'if [ -n "\${MAIN_PID:-}" ] && [ ! -e "$T/hit" ]; then C_X="\${BASH_COMMAND%%"\$C_NL"*}"; if [ -z "\$C_AT" ]; then printf "%s\n" "\$C_X" >> "$T/cmds"; elif [ "\$C_X" = "\$C_AT" ]; then : > "$T/hit"; case "\$WORK" in "$T/tmp/claude-kit-work."*) command rm -rf "$gone" ;; esac; fi; fi' DEBUG
SH
  XENV="BASH_ENV=$T/gone.sh CLAUDE_KIT_PAYLOAD_DIR=$PAY" run_in "$BASH_BIN" "$PAY/installer/setup-core.sh" "$@"; mkdir -p "$T/tmp"
}
gone_at_end() { # ... after the last command that looks for it
  start; XENV=CLAUDE_KIT_LIB_ONLY=1 run_in "$BASH_BIN" -c '. "$1"; setup_paths; command rm -rf "$WORK"; exit 0' _ "$PAY/installer/setup-core.sh"
  assert_eq "the work directory is gone when the run ends: exit 1, one message" "1|1" "$RC|$(errors)"; assert_has "... that says why" "$OUT" "was removed or emptied while it ran. Run this again. Nothing was changed."
}
errors() { printf '%s\n' "$OUT" | grep -o 'claude-kit: error: ' | grep -c ''; }
# steps <install|update|uninstall|add|undo> [USR1]: at each of these commands (KIT_TEST_SWEEP=1: at every command)
STEPS='^act |^save |^to_list |^put|^jrec |^rec_|^fold_state |^write_atomic |^mark_unfinished |^merge_|^claude_md_|^install_|^link_all|^recover_|^load_customs|^build_allowed|^undo_|^unmerge_|^used=|^do_|^rm -f "\$UNFINISHED"|^say "Done|^remove_kit_home '
steps() {
  local what="$1" from=installed do at wrong="" w fin end said seen="|" ran=0 stops=0 silent=0; own_things; do=("${args[@]}")
  core --custom add hooks/lessons-index; rm -rf "$T/recorded"; cp -RPp "$H" "$T/recorded"
  case "$what" in install) from=fresh ;; uninstall) do=(--uninstall --yes) ;; add) do=(--custom add hooks/lessons-index) ;; undo) from=recorded; do=(--custom undo hooks/lessons-index) ;; esac
  [ -z "${2:-}" ] || trap '' USR1; again $from; now=$(tree "$H"); gone "" "${do[@]}"; assert_eq "$*, the work directory stays: exit 0" 0 "$RC"; fin="$(names)|$(records)"; awk '!s[$0]++' "$T/cmds" > "$T/list"
  [ "${KIT_TEST_SWEEP:-0}" = 1 ] || { grep -E "$STEPS" "$T/list" > "$T/l"; cat "$T/l" > "$T/list"; }
  while IFS= read -r at <&3; do
    again $from; gone "$at" "${do[@]}" 3<&-; [ -e "$T/hit" ] || continue; ran=$((ran + 1)); [ $((ran % 20)) != 0 ] || echo "PASS $*: $ran"; w=""; end="$(names)|$(records)"
    if [ "$RC" = 0 ]; then [ "$end" = "$fin" ] || w="exit 0, but not all is done"; [ "$(errors)" = 0 ] || w="$w, exit 0 with an error"
    else
      stops=$((stops + 1)); said=$(errors); [ "$said" != 0 ] || silent=$((silent + 1)); [ "$said" = 1 ] || w="$said messages"; case "$RC" in 1|143) ;; *) w="$w, exit $RC" ;; esac
      case "$OUT" in *"claude-kit: error: "*[Rr]"un this again"*) ;; *) w="$w, does not say what to do" ;; esac
      case "${WHAT:-}|$OUT" in temp*) ;; *"claude-kit: warning: "*) w="$w, a warning that is not the cause" ;; esac
      case "$OUT" in *"Nothing was changed"*) [ "$(tree "$H")" = "$now" ] || w="$w, not true that nothing was changed" ;; *"did not finish"*) [ "$(tree "$H")" != "$now" ] || w="$w, nothing was changed and it does not say so" ;; *) w="$w, does not say what the state is" ;; esac
      grep -qs mine "$A/CLAUDE.md" && grep -qs '"theme": *"a"' "$A/settings.json" && { [ "$from" = fresh ] || { grep -rqs "my own line" "$A" && grep -rqs '^edited' "$H"; }; } || w="$w, text of the user is gone"
      case "$seen" in *"|$end|"*) ;; *) seen="$seen$end|"; core "${do[@]}"; [ "$RC|$(names)|$(records)" = "0|$fin" ] || w="$w, the next run does not finish it: $RC, $(printf '%s' "$OUT" | tail -n 1)" ;; esac
    fi
    [ -z "$w" ] || wrong="$wrong
  [$at] ${w#, }"
  done 3< "$T/list"
  if [ -z "$wrong" ] && [ $stops -gt 0 ]; then pass "$*, the work directory goes away${WHAT:+ ($WHAT)} at $ran commands: $stops stops, each says why"; else fail "$*, the work directory goes away${WHAT:+ ($WHAT)}" "$ran commands, $stops stops, $silent silent$wrong"; fi
}
mark_only() { local WHAT=mark; steps "$@"; }
whole_temp() { local WHAT=temp; steps "$@"; }
at_question() { # ... while it waits for an answer
  start; echo y > "$T/answer"; TTYF="$T/answer" gone 'ask "Apply these changes?" y' --profile "$A" --profile "$B"; check "the work directory goes away at the question: it was asked" test -e "$T/hit"
  assert_eq "... it stops with one message" "1|1" "$RC|$(errors)"; case "$OUT" in *"claude-kit: error: the work directory of this run, $T/tmp/claude-kit-work."*"was removed or emptied while it ran. Run this again. Nothing was changed."*) pass "... that says why and what to do" ;; *) fail "... that says why and what to do" "$OUT" ;; esac
  assert_tree_same "... which is so" "$now" "$(tree "$H")"
}

# ---------------------------------------------------------------- the journal is all that shows that a run of 0.2.0 was killed. Whatever ends it must keep that
killed_020() {
  start; "$REAL_JQ" 'del(.customs, .installed_hooks)' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"
  "$REAL_JQ" -c '{rec: "run", version: .version, kit_home: .kit_home, mode: .mode, primary: "", share: "", no_cli: false, bin_dir: "", profiles: .profiles}' "$KH/state/install.json" > "$KH/state/journal.jsonl"
  rm -rf "$T/installed"; cp -RPp "$H" "$T/installed"; now=$(tree "$H"); mine=none; core --doctor; assert_has "$1: doctor says so before" "$OUT" "did not finish"
}
folded() { # what the next run does: install | uninstall
  local n do=("${args[@]}"); killed_020 "0.2.0 killed, next $1"; if [ "$1" = install ]; then do=("${args[@]}"); else do=(--uninstall --yes); fi
  stop TERM 0 none 0 "${do[@]}"; n=$(grep -n "^rm .*$KH/state/journal.jsonl" "$T/log" | head -n 1 | cut -d: -f1); check "0.2.0 killed, next $1: it folds the journal" test "${n:-0}" -gt 0
  for w in "TERM before" "TERM after" "KILL after"; do again; stop ${w% *} "$n" ${w#* } 0 "${do[@]}"; looked_at "0.2.0 killed, next $1 stopped ($w its journal is folded)"; done
  again; stop TERM $((n + 1)) before 0 "${do[@]}"; looked_at "0.2.0 killed, next $1 stopped (at the next command)"
}
by_name() { # "custom add <item>" writes to the same journal
  local s; killed_020 "0.2.0 killed, custom add"
  for s in TERM KILL; do
    again; printf '#!/bin/bash\n"%s" "$@"; rc=$?\ncase "$*" in *"rec: \\$r"*) kill -%s "$(/bin/cat "%s/pid")" ;; esac\nexit $rc\n' "$REAL_JQ" "$s" "$T" > "$T/ck/jq"; chmod +x "$T/ck/jq"
    stop $s 0 none 0 --custom add hooks/lessons-index; check "0.2.0 killed, custom add stopped by $s: stopped" test "$RC" != 0; rm -f "$T/ck/jq"
    core --doctor; assert_has "0.2.0 killed, custom add stopped by $s: doctor still says that the run did not finish" "$OUT" "did not finish"
    core --custom add --all; assert_eq "0.2.0 killed, custom add stopped by $s: --all is still refused" 1 "$RC"
  done
}

# ---------------------------------------------------------------- every command
sweep() { # install | update | uninstall, signal, installer options...
  local what="$1" sig="$2" n last do from=installed; shift 2; start "$@"; do=("${args[@]}"); [ "$what" != uninstall ] || do=(--uninstall --yes); [ "$what" != install ] || { from=fresh; now="$before"; }
  again $from; stop $sig 0 none 0 "${do[@]}"; finished=$(names); last=$(grep -c '' "$T/log"); n=1
  while [ "$n" -le "$last" ]; do for w in before after; do again $from; stop $sig $n $w 0 "${do[@]}"; [ "$RC" = 0 ] || looked_at "$what ${*:-independent}, $sig $w command $n: $(sed -n "${n}p" "$T/log" | cut -c1-150)"; done; n=$((n + 1)); done
  total "$what ${*:-independent}, $sig: every stop shows" 10
}
if [ "${KIT_TEST_SWEEP:-0}" = 1 ]; then
  side "sweep uninstall TERM" "sweep uninstall KILL" "sweep update TERM" "sweep update KILL" "sweep install TERM" "sweep install KILL" "sweep uninstall TERM --mode shared" "sweep uninstall KILL --mode shared" "sweep update TERM --mode shared" "sweep install KILL --mode shared"
else echo "SKIP stops at every command (set KIT_TEST_SWEEP=1)"; fi

assert_eq "each here-document that feeds a loop is checked" "" "$(grep -n 'done.*<<EOF' "$REPO/installer/setup-core.sh" "$REPO/bin/claude-kit" | sed 's/  *#[^#]*$//' | grep -v -e '; :; } <<EOF || no_temp$')"
assert_eq "each write to the temp directory is checked" "" "$(grep -n -e '> *"\$WORK' -e 'put[_a-z]* "\$WORK' "$REPO/installer/setup-core.sh" | grep -v '||')"
side "removal TERM" "removal KILL" unwritable "no_room uninstall" "no_room install" no_room_elsewhere temp_uninstall temp_ignored temp_install temp_custom temp_cli temp_unwritable at_question gone_at_end "steps install" "steps update" "steps uninstall" "steps add" "steps undo" "steps uninstall USR1" "mark_only uninstall" "mark_only update USR1" "whole_temp uninstall" "whole_temp update USR1" "folded install" "folded uninstall" by_name
finish

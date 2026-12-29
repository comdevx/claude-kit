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
# full <once|rest> <pattern> <args...>: the installer, with no room for the first command that matches, or from there on. LATE=1: that is the first one after
# it has written down that it has begun
full() {
  local how="$1" at="$2"; shift 2; rm -f "$T/hit"
  cat > "$T/full.sh" <<SH
trap '' XFSZ; set -T
trap 'case "\$BASH_COMMAND" in $at) [ -e "$T/hit" ] || { [ -n "${LATE:-}" ] && [ ! -e "$KH/.claude-kit-unfinished" ]; } || { : > "$T/hit"; D=\${#FUNCNAME[@]}; S=\$BASH_SUBSHELL; ulimit -S -f 0; } ;; *) [ $how = rest ] || [ \${#FUNCNAME[@]} -gt "\${D:-0}" ] || [ \$BASH_SUBSHELL -gt "\${S:-0}" ] || ulimit -S -f unlimited ;; esac' DEBUG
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
  start; for at in "*incomplete*" "*new/VERSION*" "*new/*UNFINISHED*" "*new/*SHIPPED*" "*managed*SENTINEL*"; do again; full once "$at" "${args[@]}"; assert_eq "update, no room for $at: it stops" 1 "$RC"; assert_tree_same "... and has changed nothing" "$now" "$(tree "$H")"; done
  # a record that cannot be read back must not be taken for an empty one
  again; full once "cp*old.json*" --custom add hooks/lessons-index; check "custom add, no room to fold the journal: it says so" test "$RC" = 1; core --custom add hooks/lessons-index; assert_eq "... and the record of the install is still whole" "0|2|hooks/lessons-index " "$RC|$("$REAL_JQ" '.profiles | length' "$KH/state/install.json")|$(records)"
  # a journal that ends in the middle of a line, as a full disk leaves it
  again; printf '{"rec":"created","type":"li' > "$KH/state/journal.jsonl"; core --custom add hooks/lessons-index; assert_eq "custom add after a half line in the journal: recorded" "0|hooks/lessons-index " "$RC|$(records)"
  again; full once "cp*-p*dst*" --uninstall --yes; assert_has "uninstall, no room for the user's files: it says so" "$OUT" "not everything could be undone"; assert_eq "... and leaves no half copy of them" "" "$(find "$H" -name '.claude-kit.tmp.*')"
  core --uninstall --yes; assert_eq "... with room again it gives the HOME back" "0|$before" "$RC|$(tree "$H" skip)"
  # what 0.2.0 left in the journal shows until it is folded, and that waits for room
  killed_020 "0.2.0 killed, no room"; full rest "*echo\ install*|mark_unfinished\ install*" "${args[@]}"; assert_eq "0.2.0 killed, no room to fold the journal: it stops" 1 "$RC"; assert_tree_same "... and has changed nothing" "$now" "$(tree "$H")"
}

# ---------------------------------------------------------------- the temp directory. The run works through lists that it writes there. One that is short or empty must end the
# run, not look like "nothing to do": before the first change, or so that the next run finishes it
no_temp() { # <label> <changed|unchanged>: what a run that could not write there says and leaves
  assert_eq "$1: it stops" 1 "$RC"; case "$OUT" in *"File too large"*) ;; *) fail "$1: with the real error" "$OUT" ;; esac
  case "$OUT" in *"cannot write to the temp directory"*"Make room there"*"set TMPDIR"*"run this again"*) pass "$1: it says what to do" ;; *) fail "$1: it says what to do" "$OUT" ;; esac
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
temp_uninstall() {
  start; echo edited >> "$KH/skills/recheck/SKILL.md"; sed 's/^<!-- claude-kit:end -->/my own line\
&/' "$A/CLAUDE.md" > "$T/c.md"; cat "$T/c.md" > "$A/CLAUDE.md"; "$REAL_JQ" --arg b "$A/x.backup" '.backups += [$b]' "$KH/state/install.json" > "$T/m.json"; cat "$T/m.json" > "$KH/state/install.json"; rm -rf "$T/installed"; cp -RPp "$H" "$T/installed"
  lists uninstall installed unchanged --uninstall --yes -- "*profiles.txt*" "printf*profiles.ok*" "*created.tsv*" "*orig.tsv*" "*dirs.txt*" "*kept.txt*"
  lists uninstall installed changed --uninstall --yes -- "*edited.txt*" "printf*kit.imports*" 'save\ \"\$2\"' "save*u.orig*|cp*ofile*" "*u.json*"; assert_has "uninstall: my own line is still there" "$(cat "$A/CLAUDE.md")" "my own line"
  ! here_files || lists uninstall installed changed --uninstall --yes -- "case*general*"
}
temp_install() {
  local ENVX="" shared; start; shared=(--profile "$B" --profile "$A" --yes --mode shared --primary "$A")      # (B first: only B has share records)
  lists install fresh unchanged "${args[@]}" -- "*settings.src*" 'save\ \"\$2\"'
  lists install fresh changed "${args[@]}" -- "*settings.src*" "save\ block|block_text*WORK*" 'save\ \"\$out\"'
  lists update installed changed "${args[@]}" -- "*prune.tsv*"
  ENVX="CLAUDE_KIT_FORCE_NO_SYMLINK=1"; again fresh; core "${shared[@]}"; assert_eq "setup: shared, with copies" 0 "$RC"; rm -rf "$T/shared"; cp -RPp "$H" "$T/shared"
  lists "update, shared" shared changed "${shared[@]}" -- "*resume.tsv*"; lists "from shared to independent" shared changed --profile "$B" --profile "$A" --yes -- "*import.tsv*"; ENVX=""
  again fresh; core "${shared[@]}"; rm "$B/settings.json"; echo '{"theme":"new"}' > "$B/settings.json"; rm -rf "$T/shared"; cp -RPp "$H" "$T/shared"; lists "update, shared, a file of my own" shared changed "${shared[@]}" -- "*aside.tsv*"
  ! here_files || lists install fresh changed "${args[@]}" -- "*MODE*=*shared*"
}
temp_custom() {
  local at; start; core --custom add hooks/lessons-index --profile "$A"; assert_eq "setup: recorded" "0|hooks/lessons-index " "$RC|$(records)"; rm -rf "$T/recorded"; cp -RPp "$H" "$T/recorded"
  for at in "*dp.txt*" "*dc.tsv*"; do again; now=$(tree "$H"); full once "$at" --custom add --all; no_temp "custom add --all, no room for $at" unchanged; core --custom add --all; assert_eq "custom add --all, no room for $at: with room again it works" "0|hooks/lessons-index " "$RC|$(records)"; done
  here_files || return 0
  "$REAL_JQ" '.hooks |= map_values(map(.hooks |= map(select(.command | contains("lessons-index.sh") | not))) | map(select(.hooks | length > 0)))' "$B/settings.json" > "$T/s.json" && cat "$T/s.json" > "$B/settings.json"; rm -rf "$T/installed"; cp -RPp "$H" "$T/installed"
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

assert_eq "each here-document that feeds a loop is checked" "" "$(grep -n 'done.*<<EOF' "$REPO/installer/setup-core.sh" "$REPO/bin/claude-kit" | sed 's/  *#[^#]*$//' | grep -v -e '; :; } <<EOF || no_temp$' -e '; :; } <<EOF | save [a-z.]*$')"
assert_eq "each write to the temp directory is checked" "" "$(grep -n '> *"\$WORK' "$REPO/installer/setup-core.sh" | grep -v '||')"
side "removal TERM" "removal KILL" unwritable "no_room uninstall" "no_room install" no_room_elsewhere temp_uninstall temp_install temp_custom temp_cli temp_unwritable "folded install" "folded uninstall" by_name
finish

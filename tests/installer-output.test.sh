#!/bin/bash
# Output that cannot be written (closed, a log on a full disk, a reader that is gone) must never change what the installer does. bash 3.2 keeps a text that a
# builtin could not write and puts it in front of all that the shell writes next: every path that comes out of a $( ) was wrong then, and an uninstall removed the kit
# home and left the hooks and the links. So for each way to lose the output: the work is done to its end as with a good output, and exit 0 says so.
# And whatever is wrong with the lists of a run: the kit home stays until the links, the hooks, the originals and the edited items are really taken care of.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/installer-lib.sh"
case "${OSTYPE:-}" in msys*|cygwin*) echo "SKIP output that cannot be written needs POSIX signals and limits"; finish; exit $? ;; esac

# the kit with two skills, so that a run has few commands
PAY="$T/pay"; mkdir -p "$PAY/skills"; for d in installer hooks rules bin commands agents skills/recheck skills/jobs-review; do cp -R "$REPO/$d" "$PAY/$d"; done; echo 9.9.9-test > "$PAY/VERSION"
core() { XENV="CLAUDE_KIT_PAYLOAD_DIR=$PAY ${ENVX:-}" run_in "$BASH_BIN" "$PAY/installer/setup-core.sh" "$@"; }
alone() { T="$1"; mkdir -p "$T/tmp"; }
check() { local n="$1"; shift; if "$@"; then pass "$n"; else fail "$n" "$* -- $(printf '%s' "$OUT" | tail -n 4)"; fi; }
again() { rm -rf "$H"; cp -RPp "$T/$1" "$H"; }
# start: $T/fresh (before the kit), $T/installed (with a skill that the user edited, and one hook removed) and $T/recorded (that hook recorded as a customisation)
start() {
  new_home home; A="$H/.claude"; B="$H/.claude-b x"; mkdir -p "$A" "$B"; args=(--profile "$A" --profile "$B" --yes)
  echo '{"theme":"a"}' > "$A/settings.json"; echo '{"theme":"b"}' > "$B/settings.json"; echo mine > "$A/CLAUDE.md"; before=$(tree "$H"); cp -RPp "$H" "$T/fresh"
  core "${args[@]}"; assert_eq "setup: installed" 0 "$RC"; echo edited >> "$KH/skills/recheck/SKILL.md"
  "$REAL_JQ" '.hooks |= map_values(map(.hooks |= map(select(.command | contains("lessons-index.sh") | not))) | map(select(.hooks | length > 0)))' "$A/settings.json" > "$T/s.json" && cat "$T/s.json" > "$A/settings.json"
  cp -RPp "$H" "$T/installed"; core --custom add hooks/lessons-index; assert_eq "setup: recorded" 0 "$RC"; cp -RPp "$H" "$T/recorded"
}
actions() { # sets do and from
  case "$1" in install) from=fresh; do=("${args[@]}") ;; update) from=installed; do=("${args[@]}") ;; uninstall) from=installed; do=(--uninstall --yes) ;;
    "custom add") from=installed; do=(--custom add hooks/lessons-index) ;; "custom undo") from=recorded; do=(--custom undo hooks/lessons-index) ;; esac
}
# state: all that a run leaves, without what differs from run to run
state() {
  tree "$H" | sed -E '/^F \.\/\.claude-kit\//s/ [0-9]+ [0-9]+$//; s#\.claude-kit-backups/[-0-9]+#.claude-kit-backups/N#'
  "$REAL_JQ" -c '[.customs, (.profiles | length), (.created | length), (.originals | length)]' "$KH/state/install.json" 2>/dev/null
}
dead_links() { find "$H" -type l | while IFS= read -r l; do [ -e "$l" ] || echo "$l"; done; }
hooks_left() { grep -rsh -c '/hooks/.*\.sh' "$A/settings.json" "$B/settings.json" | awk '{ n += $1 } END { print n + 0 }'; }

# lost <how> <args...>: the installer (PROG: another program) with an output that is lost in that way -> RC; what could be written: $T/got
go() { (mkdir -p "$T/cwd"; cd "$T/cwd" && env -i HOME="$H" PATH="$JQ_PATH" TMPDIR="$T/tmp" LANG=C CLAUDE_KIT_HOME="$KH" CLAUDE_KIT_TTY="${TTYF:-none}" CLAUDE_KIT_ASSUME_RUNNING=0 CLAUDE_KIT_PAYLOAD_DIR="$PAY" ${ENVX:-} "$BASH_BIN" "${PROG:-$PAY/installer/setup-core.sh}" "$@" < /dev/null); echo "$?" > "$T/rc"; }
no_reader() { until [ -e "$T/gone" ]; do sleep 0.02; done; go "$@"; }
lost() {
  local how="$1"; shift; rm -f "$T/rc" "$T/gone"; : > "$T/got"
  case "$how" in
    "stdout closed") go "$@" 2> "$T/got" >&- ;;
    "stderr closed") go "$@" > "$T/got" 2>&- ;;     # (the env of Ubuntu 26.04 opens it on /dev/null; case "closed" goes without env)
    "stderr on /dev/null") go "$@" > "$T/got" 2>/dev/null ;;
    "both closed") go "$@" >&- 2>&- ;;
    # a file that cannot grow: the place to write is behind the limit. Nothing is ever written there
    "a full log") { dd if=/dev/null bs=1024 seek=65536 conv=notrunc 2>/dev/null; (ulimit -f 20480; go "$@" 2>&1); } > "$T/log" ;;
    "a full log, XFSZ ignored") { dd if=/dev/null bs=1024 seek=65536 conv=notrunc 2>/dev/null; (trap '' XFSZ; ulimit -f 20480; go "$@" 2>&1); } > "$T/log" ;;
    "no reader") no_reader "$@" 2>&1 | { exec < /dev/null; : > "$T/gone"; } ;;
    "no reader, PIPE ignored") (trap '' PIPE; no_reader "$@" 2>&1) | { exec < /dev/null; : > "$T/gone"; } ;;
    "stderr without a reader") (trap '' PIPE; no_reader "$@" 2>&1 > "$T/got") | { exec < /dev/null; : > "$T/gone"; } ;;
    "a reader that ends early") go "$@" 2>&1 | head -n 2 > "$T/got" ;;
  esac
  RC=$(cat "$T/rc"); OUT=$(cat "$T/got")
}
works() { # <how...>: every action does the same work as with a good output
  local how="$*" what do from good next; start
  for what in install update uninstall "custom add" "custom undo"; do
    actions "$what"; again $from; core "${do[@]}"; good="$RC|$(state)"; core "${do[@]}"; next="$RC|$(state)"; rm -rf "$T/cwd"
    again $from; lost "$how" "${do[@]}"; check "$what, $how: all is done, exit 0" test "$RC|$(state)" = "$good"; [ "$RC" = 0 ] || echo "# exit $RC"
    [ "$from" = fresh ] || [ "$from" = recorded ] || assert_eq "$what, $how: the edited skill is still there" yes "$(grep -rqs '^edited' "$H" && echo yes)"
    assert_eq "$what, $how: no dead link, and nothing in the current or the temp directory" "||" "$(dead_links)|$(ls -A "$T/cwd")|$(ls -A "$T/tmp")"
    [ "$what" != uninstall ] || assert_eq "$what, $how: no hook and no kit home is left, my text is" "0|gone|mine" "$(hooks_left)|$( [ -e "$KH" ] && echo there || echo gone)|$(cat "$A/CLAUDE.md")"
    core "${do[@]}"; check "$what, $how: the same command again does what it does after a good run" test "$RC|$(state)" = "$next"
  done
  # what goes wrong still shows in the exit code
  again installed; echo '{' > "$KH/state/install.json"; now=$(tree "$H"); lost "$how" --uninstall --yes; assert_eq "a damaged record, $how: exit 1" 1 "$RC"; assert_tree_same "... and nothing was changed" "$now" "$(tree "$H")"
}
only_output() { # there is nothing but the output: a closed one is not wanted, but one that cannot be written is an error
  local how do; start
  for how in "stdout closed|0" "both closed|0" "a full log|1" "no reader|1" "no reader, PIPE ignored|1"; do for do in --status --list-profiles "--custom list" "${args[*]:4} --profile ~/.claude --dry-run"; do
    lost "${how%|*}" $do; assert_eq "$do, ${how%|*}: exit ${how#*|}" "${how#*|}" "$RC"; done; done
  assert_tree_same "... and nothing was changed" "$(again_tree recorded)" "$(tree "$H")"
}
again_tree() { (cd "$T" && tree "$1"); }
says_so() { # when one of the two still works, it says that the other does not
  start; again installed; lost "stderr without a reader" --uninstall --yes; assert_has "stderr is lost: stdout has the messages" "$OUT" "claude-kit was removed"
  # stdout without a reader, stderr works
  again installed; rm -f "$T/gone"; (trap '' PIPE; no_reader --uninstall --yes 2> "$T/got") | { exec < /dev/null; : > "$T/gone"; }; OUT=$(cat "$T/got")
  assert_eq "stdout is lost: stderr says so, once, and nothing else" "claude-kit: warning: a part of the output could not be written. The work was done all the same." "$OUT"
}
bash_itself() { # a message that bash prints on its own (here: cd fails) must not end the run half-way either
  local how; start; PROG="$T/probe.sh"; echo '. "$1"; setup_paths; cd /nonexistent; exit 7' > "$PROG"
  for how in "no reader" "no reader, PIPE ignored" "a full log" "a full log, XFSZ ignored" "both closed"; do ENVX=CLAUDE_KIT_LIB_ONLY=1 lost "$how" "$PAY/installer/setup-core.sh"; assert_eq "a message of bash itself, $how: the run goes on" 7 "$RC"; done; PROG=""
}
closed() { # a closed descriptor would be given to the next file or pipe, and messages would become data (every bash)
  local f; start
  for f in "$PAY/installer/setup-core.sh" "$PAY/bin/claude-kit" "$REPO/installer/install.sh.tmpl"; do
    { sed -E '/^(SCRIPT_DIR=|no_temp\(\)|kit_no_temp\(\))/,$d' "$f"; echo 'for d in 0 1 2; do [ /dev/fd/$d -ef /dev/null ] && printf "$d " >> "$1"; done; x=$(echo value; cd /nonexistent); echo "[$x]" >> "$1"'; } > "$T/top.sh"
    : > "$T/open"; "$BASH_BIN" "$T/top.sh" "$T/open" <&- >&- 2>&-; "$BASH_BIN" "$T/top.sh" "$T/open" < "$T/top.sh" >&- 2>&-
    assert_eq "${f##*/}: closed descriptors become /dev/null, and a message does not become data" "0 1 2 [value]|1 2 [value]|" "$(tr '\n' '|' < "$T/open")"
  done
}
question() { # nobody can answer a question that is not shown
  local how; start; printf 'y\n' > "$T/answer"
  # claude-kit and install.sh open a closed stderr on /dev/null before the installer starts
  again installed; now=$(tree "$H"); PROG="$KH/bin/claude-kit" TTYF="$T/answer" lost "stderr closed" uninstall; assert_eq "the question of claude-kit uninstall, stderr closed: exit 1" 1 "$RC"; assert_tree_same "... and nothing was changed" "$now" "$(tree "$H")"
  for how in "stderr closed" "stderr on /dev/null" "both closed" "stderr without a reader" "a full log"; do
    again installed; now=$(tree "$H"); TTYF="$T/answer" lost "$how" --uninstall; assert_eq "the question of the uninstall, $how: exit 1" 1 "$RC"; assert_tree_same "... and nothing was changed" "$now" "$(tree "$H")"
    again fresh; now=$(tree "$H"); TTYF="$T/answer" lost "$how" --profile "$A"; assert_eq "the question of the install, $how: exit 1" 1 "$RC"; assert_tree_same "... and nothing was changed" "$now" "$(tree "$H")"
  done
  again installed; TTYF="$T/answer" lost "stdout closed" --uninstall; assert_eq "the question, stdout closed: it is on stderr, and the answer counts" "0|gone" "$RC|$( [ -e "$KH" ] || echo gone)"
  XENV="CLAUDE_KIT_LIB_ONLY=1" run_in "$BASH_BIN" -c '. "$1"; UNSEEN=1; TTY_OK=1; a() { ask q $1 && echo yes || echo no; }; a y; a n; STARTED=x; a y; a n' _ "$PAY/installer/setup-core.sh"
  assert_eq "a question that is not shown: no, but once the work has begun its default" "no no yes no" "$(echo $OUT)"
}

# ---------------------------------------------------------------- the reason: after no command does the shell hold a text that it could not write (bash 3.2)
# x=$(:) gives such a text back. So this finds each new "printf" or "echo" that prints by itself and not through out
holds() {
  local do; start; [ "${BASH_VERSINFO[0]}" = 3 ] || { echo "SKIP this shell does not keep what it cannot write"; return; }
  cat > "$T/holds.sh" <<SH
set -T; trap 'H_X=\$(:); if [ "\${#H_X}" -gt "\${H_N:-0}" ]; then /bin/sh -c "echo \"\\\$1\" >> \"\\\$2\"" _ "\${H_F:-main}: \${H_C:-}" "$T/held"; fi; H_N=\${#H_X}; H_C=\$BASH_COMMAND; H_F=\${FUNCNAME[0]:-}' DEBUG
SH
  printf '1\nn\n' > "$T/answer"; : > "$T/held"
  held() { local l="$1"; shift; ENVX="BASH_ENV=$T/holds.sh" lost "no reader, PIPE ignored" "$@"; assert_eq "$l: the shell never holds a text that it could not write" "" "$(sort "$T/held" | uniq -c | head -n 5)"; : > "$T/held"; }
  PROG="$T/probe.sh"; echo 'printf "not written\n"; :' > "$PROG"; ENVX="BASH_ENV=$T/holds.sh" lost "no reader, PIPE ignored"; PROG=""; assert_has "the check itself works" "$(cat "$T/held")" "not written"; : > "$T/held"
  again fresh; TTYF="$T/answer" held "the menu"; held install "${args[@]}"; again recorded; held status --status; held "the list" --list-profiles; held doctor --doctor; held "a wrong option" --nonsense; held "custom, a wrong name" --custom add skills/nonsense
  sed 's/^{/{,/' "$B/settings.json" > "$T/s.json"; cat "$T/s.json" > "$B/settings.json"; held "an uninstall with warnings" --uninstall --yes; assert_eq "... which it could not finish" 1 "$RC"
}

# ---------------------------------------------------------------- the second barrier: the disk is looked at before the kit home is removed
# wrong_list <command> <file>: the uninstall, and that list is empty from that command on
wrong_list() {
  printf 'set -T; trap '\''case "$BASH_COMMAND" in "%s"*) : > "$WORK/%s" ;; esac'\'' DEBUG\n' "$1" "$2" > "$T/wrong.sh"
  again installed; ENVX="BASH_ENV=$T/wrong.sh" core --uninstall --yes
}
stays() { # <label> <what is left>: the kit home and all that it needs are still there, and the next uninstall finishes
  assert_eq "$1: exit 1, the kit home stays" "1|there" "$RC|$( [ -f "$KH/state/install.json" ] && [ -d "$KH/hooks" ] && echo there)"; assert_has "$1: it says what is left" "$OUT" "$2"
  assert_eq "$1: no dead link, the edited skill is there" "|yes" "$(dead_links)|$(grep -rqs '^edited' "$H" && echo yes)"; core --doctor; assert_has "$1: doctor says that it did not finish" "$OUT" "did not finish"
}
finishes() { core --uninstall --yes; assert_eq "$1: the next uninstall finishes" "0|$before|0" "$RC|$(tree "$H" skip)|$(hooks_left)"; assert_eq "$1: ... and keeps the edited skill" yes "$(grep -rqs '^edited' "$H" && echo yes)"; }
barrier() {
  start
  wrong_list 'save_edited_items' created.tsv; stays "no list of the links" "the kit's link ~/.claude"; finishes "no list of the links"
  printf 'set -T; trap '\''case "$BASH_COMMAND" in "save_edited_items"*) : > "$WORK/orig.tsv"; : > "$WORK/profiles.ok" ;; esac'\'' DEBUG\n' > "$T/wrong.sh"; again installed; ENVX="BASH_ENV=$T/wrong.sh" core --uninstall --yes
  stays "no list of the files" "is still there"; finishes "no list of the files"
  echo 'cp() { case "$*" in "-Rp "*"/skills/recheck "*) return 0 ;; esac; command cp "$@"; }' > "$T/wrong.sh"; again installed; now=$(tree "$H" skip); ENVX="BASH_ENV=$T/wrong.sh" core --uninstall --yes
  stays "the edited skill was not copied" "your edited skills/recheck is not in any .claude-kit-backups"; finishes "the edited skill was not copied"
  again installed; ENVX="BASH_ENV=$T/wrong.sh" core "${args[@]}"; assert_eq "update, the edited skill was not copied: exit 1, it is still in the kit home" "1|1" "$RC|$(grep -c '^edited' "$KH/skills/recheck/SKILL.md")"
  # a settings.json that nobody can read: its hooks would call scripts that are gone
  again installed; cp "$B/settings.json" "$T/good.json"; sed 's/^{/{,/' "$T/good.json" > "$B/settings.json"; core --uninstall --yes; stays "a damaged settings.json" "~/.claude-b x/settings.json still names claude-kit hooks, and it is not valid JSON"
  cat "$T/good.json" > "$B/settings.json"; finishes "a damaged settings.json, repaired"
  # an original that was set aside and is not put back (Shared mode)
  new_home shared; A="$H/.claude"; B="$H/.claude-b x"; mkdir -p "$A" "$B/skills/own"; echo '{"theme":"a"}' > "$A/settings.json"; echo '{"theme":"b"}' > "$B/settings.json"; echo x > "$B/skills/own/SKILL.md"; before=$(tree "$H")
  core --profile "$A" --profile "$B" --mode shared --primary "$A" --yes; assert_eq "setup: Shared mode" 0 "$RC"
  echo 'mv() { case "$1" in *.backup*) return 0 ;; esac; command mv "$@"; }' > "$T/wrong.sh"; ENVX="BASH_ENV=$T/wrong.sh" core --uninstall --yes; assert_eq "an original that was not put back: exit 1, the kit home stays" "1|there" "$RC|$( [ -f "$KH/state/install.json" ] && echo there)"
  assert_has "... it says which" "$OUT" "your original ~/.claude-b x/"; core --uninstall --yes; assert_eq "... and the next uninstall puts it back" "0|$before" "$RC|$(tree "$H" skip)"
}

# ---------------------------------------------------------------- a signal leaves no temporary file, also when a second one comes during the clean-up
no_temp_left() { # <signal>: the first one while a file is written, the second one goes to the rm that takes away the work directory (as to all of a process group)
  start; cat > "$T/wrong.sh" <<SH
set -T; trap 'case "\$BASH_COMMAND" in "cat \"\\\$src\""*) kill -$1 \$\$ ;; esac' DEBUG
rm() { case "\$*" in *claude-kit-work.*) /bin/sh -c 'kill -$1 \$\$; exec /bin/rm "\$@"' _ "\$@" ;; *) command rm "\$@" ;; esac; }
SH
  again fresh; ENVX="BASH_ENV=$T/wrong.sh" core "${args[@]}"; check "$1, and once more during the clean-up: stopped" test "$RC" != 0; assert_eq "$1: no temporary file is left" "|" "$(find "$H" -name '.claude-kit.tmp.*')|$(ls -A "$T/tmp")"
  core "${args[@]}"; assert_eq "$1: the next run finishes" 0 "$RC"
}

assert_eq "no builtin of the installer prints to stderr by itself" "" "$(grep -nE '(printf|echo) [^|]*>&2' "$REPO/installer/setup-core.sh" "$REPO/bin/claude-kit" "$REPO/installer/install.sh.tmpl" | grep -v 'kit_die()\|^[^:]*:[0-9]*: *#')"
side "works stdout closed" "works stderr closed" "works both closed" "works a full log" "works a full log, XFSZ ignored" "works no reader" "works no reader, PIPE ignored" "works a reader that ends early" only_output says_so bash_itself closed question holds barrier "no_temp_left TERM" "no_temp_left HUP"
finish

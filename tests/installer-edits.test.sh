#!/bin/bash
# What the user changed is not lost, and what an older kit left behind is said:
#   - an edit made through a kit link (it lands in the kit home) is saved and reported before an update
#     replaces the kit home or an uninstall removes it
#   - Cursor hooks of a 0.1.x kit are named by update, doctor and uninstall; the file itself is the user's
#   - a kit home path that would run code inside the hook commands is refused
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/installer-lib.sh"
build_dist
case "${OSTYPE:-}" in msys*|cygwin*) LINKS=0 ;; *) LINKS=1 ;; esac      # no links there, so nothing edits the kit home

payload() { # <dir> <version>: a payload made from the source tree
  rm -rf "$1"; mkdir -p "$1"; for d in installer hooks rules bin commands agents skills; do cp -R "$REPO/$d" "$1/"; done; printf '%s\n' "$2" > "$1/VERSION"
}
update() { XENV="CLAUDE_KIT_PAYLOAD_DIR=$T/next" run_in "$BASH_BIN" "$T/next/installer/setup-core.sh" --all --yes "$@"; }
kept() { ls -d "$P"/.claude-kit-backups/*/"$1" 2>/dev/null; }          # backups of an item
kept_n() { kept "$1" | wc -l | tr -d ' '; }
payload "$T/next" 9.9.10-test; printf '\nnew in the next release\n' >> "$T/next/skills/fable-loop/SKILL.md"

if [ "$LINKS" = 1 ]; then
  # -------------------------------------------------------------- an update
  new_home "edits home"; P="$H/.claude"; mkdir -p "$P"; printf '{}\n' > "$P/settings.json"; before=$(tree "$H")
  run_inst --all --yes
  run_inst --all --yes
  assert_eq "no edits: a re-run saves nothing" 0 "$(ls "$P/.claude-kit-backups" 2>/dev/null | while read -r d; do ls "$P/.claude-kit-backups/$d"; done | grep -cE '^(skills|commands|agents)$')"
  echo 'MY SKILL EDIT' >> "$P/skills/recheck/SKILL.md"
  echo 'my notes' > "$P/skills/recheck/notes of mine.md"
  echo 'MY AGENT EDIT' >> "$P/agents/verifier.md"
  echo 'MY COMMAND EDIT' >> "$P/commands/test-audit.md"
  cp "$T/next/skills/fable-loop/SKILL.md" "$KH/skills/fable-loop/SKILL.md"          # already what the next release ships
  touch "$P/skills/fable-judge/SKILL.md"; : > "$P/skills/fable-judge/.DS_Store"     # touched, not changed
  t1=$(tree "$H")
  update --dry-run
  assert_has "edits: dry run says the skill will be saved" "$OUT" "keep your edited skills/recheck"
  assert_tree_same "edits: dry run changes nothing" "$t1" "$(tree "$H")"
  update
  assert_eq "edits: update exit 0" 0 "$RC"
  assert_eq "edits: the edited skill is saved" "MY SKILL EDIT" "$(tail -n 1 "$(kept skills/recheck)/SKILL.md" 2>/dev/null)"
  assert_eq "edits: with the file added to it" "my notes" "$(cat "$(kept skills/recheck)/notes of mine.md" 2>/dev/null)"
  assert_eq "edits: the edited agent is saved" "MY AGENT EDIT" "$(tail -n 1 "$(kept agents/verifier.md)" 2>/dev/null)"
  assert_eq "edits: the edited command is saved" "MY COMMAND EDIT" "$(tail -n 1 "$(kept commands/test-audit.md)" 2>/dev/null)"
  for it in skills/recheck agents/verifier.md commands/test-audit.md; do assert_has "edits: $it is reported with its place" "$OUT" "keep your edited $it as ~/.claude/.claude-kit-backups/"; done
  assert_not_has "edits: the kit's own content is back" "$(cat "$P/skills/recheck/SKILL.md")" "MY SKILL EDIT"
  assert_eq "edits: what the release ships anyway is not saved" 0 "$(kept_n skills/fable-loop)"
  assert_eq "edits: an unchanged skill is not saved" 0 "$(kept_n skills/fable-judge)"
  update
  assert_eq "edits: the next update saves nothing more" "1 1 1" "$(kept_n skills/recheck) $(kept_n agents/verifier.md) $(kept_n commands/test-audit.md)"

  # -------------------------------------------------------------- an uninstall
  echo 'EDIT BEFORE UNINSTALL' >> "$P/skills/recheck/SKILL.md"
  run_cli uninstall --yes
  assert_eq "edits, uninstall: exit 0" 0 "$RC"
  assert_has "edits, uninstall: the last line does not call the saved edits disposable" "$OUT" "except items you edited"
  assert_has "edits, uninstall: reported" "$OUT" "keep your edited skills/recheck"
  grep -rqs 'EDIT BEFORE UNINSTALL' "$P/.claude-kit-backups" && pass "edits, uninstall: saved" || fail "edits, uninstall: saved" "$(find "$P" | head)"
  assert_tree_same "edits, uninstall: HOME as before, backups aside" "$before" "$(tree "$H" skip)"

  # -------------------------------------------------------------- a kit home without the checksum list (0.1.x)
  new_home "edits old"; P="$H/.claude"; mkdir -p "$P"; printf '{}\n' > "$P/settings.json"
  run_inst --all --yes
  chmod 755 "$KH/state"; run_inst --all --yes
  assert_empty "the state directory of an older install is made private" "$(find "$KH/state" -maxdepth 0 \( -perm -040 -o -perm -010 -o -perm -004 -o -perm -001 \))"
  rm -f "$KH/.claude-kit-shipped"
  find "$KH/skills" "$KH/commands" "$KH/agents" -type f -exec touch -t 202001010000 {} +; touch -t 202001010001 "$KH/.claude-kit-home"
  echo 'EDIT IN AN OLD INSTALL' >> "$P/skills/recheck/SKILL.md"
  update
  assert_eq "edits, older kit: the edited skill is saved" "EDIT IN AN OLD INSTALL" "$(tail -n 1 "$(kept skills/recheck)/SKILL.md" 2>/dev/null)"
  assert_eq "edits, older kit: nothing else is" 1 "$(find "$P/.claude-kit-backups" -mindepth 3 -maxdepth 3 | grep -cE '/(skills|commands|agents)/')"

  # -------------------------------------------------------------- the edit cannot be saved: the kit home stays
  if [ "$(id -u)" != 0 ]; then
    new_home "edits full"; P="$H/.claude"; mkdir -p "$P"; printf '{}\n' > "$P/settings.json"
    run_inst --all --yes
    echo 'EDIT TO KEEP' >> "$P/skills/recheck/SKILL.md"
    mkdir -p "$P/.claude-kit-backups"; chmod a-w "$P/.claude-kit-backups"; update; chmod u+w "$P/.claude-kit-backups"
    [ "$RC" -ne 0 ] && pass "edits, not savable: the update stops" || fail "edits, not savable: the update stops" "$OUT"
    assert_eq "edits, not savable: the edit is still in place" "EDIT TO KEEP" "$(tail -n 1 "$P/skills/recheck/SKILL.md")"
  fi
else
  echo "SKIP edits through links (copies on this platform)"
fi

# ---------------------------------------------------------------- Cursor hooks of a 0.1.x kit
new_home "cursor left"; P="$H/.claude"; mkdir -p "$P" "$H/.cursor"; printf '{}\n' > "$P/settings.json"
hooks='{"version":1,"hooks":{"stop":[{"command":"bash \"'$KH'/cursor/hooks/stop-gate.sh\""},{"command":"bash my-own.sh"}],"afterFileEdit":[{"command":"bash \"'$KH'/cursor/hooks/record-edit.sh\""}]}}'
printf '%s\n' "$hooks" > "$H/.cursor/hooks.json"; c1=$(cksum < "$H/.cursor/hooks.json")
cursor_record() { "$REAL_JQ" --arg p "$H/.cursor/hooks.json" '.originals += [{path: $p, backup: null, kind: "cursor"}]' "$KH/state/install.json" > "$T/m.json" && cp "$T/m.json" "$KH/state/install.json"; }
run_inst --all --yes
assert_not_has "cursor: a file the kit never recorded is not mentioned" "$OUT" "Cursor"
cursor_record
run_inst --all --yes --dry-run
assert_has "cursor: dry run names the file" "$OUT" "no longer supports Cursor. ~/.cursor/hooks.json"
run_inst --all --yes
assert_eq "cursor: update exit 0" 0 "$RC"
assert_has "cursor: update names the file and how many commands" "$OUT" "~/.cursor/hooks.json still has 2 hook command(s)"
assert_has "cursor: update says what to delete and what to keep" "$OUT" "contains \"$KH/cursor/hooks/\""
assert_has "cursor: the user's own hooks stay" "$OUT" "keep your own"
run_cli doctor
[ "$RC" -ne 0 ] && pass "cursor: doctor reports a problem" || fail "cursor: doctor reports a problem" "$OUT"
assert_has "cursor: doctor names the file" "$OUT" "~/.cursor/hooks.json"
assert_eq "cursor: the file is untouched" "$c1" "$(cksum < "$H/.cursor/hooks.json")"
printf '{"version":1,"hooks":{"stop":[{"command":"bash my-own.sh"}]}}\n' > "$H/.cursor/hooks.json"      # the user follows the advice
run_cli doctor; assert_eq "cursor: doctor is content once the entries are gone" 0 "$RC"
run_inst --all --yes; assert_not_has "cursor: and update is silent" "$OUT" "Cursor"
printf '%s\n' "$hooks" > "$H/.cursor/hooks.json"
run_inst --uninstall --yes
assert_has "cursor: uninstall names the file" "$OUT" "~/.cursor/hooks.json still has 2 hook command(s)"
assert_eq "cursor: uninstall leaves the file untouched" "$c1" "$(cksum < "$H/.cursor/hooks.json")"

# ---------------------------------------------------------------- the kit home path lands inside "..." in the hook commands
new_home "kit path"; P="$H/.claude"; mkdir -p "$P"; printf '{}\n' > "$P/settings.json"; before=$(tree "$H")
KH="$H/kit \`touch $T/ran\`" run_inst --all --yes
[ "$RC" -ne 0 ] && pass "kit home with a backtick: refused" || fail "kit home with a backtick: refused" "$OUT"
assert_tree_same "kit home with a backtick: nothing changed" "$before" "$(tree "$H")"
[ ! -e "$T/ran" ] && pass "kit home with a backtick: nothing ran" || fail "kit home with a backtick: nothing ran" "ran"

# ---------------------------------------------------------------- Shared mode without symlinks: the dry run tells the truth
new_home "dry copies"; P="$H/.claude"; Q="$H/.claude-two"; mkdir -p "$P" "$Q/skills/mine"; printf '{}\n' > "$P/settings.json"; printf '{}\n' > "$Q/settings.json"; echo x > "$Q/skills/mine/SKILL.md"
XENV="CLAUDE_KIT_FORCE_NO_SYMLINK=1" run_inst --profile "$P" --profile "$Q" --mode shared --yes --dry-run
assert_has "no symlinks: the dry run plans the junction the install makes" "$OUT" "junction ~/.claude-two/skills"
XENV="CLAUDE_KIT_FORCE_NO_SYMLINK=1" run_inst --profile "$P" --profile "$Q" --mode shared --yes
assert_has "no symlinks: the install does the same" "$OUT" "junction ~/.claude-two/skills"
finish

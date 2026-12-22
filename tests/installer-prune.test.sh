#!/bin/bash
# A kit skill/command that is renamed or removed between releases: the update removes the links (or
# unmodified copies) the kit made for it, keeps anything the user put there, and drops the stale
# manifest entries so doctor stays clean. Payload 2 is the installed kit with items renamed.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/installer-lib.sh"
build_dist

OLD_S=fable-method; NEW_S=fable-method-renamed
OLD_C=test-audit.md; NEW_C=test-audit-renamed.md

# update_with_rename: re-runs the core from a payload that is the installed kit with the skill and command renamed
update_with_rename() {
  local pl="$T/payload2"
  rm -rf "$pl"; mkdir -p "$pl"
  cp -R "$KH/." "$pl/"; rm -rf "$pl/state" "$pl/.claude-kit-home" "$pl/VERSION"
  mv "$pl/skills/$OLD_S" "$pl/skills/$NEW_S"; mv "$pl/commands/$OLD_C" "$pl/commands/$NEW_C"
  XENV="CLAUDE_KIT_PAYLOAD_DIR=$pl CLAUDE_KIT_VERSION=9.9.10-test ${XENV0:-}" run_in "$BASH_BIN" "$pl/installer/setup-core.sh" --all --yes "$@"
}
manifest_has() { "$REAL_JQ" -e --arg p "$1" '(.created // []) | any(.path == $p)' "$KH/state/install.json" >/dev/null 2>&1; }

# ---------------------------------------------------------------- 1. renamed skill and command (links)
new_home "prune links"
run_inst --all --yes
assert_eq "links: first install ok" 0 "$RC"
P="$H/.claude"
[ -L "$P/skills/$OLD_S" ] && manifest_has "$P/skills/$OLD_S" && pass "links: old skill linked and recorded" || fail "links: old skill linked and recorded" "$(ls -l "$P/skills" | head -5)"
update_with_rename
assert_eq "links: update exit 0" 0 "$RC"
[ ! -e "$P/skills/$OLD_S" ] && [ ! -L "$P/skills/$OLD_S" ] && pass "links: old skill link removed" || fail "links: old skill link removed" "$(ls -l "$P/skills/$OLD_S")"
[ ! -e "$P/commands/$OLD_C" ] && [ ! -L "$P/commands/$OLD_C" ] && pass "links: old command link removed" || fail "links: old command link removed" "present"
assert_eq "links: new skill linked" "$KH/skills/$NEW_S" "$(readlink "$P/skills/$NEW_S")"
assert_eq "links: new command linked" "$KH/commands/$NEW_C" "$(readlink "$P/commands/$NEW_C")"
manifest_has "$P/skills/$OLD_S" && fail "links: no manifest entry for the old skill" "still recorded" || pass "links: no manifest entry for the old skill"
manifest_has "$P/commands/$OLD_C" && fail "links: no manifest entry for the old command" "still recorded" || pass "links: no manifest entry for the old command"
manifest_has "$P/skills/$NEW_S" && pass "links: new skill recorded" || fail "links: new skill recorded" "missing"
run_cli doctor
assert_eq "links: doctor exit 0" 0 "$RC"
assert_has "links: doctor all checks passed" "$OUT" "doctor: all checks passed"

# ---------------------------------------------------------------- 2. the user replaced the old link with their own directory
new_home "prune user dir"
run_inst --all --yes
P="$H/.claude"
rm -f "$P/skills/$OLD_S"; mkdir -p "$P/skills/$OLD_S"; printf 'mine\n' > "$P/skills/$OLD_S/SKILL.md"
# and a command link the user re-pointed at their own file
rm -f "$P/commands/$OLD_C"; ln -s "$T/my-command.md" "$P/commands/$OLD_C"
before=$(tree "$P/skills/$OLD_S")
update_with_rename
assert_eq "user dir: update exit 0" 0 "$RC"
assert_eq "user dir: own directory untouched" "$before" "$(tree "$P/skills/$OLD_S")"
assert_eq "user dir: own SKILL.md kept" "mine" "$(cat "$P/skills/$OLD_S/SKILL.md")"
assert_eq "user link: link to the user's file kept" "$T/my-command.md" "$(readlink "$P/commands/$OLD_C")"
manifest_has "$P/skills/$OLD_S" && fail "user dir: stale entry dropped" "still recorded" || pass "user dir: stale entry dropped"
manifest_has "$P/commands/$OLD_C" && fail "user link: stale entry dropped" "still recorded" || pass "user link: stale entry dropped"
run_cli doctor
assert_eq "user dir: doctor exit 0" 0 "$RC"

# ---------------------------------------------------------------- 3. the old link was already deleted by hand
new_home "prune deleted"
run_inst --all --yes
P="$H/.claude"
rm -f "$P/skills/$OLD_S"
run_cli doctor
[ "$RC" -ne 0 ] && pass "deleted: doctor flags the missing link before the re-run" || fail "deleted: doctor flags before" "$OUT"
update_with_rename
assert_eq "deleted: update exit 0" 0 "$RC"
manifest_has "$P/skills/$OLD_S" && fail "deleted: stale entry dropped" "still recorded" || pass "deleted: stale entry dropped"
run_cli doctor
assert_eq "deleted: doctor exit 0 after the re-run" 0 "$RC"
# the observed case: a dangling link left behind, then deleted by hand AFTER the update that did not prune it
# (manifest keeps an entry for a path that is gone); a plain re-run with the same payload clears it
"$REAL_JQ" --arg p "$P/skills/gone-skill" '.created += [{type: "link", path: $p, target: "x"}]' "$KH/state/install.json" > "$T/m.json" && cp "$T/m.json" "$KH/state/install.json"
run_cli doctor
[ "$RC" -ne 0 ] && pass "deleted: doctor fails on an entry whose path is gone" || fail "deleted: doctor fails on stale entry (setup)" "$OUT"
run_inst --all --yes
manifest_has "$P/skills/gone-skill" && fail "deleted: plain re-run drops the stale entry" "still recorded" || pass "deleted: plain re-run drops the stale entry"
run_cli doctor
assert_eq "deleted: doctor clean after the plain re-run" 0 "$RC"

# ---------------------------------------------------------------- 4. copies (no symlinks): unmodified removed, edited kept
new_home "prune copies"
XENV="CLAUDE_KIT_FORCE_NO_SYMLINK=1" run_inst --all --yes
assert_eq "copies: first install ok" 0 "$RC"
P="$H/.claude"
[ -d "$P/skills/$OLD_S" ] && [ ! -L "$P/skills/$OLD_S" ] && pass "copies: skill is a copy" || fail "copies: skill is a copy" "$(ls -ld "$P/skills/$OLD_S")"
printf 'edited\n' >> "$P/commands/$OLD_C"
XENV0="CLAUDE_KIT_FORCE_NO_SYMLINK=1" update_with_rename
assert_eq "copies: update exit 0" 0 "$RC"
[ ! -e "$P/skills/$OLD_S" ] && pass "copies: unmodified old skill copy removed" || fail "copies: unmodified old skill copy removed" "present"
[ ! -e "$P/commands/$OLD_C" ] && pass "copies: edited old command moved out of the profile" || fail "copies: edited command moved" "present"
assert_has "copies: edited copy kept in the backups dir" "$(find "$P/.claude-kit-backups" -name "$OLD_C" 2>/dev/null | head -1)" "$OLD_C"
manifest_has "$P/skills/$OLD_S" && fail "copies: stale entry dropped" "still recorded" || pass "copies: stale entry dropped"
run_cli doctor
assert_eq "copies: doctor exit 0" 0 "$RC"

finish

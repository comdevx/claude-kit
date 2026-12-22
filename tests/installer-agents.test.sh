#!/bin/bash
# Kit agents (agents/*.md) are installed like kit commands: linked or copied, shared, pruned, checked by
# doctor, removed by uninstall. A user's own agent file is never overwritten, moved or shadowed.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/installer-lib.sh"
build_dist

A=verifier.md; OTHERS="bug-hunter.md security-auditor.md"
recorded() { # path -> the record type, empty when not recorded
  "$REAL_JQ" -r --arg p "$1" '[(.created // [])[] | select(.path == $p) | .type] | last // ""' "$KH/state/install.json" 2>/dev/null
}
is_kit_link() { [ -L "$1" ] && [ "$(readlink "$1")" = "$KH/agents/$(basename "$1")" ]; }
check() { local n="$1"; shift; if "$@"; then pass "$n"; else fail "$n" "$(ls -la "$P/agents" 2>&1 | head -8)"; fi; }
# a payload that is the installed kit with verifier.md renamed (the frontmatter name stays the same)
update_renamed() {
  local pl="$T/payload-r"
  rm -rf "$pl"; mkdir -p "$pl"; cp -R "$KH/." "$pl/"; rm -rf "$pl/state" "$pl/.claude-kit-home" "$pl/VERSION"
  mv "$pl/agents/$A" "$pl/agents/checker.md"
  XENV="CLAUDE_KIT_PAYLOAD_DIR=$pl CLAUDE_KIT_VERSION=9.9.10-test ${XENV0:-}" run_in "$BASH_BIN" "$pl/installer/setup-core.sh" --all --yes
}

# ---------------------------------------------------------------- 1. links
new_home "agents links"; P="$H/.claude"; mkdir -p "$P"; printf '{}\n' > "$P/settings.json"
before=$(tree "$H")
run_inst --all --yes --dry-run
assert_has "links: dry run plans the agents dir" "$OUT" "~/.claude/agents"
assert_tree_same "links: dry run changes nothing" "$before" "$(tree "$H")"
run_inst --all --yes
assert_eq "links: install exit 0" 0 "$RC"
check "payload: the kit home has the agents" test -f "$KH/agents/$A"
for a in $A $OTHERS; do
  check "links: $a linked into the kit home" is_kit_link "$P/agents/$a"
  assert_eq "links: $a recorded" link "$(recorded "$P/agents/$a")"
done
assert_eq "links: the agents dir the kit made is recorded" dir "$(recorded "$P/agents")"
t1=$(tree "$P/agents"); run_inst --all --yes
assert_tree_same "links: re-run changes nothing" "$t1" "$(tree "$P/agents")"
run_cli doctor; assert_eq "links: doctor exit 0" 0 "$RC"
rm -f "$P/agents/$A"; run_cli doctor
check "links: doctor fails on a missing agent link" test "$RC" -ne 0
assert_has "links: doctor names the agent" "$OUT" "agents/$A"
run_inst --all --yes
check "links: re-run restores the link" is_kit_link "$P/agents/$A"
run_inst --uninstall --yes
assert_eq "links: uninstall exit 0" 0 "$RC"
assert_tree_same "links: uninstall leaves HOME byte-identical" "$before" "$(tree "$H" skip)"

# ---------------------------------------------------------------- 2. the user's own agent with the same file name
for m in links copies; do
  X=""; [ "$m" = copies ] && X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"
  new_home "agents own $m"; P="$H/.claude"; mkdir -p "$P/agents"; printf '{}\n' > "$P/settings.json"
  printf 'my own verifier\n' > "$P/agents/$A"; printf 'mine too\n' > "$P/agents/mine.md"
  before=$(tree "$H")
  XENV="$X" run_inst --all --yes
  assert_eq "own file ($m): install exit 0" 0 "$RC"
  assert_eq "own file ($m): untouched by install" "my own verifier" "$(cat "$P/agents/$A")"
  assert_has "own file ($m): reported as skipped" "$OUT" "SKIP agents/$A"
  assert_eq "own file ($m): not recorded" "" "$(recorded "$P/agents/$A")"
  check "own file ($m): the other kit agents are installed" test -e "$P/agents/bug-hunter.md"
  XENV="$X" run_inst --all --yes
  assert_eq "own file ($m): untouched by a re-run" "my own verifier" "$(cat "$P/agents/$A")"
  XENV0="$X" update_renamed
  assert_eq "own file ($m): untouched when the kit drops its agent" "my own verifier" "$(cat "$P/agents/$A")"
  run_cli doctor; assert_eq "own file ($m): doctor exit 0" 0 "$RC"
  XENV="$X" run_inst --uninstall --yes
  assert_tree_same "own file ($m): uninstall leaves HOME byte-identical" "$before" "$(tree "$H" skip)"
done

# ---------------------------------------------------------------- 3. the same agent name declared in a file with another name
new_home "agents own name"; P="$H/.claude"; mkdir -p "$P/agents/team"; printf '{}\n' > "$P/settings.json"
printf -- '---\r\nname: "verifier"\r\ndescription: mine\r\n---\r\nbody\r\n' > "$P/agents/team/qa check.md"
printf -- '---\nname: other\ndescription: mine\n---\nname: bug-hunter\n' > "$P/agents/other.md"
before=$(tree "$H")
run_inst --all --yes
assert_eq "own name: install exit 0" 0 "$RC"
check "own name: the kit agent is not added next to the user's" test ! -e "$P/agents/$A"
assert_has "own name: reported as skipped, naming the user's file" "$OUT" "agents/team/qa check.md"
check "own name: text outside the frontmatter does not count" is_kit_link "$P/agents/bug-hunter.md"
run_inst --uninstall --yes
assert_tree_same "own name: uninstall leaves HOME byte-identical" "$before" "$(tree "$H" skip)"
new_home "agents own name later"; P="$H/.claude"
run_inst --all --yes
rm -f "$P/agents/$A"; printf -- '---\nname: verifier\n---\nmine\n' > "$P/agents/qa.md"
run_inst --all --yes
check "own name: a kit link the user deleted in favour of their own agent stays deleted" test ! -e "$P/agents/$A"
run_cli doctor; assert_eq "own name: and its record is dropped (doctor exit 0)" 0 "$RC"

# ---------------------------------------------------------------- 4. the user replaced a kit link with their own file
new_home "agents replaced"; P="$H/.claude"
run_inst --all --yes
rm -f "$P/agents/$A"; printf 'replaced by me\n' > "$P/agents/$A"
run_inst --all --yes
assert_eq "replaced: kept by a re-run" "replaced by me" "$(cat "$P/agents/$A")"
update_renamed
assert_eq "replaced: kept when the kit drops its agent" "replaced by me" "$(cat "$P/agents/$A")"
run_inst --uninstall --yes
assert_eq "replaced: kept by uninstall" "replaced by me" "$(cat "$P/agents/$A")"

# ---------------------------------------------------------------- 5. copies (no symlinks)
new_home "agents copies"; P="$H/.claude"
XENV="CLAUDE_KIT_FORCE_NO_SYMLINK=1" run_inst --all --yes
for a in $A $OTHERS; do
  check "copies: $a is a regular file" test -f "$P/agents/$a" -a ! -L "$P/agents/$a"
  assert_eq "copies: $a recorded" copy "$(recorded "$P/agents/$a")"
done
printf 'my edit\n' >> "$P/agents/$A"; edited=$(cat "$P/agents/$A")
XENV="CLAUDE_KIT_FORCE_NO_SYMLINK=1" run_inst --all --yes
b=$(find "$P/.claude-kit-backups" -path "*/agents/$A" 2>/dev/null | head -1)
assert_eq "copies: an edited copy is kept in the backups dir" "$edited" "$(cat "$b" 2>/dev/null)"
check "copies: and the shipped agent is back" cmp -s "$KH/agents/$A" "$P/agents/$A"

# ---------------------------------------------------------------- 6. an agent the release renamed
for m in links copies; do
  X=""; [ "$m" = copies ] && X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"
  new_home "agents prune $m"; P="$H/.claude"
  XENV="$X" run_inst --all --yes
  XENV0="$X" update_renamed
  assert_eq "prune ($m): update exit 0" 0 "$RC"
  check "prune ($m): the old agent is gone" test ! -e "$P/agents/$A" -a ! -L "$P/agents/$A"
  check "prune ($m): the new one is installed (the old kit file does not block its name)" test -e "$P/agents/checker.md"
  assert_eq "prune ($m): no record of the old agent" "" "$(recorded "$P/agents/$A")"
  run_cli doctor; assert_eq "prune ($m): doctor exit 0" 0 "$RC"
done

# ---------------------------------------------------------------- 7. shared mode: only the secondary had agents
new_home "agents shared"; P="$H/.claude"; S="$H/.claude-two"; mkdir -p "$P" "$S/agents"
printf '{}\n' > "$P/settings.json"; printf '{}\n' > "$S/settings.json"; printf 'secondary verifier\n' > "$S/agents/$A"
before=$(tree "$H")
run_inst --all --mode shared --primary "~/.claude" --yes --dry-run
assert_has "shared: dry run plans the agents link" "$OUT" "would link ~/.claude-two/agents ["
assert_tree_same "shared: dry run changes nothing" "$before" "$(tree "$H")"
run_inst --all --mode shared --primary "~/.claude" --yes
assert_eq "shared: exit 0" 0 "$RC"
check "shared: the primary has the kit agents" is_kit_link "$P/agents/$A"
assert_eq "shared: the secondary links to them" "$P/agents" "$(readlink "$S/agents")"
assert_eq "shared: the secondary's own agent is kept as .backup" "secondary verifier" "$(cat "$S/agents.backup/$A")"
run_inst --uninstall --yes
assert_tree_same "shared: uninstall restores it, HOME byte-identical" "$before" "$(tree "$H" skip)"

# ---------------------------------------------------------------- 8. an agents path the kit cannot use
new_home "agents file"; P="$H/.claude"; mkdir -p "$P"; printf '{}\n' > "$P/settings.json"; printf 'a file\n' > "$P/agents"
run_inst --all --yes
assert_eq "agents is a file: install exit 0" 0 "$RC"
assert_has "agents is a file: warned" "$OUT" "skip agents"
assert_eq "agents is a file: untouched" "a file" "$(cat "$P/agents")"
if [ "$(id -u)" != 0 ] && case "${OSTYPE:-}" in msys*|cygwin*) false ;; esac; then
  new_home "agents readonly"; P="$H/.claude"; mkdir -p "$P/agents"; printf '{}\n' > "$P/settings.json"
  before=$(tree "$H"); chmod 555 "$P/agents"
  run_inst --all --yes
  chmod 755 "$P/agents"
  check "read-only agents dir: refused before any change" test "$RC" -ne 0
  assert_tree_same "read-only agents dir: nothing changed" "$before" "$(tree "$H")"
fi

# ---------------------------------------------------------------- 9. where and how the user's own agent may be written
case "${OSTYPE:-}" in msys*|cygwin*) WIN=1 ;; *) WIN=0 ;; esac
own_found() { # <label> : after the fixture is in place
  before=$(tree "$H")
  run_inst --all --yes
  check "own agent, $1: the kit agent is not added" test ! -e "$P/agents/$A" -a ! -L "$P/agents/$A"
  assert_has "own agent, $1: reported as skipped" "$OUT" "SKIP agents/$A"
  check "own agent, $1: the other kit agents are" test -e "$P/agents/bug-hunter.md"
  run_inst --uninstall --yes
  assert_tree_same "own agent, $1: uninstall leaves HOME byte-identical" "$before" "$(tree "$H" skip)"
}
fresh_agents() { new_home "agents form"; P="$H/.claude"; mkdir -p "$P/agents"; printf '{}\n' > "$P/settings.json"; }
fresh_agents; printf -- '---\nname: verifier # my own\ndescription: mine\n---\nx\n' > "$P/agents/zz.md"; own_found "name with a comment"
fresh_agents; printf -- '---\nname: '"'verifier'"' # my own\n---\nx\n' > "$P/agents/zz.md"; own_found "quoted name with a comment"
fresh_agents; printf '\357\273\277---\nname: verifier\n---\nx\n' > "$P/agents/zz.md"; own_found "byte order mark"
fresh_agents; printf -- '---\ndescription: caf\351 \377\nname: verifier\n---\nx\n' > "$P/agents/zz.md"; own_found "bytes that are not UTF-8"
if [ "$WIN" = 0 ]; then
  fresh_agents; mkdir -p "$H/dot files/team"; printf -- '---\nname: verifier\n---\nx\n' > "$H/dot files/team/qa.md"; ln -s "$H/dot files/team" "$P/agents/team"; own_found "in a symlinked directory"
  fresh_agents; printf -- '---\nname: verifier\n---\nx\n' > "$P/agents/zz.md"; ln -s /nonexistent/a.md "$P/agents/a.md"; mkdir "$P/agents/dir.md"; own_found "next to a broken link"
  if [ "$(id -u)" != 0 ]; then
    fresh_agents; printf -- '---\nname: verifier\n---\nx\n' > "$P/agents/zz.md"; printf 'secret\n' > "$P/agents/a.md"; chmod 000 "$P/agents/a.md"; own_found "next to an unreadable file"
  fi
fi
fresh_agents; printf -- '---\nname: verifier-two\n---\nx\n' > "$P/agents/zz.md"; printf -- '---\nname: "#verifier"\n---\nx\n' > "$P/agents/zy.md"
run_inst --all --yes
check "own agent: a longer or different name is another agent" test -e "$P/agents/$A"

# the user's agent arrives after the kit was installed: the kit one makes way
for m in links copies; do
  X=""; [ "$m" = copies ] && X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"
  new_home "agents later $m"; P="$H/.claude"
  XENV="$X" run_inst --all --yes
  printf -- '---\nname: verifier\n---\nmine\n' > "$P/agents/my-verifier.md"
  XENV="$X" run_inst --all --yes
  check "own agent added later ($m): the kit agent is removed" test ! -e "$P/agents/$A" -a ! -L "$P/agents/$A"
  assert_has "own agent added later ($m): and reported" "$OUT" "your own ~/.claude/agents/my-verifier.md already defines the agent"
  assert_eq "own agent added later ($m): no record of it" "" "$(recorded "$P/agents/$A")"
  run_cli doctor; assert_eq "own agent added later ($m): doctor exit 0" 0 "$RC"
done
new_home "agents later edited"; P="$H/.claude"
XENV="CLAUDE_KIT_FORCE_NO_SYMLINK=1" run_inst --all --yes
printf 'my edit\n' >> "$P/agents/$A"; printf -- '---\nname: verifier\n---\nmine\n' > "$P/agents/my-verifier.md"
XENV="CLAUDE_KIT_FORCE_NO_SYMLINK=1" run_inst --all --yes
assert_eq "own agent added later: an edited kit copy is kept in the backups" "my edit" "$(tail -n 1 "$(find "$P/.claude-kit-backups" -path "*/agents/$A" | head -1)" 2>/dev/null)"

# ---------------------------------------------------------------- 10. skills, commands, agents are links to a directory elsewhere
if [ "$WIN" = 0 ]; then
  for m in links copies; do
    X=""; [ "$m" = copies ] && X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"
    new_home "agents dotfiles $m"; P="$H/.claude"; mkdir -p "$P"; printf '{}\n' > "$P/settings.json"
    for k in skills commands agents; do mkdir -p "$H/dot files/$k"; ln -s "$H/dot files/$k" "$P/$k"; done
    printf 'mine\n' > "$H/dot files/agents/mine.md"; before=$(tree "$H")
    XENV="$X" run_inst --all --yes
    check "dotfiles ($m): installed through the link" test -e "$H/dot files/agents/$A"
    run_cli uninstall --yes
    assert_eq "dotfiles ($m): uninstall exit 0" 0 "$RC"
    assert_tree_same "dotfiles ($m): uninstall cleans up through the link, HOME byte-identical" "$before" "$(tree "$H" skip)"
  done
  # a record that names a place next to the profile, without such a link, is still refused
  new_home "agents tampered"; P="$H/.claude"; run_inst --all --yes
  mkdir -p "$H/else/agents"; ln -s "$KH/agents/$A" "$H/else/agents/$A"
  "$REAL_JQ" --arg p "$H/else/agents/$A" --arg g "$KH/agents/$A" '.created += [{type: "link", path: $p, target: $g}]' "$KH/state/install.json" > "$T/m.json" && cp "$T/m.json" "$KH/state/install.json"
  run_inst --uninstall --yes
  check "dotfiles: a recorded path outside every profile is not touched" test -L "$H/else/agents/$A"
fi

finish

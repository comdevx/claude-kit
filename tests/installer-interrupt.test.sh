#!/bin/bash
# An installer that is killed at any point loses nothing: afterwards an uninstall, or a re-run followed by an
# uninstall, gives back the HOME as it was before the kit, and leaves no kit file behind.
# The installer runs with wrappers for mv, ln, rm, cp, mkdir and rmdir on its PATH; the wrapper for a chosen
# command kills it right before or right after that command.
# The kill points below are the ones that matter. KIT_TEST_SWEEP=1 kills at every command (slow, many minutes).
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/installer-lib.sh"
case "${OSTYPE:-}" in msys*|cygwin*) echo "SKIP interruption tests need POSIX signals"; finish; exit $? ;; esac

CK="$T/ck"; mkdir -p "$CK/bin"
for c in mv ln rm cp mkdir rmdir; do
  cat > "$CK/bin/$c" <<SH
#!/bin/bash
n=\$(( \$(/bin/cat "$CK/n") + 1 )); echo \$n > "$CK/n"; line="$c \$*"
at=\$(/bin/cat "$CK/at"); hit=0; [ -f "$CK/hit" ] || case "\$line" in \$at) hit=1 ;; esac; [ "\$at" = "\$n" ] && hit=1
[ \$hit = 1 ] && printf '%s\n' "\$line" > "$CK/hit"
[ \$hit = 1 ] && [ "\$(/bin/cat "$CK/when")" = before ] && { kill -"\$(/bin/cat "$CK/sig")" "\$(/bin/cat "$CK/pid")"; exit 1; }
/bin/$c "\$@"; rc=\$?
[ \$hit = 1 ] && [ "\$(/bin/cat "$CK/when")" = after ] && kill -"\$(/bin/cat "$CK/sig")" "\$(/bin/cat "$CK/pid")"
exit \$rc
SH
  chmod +x "$CK/bin/$c"
done
# payload <dir> <version>: the kit with two skills, so that a run has few commands
payload() {
  mkdir -p "$1/skills"; cp -R "$REPO/installer" "$REPO/hooks" "$REPO/rules" "$REPO/bin" "$REPO/commands" "$REPO/agents" "$1/"
  cp -R "$REPO/skills/fable-judge" "$REPO/skills/recheck" "$1/skills/"; printf '%s\n' "$2" > "$1/VERSION"
}
payload "$T/old" 9.9.8-test; payload "$T/new" 9.9.9-test
core() { local v="$1"; shift; XENV="CLAUDE_KIT_PAYLOAD_DIR=$T/$v ${X:-}" run_in "$BASH_BIN" "$T/$v/installer/setup-core.sh" "$@"; }
# killed <when> <signal> <command glob or number> <args...>: the same, killed there; HIT = the command
killed() {
  printf '%s\n' "$1" > "$CK/when"; printf '%s\n' "$2" > "$CK/sig"; printf '%s\n' "$3" > "$CK/at"; echo 0 > "$CK/n"; rm -f "$CK/hit"; shift 3
  XENV="CLAUDE_KIT_PAYLOAD_DIR=$T/new ${X:-}" INST_PATH="$CK/bin:$JQ_PATH" \
    run_in "$BASH_BIN" -c 'echo $$ > "$1"; shift; exec "$BASH" "$@"' _ "$CK/pid" "$T/new/installer/setup-core.sh" "$@" 2>/dev/null
  HIT=$(cat "$CK/hit" 2>/dev/null)
}
ag() { mkdir -p "$(dirname "$1")"; printf -- '---\nname: %s\ndescription: mine\n---\nmine\n' "$2" > "$1"; }
# a primary, a secondary with content of its own under every shared name, one with a symlinked agents dir
seed() {
  new_home "$1"; A="$H/.claude"; B="$H/.claude-b x"; C="$H/.claude-c"
  mkdir -p "$A" "$B/agents.backup" "$B/commands" "$C" "$H/dot files/agents"
  echo '{"theme":"a"}' > "$A/settings.json"; echo 'A mem' > "$A/CLAUDE.md"
  echo '{"theme":"b"}' > "$B/settings.json"; echo 'B mem' > "$B/CLAUDE.md"; echo '{"theme":"c"}' > "$C/settings.json"
  ag "$B/agents/verifier.md" verifier; echo keep > "$B/agents.backup/old.md"; echo own > "$B/commands/test-audit.md"
  ag "$H/dot files/agents/sec.md" security-auditor; ln -s "$H/dot files/agents" "$C/agents"
  before=$(tree "$H")
}
# installed [mode]: seed + the older kit installed, from a copy after the first time
installed() {
  local c="$T/installed-${1:-shared}${X:+-copies}"
  seed "interrupt"; args "${1:-shared}"
  if [ -d "$c" ]; then rm -rf "$H"; cp -Rp "$c" "$H"
  else core old "${ARGS[@]}"; assert_eq "setup (${1:-shared}${X:+, no symlinks}): install exit 0" 0 "$RC"; cp -Rp "$H" "$c"; fi
}
args() { ARGS=(--profile "$A" --profile "$B" --profile "$C" --mode "$1" --yes); }
restored() { assert_eq "$1: uninstall exit 0" 0 "$RC"; assert_tree_same "$1: HOME as before the kit" "$before" "$(tree "$H" skip)"; }
# crash <label> <when> <signal> <command glob> <start: fresh|installed> <what: install|uninstall> [first: shared|independent]
crash() {
  local label="$1 [$2, $3]" fin
  for fin in uninstall rerun independent; do
    [ "$fin" = independent ] && { [ "$5" = installed ] || [ "$3" = TERM ]; } && continue
    if [ "$5" = fresh ]; then seed "interrupt"; args shared; else installed; fi
    if [ "$6" = uninstall ]; then killed "$2" "$3" "$4" --uninstall --yes; else killed "$2" "$3" "$4" "${ARGS[@]}"; fi
    [ -n "$HIT" ] || { fail "$label: the kill point was reached" "no command matched $4; output: $(printf '%s' "$OUT" | tail -n 3)"; return; }
    [ "$fin" = independent ] && args independent
    if [ "$fin" != uninstall ]; then core new "${ARGS[@]}"; assert_eq "$label, re-run ($fin): exit 0" 0 "$RC"; fi
    core new --uninstall --yes
    restored "$label, then $fin"
  done
}

# ---------------------------------------------------------------- moving a user's item aside, linking, undoing
crash "install, original moved aside, link not made yet" after KILL "mv */.claude-b x/agents */agents.backup.*" fresh install
crash "install, original recorded, not moved yet" before KILL "mv */.claude-c/agents */agents.backup" fresh install
crash "install, same point, Ctrl-C style" after TERM "mv */.claude-b x/CLAUDE.md */CLAUDE.md.backup" fresh install
crash "uninstall, link removed, original not back yet" after KILL "rm -f */.claude-b x/agents" installed uninstall
crash "uninstall, same point, Ctrl-C style" after TERM "rm -f */.claude-c/agents" installed uninstall
crash "uninstall, half of the kit home removed" after KILL "rm -rf */.claude-kit/state" installed uninstall
X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"     # junctions and an import file instead of links
crash "no symlinks: install, recorded, not moved yet" before KILL "mv */.claude-c/agents */agents.backup" fresh install
crash "no symlinks: install, moved aside" after KILL "mv */.claude-b x/CLAUDE.md */CLAUDE.md.backup" fresh install
crash "no symlinks: uninstall, junction removed" after KILL "rm -f */.claude-b x/agents" installed uninstall
crash "no symlinks: uninstall, import file removed" after KILL "rm -f */.claude-b x/CLAUDE.md" installed uninstall
X=""

# ---------------------------------------------------------------- the kit home swap
crash "update, new kit home half copied" after KILL "mkdir -p */.claude-kit.new.*" installed install
crash "update, new kit home copied" after KILL "cp -R */new/. */.claude-kit.new.*" installed install
crash "update, old kit home renamed away" after KILL "mv */.claude-kit */.claude-kit.old.*" installed install
crash "update, new kit home in place, old one still there" after KILL "mv */.claude-kit.new.* */.claude-kit" installed install
crash "first install, kit home in place, nothing recorded yet" after KILL "mv */.claude-kit.new.* */.claude-kit" fresh install
crash "update, manifest written, journal still there" after KILL "mv -f */state/.claude-kit.tmp.* */state/install.json" installed install
crash "install, a profile file half written" before KILL "mv -f */.claude/.claude-kit.tmp.* */settings.json" fresh install

# an update killed in the swap, then an update killed again further on: both records survive
installed
killed after KILL "mv */.claude-kit */.claude-kit.old.*" "${ARGS[@]}"; killed after KILL "mv */.claude-kit */.claude-kit.old.*" "${ARGS[@]}"
core new --uninstall --yes; restored "killed twice in the swap, then uninstall"
installed
killed after KILL "mv */.claude-kit */.claude-kit.old.*" "${ARGS[@]}"
core new "${ARGS[@]}"
assert_has "killed in the swap: the re-run says it restored the previous kit home" "$OUT" "restored the previous kit home"
assert_empty "killed in the swap: no leftover kit home after the re-run" "$(ls -d "$H"/.claude-kit.* 2>/dev/null)"

# an older installer moved its record into the new kit home before the renames: stopped before or between them
for gone in no yes; do
  for fin in uninstall rerun; do
    installed; label="older installer stopped in its swap (kit home renamed: $gone), then $fin"
    cp -Rp "$KH" "$KH.new.999998"; rm -rf "$KH.new.999998/state"; mv "$KH/state" "$KH.new.999998/state"
    [ "$gone" = no ] || mv "$KH" "$KH.old.999998"
    if [ $fin = rerun ]; then core new "${ARGS[@]}"; assert_eq "$label: exit 0" 0 "$RC"; fi
    core new --uninstall --yes; restored "$label"
  done
done
# the removal of a kit home itself stopped half-way: only the marker is left
installed; mkdir "$KH.old.999997"; cp "$KH/.claude-kit-home" "$KH.old.999997/"
core new "${ARGS[@]}"
[ ! -e "$KH.old.999997" ] && pass "a half removed old kit home is finished by the next run" || fail "a half removed old kit home is finished by the next run" "$(ls -A "$KH.old.999997")"
installed; for f in "$KH"/* "$KH"/.claude-kit-shipped; do rm -rf "$f"; done
core new --uninstall --yes
assert_eq "an uninstall stopped at its last step: running it again exits 0" 0 "$RC"
[ ! -e "$KH" ] && pass "an uninstall stopped at its last step: the kit home is gone" || fail "an uninstall stopped at its last step: the kit home is gone" "$(ls -A "$KH")"

# ---------------------------------------------------------------- a leftover that is still in use, or is not the kit's
installed
mkdir -p "$KH.new.$$" "$KH.old.keepme" "$KH.new.999999"; cp "$KH/.claude-kit-home" "$KH.new.$$/"; echo mine > "$KH.old.keepme/x"; echo mine > "$KH.new.999999/x"
core new "${ARGS[@]}"
[ -d "$KH.new.$$" ] && pass "leftover: one of a running installer is left alone" || fail "leftover: one of a running installer is left alone" "gone"
[ -f "$KH.old.keepme/x" ] && [ -f "$KH.new.999999/x" ] && pass "leftover: directories the kit did not make are left alone" || fail "leftover: directories the kit did not make are left alone" "$(ls -d "$KH"*)"

# ---------------------------------------------------------------- the uninstall cannot restore an original
if [ "$(id -u)" != 0 ]; then
  installed
  chmod a-w "$B"; core new --uninstall --yes; chmod u+w "$B"
  [ "$RC" -ne 0 ] && pass "restore fails: exit code is not 0" || fail "restore fails: exit code is not 0" "$OUT"
  [ -f "$KH/state/install.json" ] && pass "restore fails: the install record is kept" || fail "restore fails: the install record is kept" "$(ls -A "$KH" 2>&1)"
  core new --uninstall --yes; restored "restore fails, cause fixed, uninstall again"
fi

# ---------------------------------------------------------------- a second original under the same name
installed
rm "$B/CLAUDE.md"; echo 'B mem, second' > "$B/CLAUDE.md"      # the user replaced the shared link by a file of their own
core new "${ARGS[@]}"
assert_eq "two originals: re-run exit 0" 0 "$RC"
assert_has "two originals: the first one is reported" "$OUT" "CLAUDE.md.backup"
assert_eq "two originals: the first one is still there" "B mem" "$(cat "$B/CLAUDE.md.backup")"
core new --uninstall --yes
assert_eq "two originals: uninstall restores the second" "B mem, second" "$(cat "$B/CLAUDE.md")"
assert_eq "two originals: and keeps the first" "B mem" "$(cat "$B/CLAUDE.md.backup")"
assert_has "two originals: and says so" "$OUT" "earlier original of yours"

# ---------------------------------------------------------------- the journal: the newest record of a path wins
installed independent
l="$A/commands/test-audit.md"; rm "$l"; ln -s "$KH/commands/test-audit.md" "$l"
printf '{"rec":"removed","path":"%s"}\n{"rec":"created","type":"link","path":"%s","target":"%s"}\n' "$l" "$l" "$KH/commands/test-audit.md" > "$KH/state/journal.jsonl"
core new --uninstall --yes; restored "journal: removed, then created again"

# ---------------------------------------------------------------- every command (opt-in)
if [ "${KIT_TEST_SWEEP:-0}" = 1 ]; then
  for m in shared independent; do for X in "" "CLAUDE_KIT_FORCE_NO_SYMLINK=1"; do for what in fresh update uninstall; do
    if [ $what = fresh ]; then seed "interrupt"; args $m; else installed $m; fi
    if [ $what = uninstall ]; then do=(--uninstall --yes); else do=("${ARGS[@]}"); fi
    killed never KILL "" "${do[@]}"; total=$(cat "$CK/n"); bad=0
    for ((i = 1; i <= total; i++)); do for w in before after; do for fin in uninstall rerun; do
      if [ $what = fresh ]; then seed "interrupt"; args $m; else installed $m; fi
      if [ $what = uninstall ]; then do=(--uninstall --yes); else do=("${ARGS[@]}"); fi
      killed $w KILL "$i" "${do[@]}"
      [ $fin = uninstall ] || core new "${ARGS[@]}"
      core new --uninstall --yes
      [ "$before" = "$(tree "$H" skip)" ] || { bad=$((bad + 1)); printf '# %s %s [%s] kill %s command %s (%s), %s\n' "$what" "$m" "$X" "$w" "$i" "$HIT" "$fin"; }
    done; done; done
    assert_eq "sweep: $what, $m${X:+, no symlinks}: $total commands, before and after" 0 "$bad"
  done; done; done
else
  echo "SKIP kill at every command (set KIT_TEST_SWEEP=1)"
fi
finish

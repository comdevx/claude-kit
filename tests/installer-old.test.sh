#!/bin/bash
# From a released version to this one, with the REAL old installers (v0.1.1 and v0.2.0, built from their tags) and the built one of this tree:
# what 0.2.0 leaves when it is told to stop, what the user declined or removed, and what "custom add --all" makes of it.
# Without the tags (a shallow clone) this is skipped, but on a CI runner that is a failure: nothing else runs the old versions. KIT_TEST_OLD_011=<install.sh> and KIT_TEST_OLD_020=<install.sh> name released files instead.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/installer-lib.sh"
case "${OSTYPE:-}" in msys*|cygwin*) echo "SKIP updates from old versions, on Windows: a run can only be told to stop with POSIX signals"; finish; exit $? ;; esac

released() { # tag -> $T/old-<tag>/install.sh; 1 when this clone does not have the tag
  local d="$T/old-$1"; mkdir -p "$d/repo"
  git -C "$REPO" archive "$1" 2>/dev/null | tar -xf - -C "$d/repo" 2>/dev/null; [ -f "$d/repo/build-release.sh" ] || return 1
  (cd "$d/repo" && git init -q . && git add -A . && HOME="$d" "$BASH_BIN" build-release.sh --worktree --version "$1" --out "$d") > "$d/log" 2>&1 || { fail "build $1 from its tag" "$(tail -n 3 "$d/log")"; finish; exit 1; }
}
V11="${KIT_TEST_OLD_011:-$T/old-v0.1.1/install.sh}"; V20="${KIT_TEST_OLD_020:-$T/old-v0.2.0/install.sh}"
if ! { [ -f "$V11" ] || released v0.1.1; } || ! { [ -f "$V20" ] || released v0.2.0; }; then
  why="this clone does not have the tags v0.1.1 and v0.2.0 (git fetch --tags; in a workflow: fetch-depth: 0 for actions/checkout)"
  if [ -n "${CI:-}" ]; then fail "updates from old versions" "$why"; else echo "SKIP updates from old versions: $why"; fi
  finish; exit $?
fi
build_dist 1.0.0-test

GUARDS="hooks/heavy-guard hooks/kill-guard"
check() { local n="$1"; shift; if "$@"; then pass "$n"; else fail "$n" "$* -- $(printf '%s' "$OUT" | tail -n 4)"; fi; }
v11() { XENV="${X:-}" INSTALLER="$V11" run_inst "${args[@]}"; assert_eq "$NAME: 0.1.1 is installed" 0 "$RC"; }
v20() { XENV="${X:-}" INSTALLER="$V20" run_inst "${args[@]}"; assert_eq "$NAME: 0.2.0 is installed" 0 "$RC"; }
new() { XENV="${X:-}" run_inst "$@"; }
healthy() { XENV="${X:-}" run_cli doctor; assert_eq "$NAME: $1: doctor has 0 problems" "0|0" "$RC|$(count_of "$OUT" FAIL)"; }
records() { "$REAL_JQ" -r '(.customs // [])[] | .item' "$KH/state/install.json" | LC_ALL=C sort | tr '\n' ' '; }
unhook() { # settings file, text of the command...: removes those hooks
  local f="$1" h; shift
  for h in "$@"; do "$REAL_JQ" --arg h "$h" '.hooks |= map_values(map(.hooks |= map(select(.command | contains($h) | not))) | map(select(.hooks | length > 0)))' "$f" > "$T/s.json" && cat "$T/s.json" > "$f"; done
}
guards() { printf '%s%s' "$(grep -c 'hooks/heavy-guard\.sh\|hooks/kill-guard\.sh' "$A/settings.json")" "$(grep -c 'hooks/heavy-guard\.sh\|hooks/kill-guard\.sh' "$B/settings.json")"; }
agent() { mkdir -p "$(dirname "$2")"; printf -- '---\nname: %s\ndescription: x\n---\nOWN\n' "$1" > "$2"; }
# home <the user's own: none|one|names|five>: two profiles A and B. five: everything that 0.2.0 adds, by the same names
home() {
  local own="$1" p a; NAME="${NAME:-${FUNCNAME[1]}}"; new_home "$NAME home"; A="$H/.claude"; B="$H/.claude-b x"; mkdir -p "$A" "$B"; args=(--profile "$A" --profile "$B" --yes)
  echo '{"theme":"a"}' > "$A/settings.json"; echo '{"theme":"b"}' > "$B/settings.json"; echo mine > "$A/CLAUDE.md"
  for p in "$A" "$B"; do
    case "$own" in
      one) agent verifier "$p/agents/verifier.md" ;;
      names) for a in bug-hunter security-auditor verifier; do agent $a "$p/agents/my-$a.md"; done ;;
      five) for a in bug-hunter security-auditor verifier; do agent $a "$p/agents/$a.md"; done
        for a in jobs-review ui-verification; do mkdir -p "$p/skills/$a"; echo OWN > "$p/skills/$a/SKILL.md"; done ;;
    esac
  done
}
# cut_at <before|after> <command pattern> <args...>: the installer of 0.2.0, told to stop (TERM) right before or after that command. The wrapper around the
# command looks for the installer proper, the topmost process that runs setup-core.sh below this test.
cut_at() {
  local c; mkdir -p "$T/ck"; rm -f "$T/ck/hit"; printf '%s\n' "$2" > "$T/ck/at"; echo "$1" > "$T/ck/when"; shift 2
  for c in mv cp ln rm; do cat > "$T/ck/$c" <<SH
#!/bin/bash
stop() { local p=\$PPID top="" i; for i in 1 2 3 4 5 6 7 8; do [ "\$p" != $$ ] || break; case "\$(/bin/ps -o command= -p "\$p")" in */setup-core.sh*) top=\$p ;; esac; p=\$(/bin/ps -o ppid= -p "\$p" | /usr/bin/tr -d ' '); [ "\${p:-1}" -gt 1 ] || break; done; kill -TERM "\$top"; }
hit=0; [ -f "$T/ck/hit" ] || case "$c \$*" in \$(/bin/cat "$T/ck/at")) hit=1; : > "$T/ck/hit" ;; esac
[ \$hit = 0 ] || [ "\$(/bin/cat "$T/ck/when")" = after ] || { stop; exit 1; }
/bin/$c "\$@"; rc=\$?
[ \$hit = 0 ] || stop
exit \$rc
SH
  chmod +x "$T/ck/$c"; done
  XENV="${X:-}" INST_PATH="$T/ck:$JQ_PATH" INSTALLER="$V20" run_inst "$@"
}
stopped_at() { # <before|after> <command pattern> [version in the manifest]: the update to 0.2.0, stopped there
  cut_at "$1" "$2" "${args[@]}"
  assert_eq "$NAME: 0.2.0 is stopped there and leaves no journal" "hit|143|${3:-0.2.0}|0.2.0|none" \
    "$( [ -f "$T/ck/hit" ] && echo hit)|$RC|$("$REAL_JQ" -r .version "$KH/state/install.json" | sed 's/^v//')|$(sed 's/^v//' "$KH/VERSION")|$( [ -e "$KH/state/journal.jsonl" ] || echo none)"
}
# before_settings <first|second>: a hook that the user had removed from that profile, and 0.2.0 stopped right before it merges its settings.json
before_settings() {
  case "$1" in
    first) unhook "$A/settings.json" lessons-index.sh; stopped_at before "mv -f *.claude-kit.tmp.* */.claude/settings.json" ;;
    *) unhook "$B/settings.json" lessons-index.sh; stopped_at before "mv -f *.claude-kit.tmp.* */.claude-b x/settings.json" ;;
  esac
}
alone() { T="$1"; mkdir -p "$T/tmp"; }
# seen: doctor says that it was not finished, --all is refused, and the update finishes it. records: what the user had removed before
seen() {
  check "$NAME: the guards are not in every profile yet" test "$(guards)" != 22
  new --doctor; assert_has "$NAME: doctor says that it did not finish" "$OUT" "did not finish"
  new --custom add --all; assert_eq "$NAME: --all is refused and records nothing" "1|" "$RC|$(records)"; assert_has "$NAME: with the way out" "$OUT" "claude-kit update"
  new --custom add hooks/lessons-index; assert_eq "$NAME: by name it works" "0|hooks/lessons-index " "$RC|$(records)"
  new --custom add --all; assert_eq "$NAME: --all is still refused" "1|hooks/lessons-index " "$RC|$(records)"
  new "${args[@]}"; assert_eq "$NAME: the update finishes it, with the guards" "0|22" "$RC|$(guards)"; healthy finished
  XENV="${X:-}" run_cli custom add --all; assert_eq "$NAME: then --all works" "0|hooks/lessons-index " "$RC|$(records)"
}
# not_certain <expected records>: nothing shows whether the guards had been added. --all records the rest and names them, with the command for them
not_certain() {
  new --doctor; assert_not_has "$NAME: doctor does not claim that it did not finish" "$OUT" "did not finish"; assert_has "$NAME: doctor misses the guards, with the way to go without them" "$OUT" "claude-kit custom add $GUARDS"
  new --custom add --all; assert_eq "$NAME: --all works and records no guard" "0|$1" "$RC|$(records)"; assert_has "$NAME: it names them, with the command" "$OUT" "claude-kit custom add $GUARDS"
}

# ---------------------------------------------------------------- finding A: the three new agents declined by name before the update
declined() {
  home none; echo 'my agent' > "$T/mine.md"; mkdir "$A/agents"; cp "$T/mine.md" "$A/agents/mine.md"; args=(--profile "$A" --yes); v11
  new --custom add agents/bug-hunter agents/security-auditor agents/verifier; assert_eq "$NAME: recorded" "0|agents/bug-hunter.md agents/security-auditor.md agents/verifier.md " "$RC|$(records)"
  new "${args[@]}"; assert_eq "$NAME: update exit 0, the agents stay out" "0|mine.md" "$RC|$(ls "$A/agents")"; healthy "updated"
  XENV="CLAUDE_KIT_RELEASE_URL=$(file_url "$DIST")" run_cli update; assert_eq "$NAME: claude-kit update exit 0" 0 "$RC"; healthy "claude-kit update"
  unhook "$A/settings.json" stop-gate.sh; run_cli custom add --all; assert_eq "$NAME: --all works" "0|agents/bug-hunter.md agents/security-auditor.md agents/verifier.md hooks/stop-gate " "$RC|$(records)"
}

# ---------------------------------------------------------------- finding B: an agent of the user's own hides that 0.2.0 was stopped
own_verifier() { # shared or not, first or second profile
  NAME="own verifier, $*"; home one; [ "$1" = independent ] || args+=(--mode shared --primary "$A")
  v11; before_settings "$2"; seen
}
# a first install is stopped the same way: no hook was ever there
first_install() {
  home one; stopped_at before "mv -f *.claude-kit.tmp.* */.claude/settings.json"; new --custom add --all; assert_eq "$NAME: --all is refused and records nothing" "1|" "$RC|$(records)"
  new "${args[@]}"; assert_eq "$NAME: the update finishes it" "0|22" "$RC|$(guards)"; healthy finished
}

# an uninstall by 0.2.0 that is stopped leaves no trace either, but at its end nothing of the kit is in the profiles any more
old_uninstall() { # what it had removed of the kit home by then: nothing | half | most
  local at="rm -rf */.claude-kit/hooks*"; NAME="uninstall by 0.2.0, $1 of the kit home removed"; home one; v20; [ "$1" != most ] || at="rm -rf */.claude-kit/state"
  ln -s "$A/CLAUDE.md" "$T/own"; rm "$B/commands/test-audit.md"; mv "$T/own" "$B/commands/test-audit.md"      # (a link of the user's own in place of the kit's)
  [ "$1" != half ] || mv "$B" "$T/away"      # a profile on a disk that is not there; it comes back later
  cut_at before "$at" --uninstall --yes; assert_eq "$NAME: stopped, the record is still there" "hit|143|yes" "$( [ -f "$T/ck/hit" ] && echo hit)|$RC|$( [ -f "$KH/state/install.json" ] && echo yes)"; [ "$1" != half ] || { rm -rf "$KH/VERSION" "$KH/skills"; mv "$T/away" "$B"; }
  assert_eq "$NAME: no guard is left" "0$([ "$1" = half ] && echo 2 || echo 0)" "$(guards)"; new --doctor; assert_has "$NAME: doctor says that it did not finish" "$OUT" "did not finish"
  new --custom add --all; assert_eq "$NAME: --all is refused and records nothing" "1|" "$RC|$(records)"; rm "$B/commands/test-audit.md"
  new "${args[@]}"; assert_eq "$NAME: a new install brings everything" "0|22" "$RC|$(guards)"; healthy finished; XENV="${X:-}" run_cli custom add --all; assert_eq "$NAME: then --all works" "0|" "$RC|$(records)"
}
# Stopped before that, while it cleans the profiles, it leaves the same as a user who removed those things, and this is a limit that the README names:
# doctor does not say that it did not finish, and --all records them. The hooks only when this version had installed the kit: then its record is certain.
# The ways out that the README gives: finish the uninstall, or install again; and after --all, undo by name and update.
half_uninstalled() { # installed by: 0.2.0 | this
  local before n; NAME="uninstall by 0.2.0 stopped in the profiles, installed by $1"; home one; before=$(tree "$H")
  if [ "$1" = this ]; then new "${args[@]}"; cut_at after "mv -f *.claude-kit.tmp.* */.claude-b x/settings.json" --uninstall --yes; else v20; cut_at after "mv -f *.claude-kit.tmp.* */.claude/CLAUDE.md" --uninstall --yes; fi
  assert_eq "$NAME: stopped" "hit|143|yes" "$( [ -f "$T/ck/hit" ] && echo hit)|$RC|$( [ -f "$KH/state/install.json" ] && echo yes)"; rm -rf "$T/state"; cp -RPp "$H" "$T/state"
  if [ "$1" = this ]; then run_cli uninstall --yes; else new --uninstall --yes; fi; assert_eq "$NAME: the uninstall can be finished" 0 "$RC"; assert_tree_same "$NAME: ... and gives the HOME back" "$before" "$(tree "$H" skip)"
  rm -rf "$H"; cp -RPp "$T/state" "$H"; new "${args[@]}"; assert_eq "$NAME: a new install brings everything" "0|22|" "$RC|$(guards)|$(records)"; healthy "installed again"
  rm -rf "$H"; cp -RPp "$T/state" "$H"; new --doctor; assert_not_has "$NAME: doctor does not know" "$OUT" "did not finish"
  new --custom add --all; n=$(records | wc -w | tr -d ' '); assert_eq "$NAME: --all prints each of its records" "0|$n" "$RC|$(count_of "$OUT" '^  record ')"
  case "$1,$(records)" in this,*CLAUDE.md*hooks/heavy-guard*hooks/kill-guard*skills/*|0.2.0,*CLAUDE.md*skills/*) pass "$NAME: --all records what is gone" ;; *) fail "$NAME: --all records what is gone" "$(records)" ;; esac
  [ "$1" = this ] || assert_not_has "$NAME: but no hook" "$(records)" "hooks/"
  new --custom undo $(records | tr ' ' '\n' | sort -u); assert_eq "$NAME: undo by name" "0|" "$RC|$(records)"; XENV="CLAUDE_KIT_RELEASE_URL=$(file_url "$DIST")" run_cli update; assert_eq "$NAME: and the update brings everything" "0|22|" "$RC|$(guards)|$(records)"; healthy "after undo"
}
# right after the new kit home is in place the manifest is still that of 0.1.1
new_home_only() { home names; v11; unhook "$A/settings.json" lessons-index.sh; stopped_at after "mv *.claude-kit.new.* */.claude-kit" 0.1.1; seen; }

# ---------------------------------------------------------------- nothing on the disk tells: no guard is recorded, nothing is refused
own_five() { # first or second profile
  NAME="own five, $*"; home five; v11; before_settings "$1"
  not_certain "hooks/lessons-index "; new "${args[@]}"; assert_eq "$NAME: the update adds the guards" "0|22" "$RC|$(guards)"; healthy finished
}
# Shared mode without symlinks: the second profile has a settings.json of its own, and all its directories have been the primary's since 0.1.1
own_settings() {
  X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"; home one; args+=(--mode shared --primary "$A"); v11; before_settings second
  not_certain "hooks/lessons-index "; new "${args[@]}"; assert_eq "$NAME: the update adds the guards" "0|22" "$RC|$(guards)"; healthy finished
}
removed_both() {
  home none; v11; v20; unhook "$A/settings.json" heavy-guard.sh kill-guard.sh; unhook "$B/settings.json" heavy-guard.sh kill-guard.sh lessons-index.sh
  not_certain "hooks/lessons-index "; new --custom add $GUARDS; assert_eq "$NAME: by name they are recorded" "0|hooks/heavy-guard hooks/heavy-guard hooks/kill-guard hooks/kill-guard hooks/lessons-index " "$RC|$(records)"
  new "${args[@]}"; assert_eq "$NAME: the update leaves them out" "0|00" "$RC|$(guards)"; healthy updated
}
removed_one() {
  home names; v11; v20; unhook "$A/settings.json" kill-guard.sh; new --doctor; assert_not_has "$NAME: own agents by the names of the kit's are no unfinished install" "$OUT" "did not finish"
  new --custom add --all; assert_eq "$NAME: the other guard shows that it was there: recorded" "0|hooks/kill-guard " "$RC|$(records)"
  new "${args[@]}"; assert_eq "$NAME: the update leaves it out" "0|12" "$RC|$(guards)"; healthy updated
}
# the last thing that it noted was never made; a copy that it had taken away for the new one
last_agent() {
  home none; v11; stopped_at before "ln -s * */.claude-b x/agents/verifier.md"; check "$NAME: it is noted, and not there" test ! -e "$B/agents/verifier.md" -a "$("$REAL_JQ" -r '.created[-1].path' "$KH/state/install.json")" = "$B/agents/verifier.md"
  new --custom add --all; assert_eq "$NAME: --all does not record it" "0|" "$RC|$(records)"; assert_has "$NAME: and names it" "$OUT" "claude-kit custom add agents/verifier.md"
  new "${args[@]}"; check "$NAME: the update makes it" test -e "$B/agents/verifier.md"; healthy finished
}
old_copy() {
  X="CLAUDE_KIT_FORCE_NO_SYMLINK=1"; home five; v11; stopped_at after "rm -rf */.claude-b x/commands/test-audit.md"; check "$NAME: the old copy is gone" test ! -e "$B/commands/test-audit.md"
  new --custom add --all; assert_eq "$NAME: --all does not record it" "0|" "$RC|$(records)"; assert_has "$NAME: and names it" "$OUT" "claude-kit custom add commands/test-audit.md"
  new "${args[@]}"; check "$NAME: the update brings the new one" test -e "$B/commands/test-audit.md"; healthy finished
}

side declined "own_verifier independent first" "own_verifier independent second" "own_verifier shared first" first_install new_home_only "old_uninstall nothing" "old_uninstall half" "old_uninstall most" "half_uninstalled 0.2.0" "half_uninstalled this" \
  "own_five first" "own_five second" own_settings removed_both removed_one last_agent old_copy
finish

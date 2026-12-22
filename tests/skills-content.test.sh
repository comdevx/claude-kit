#!/usr/bin/env bash
# Structure checks for the shipped skills and rules: MANIFEST coverage, SKILL.md frontmatter,
# rule size cap. KIT_CONTENT_ROOT overrides the tree under test (used to prove the checks bite).
set -u
ROOT="${KIT_CONTENT_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SETUP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/installer/setup-core.sh"
fail=0
res() { # name, problems
  if [ -z "$2" ]; then echo "PASS: $1"; else echo "FAIL: $1"; printf '%s\n' "$2" | sed 's/^/    /'; fail=1; fi
}

# MANIFEST rows: "name<TAB>included-cell"
rows=$(awk -F'|' '/^\| / && $2 !~ /^ *(Name|---)/ { n=$2; i=$(NF-1); gsub(/^ +| +$/,"",n); gsub(/^ +| +$/,"",i); print n "\t" i }' "$ROOT/skills/MANIFEST.md")

# a. manifest coverage
p=""
for d in "$ROOT"/skills/*/; do
  [ -f "$d/SKILL.md" ] || continue
  n=$(basename "$d")
  line=$(printf '%s\n' "$rows" | awk -F'\t' -v n="$n" '$1 == n { print $2; exit }')
  case "$line" in
    yes*) ;;
    "") p="$p
skills/$n has no MANIFEST row" ;;
    *) p="$p
skills/$n MANIFEST row is not Included yes ($line)" ;;
  esac
done
for f in "$ROOT"/commands/*.md "$ROOT"/agents/*.md; do
  [ -f "$f" ] || continue
  n=$(basename "$f" .md)
  printf '%s\n' "$rows" | awk -F'\t' -v n="$n" '$1 == n && $2 ~ /^yes/ { ok = 1 } END { exit !ok }' || p="$p
${f#"$ROOT"/} has no MANIFEST row that says Included yes"
done
while IFS="$(printf '\t')" read -r n inc; do
  case "$inc" in yes*) ;; *) continue ;; esac
  if [ ! -f "$ROOT/skills/$n/SKILL.md" ] && [ ! -f "$ROOT/commands/$n.md" ] && [ ! -f "$ROOT/agents/$n.md" ]; then
    p="$p
MANIFEST says $n is included but none of skills/$n/SKILL.md, commands/$n.md, agents/$n.md exists"
  fi
done <<EOF
$rows
EOF
res "skills, commands and agents match MANIFEST.md" "${p#
}"

# b. frontmatter
p=""
for f in "$ROOT"/skills/*/SKILL.md; do
  [ -f "$f" ] || continue
  n=$(basename "$(dirname "$f")")
  fm=$(awk 'NR==1 { if ($0 != "---") exit; next } /^---[[:space:]]*$/ { exit } { print }' "$f")
  if [ -z "$fm" ]; then p="$p
$n: no YAML frontmatter"; continue; fi
  nm=$(printf '%s\n' "$fm" | sed -n 's/^name:[[:space:]]*//p' | head -1 | tr -d '\r"'"'"' ')
  [ "$nm" = "$n" ] || p="$p
$n: frontmatter name is '$nm'"
  desc=$(printf '%s\n' "$fm" | awk '
    /^description:/ { on=1; s=$0; sub(/^description:[[:space:]]*/, "", s); if (s !~ /^[>|][-+]?[[:space:]]*$/) out=s; next }
    on && /^[^[:space:]]/ { on=0 }
    on { l=$0; sub(/^[[:space:]]+/, "", l); out = (out == "" ? l : out " " l) }
    END { print out }')
  if [ -z "$desc" ]; then p="$p
$n: no description"; continue; fi
  len=$(printf '%s' "$desc" | LC_ALL=en_US.UTF-8 wc -m | tr -d ' ')
  [ "$len" -le 1024 ] || p="$p
$n: description is $len chars (max 1024)"
done
res "SKILL.md frontmatter (name matches dir, description <= 1024)" "${p#
}"

# b2. agents: Claude Code identifies an agent by its frontmatter name, so it must match the file name
p=""
for f in "$ROOT"/agents/*.md; do
  [ -f "$f" ] || continue
  n=$(basename "$f" .md)
  fm=$(awk 'NR==1 { if ($0 != "---") exit; next } /^---[[:space:]]*$/ { exit } { print }' "$f")
  [ "$(printf '%s\n' "$fm" | sed -n 's/^name:[[:space:]]*//p')" = "$n" ] || p="$p
agents/$n.md: frontmatter name does not match the file name"
  for k in description tools model effort; do
    printf '%s\n' "$fm" | grep -q "^$k: *[^ ]" || p="$p
agents/$n.md: no $k"
  done
done
res "agents/*.md frontmatter (name matches file; description, tools, model, effort set)" "${p#
}"

# c. rule size cap, counted like the doctor's char_count
cap=$(sed -n 's/^RULE_CAP=\([0-9][0-9]*\).*/\1/p' "$SETUP" | head -1)
p=""
[ -n "$cap" ] || p="RULE_CAP not found in installer/setup-core.sh"
for f in "$ROOT"/rules/*.md; do
  [ -f "$f" ] || continue
  n=$(wc -c < "$f" | tr -d ' ')
  if [ -n "$cap" ] && [ "$n" -gt "$cap" ]; then
    c=$(LC_ALL=en_US.UTF-8 wc -m < "$f" 2>/dev/null | tr -d ' ')
    [ -n "$c" ] && [ "$c" -lt "$n" ] && n="$c"
  fi
  [ -z "$cap" ] || [ "$n" -le "$cap" ] || p="$p
rules/$(basename "$f") is $n chars, over the $cap cap"
done
res "rules/*.md within RULE_CAP" "${p#
}"

# d. skills and commands do not contradict the rules (Coordination, Review and verification, Context budget,
# Browser automation). The fable-* skills are unmodified third-party copies: core.md says how to read them.
p=""
own=$(ls "$ROOT"/commands/*.md; find "$ROOT/skills" -name '*.md' ! -path '*/fable-*' ! -name MANIFEST.md)
while IFS= read -r f; do
  n=${f#"$ROOT"/}
  # who runs what: the verifier or the auditing agent, never the coordinating session or the author of the code
  h=$(tr '\n' ' ' < "$f" | tr -s ' ' | grep -oiE '(coordinating session|coordinator)[^.]{0,60}(runs|self-run|re-runs|re-verifies)|(run|runs) (every|all) (the )?test suites?[^.]{0,40}|end-to-end yourself|implement the fix with the current model|paste the output')
  [ -z "$h" ] || p="$p
$n: $h"
  # every agent call sets model and effort
  h=$(awk '/subagent_type: *.?general-purpose/ || /^Agent\(\{/ { s = $0; for (i = 0; i < 6 && (getline l) > 0; i++) s = s " " l; if (s !~ /model: *.?[a-z]/ || s !~ /effort: *.?[a-z]/) print "agent call without model or effort: " substr(s, 1, 80) }' "$f")
  [ -z "$h" ] || p="$p
$n: $h"
  h=$(grep -n 'cannot read files' "$f")
  [ -z "$h" ] || p="$p
$n: $h"
done <<EOF
$own
EOF
while IFS= read -r f; do
  h=$(grep -nE 'chromium\.launch(PersistentContext)?\(' "$f" | grep -v -- '--mute-audio')
  [ -z "$h" ] || p="$p
${f#"$ROOT"/}: browser launched without --mute-audio: $h"
done <<EOF
$(grep -rlE 'chromium\.launch' "$ROOT/skills" "$ROOT/commands" "$ROOT/agents")
EOF
grep -q 'Coordination still decides who does it' "$ROOT/rules/core.md" || p="$p
rules/core.md: does not say who acts when a skill addresses the main thread"
res "skills and commands agree with the rules on who runs, verifies and launches" "${p#
}"

exit "$fail"

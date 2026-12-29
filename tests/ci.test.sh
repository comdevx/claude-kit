#!/bin/bash
# What the workflow must give the suites. installer-old.test.sh runs the real old versions, which it builds from their tags: a clone without tags must
# not turn it into a green job that has tested nothing.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
W="$REPO/.github/workflows"; [ -d "$W" ] || { echo "SKIP no workflows in this copy"; finish; exit $?; }

# every job that runs the suites has the history and the tags
jobs() { awk '/^jobs:/ { on = 1; next } !on { next } /^  [A-Za-z0-9_-]+:/ { job = $1 } /^      - / { step = "" } /uses: actions\/checkout/ { step = "checkout"; c[job]++ }
  step == "checkout" && /^ *fetch-depth: *0 *(#.*)?$/ { full[job]++ } /tests\/(run|installer-old\.test)\.sh/ && !/^ *#/ { runs[job] = 1 }
  END { for (j in runs) print j, (c[j] > 0 && full[j] == c[j] ? "full" : "shallow") }' "$1"; }
n=0; for f in "$W"/*.yml; do while read -r j how; do [ -n "$j" ] || continue; n=$((n + 1)); assert_eq "$(basename "$f"), job ${j%:}: checkout with fetch-depth: 0" full "$how"; done <<EOF
$(jobs "$f")
EOF
done
[ "$n" -gt 0 ] && pass "the job that runs the suites is found" || fail "the job that runs the suites is found"

# the suite itself, in a repository without tags
git init -q "$T/no tags" 2>/dev/null; old() { OUT=$(env KIT_TEST_REPO="$T/no tags" KIT_TEST_OLD_011= KIT_TEST_OLD_020= CI="$1" "$BASH_BIN" "$REPO/tests/installer-old.test.sh" 2>&1); RC=$?; }
case "${OSTYPE:-}" in msys*|cygwin*) echo "SKIP the suite for old versions does not run on Windows" ;; *)
  old true; assert_eq "no tags, on a CI runner: the suite fails" "1|1" "$RC|$(printf '%s\n' "$OUT" | grep -c '^FAIL ')"; assert_has "... and says what to do" "$OUT" "fetch-depth: 0"
  old ""; assert_eq "no tags, anywhere else: it is skipped" "0|1|0" "$RC|$(printf '%s\n' "$OUT" | grep -c '^SKIP ')|$(printf '%s\n' "$OUT" | grep -c '^FAIL ')"; assert_has "... and says why" "$OUT" "does not have the tags" ;;
esac
finish

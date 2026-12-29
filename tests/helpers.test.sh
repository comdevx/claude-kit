#!/bin/bash
# The helpers of the suites themselves. What they get wrong makes a suite pass that tests nothing: programs of a fixture that do not start, and
# cases of `side` that are not there, say nothing or never end. Each check runs a small suite of its own and looks at what that prints.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
unset KIT_TEST_LIMIT KIT_TEST_TOOLS KIT_TEST_JOBS KIT_TEST_TIMES SLOW
SLOWER=$(slowness 4)
# suite [VAR=VALUE...] <<< TEXT: runs this text as a suite ("." HELPERS loads the helpers) -> WD_OUT, WD_RC (124: it had to be stopped)
suite() {
  { cat; echo 'finish'; } >"$T/suite.sh"; with_timeout $((60 * SLOWER)) env ${1+"$@"} HELPERS="$REPO/tests/helpers.sh" KIT_TEST_REPO="$REPO" "$BASH_BIN" "$T/suite.sh"
}
alive() { kill -0 "$1" 2>/dev/null && case "$(ps -o stat= -p "$1" 2>/dev/null)" in Z*) return 1 ;; esac; }   # (Z: a container whose process 1 does not care)

# ---------------------------------------------------------------- PATHs without some programs
for how in link real script; do
  case "$how:${OSTYPE:-}" in link:msys*|link:cygwin*) echo "SKIP [link] in Git Bash"; continue ;; esac
  # a small system of its own: it has a jq, or (real, as in Git Bash) it has none
  suite KIT_TEST_TOOLS=$how HOW=$how <<'S'
KIT_TEST_TOOLS=script . "$HELPERS"; TOOLS_BY=script; only_tools "$T/sys" bash cat env sh sort tr; TOOLS_BY=$HOW
[ "$HOW" = real ] || { printf '#!/bin/sh\necho jq\n' >"$T/sys/jq"; chmod +x "$T/sys/jq"; }
printf '#!/bin/sh\necho 3\n' >"$T/sys/tool3.1"; chmod +x "$T/sys/tool3.1"; SYSTEM=("$T/sys"); SYSTEM_PATH="$T/sys"
tools "$T/a" jq; A="$TOOLS_PATH"; tools "$T/b" jq 'tool3.*'; B="$TOOLS_PATH"
echo "real: $([ "$A" = "$T/sys" ] && echo a)$([ "$B" = "$T/sys" ] && echo b)"
(PATH="$A"; hash -r; echo "jq: $(command -v jq)."; echo "a: $(tool3.1) $(printf 'b\na\n' | sort | env cat | sh -c 'cat | tr "\n" .')")
(PATH="$B"; hash -r; echo "b: $(command -v tool3.1) $(printf 'b\na\n' | sort | env cat | sh -c 'cat | tr "\n" .')")
echo "in itself: $(grep -l "\"$T/[ab]/" "$T"/[ab]/* 2>/dev/null)."
S
  assert_eq "[$how] PATH without jq: no jq, and every other program works" "0|jq: .|a: 3 a.b." "$WD_RC|$(grep '^jq' <<<"$WD_OUT")|$(grep '^a:' <<<"$WD_OUT")"
  assert_eq "[$how] ... without a name that is given as a pattern" "b:  a.b." "$(grep '^b:' <<<"$WD_OUT")"
  assert_has "[$how] ... no script in it starts another one of it" "$WD_OUT" "in itself: ."
  [ $how != real ] || assert_has "[real] the directories of the system themselves, if they have none of the programs" "$WD_OUT" "real: a"
done
suite <<'S'
. "$HELPERS"; for f in "$T/nojq-bin"/cat; do [ ! -e "$f" ] || echo "first line: $(head -c 2 "$f" | tr -d '\0')"; done; (PATH="$NOJQ_BIN"; hash -r; command -v jq; printf 'x\n' | cat | sed s/x/works/); pass x
S
assert_has "the one that all suites use works here" "$WD_OUT" works; assert_not_has "... and has no jq" "$WD_OUT" jq
# A copied program that does not find its libraries, as `ln -s` makes it in Git Bash
BROKEN='ln() { local d f; for d in "$@"; do :; done; command ln "$@"; f="$d/cat"; [ ! -e "$f" ] || { rm -f "$f"; printf "#!/bin/sh\necho \"\$0: error while loading shared libraries: ?: cannot open shared object file\" >&2; exit 127\n" >"$f"; chmod +x "$f"; }; }'
case "${OSTYPE:-}" in
  msys*|cygwin*) echo "SKIP the same for all programs of the system: there ln -s makes such copies of its own" ;;
  *) suite KIT_TEST_TOOLS=link <<<"$BROKEN"'; . "$HELPERS"; echo "it goes on"; pass x'
    assert_eq "a program that does not start: the suite ends at once and fails" "1|1|0" "$WD_RC|$(grep -c '^FAIL ' <<<"$WD_OUT")|$(grep -c 'goes on\|^PASS' <<<"$WD_OUT")"
    assert_eq "... and says which one and why" 1 "$(grep -c -- '-- cat does not start: .*/nojq-bin/cat: error while loading shared libraries' <<<"$WD_OUT")" ;;
esac
suite <<<'. "$HELPERS"; TOOLS_BY=link; '"$BROKEN"'; only_tools "$T/x" cat sh; echo "it goes on"; pass x'
assert_eq "... also one of a few" "1|1|0" "$WD_RC|$(grep -c '^FAIL .* -- cat does not start: ' <<<"$WD_OUT")|$(grep -c 'goes on\|^PASS' <<<"$WD_OUT")"
suite <<<'. "$HELPERS"; TOOLS_BY=script; '"$BROKEN"'; only_tools "$T/x" cat sh; PATH="$TOOLS_PATH" cat <<<"it works"; pass x'
assert_eq "where links are such copies, scripts work" "0|1" "$WD_RC|$(grep -c 'it works' <<<"$WD_OUT")"
suite <<<'. "$HELPERS"; only_tools "$T/x" cat no-such-program; pass x'; assert_eq "a program that does not exist: the suite fails" "1|0" "$WD_RC|$(grep -c '^PASS' <<<"$WD_OUT")"
suite <<<'. "$HELPERS"; rm() { :; }; trap "command rm -rf \"$T\"" EXIT; SYSTEM=("$T/s"); SYSTEM_PATH="$T/s"; mkdir "$T/s"; printf "#!/bin/sh\n" >"$T/s/jq"; chmod +x "$T/s/jq"; tools "$T/x" jq; pass x'
assert_eq "a jq in the PATH without jq: the suite fails" "1|1|0" "$WD_RC|$(grep -c 'jq is there' <<<"$WD_OUT")|$(grep -c '^PASS' <<<"$WD_OUT")"

# ---------------------------------------------------------------- as_fast: it must not pass whatever a script does
# The two slow ones take four times as long as the job that as_fast compares with, on any machine: one does it four times, one waits three times as long as it took.
# Once more where each program takes 0.1 s longer to start, as in Git Bash (there it is so anyway): samples of a fixed length passed there.
for starts in 0 0.1; do case "$starts:${OSTYPE:-}" in 0.1:msys*|0.1:cygwin*) continue ;; esac
suite STARTS=$starts <<'S'
. "$HELPERS"; : >"$T/in"; export AS_FAST_JOB
[ "$STARTS" = 0 ] || { mkdir "$T/slow"; for p in cat dirname perl; do printf '#!/bin/sh\n"%s" %s\nexec "%s" "$@"\n' "$(command -v sleep)" "$STARTS" "$(command -v $p)" >"$T/slow/$p"; chmod +x "$T/slow/$p"; done; PATH="$T/slow:$PATH"; }
script() { printf 'cat >/dev/null; exec </dev/null >/dev/null; %s\n' "$1" >"$T/s.sh"; as_fast "$2" 2 "$T/s.sh" "$T/in" 5; }
script 'exit 2' quick; script 'perl -MTime::HiRes=time,sleep -e '\''my $t = time; system(@ARGV); sleep(3 * (time - $t))'\'' "$BASH" -c "$AS_FAST_JOB"; exit 2' waits
script 'for i in 1 2 3 4; do "$BASH" -c "$AS_FAST_JOB"; done; exit 2' works; script 'exit 0' "other code"
S
assert_eq "as_fast, starts take $starts s longer: a quick script passes, one that waits, one that works too long and one with another exit code do not" "PASS quick,FAIL waits,FAIL works,FAIL other code," "$(grep -oE '^(PASS|FAIL) (quick|waits|works|other code)' <<<"$WD_OUT" | tr '\n' ,)"
done

# ---------------------------------------------------------------- side
suite KIT_TEST_JOBS=2 <<'S'
. "$HELPERS"
alone() { D="$1"; }
slow() { sleep 0.4; [ -d "$D" ] && echo "$1" >"$D/x" && pass "slow $1"; }
quick() { [ ! -e "$D/x" ] && pass "quick $1"; X=changed; }
skipped() { echo "SKIP nothing to do here"; }
X=kept; side "slow 1" "quick 1" skipped "quick 2" "slow 2"; pass "X is $X"
S
assert_eq "side: results in the order given, each case with a directory and variables of its own" "0|PASS slow 1,PASS quick 1,SKIP nothing to do here,PASS quick 2,PASS slow 2,PASS X is kept,# 5 passed, 0 failed" "$WD_RC|$(tr '\n' , <<<"$WD_OUT" | sed 's/,*$//')"
wrong() { # NAME CASE TEXT DEFINITION: this case fails with this text, the one after it still counts
  suite <<<'. "$HELPERS"; '"$4"'; good() { pass good; }; side '"$2"' good'
  assert_eq "side: $1 fails" "1|# 1 passed, 1 failed" "$WD_RC|$(tail -1 <<<"$WD_OUT")"; assert_has "... it says so" "$WD_OUT" "$3"
}
wrong "a case that does not exist" "no_such_case" "FAIL all of: no_such_case -- there is no such case" ":"
wrong "an empty name" "''" "there is no such case" ":"
wrong "a case that prints no result" "silent" "FAIL all of: silent -- the case printed no result" 'silent() { echo "# hello"; false; }'
wrong "a case that returns before its checks" "back" "the case printed no result" 'back() { [ -n "" ] || return 0; pass never; }'
suite <<<'. "$HELPERS"; early() { pass first; exit 0; }; good() { pass good; }; side early good'
assert_eq "side: a case that ends early fails, whatever it has printed" "1|1|# 2 passed, 1 failed" "$WD_RC|$(grep -c 'FAIL all of: early -- the case ended early' <<<"$WD_OUT")|$(tail -1 <<<"$WD_OUT")"
suite <<<'. "$HELPERS"; LIST=""; side $LIST'; assert_eq "side: without a case it fails" "1|# 0 passed, 1 failed" "$WD_RC|$(tail -1 <<<"$WD_OUT")"

# A case that never ends, with processes below it that ignore every signal they can. It is stopped with them; a process that does not belong to it,
# a case that still runs, and one that starts afterwards are not touched.
sleep 600 & stranger=$!
export PIDS="$T/pids"; : >"$PIDS"
suite KIT_TEST_LIMIT=$((6 * SLOWER)) KIT_TEST_JOBS=2 LONG=$((2 * SLOWER)) <<'S'
. "$HELPERS"
hangs() {
  pass "before it hangs"; trap '' INT TERM HUP
  "$BASH" -c 'trap "" INT TERM HUP; echo $$ >>"$PIDS"; "$BASH" -c '\''echo $$ >>"$PIDS"; while :; do sleep 1; done'\'' & while :; do sleep 1; done' &
  while :; do sleep 1; done
}
long() { sleep "$LONG"; pass "long $1"; }
side hangs "long 1" "long 2"; pass "the suite goes on"
S
assert_eq "side: a case that never ends is stopped and fails, the others count" "1|# 4 passed, 1 failed" "$WD_RC|$(tail -1 <<<"$WD_OUT")"
assert_has "... it says so" "$WD_OUT" "FAIL all of: hangs -- no new result for $((6 * SLOWER)) s, stopped"
sleep 0.3; left=""; n=0; while read -r p; do n=$((n + 1)); ! alive "$p" || left="$left $p"; done <"$PIDS"
assert_eq "... with everything it has started" "2 started, left:" "$n started, left:$left"
[ -z "$left" ] || kill -KILL $left
alive $stranger && pass "... and nothing else" || fail "... and nothing else" "a process of the suite around it is gone"
kill $stranger; wait $stranger 2>/dev/null

# The limit is for a case that hangs, not for a slow machine: a case that goes on to print results is not stopped, however long it takes in all.
# (One that prints without end is stopped after ten times the limit.)
suite KIT_TEST_LIMIT=$((3 * SLOWER)) STEP=$((2 * SLOWER)) <<<'. "$HELPERS"; steady() { local i; for i in 1 2 3 4; do sleep "$STEP"; pass "step $i"; done; }; side steady'
assert_eq "side: a case that takes longer than the limit, but goes on, is not stopped" "0|# 4 passed, 0 failed" "$WD_RC|$(tail -1 <<<"$WD_OUT")"
suite KIT_TEST_LIMIT=1 <<<'. "$HELPERS"; endless() { while :; do pass again; sleep 0.2; done; }; good() { pass good; }; side endless good'
assert_eq "side: a case that prints results without end is stopped too" "1|1" "$WD_RC|$(grep -c 'FAIL all of: endless -- not done after 10 s, stopped' <<<"$WD_OUT")"

# ---------------------------------------------------------------- kill_tree without a ps that knows -o
if [ -r /proc/self/stat ]; then
  sh -c 'sleep 600 & sleep 600; :' & top=$!; sleep 600 & stranger=$!; sleep 0.3
  ps() { return 1; }; n=$(tree_of $top | grep -c .); kill_tree $top; unset -f ps; wait $top 2>/dev/null
  assert_eq "kill_tree by /proc: the process, and the two below it" "3|" "$n|$(tree_of $top)"
  alive $stranger && pass "... and nothing else" || fail "... and nothing else" "gone"; kill $stranger; wait $stranger 2>/dev/null

# The limit is for a case that hangs, not for a slow machine: a case that goes on to print results is not stopped, however long it takes in all.
# (One that prints without end is stopped after ten times the limit.)
suite KIT_TEST_LIMIT=$((3 * SLOWER)) STEP=$((2 * SLOWER)) <<<'. "$HELPERS"; steady() { local i; for i in 1 2 3 4; do sleep "$STEP"; pass "step $i"; done; }; side steady'
assert_eq "side: a case that takes longer than the limit, but goes on, is not stopped" "0|# 4 passed, 0 failed" "$WD_RC|$(tail -1 <<<"$WD_OUT")"
suite KIT_TEST_LIMIT=1 <<<'. "$HELPERS"; endless() { while :; do pass again; sleep 0.2; done; }; good() { pass good; }; side endless good'
assert_eq "side: a case that prints results without end is stopped too" "1|1" "$WD_RC|$(grep -c 'FAIL all of: endless -- not done after 10 s, stopped' <<<"$WD_OUT")"
else echo "SKIP kill_tree by /proc: there is none"; fi
with_timeout 1 sh -c 'sleep 600 & echo $!; sleep 600; :'; assert_eq "with_timeout: 124" 124 "$WD_RC"; sleep 0.2
! alive "$WD_OUT" && pass "... the process below it is gone too" || { fail "... the process below it is gone too" "$WD_OUT"; kill "$WD_OUT"; }
finish

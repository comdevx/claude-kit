#!/bin/bash
# heavy-lock after a signal: the units must stay held until every process of the job is gone, also when the shell that started them died
# first and they were reparented. Each case queues a second full-budget job that looks, at the moment it starts, whether a process of
# the first job is still alive. `sleep` jobs only.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/heavy-lock-lib.sh"
export HEAVY_LOCK_TIMEOUT=$((60 * SLOW)) TOP="$TMP/programs"; mkdir "$TOP"
alive() { local p; for p in "$TMP"/*.pid; do [ -s "$p" ] && kill -0 "$(cat "$p")" 2>/dev/null && return 0; done; return 1; }
export -f alive
# CMD in its own process group with default signal handling, like a command started by a terminal or a harness
group() { perl -e 'setpgrp(0, 0); $SIG{$_} = "DEFAULT" for qw(INT QUIT HUP TERM); exec @ARGV or die' "$@" & G=$!; }
member() { mine "$TMP/m.pid"; }; ALONE_END='p="$(member)" && kill -9 "$p"'

# helper programs of the jobs
cat >"$TOP/fg" <<'S'
#!/bin/bash
echo $$ >"$TMP/m.pid"; exec sleep $((25 * SLOW))
S
cat >"$TOP/slow" <<'S'
#!/bin/bash
trap 'sleep 4; echo clean >"$TMP/clean"; exit' TERM INT HUP
echo $$ >"$TMP/m.pid"; while [ $SECONDS -lt $((40 * SLOW)) ]; do sleep 0.1 & wait; done # (a bash that waits for a plain command can drop an INT)
S
{ echo "#!$(command -v /opt/homebrew/bin/bash || command -v /usr/local/bin/bash || echo /bin/bash)"; sed 1d "$TOP/slow"; } >"$TOP/slow-env" # shows its environment to ps
printf '#!/usr/bin/perl\nsetpgrp(0, 0); exec { $ARGV[0] } @ARGV;\n' >"$TOP/newgroup"
chmod +x "$TOP"/*

one() { # name SIGNAL group|wrapper wanted-exit max-seconds clean|any CMD...
  local name="$1" sig="$2" how="$3" want="$4" max="$5" clean="$6" g o rc t0 el left=no; shift 6
  group "$HL" run -w 10 -n job -- "$@" 2>>"$TMP/err"; g=$G
  until_ok 10 test -s "$TMP/m.pid" || { fail "$name" "job did not start: $(cat "$TMP/err")"; return; }
  sleep 0.3
  "$HL" run -w 10 -n next -- bash -c 'alive && echo ALIVE || echo gone' >"$TMP/next" 2>/dev/null & o=$!
  until_ok 5 waiting next
  t0=$SECONDS; if [ "$how" = group ]; then kill "-$sig" "-$g"; else kill "-$sig" "$g"; fi
  wait "$g"; rc=$?; el=$((SECONDS - t0)); alive && left=yes; wait "$o"
  # (the system bash 3.2 itself ends with 129 when INT interrupts its `wait`)
  [ "$rc" = 129 ] && [ "$sig" = INT ] && [ "${BASH_VERSINFO[0]}" = 3 ] && rc=130
  check "$name (${el}s)" "$([ "$rc" = "$want" ] && [ $left = no ] && [ "$(cat "$TMP/next")" = gone ] && [ $el -le $((max * SLOW)) ] && { [ "$clean" = any ] || [ -f "$TMP/clean" ]; } && ! grep -q "still running" "$TMP/err" && echo ok)" \
    "rc=$rc want $want, member alive at wrapper exit=$left, when the next job started=$(cat "$TMP/next"), cleanup=$(cat "$TMP/clean" 2>/dev/null) $(cat "$TMP/err")"
}
# SIGNAL group|wrapper EXIT-CODE
foreground_child() { one "$1-$2-foreground-child" "$1" "$2" "$3" 8 any bash -c '"$TOP/fg"; true'; }
background_child() { # 8 = before the TERM that comes after 10 s, also on a busy machine; a shell starts `&` jobs with INT ignored
  local max=8; [ "$1" != INT ] || max=14; one "$1-$2-background-child-and-wait" "$1" "$2" "$3" $max any bash -c '"$TOP/fg" & wait; true'
}
grandchild() { # (after INT: bash goes on, to `true`, when its child handled the INT and ended normally)
  local w="$3"; [ "$1" != INT ] || w=0; one "$1-$2-grandchild-needs-4s" "$1" "$2" "$w" 9 clean bash -c 'bash -c "\"\$TOP/slow\"; true"; true'
}
# one way of recognizing members is lost, another must do
closed_descriptor() { one closed-descriptor TERM group 143 9 clean bash -c 'for i in 100 101 102; do eval "exec $i>&-"; done; "$TOP/slow"; true'; }
other_group() { one left-the-group TERM group 143 9 clean bash -c '"$TOP/newgroup" "$TOP/slow"; true'; }
both_lost() { one left-the-group-and-closed-descriptor TERM group 143 9 clean bash -c 'for i in 100 101 102; do eval "exec $i>&-"; done; "$TOP/newgroup" "$TOP/slow-env"; true'; }
nested() { one nested TERM group 143 9 clean "$HL" run -n inner -- bash -c '"$TOP/slow"; true'; }

two_jobs() { # two jobs in one group must not wait for each other's wrapper
  group bash -c '"$HL" run -n a -- sleep $((25 * SLOW)) & echo $! >"$TMP/w1"; "$HL" run -n b -- sleep $((25 * SLOW)) & echo $! >"$TMP/w2"; wait' 2>/dev/null
  until_ok 5 sh -c '"$HL" status --all | grep -q "2 running"'; sleep 0.3; t0=$SECONDS; kill -TERM "-$G"; wait "$G"
  until_ok 20 sh -c '! kill -0 $(cat "$TMP/w1") 2>/dev/null && ! kill -0 $(cat "$TMP/w2") 2>/dev/null'; el=$((SECONDS - t0))
  check "two jobs in one signalled group end at once (${el}s)" "$([ $el -le $((9 * SLOW)) ] && queue | grep -q ' 0 running, 0 waiting' && echo ok)" "$(queue)"
}
daemon() { # no signal: a daemon left behind is not waited for and stays alive
  t0=$SECONDS; "$HL" run -- bash -c '"$TOP/fg" >/dev/null 2>&1 & while [ ! -s "$TMP/m.pid" ]; do sleep 0.05; done'; rc=$?; el=$((SECONDS - t0))
  check "a normal end does not wait for a daemon" "$([ $rc = 0 ] && [ $el -le $((5 * SLOW)) ] && alive && [ "$("$HL" status)" = free ] && echo ok)" "rc=$rc ${el}s"
}
capped() { # a member that never stops: capped, named
  export HEAVY_LOCK_KILL_WAIT=2; group "$HL" run -- bash -c 'bash -c "trap \"\" TERM; echo \$\$ >\"\$TMP/m.pid\"; exec sleep $((40 * SLOW))"; true' 2>>"$TMP/err"; until_ok 5 test -s "$TMP/m.pid"; sleep 0.2
  t0=$SECONDS; kill -TERM "-$G"; wait "$G"; rc=$?; el=$((SECONDS - t0))
  check "an orphan that ignores TERM: held until the cap, then named" "$([ $rc = 143 ] && [ $el -ge 2 ] && [ $el -le $((15 * SLOW)) ] && grep -q "still running after TERM.* $(cat "$TMP/m.pid")" "$TMP/err" && echo ok)" "rc=$rc ${el}s $(cat "$TMP/err")"
}
wrapper_killed() { # CMD lives on, units are free at once, no temp directory is left
  export TMPDIR="$TMP/tmp"; mkdir "$TMPDIR"; "$HL" run -w 10 -- bash "$TOP/fg" & w=$!; until_ok 5 test -s "$TMP/m.pid"; kill -9 $w; wait $w; until_ok 3 sh -c '[ -z "$(ls "$TMPDIR")" ]'
  check "kill -9 of the wrapper: CMD goes on without units, nothing left in TMPDIR" "$(alive && "$HL" status --all | grep -q '^budget: 0 of 10' && [ -z "$(ls "$TMPDIR")" ] && echo ok)" "$("$HL" status --all), tmp: $(ls "$TMPDIR")"
}

BOTH=""; [ "$(head -1 "$TOP/slow-env")" = "#!/bin/bash" ] || BOTH=both_lost
CASES=(); for h in group wrapper; do CASES+=("background_child INT $h 130"); for s in TERM:143 INT:130 HUP:129; do CASES+=("grandchild ${s%:*} $h ${s#*:}"); done; done
CASES+=(closed_descriptor other_group $BOTH nested capped)
for h in group wrapper; do for s in TERM:143 INT:130 HUP:129; do CASES+=("foreground_child ${s%:*} $h ${s#*:}"); done; for s in TERM:143 HUP:129; do CASES+=("background_child ${s%:*} $h ${s#*:}"); done; done
side "${CASES[@]}" two_jobs daemon wrapper_killed
[ "$PASSES" -ge 25 ] || fail "all cases ran" "only $PASSES passed"
finish

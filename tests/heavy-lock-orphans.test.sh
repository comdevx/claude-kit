#!/bin/bash
# heavy-lock after a signal: the units must stay held until every process of the job is gone, also when the shell that started them died
# first and they were reparented. Each case queues a second full-budget job that looks, at the moment it starts, whether a process of
# the first job is still alive. `sleep` jobs only, an own HEAVY_LOCK_DIR per case; T is the directory of the case.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/heavy-lock-lib.sh"
export HEAVY_LOCK_TIMEOUT=$((60 * SLOW)); KEEP="$T"; trap 'rm -rf "$KEEP"' EXIT; TOP="$TMP"
alive() { local p; for p in "$T"/*.pid; do [ -s "$p" ] && kill -0 "$(cat "$p")" 2>/dev/null && return 0; done; return 1; }
export -f alive
# CMD in its own process group with default signal handling, like a command started by a terminal or a harness
group() { perl -e 'setpgrp(0, 0); $SIG{$_} = "DEFAULT" for qw(INT QUIT HUP TERM); exec @ARGV or die' "$@" & G=$!; }

# helper programs of the jobs
cat >"$TOP/fg" <<'S'
#!/bin/bash
echo $$ >"$T/m.pid"; exec sleep $((25 * SLOW))
S
cat >"$TOP/slow" <<'S'
#!/bin/bash
trap 'sleep 4; echo clean >"$T/clean"; exit' TERM INT HUP
echo $$ >"$T/m.pid"; while :; do sleep 0.1; done
S
{ echo "#!$(command -v /opt/homebrew/bin/bash || command -v /usr/local/bin/bash || echo /bin/bash)"; sed 1d "$TOP/slow"; } >"$TOP/slow-env" # shows its environment to ps
printf '#!/usr/bin/perl\nsetpgrp(0, 0); exec { $ARGV[0] } @ARGV;\n' >"$TOP/newgroup"
chmod +x "$TOP"/*; export TOP

one() { # name SIGNAL group|wrapper wanted-exit max-seconds clean|any CMD...
  local name="$1" sig="$2" how="$3" want="$4" max="$5" clean="$6" g o rc t0 el left=no; shift 6
  export T="$TOP/$name"; mkdir -p "$T"; export HEAVY_LOCK_DIR="$T/l"
  group "$HL" run -w 10 -n job -- "$@" 2>"$T/err"; g=$G
  until_ok 10 test -s "$T/m.pid" || { echo "FAIL $name (job did not start: $(cat "$T/err"))"; return; }
  sleep 0.3
  "$HL" run -w 10 -n next -- bash -c 'alive && echo ALIVE || echo gone' >"$T/next" 2>/dev/null & o=$!
  until_ok 5 sh -c '"$HL" status --all | grep -q "^waiting: .next"'
  t0=$SECONDS; if [ "$how" = group ]; then kill "-$sig" "-$g"; else kill "-$sig" "$g"; fi
  wait "$g"; rc=$?; el=$((SECONDS - t0)); alive && left=yes; wait "$o"
  # (the system bash 3.2 itself ends with 129 when INT interrupts its `wait`)
  [ "$rc" = 129 ] && [ "$sig" = INT ] && [ "${BASH_VERSINFO[0]}" = 3 ] && rc=130
  if [ "$rc" = "$want" ] && [ $left = no ] && [ "$(cat "$T/next")" = gone ] && [ $el -le $((max * SLOW)) ] && { [ "$clean" = any ] || [ -f "$T/clean" ]; } \
    && ! grep -q "still running" "$T/err"; then echo "ok   $name (${el}s)"
  else echo "FAIL $name (rc=$rc want $want, member alive at wrapper exit=$left, when the next job started=$(cat "$T/next"), ${el}s, cleanup=$(cat "$T/clean" 2>/dev/null)) $(cat "$T/err")"; fi
  p="$(mine "$T/m.pid")" && kill -9 "$p"
}

{ # all cases at once: they only sleep
  for h in group wrapper; do for s in TERM:143 INT:130 HUP:129; do
    n="${s%:*}-$h"; w="${s#*:}"; bgmax=8; [ "${s%:*}" = INT ] && bgmax=14 # 8 = before the TERM that comes after 10 s, also on a busy machine; a shell starts `&` jobs with INT ignored
    one "$n-foreground-child" "${s%:*}" $h "$w" 8 any bash -c '"$TOP/fg"; true' &
    one "$n-background-child-and-wait" "${s%:*}" $h "$w" $bgmax any bash -c '"$TOP/fg" & wait; true' &
    [ "${s%:*}" = INT ] && w=0 # bash goes on (to `true`) when its child handled the INT and ended normally
    one "$n-grandchild-needs-4s" "${s%:*}" $h "$w" 9 clean bash -c 'bash -c "\"\$TOP/slow\"; true"; true' &
  done; done
  # one way of recognizing members is lost, another must do
  one closed-descriptor TERM group 143 9 clean bash -c 'for i in 100 101 102; do eval "exec $i>&-"; done; "$TOP/slow"; true' &
  one left-the-group TERM group 143 9 clean bash -c '"$TOP/newgroup" "$TOP/slow"; true' &
  if [ "$(head -1 "$TOP/slow-env")" != "#!/bin/bash" ]; then
    one left-the-group-and-closed-descriptor TERM group 143 9 clean bash -c 'for i in 100 101 102; do eval "exec $i>&-"; done; "$TOP/newgroup" "$TOP/slow-env"; true' &
  fi
  one nested TERM group 143 9 clean "$HL" run -n inner -- bash -c '"$TOP/slow"; true' &
  ( # two jobs in one group must not wait for each other's wrapper
    export T="$TOP/two" HEAVY_LOCK_DIR="$TOP/two/l"; mkdir -p "$T"
    group bash -c '"$HL" run -n a -- sleep "$(x 25)" & echo $! >"$T/w1"; "$HL" run -n b -- sleep "$(x 25)" & echo $! >"$T/w2"; wait' 2>/dev/null
    until_ok 5 sh -c '"$HL" status --all | grep -q "2 running"'; sleep 0.3; t0=$SECONDS; kill -TERM "-$G"; wait "$G"
    until_ok 20 sh -c '! kill -0 $(cat "$T/w1") 2>/dev/null && ! kill -0 $(cat "$T/w2") 2>/dev/null'; el=$((SECONDS - t0))
    [ $el -le $((9 * SLOW)) ] && echo "ok   two jobs in one signalled group end at once (${el}s)" || echo "FAIL two jobs in one signalled group (${el}s)" ) &
  ( # no signal: a daemon left behind is not waited for and stays alive
    export T="$TOP/daemon" HEAVY_LOCK_DIR="$TOP/daemon/l"; mkdir -p "$T"; t0=$SECONDS
    "$HL" run -- bash -c '"$TOP/fg" >/dev/null 2>&1 & while [ ! -s "$T/m.pid" ]; do sleep 0.05; done'; rc=$?; el=$((SECONDS - t0))
    [ $rc = 0 ] && [ $el -le $((5 * SLOW)) ] && alive && [ "$("$HL" status)" = free ] && echo "ok   a normal end does not wait for a daemon" || echo "FAIL normal end with a daemon (rc=$rc ${el}s)"; kill "$(mine "$T/m.pid")" ) &
  ( # a member that never stops: capped, named
    export T="$TOP/cap" HEAVY_LOCK_DIR="$TOP/cap/l"; mkdir -p "$T"
    export HEAVY_LOCK_KILL_WAIT=2; group "$HL" run -- bash -c 'bash -c "trap \"\" TERM; echo \$\$ >\"\$T/m.pid\"; sleep $((40 * SLOW)); true"; true' 2>"$T/err"; until_ok 5 test -s "$T/m.pid"; sleep 0.2
    t0=$SECONDS; kill -TERM "-$G"; wait "$G"; rc=$?; el=$((SECONDS - t0))
    [ $rc = 143 ] && [ $el -ge 2 ] && [ $el -le $((15 * SLOW)) ] && grep -q "still running after TERM.* $(cat "$T/m.pid")" "$T/err" && echo "ok   an orphan that ignores TERM: held until the cap, then named" || echo "FAIL cap (rc=$rc ${el}s) $(cat "$T/err")"; kill -9 "$(mine "$T/m.pid")" 2>/dev/null ) &
  ( # kill -9 of the wrapper: CMD lives on, units are free at once, no temp directory is left
    export T="$TOP/k9" HEAVY_LOCK_DIR="$TOP/k9/l" TMPDIR="$TOP/k9/tmp"; mkdir -p "$TMPDIR"
    "$HL" run -w 10 -- bash "$TOP/fg" & w=$!; until_ok 5 test -s "$T/m.pid"; kill -9 $w; wait $w; nap 1.2
    alive && "$HL" status --all | grep -q '^budget: 0 of 10' && [ -z "$(ls "$TMPDIR")" ] && echo "ok   kill -9 of the wrapper: CMD goes on without units, nothing left in TMPDIR" || echo "FAIL kill -9 of the wrapper ($("$HL" status --all), tmp: $(ls "$TMPDIR"))"; kill "$(mine "$T/m.pid")" ) &
  wait
} >"$TOP/out" 2>"$TOP/noise"
while IFS= read -r l; do case "$l" in "ok   "*) pass "${l#ok   }" ;; FAIL*) fail "${l#FAIL }" "" ;; *) echo "$l" ;; esac; done <<<"$(sort "$TOP/out")"
[ "$PASSES" -ge 25 ] || fail "all cases ran" "only $PASSES passed"
finish

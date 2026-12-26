#!/bin/bash
# heavy-lock when things go wrong: signals to the wrapper or to its whole process group, lock files deleted under a waiter, a wakeup line
# that arrives after the wrapper stopped reading. `sleep` jobs only.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/heavy-lock-lib.sh"
export HEAVY_LOCK_TIMEOUT=$((20 * SLOW))
trap 'stop_jobs; fresh; rm -rf "$T"' EXIT
alive() { kill -0 "$(cat "$TMP/$1.pid")" 2>/dev/null; }
used() { "$HL" status --all | sed -n 's/^budget: \([0-9]*\) of.*/\1/p'; }
# start CMD as leader of its own process group with default signal handling (async jobs start with INT ignored)
group() { perl -e 'setpgrp(0, 0); $SIG{$_} = "DEFAULT" for qw(INT QUIT HUP TERM); exec @ARGV or die' "$@" 2>>"$TMP/err" & LAST=$!; }
stop_left() { # end what a failing case left behind (only if the pid is still one of ours)
  local f p; for f in "$TMP"/*.pid; do
    p="$(mine "$f")" && kill -9 "$p"
  done
}
fresh() { stop_left; forget; rm -rf "$HEAVY_LOCK_DIR" "$TMP"/*.pid "$TMP/ran"; : >"$TMP/err"; }

# --- signals to the whole process group (Ctrl-C, closed terminal, a harness killing the group)
fresh; group "$HL" run -w 10 -- bash -c 'trap "" INT; echo $$ >"$TMP/a.pid"; sleep $((3 * SLOW))'; g=$LAST; until_ok 5 test -s "$TMP/a.pid"
kill -INT "-$g"; sleep 0.8; u="$(used)"; st="$("$HL" status)"; al=no; alive a && al=yes; wait "$g"
check "INT to the group, CMD ignores it: units and name stay held" "$([ $al = yes ] && [ "$u" = 10 ] && [ "$st" != free ] && [ "$(used)" = 0 ] && echo ok)" "alive=$al used=$u status=$st"

fresh; group nohup "$HL" run -w 10 -- bash -c 'echo $$ >"$TMP/a.pid"; exec sleep $((3 * SLOW))' >/dev/null; g=$LAST; until_ok 5 test -s "$TMP/a.pid"
kill -HUP "-$g"; sleep 0.8; u="$(used)"; al=no; alive a && al=yes; wait "$g"; rc=$?
check "HUP to the group under nohup: job goes on and keeps its units" "$([ $al = yes ] && [ "$u" = 10 ] && [ $rc = 0 ] && echo ok)" "alive=$al used=$u rc=$rc"

for s in TERM QUIT INT; do
  fresh; group "$HL" run -w 10 -- bash -c 'trap "sleep $((2 * SLOW)); exit 9" TERM QUIT INT; echo $$ >"$TMP/a.pid"; while :; do sleep 0.1; done'; g=$LAST; until_ok 5 test -s "$TMP/a.pid"; sleep 0.2
  kill "-$s" "-$g"; sleep 0.8; u="$(used)"; al=no; alive a && al=yes; wait "$g"; rc=$?
  check "$s to the group: units stay held until CMD has shut down" "$([ $al = yes ] && [ "$u" = 10 ] && [ $rc = 9 ] && [ "$(used)" = 0 ] && echo ok)" "alive=$al used=$u rc=$rc"
done

# bash 5.2 forgets a child whose end comes together with a trapped signal during `wait`; heavy-lock then waited forever (about 1 in 15)
many() { # N jobs at once, each signalled with its group as soon as it runs: prints how many do not end with 143 within 12 s
  local i left p; left=0; local -a gs=()
  for i in $(seq 1 "$1"); do HEAVY_LOCK_DIR="$TMP/many/$i" group "$HL" run -- sh -c 'sleep $((25 * SLOW)) & echo $! >"$TMP/many.'"$i"'"; wait; true'; gs+=("$LAST"); done
  for i in $(seq 1 "$1"); do until_ok 10 test -s "$TMP/many.$i"; done; sleep 0.3; for p in "${gs[@]}"; do kill -TERM "-$p"; done
  for p in "${gs[@]}"; do until_ok 12 sh -c "! kill -0 $p" || kill -9 "$p"; wait "$p"; [ $? = 143 ] || left=$((left+1)); done 2>/dev/null
  rm -rf "$TMP"/many "$TMP"/many.*; echo "$left"
}
fresh; mkdir "$TMP/many"; bad="$(many 24)"; mkdir "$TMP/many"; bad="$bad $(many 24)"
check "TERM to the group: every one of 48 jobs ends" "$([ "$bad" = "0 0" ] && echo ok)" "hanging or wrong exit code: $bad"

# --- heavy-lock as process 1 (a container without --init): its own subshells have parent 1 too and are not orphans of the
# job. Needs a PID namespace: root on Linux, in a container with CAP_SYS_ADMIN.
if unshare --pid --fork --mount-proc true 2>/dev/null; then
  first() { # CMD: heavy-lock as process 1 of a new namespace; CMD signals the whole group itself. Sets RC and EL
    local t0; fresh; t0=$SECONDS; group unshare --pid --fork --mount-proc env HEAVY_LOCK_KILL_WAIT=8 "$HL" run -- bash -c "$1"; wait "$LAST"; RC=$?; EL=$((SECONDS - t0)); }
  bad=""; for s in INT TERM; do
    first 'echo "$PPID" >"$TMP/ran"; trap "exit 0" INT TERM; sleep 0.3; kill -'$s' 0; sleep 1'
    [ "$RC" = 0 ] && [ "$(cat "$TMP/ran")" = 1 ] && [ $EL -le $((4 * SLOW)) ] && ! grep -q "still running" "$TMP/err" || bad="$bad [$s: rc=$RC ${EL}s $(cat "$TMP/err")]"; done
  check "as process 1: the end after a signal to the group does not wait for heavy-lock itself" "$([ -z "$bad" ] && echo ok)" "$bad"
  first 'bash -c "trap \"sleep 2.5; echo clean >\\\"\$TMP/ran\\\"; exit\" TERM; while :; do sleep 0.1; done" & trap "exit 0" TERM; sleep 0.5; kill -TERM 0; sleep 1'
  check "... but still for a child of the job whose parent has died" "$(grep -q clean "$TMP/ran" && [ $EL -ge 2 ] && [ $EL -le $((6 * SLOW)) ] && ! grep -q "still running" "$TMP/err" && echo ok)" "rc=$RC ${EL}s $(cat "$TMP/ran" "$TMP/err")"
else echo "SKIP heavy-lock as process 1: no PID namespace here"; fi

# --- signals to the wrapper only: nothing started by CMD survives
cat >"$TMP/slow.sh" <<'S'
#!/bin/bash
trap 'sleep $SLOW; echo stopped >"$TMP/ran"; exit' TERM INT HUP
echo $$ >"$TMP/b.pid"; while :; do sleep 0.1; done
S
chmod +x "$TMP/slow.sh"
for s in TERM:143 HUP:129; do
  fresh; group "$HL" run -- bash -c 'sleep $((30 * SLOW)) & echo $! >"$TMP/a.pid"; wait; true'; g=$LAST; until_ok 5 test -s "$TMP/a.pid"
  kill "-${s%:*}" "$g"; wait "$g"; rc=$?; al=no; alive a && al=yes
  check "${s%:*} to the wrapper: grandchildren end too, exit ${s#*:}" "$([ $al = no ] && [ $rc = "${s#*:}" ] && [ "$("$HL" status)" = free ] && echo ok)" "alive=$al rc=$rc"
done
fresh; group "$HL" run -w 10 -- bash -c '"$TMP/slow.sh"; true'; g=$LAST; until_ok 5 test -s "$TMP/b.pid"
kill -TERM "$g"; sleep 0.4; u="$(used)"; wait "$g"; al=no; alive b && al=yes
check "TERM: units stay held while a grandchild shuts down" "$([ "$u" = 10 ] && [ $al = no ] && [ -f "$TMP/ran" ] && echo ok)" "used=$u alive=$al"
fresh; group "$HL" run -- bash -c 'trap "sleep $SLOW.2; echo clean >\"\$TMP/ran\"; exit" TERM; echo $$ >"$TMP/a.pid"; while :; do sleep 0.1; done'; g=$LAST; until_ok 5 test -s "$TMP/a.pid"; sleep 0.2
kill -TERM "$g"; sleep 0.6; kill -0 "$g" 2>/dev/null; al=$?; wait "$g"
check "TERM to the wrapper: CMD can finish its own cleanup" "$([ $al = 0 ] && grep -q clean "$TMP/ran" && echo ok)" "wrapper gone=$al"
fresh; group "$HL" run -- perl -e 'setpgrp(0, 0); open(my $f, ">", "$ENV{TMP}/a.pid"); print $f $$; close $f; sleep 30 * $ENV{SLOW}'; g=$LAST; until_ok 5 test -s "$TMP/a.pid"
kill -TERM "-$g"; wait "$g"; al=no; alive a && al=yes
check "TERM to the group reaches a CMD that left the group" "$([ $al = no ] && echo ok)" "alive=$al"
fresh; group env HEAVY_LOCK_KILL_WAIT=1 "$HL" run -- bash -c 'bash -c "trap \"\" TERM; echo \$\$ >\"\$TMP/a.pid\"; sleep \$((6 * SLOW)); true"; true'; g=$LAST; until_ok 5 test -s "$TMP/a.pid"
t0=$SECONDS; kill -TERM "$g"; wait "$g"; rc=$?; el=$((SECONDS - t0))
check "a process that ignores TERM does not hang the wrapper; it is named" "$([ $rc = 143 ] && [ $el -le $((3 * SLOW)) ] && grep -q "still running after TERM.* $(cat "$TMP/a.pid")" "$TMP/err" && echo ok)" "rc=$rc ${el}s $(cat "$TMP/err")"
p="$(mine "$TMP/a.pid")" && kill -9 "$p"

# --- a signal between getting the lock and starting CMD: `date` (called in between) sends it
mkdir "$TMP/shim"; cat >"$TMP/shim/date" <<'S'
#!/bin/bash
if [ -n "${SIG_AT_DATE:-}" ]; then while [ ! -s "$TMP/w.pid" ]; do /bin/sleep 0.05; done; kill "-$SIG_AT_DATE" "$(cat "$TMP/w.pid")"; /bin/sleep 0.2; fi
exec /bin/date "$@"
S
chmod +x "$TMP/shim/date"
for s in TERM:143 INT:130; do
  fresh; group env PATH="$TMP/shim:$PATH" SIG_AT_DATE="${s%:*}" "$HL" run -- bash -c 'echo ran >"$TMP/ran"'; g=$LAST; echo "$g" >"$TMP/w.pid"; wait "$g"; rc=$?; rm -f "$TMP/w.pid"
  check "${s%:*} just before CMD starts: CMD does not run, exit ${s#*:}" "$([ $rc = "${s#*:}" ] && [ ! -f "$TMP/ran" ] && [ "$("$HL" status)" = free ] && [ "$(used)" = 0 ] && echo ok)" "rc=$rc ran=$(cat "$TMP/ran" 2>/dev/null)"
done

# --- lock files deleted while a job waits
fresh; "$HL" run -n e -- sleep "$(x 2)" & h=$!; until_ok 5 held e
HEAVY_LOCK_TIMEOUT=$((6 * SLOW)) "$HL" run -n e -- bash -c 'date +%s >"$TMP/ran"; "$HL" status e >"$TMP/st"; true' 2>"$TMP/err" & w=$!; until_ok 5 waiting e
rm -f "$HEAVY_LOCK_DIR/e.lock"; sleep 0.9; early=no; [ -f "$TMP/ran" ] && early=yes; wait "$h"; wait "$w"; rc=$?
check "<NAME>.lock deleted: the waiter still waits for the holder, then runs" "$([ $rc = 0 ] && [ $early = no ] && [ -f "$TMP/ran" ] && ! grep -q 'closed filehandle' "$TMP/err" && echo ok)" "rc=$rc early=$early $(cat "$TMP/err")"
check "the waiter then holds the file that others see" "$(grep -q "^'e' held by" "$TMP/st" 2>/dev/null && echo ok)" "$(cat "$TMP/st" 2>/dev/null)"
fresh; rm -f "$TMP/st"; "$HL" run -n e -- sleep "$(x 1.5)" & h=$!; until_ok 5 held e
"$HL" run -n e -- bash -c '"$HL" status e >"$TMP/st"; true' 2>"$TMP/err" & w=$!; until_ok 5 waiting e
rm -f "$HEAVY_LOCK_DIR/e.lock"; : >"$HEAVY_LOCK_DIR/e.lock"; wait "$h"; wait "$w"; rc=$?
check "<NAME>.lock deleted and recreated: the waiter locks the new file" "$([ $rc = 0 ] && grep -q "^'e' held by" "$TMP/st" && echo ok)" "rc=$rc $(cat "$TMP/st")"

# --- the wrapper learned LOCKED from the state file and closed the pipe before the helper printed
cat >"$TMP/shim/perl" <<'S'
#!/usr/bin/perl
if (@ARGV >= 2 && $ARGV[0] eq '-e' && $ENV{SLOW_LOCKED}) { $ARGV[1] =~ s/print "LOCKED\\n";/select(undef, undef, undef, 1.6); print "LOCKED\\n";/ and do { open(my $h, '>>', "$ENV{TMP}/hit"); print $h "x\n"; }; }
exec('/usr/bin/perl', @ARGV) or die "shim: $!\n";
S
chmod +x "$TMP/shim/perl"
fresh; out="$(PATH="$TMP/shim:$PATH" SLOW_LOCKED=1 "$HL" run -w 10 -- bash -c 'sleep 2.5; "$HL" status --all; "$HL" status' 2>&1)"
check "a late wakeup line does not kill the lock holder (SIGPIPE)" "$([ -s "$TMP/hit" ] && grep -q '^budget: 10 of 10' <<<"$out" && grep -q "^'build' held by" <<<"$out" && echo ok)" "$out"

finish

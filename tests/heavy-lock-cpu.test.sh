#!/bin/bash
# heavy-lock's CPU check: a job starts only if the cores really busy + its weight fit the machine. The measurement is fake (a ps and
# an iostat that report what the case wants), so the load of this machine does not matter; only the last case measures for real.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/heavy-lock-lib.sh" machine
export HEAVY_LOCK_TIMEOUT=$((60 * SLOW))
# numbers that depend on how fast the fake tools answer: exact enough only on a fast machine
c6='[4-9]\.[0-9]'; c3='[1-5]\.[0-9]'; after='[3-5]s'; [ "$SLOW" = 1 ] || { c6='[0-9][0-9]*\.[0-9]'; c3="$c6"; after='[0-9][0-9]*s'; }

# 1. enough free cores
fresh 8; t0=$(now); out="$("$HL" run -- echo ran 2>&1)"; rc=$?; dt=$(since "$t0")
check "8 of 12 cores busy, weight 4: starts after one reading, silently (${dt}s)" "$([ $rc = 0 ] && [ "$out" = ran ] && [ "$(measured)" = 1 ] && within "$dt" 10 && echo ok)" "rc=$rc readings=$(measured) $out"

# 2. a program outside the queue fills the machine while the budget is empty
fresh 9; echo "501 1 6 search" >"$FAKE/procs"
bg_run run -n a -- true; a=$LAST; until_ok 8 grep -q "waiting for free CPU" "$TMP/err"; sleep 2; run=no; kill -0 "$a" 2>/dev/null && run=yes
check "9 of 12 cores busy, weight 4: waits, although no unit is in use" "$([ $run = yes ] && queue | grep -q '^budget: 0 of 10 .* 0 running, 1 waiting' && echo ok)" "waiting=$run $(queue)"
check "says once what is missing and who uses the CPU, marked as outside" "$([ "$(grep -c 'waiting for' "$TMP/err")" = 1 ] && grep -q "free CPU: 9.0 of 12 cores are in use, this job needs 4; top users: 'search' $c6 cores (pid 501) outside the queue" "$TMP/err" && echo ok)" "$(cat "$TMP/err")"
check "status --all: that job waits for free CPU" "$(queue | grep -q "^waiting: 'a' 4u .* - waiting for free CPU" && echo ok)" "$(queue)"
echo 3 >"$FAKE/busy"; t0=$(now); wait "$a"; rc=$?; dt=$(since "$t0")
check "starts without a warning once the CPU is free (${dt}s)" "$([ $run = yes ] && [ $rc = 0 ] && within "$dt" 6 && grep -q "acquired 'a'" "$TMP/err" && ! grep -q warning "$TMP/err" && echo ok)" "rc=$rc $(cat "$TMP/err")"

# 3. short spikes and dips
fresh 3; echo 12 >"$FAKE/next"; t0=$(now); out="$("$HL" run -- echo ran 2>&1)"; dt=$(since "$t0")
check "a short spike does not hold up the start (${dt}s)" "$([ "$out" = ran ] && [ "$(measured)" = 3 ] && within "$dt" 10 && echo ok)" "readings=$(measured) $out"
fresh 11; printf '%s\n' 11 11 11 1 11 11 1 >"$FAKE/next"; bg_run run -n a -- true; a=$LAST
until_ok 20 sh -c '[ "$(grep -c end "$FAKE/calls")" -ge 8 ]'; sleep 0.5; run=no; kill -0 "$a" 2>/dev/null && run=yes
check "a short dip does not start the job" "$([ $run = yes ] && queue | grep -q '0 running, 1 waiting' && echo ok)" "running=$run $(queue)"; stop "$a"

# 4. the wait is bounded and never becomes a failure
fresh 11; t0=$(now); out="$(HEAVY_LOCK_CPU_WAIT=3 "$HL" run -- echo ran 2>&1)"; rc=$?; dt=$(since "$t0")
check "still busy after the longest wait: starts with a warning (${dt}s)" "$([ $rc = 0 ] && le 2 "$dt" && within "$dt" 6 && grep -q "warning: CPU still busy (11.0 of 12 cores, this job needs 4) after $after; starting anyway" <<<"$out" && grep -qx ran <<<"$out" && echo ok)" "rc=$rc $out"
fresh 11; t0=$(now); out="$(HEAVY_LOCK_TIMEOUT=3 "$HL" run -- echo ran 2>&1)"; rc=$?; dt=$(since "$t0")
check "never waits past the timeout, starts instead of exit 75 (${dt}s)" "$([ $rc = 0 ] && le 2 "$dt" && within "$dt" 6 && grep -q warning <<<"$out" && grep -qx ran <<<"$out" && echo ok)" "rc=$rc $out"
fresh 11; bg_run run -n a -- true; a=$LAST; bg_run run --bg -n b -- true; b=$LAST; until_ok 5 waiting a; until_ok 5 waiting b
args() { ps -wwo command= -p "$(grep -l "^NAME=$1\$" "$HEAVY_LOCK_DIR"/.budget/[0-9]* | sed 's/.*\.//')" | tail -1; }
check "the longest wait defaults to 5 min, 20 min for --bg" "$(args a | grep -q ' 12 300 30 12 JOB ' && args b | grep -q ' 12 1200 30 12 JOB ' && echo ok)" "$(args a | cut -c1-200) / $(args b | cut -c1-200)"; stop "$a" "$b"

# 5. when there is no check
fresh 12; t0=$(now); "$HL" run -w 1 -- "$HL" run -n inner -w 8 -- echo ran >"$TMP/o" 2>&1; dt=$(since "$t0")
check "-w 1 and nested runs do not measure (${dt}s)" "$(grep -qx ran "$TMP/o" && [ "$(wc -l <"$TMP/o" | tr -d ' ')" = 1 ] && [ "$(measured)" = 0 ] && "$HL" status --all | grep -q '^cpu: 12.0 of 12' && echo ok)" "readings=$(measured) $(cat "$TMP/o")"
fresh 12; out="$(HEAVY_LOCK_CORES=0 "$HL" run -- echo ran 2>&1)"; n=$(measured); HEAVY_LOCK_CORES=x "$HL" run -- echo ran >"$TMP/o" 2>&1; rc=$?
check "HEAVY_LOCK_CORES=0 turns the check off, a typo is a usage error" "$([ "$out" = ran ] && [ "$n" = 0 ] && [ $rc = 2 ] && ! grep -qx ran "$TMP/o" && echo ok)" "readings=$n rc=$rc $out"
bad=""; fresh fail; t0=$(now); out="$("$HL" run -- echo ran 2>&1)"; [ "$out" = ran ] && [ "$(measured)" = 1 ] || bad="iostat fails: $out"
out="$("$HL" status --all)"; grep -q '^cpu: could not be measured' <<<"$out" || bad="$bad status: $out"
out="$(HEAVY_LOCK_CPU_TOOLS="$TMP/none" "$HL" run -- echo ran 2>&1)"; [ "$out" = ran ] || bad="$bad no tools: $out"; dt=$(since "$t0")
check "a failed measurement does not hold up the job (${dt}s)" "$([ -z "$bad" ] && within "$dt" 4 && echo ok)" "$bad"
fresh 0.5; echo 4 >"$FAKE/cores"; out="$(HEAVY_LOCK_CORES= "$HL" run -w 10 -- echo ran 2>&1)"
check "an idle machine takes a job heavier than its cores" "$([ "$out" = ran ] && echo ok)" "$out"

# 6. jobs that just started
fresh 1; echo "501 1 1 desktop" >"$FAKE/procs"; bg_run run -n a -w 6 -- sleep "$(x 60)"; a=$LAST; until_ok 5 held a
echo 4 >"$FAKE/busy"; echo "501 1 4 desktop" >"$FAKE/procs"; rm -f "$HEAVY_LOCK_DIR/.budget/load"
bg_run run -n b -- true; b=$LAST; until_ok 6 grep -q "waiting for free CPU" "$TMP/err"
check "a job that just started counts before it shows as CPU use" "$(grep -q 'free CPU: 10.0 of 12 cores are in use (6.0 of them reserved for jobs that just started), this job needs 4' "$TMP/err" && echo ok)" "$(cat "$TMP/err")"; stop "$b"
t0=$(now); out="$(HEAVY_LOCK_CPU_WARM=1 "$HL" run -n b -- echo ran 2>&1)"; dt=$(since "$t0")
check "later only its real use counts (${dt}s)" "$([ "$out" = ran ] && within "$dt" 3 && echo ok)" "$out"
job="$(grep -h '^JOB=' "$HEAVY_LOCK_DIR"/.budget/[0-9]* | cut -d= -f2)"
twice() { rm -f "$HEAVY_LOCK_DIR/.budget/load"; out="$(HEAVY_LOCK_CPU_WAIT=2 "$HL" run -n b -- echo ran 2>&1)"; [ "$out" = ran ] && echo ok; }
echo 7 >"$FAKE/busy"; printf '%s\n' "501 1 1 desktop" "601 $a 0 sh" "602 601 6 cc1" >"$FAKE/procs"
check "its real use is not counted twice: child processes" "$(twice)" "$(HEAVY_LOCK_CPU_WAIT=2 "$HL" run -n b -- echo ran 2>&1)"
printf '%s\n' "501 1 1 desktop" "603 1 6 cc1 ${job:-none}" >"$FAKE/procs"
check "... a process whose parent has died" "$(twice)" "$(HEAVY_LOCK_CPU_WAIT=2 "$HL" run -n b -- echo ran 2>&1)"
echo "501 1 1 desktop" >"$FAKE/procs"
check "... children too short-lived for ps" "$(twice)" "$(HEAVY_LOCK_CPU_WAIT=2 "$HL" run -n b -- echo ran 2>&1)"
echo 10 >"$FAKE/busy"; printf '%s\n' "602 $a 6 cc1" "701 1 3 search" >"$FAKE/procs"; rm -f "$HEAVY_LOCK_DIR/.budget/load"; : >"$TMP/err"
HEAVY_LOCK_CPU_WAIT=3 "$HL" run -n b -- true 2>"$TMP/err"
check "the message tells jobs of the queue from other programs" "$(grep -q "free CPU: 10.0 of 12 cores are in use, this job needs 4; top users: 'cc1' $c6 cores (pid 602) of job 'a', 'search' $c3 cores (pid 701) outside the queue" "$TMP/err" && echo ok)" "$(cat "$TMP/err")"
st="$("$HL" status --all)"
check "status --all: busy cores and the programs outside the queue only" "$(grep -q '^cpu: 10.0 of 12 cores busy$' <<<"$st" && grep -q "^outside the queue: 'search' $c3 cores (pid 701)\$" <<<"$st" && ! grep -q cc1 <<<"$st" && echo ok)" "$st"; stop "$a"

fresh 4; bg_run run -n a -w 6 -- sleep "$(x 30)"; a=$LAST; until_ok 5 held a; HEAVY_LOCK_CPU_WAIT=3 "$HL" run -n b -- true 2>"$TMP/e"
check "short-lived processes that were there before do not pass for the new job" "$(grep -q 'free CPU: 10.0 of 12 cores are in use (6.0 ' "$TMP/e" && echo ok)" "$(cat "$TMP/e")"; stop "$a"

# 7. order
fresh 3; bg_run run -n a -w 5 -- sleep "$(x 30)"; a=$LAST; bg_run run -n b -w 5 -- sleep "$(x 30)"; b=$LAST; until_ok 6 grep -q "waiting for free CPU" "$TMP/err"
check "two jobs arriving together: the second counts the first" "$(queue | grep -q '^budget: 5 of 10 .* 1 running, 1 waiting' && echo ok)" "$(queue) $(cat "$TMP/err")"; stop "$a" "$b"
fresh 7; echo 0.6 >"$FAKE/len"; job() { bg_run run -n "$1" -w "$2" -- sh -c "echo $1 >>'$LOG'"; }
job big 7; big=$LAST; until_ok 5 waiting big; job small 2; small=$LAST; until_ok 8 grep -q "waiting for free CPU" "$TMP/err"; sleep 2.5
check "jobs behind the one waiting for CPU stay behind it, also those that would fit" "$(queue | grep -q '0 running, 2 waiting' && [ ! -s "$LOG" ] && echo ok)" "$(queue) $(cat "$LOG")"
over="$(sort -n "$FAKE/calls" | awk '$2=="start"{n++; if (n>m) m=n} $2=="end"{n--} END{print m+0}')"
check "only the job next to start measures, one reading at a time" "$([ "$over" = 1 ] && echo ok)" "at once: $over"
t0=$(now); job light 1; wait "$LAST"; dt=$(since "$t0")
check "a -w 1 job does not wait for free CPU (${dt}s)" "$([ "$(cat "$LOG")" = light ] && within "$dt" 1.5 && queue | grep -q '0 running, 2 waiting' && echo ok)" "$(cat "$LOG")"
echo 1 >"$FAKE/busy"; wait "$big" "$small"
check "then all start, first come, first served" "$([ "$(sed -n 2p "$LOG")" = big ] && [ "$(wc -l <"$LOG" | tr -d ' ')" = 3 ] && echo ok)" "$(cat "$LOG")"

fresh 9; bg_run run --bg -n g -- sh -c "echo g >>'$LOG'"; g=$LAST; until_ok 8 grep -q "waiting for free CPU" "$TMP/err"
t0=$(now); HEAVY_LOCK_TIMEOUT=$((8 * SLOW)) "$HL" run -n n -w 2 -- true 2>/dev/null; rc=$?; dt=$(since "$t0"); n1="$(cat "$LOG")"
fresh_units="$(HEAVY_LOCK_CORES=0 HEAVY_LOCK_TIMEOUT=$((5 * SLOW)) "$HL" run -n full -w 10 -- echo ran 2>&1)"
check "a --bg job waiting for CPU holds back no normal job, by turn or by units (${dt}s)" "$([ $rc = 0 ] && within "$dt" 3 && [ -z "$n1" ] && [ "$fresh_units" = ran ] && waiting g && echo ok)" "rc=$rc $fresh_units $(queue)"
HEAVY_LOCK_CORES=0 bg_run run -n wide -w 8 -- sleep "$(x 30)"; wide=$LAST; until_ok 5 held wide; until_ok 4 sh -c "HEAVY_LOCK_CORES=0 '$HL' status --all | grep -q \"^waiting: 'g' .*for units\""
out="$(HEAVY_LOCK_CORES=0 HEAVY_LOCK_TIMEOUT=$((3 * SLOW)) "$HL" run -n slim -w 2 -- echo ran 2>&1)"; u="$(queue)"; stop "$wide"
check "... also when the units it needs are taken meanwhile" "$([ "$out" = ran ] && grep -q "^waiting: 'g' " <<<"$u" && echo ok)" "$out $u"
echo 1 >"$FAKE/busy"; wait "$g"; check "... and starts when the CPU is free" "$([ "$(cat "$LOG")" = g ] && echo ok)" "$(cat "$LOG")"

fresh 9; bg_run run -n a -w 1 -- sleep "$(x 3)"; until_ok 5 held a; HEAVY_LOCK_CPU_WAIT=2 "$HL" run -n a -- true 2>"$TMP/e"
check "a job that first waited for its name still says when it waits for CPU" "$([ "$(grep -c 'waiting for' "$TMP/e")" = 2 ] && grep -q "waiting for 'a' held by" "$TMP/e" && grep -q 'waiting for free CPU' "$TMP/e" && echo ok)" "$(cat "$TMP/e")"

# the line that wakes the wrapper can get lost (read -t); simulated by a helper that does not send it
sed 's/print "BUSY\\n";//' "$HL_REAL" >"$TMP/hl-lost"; chmod +x "$TMP/hl-lost"; fresh 9; HEAVY_LOCK_CPU_WAIT=5 "$BASH_BIN" "$TMP/hl-lost" run -n a -- true 2>"$TMP/e"
check "the reason for waiting is shown once, also when the wakeup line is lost" "$(! cmp -s "$HL_REAL" "$TMP/hl-lost" && [ "$(grep -c 'waiting for free CPU' "$TMP/e")" = 1 ] && echo ok)" "$(cat "$TMP/e")"

# 8. leaving: while waiting and in the middle of a reading; the next in line goes on
for s in TERM INT KILL; do
  fresh 11; echo 8 >"$FAKE/len"; perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' "$HL" run -n a -- true 2>>"$TMP/err" & a=$!; until_ok 5 grep -q start "$FAKE/calls"; r="$(awk '{print $3}' "$FAKE/calls")"
  t0=$(now); kill "-$s" "$a"; wait "$a" 2>/dev/null; rc=$?; dt=$(since "$t0"); gone=no; until_ok 1 sh -c "! kill -0 ${r:-$$}" && gone=yes
  want=143; [ $s = INT ] && want=130; [ $s = KILL ] && want=137
  echo 0.3 >"$FAKE/len"; echo 2 >"$FAKE/busy"; HEAVY_LOCK_TIMEOUT=$((5 * SLOW)) "$HL" run -n b -- true 2>/dev/null; rc2=$?
  check "$s in the middle of a reading: leaves at once, with the reading (${dt}s)" "$([ $rc = $want ] && [ -n "$r" ] && within "$dt" 1.8 && [ $gone = yes ] && [ $rc2 = 0 ] && queue | grep -q '0 running, 0 waiting' && echo ok)" "rc=$rc rc2=$rc2 gone=$gone $(queue)"
done
fresh 11; bg_run run -n a -- true; a=$LAST; until_ok 8 grep -q "waiting for free CPU" "$TMP/err"; t0=$(now); kill "$a"; wait "$a"; rc=$?; dt=$(since "$t0")
check "TERM while waiting for CPU: exit 143 at once (${dt}s)" "$([ $rc = 143 ] && within "$dt" 1.8 && queue | grep -q '0 running, 0 waiting' && echo ok)" "rc=$rc $(queue)"

# 9. the real thing, once
unset HEAVY_LOCK_CPU_TOOLS; rm -rf "$HEAVY_LOCK_DIR"
if [ -r /proc/stat ] || [ -x /usr/sbin/iostat ]; then
  t0=$(now); st="$(HEAVY_LOCK_CORES= "$HL" status --all)"; dt=$(since "$t0"); n="$(sed -n 's/^machine: \([0-9.]*\) cores, .*/\1/p' <<<"$st")"
  b="$(sed -n "s/^cpu: \([0-9.]*\) of ${n:-?} cores busy$/\1/p" <<<"$st")"
  check "real measurement: ${b:-?} of $n cores busy (${dt}s)" "$([ -n "$b" ] && le 0 "$b" && le "$b" "$n" && le 1 "$dt" && within "$dt" 4 && echo ok)" "$st"
else echo "SKIP real measurement: neither macOS nor Linux"; fi

finish

#!/bin/bash
# heavy-lock: the machine budget (-w, --bg, status --all, memory wait, nesting). Only `sleep` jobs.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/heavy-lock-lib.sh"
export HEAVY_LOCK_TIMEOUT=$((60 * SLOW))

export J="$TMP/job.sh"; cat >"$J" <<'JOB'
#!/usr/bin/env bash
# job.sh LOG LABEL WEIGHT SECONDS|=NAME: log start and end with a timestamp; =NAME: runs until `end NAME`
t() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
echo "$(t) $2 start $3" >>"$1"; case "$4" in =*) "$TILL" "${4#=}" ;; *) sleep "$4" ;; esac; echo "$(t) $2 end -$3" >>"$1"
JOB
chmod +x "$J"
peak() { sort -n "$1" | awk '{u+=$4; if (u>m) m=u} END{print m+0}'; }  # highest sum of weights running at once
order() { sort -n "$1" | awk '$3=="start"{printf "%s ", $2}'; }
ps_=(); more() { bg_run "$@"; ps_+=("$LAST"); }; join() { local p; for p in "${ps_[@]}"; do wait "$p"; done; }
state() { until_ok 10 sh -c "'$HL' status --all | grep -q '$1'"; } # wait for this in status --all

shared_budget() { # jobs under different names no longer all run at once
  local n; for n in a b c d; do more run -n "$n" -- "$J" "$LOG" "$n" 4 =go; done; state '2 running, 2 waiting'; until_ok 5 sh -c "[ \"\$(grep -c start '$LOG')\" -ge 2 ]"; end go; join
  check "4 default jobs under 4 names: at most 8 of 10 units at once" "$([ "$(peak "$LOG")" = 8 ] && [ "$(grep -c end "$LOG")" = 4 ] && echo ok)" "peak=$(peak "$LOG") $(cat "$LOG")"
}
crowd() { # a crowd arriving together never exceeds the budget and everybody runs
  local i w; for i in 1 2 3 4 5 6 7 8 9 10; do w=$((i % 4 + 2)); more run -n "n$i" -w "$w" -- "$J" "$LOG" "n$i" "$w" 0.3; done; join
  check "10 racing jobs of mixed weight: peak <= 10, all ran" "$(le "$(peak "$LOG")" 10 && [ "$(grep -c end "$LOG")" = 10 ] && echo ok)" "peak=$(peak "$LOG") $(cat "$LOG" "$TMP/err")"
}

# --- weights: clamp, validation, env override
clamp() {
  out="$(HEAVY_LOCK_TIMEOUT=$((5 * SLOW)) "$HL" run -w 99 -- "$HL" status --all 2>&1)"; rc=$?
  check "-w 99 is clamped to the budget and runs" "$([ $rc = 0 ] && grep -q '^budget: 10 of 10 units' <<<"$out" && echo ok)" "rc=$rc $out"
  bad=""; for w in 0 -1 abc 1.5; do "$HL" run -w "$w" -- echo ran >"$TMP/o" 2>&1; rc=$?; [ $rc = 2 ] && ! grep -qx ran "$TMP/o" || bad="$bad $w:$rc"; done
  HEAVY_LOCK_BUDGET=x "$HL" run -- echo ran >"$TMP/o" 2>&1; rc=$?; [ $rc = 2 ] || bad="$bad budget=x:$rc"
  check "invalid -w or budget: usage error (exit 2), CMD not run" "$([ -z "$bad" ] && echo ok)" "$bad"
}
small_budget() {
  export HEAVY_LOCK_BUDGET=4 HEAVY_LOCK_BG_BUDGET= # (empty: the share follows the budget, as when only the budget is set)
  more run -n a -- "$J" "$LOG" a 4 =go; more run -n b -- "$J" "$LOG" b 4 =go; state '1 running, 1 waiting'; until_ok 5 grep -q start "$LOG"; end go; join
  check "HEAVY_LOCK_BUDGET=4 serializes two default jobs" "$([ "$(peak "$LOG")" = 4 ] && [ "$(grep -c end "$LOG")" = 2 ] && echo ok)" "$(cat "$LOG")"
}

status() { # status --all, waiting message, no hold-and-wait; then the holder is killed
  st="$("$HL" status --all)"; rc=$?
  check "status --all on an empty queue" "$([ $rc = 0 ] && [ "$(sed -n 1p <<<"$st")" = "budget: 0 of 10 units in use (bg 0 of 4), 0 running, 0 waiting" ] && echo ok)" "$st"
  bg_run run -n big -w 8 --owner own-big -- bash -c 'echo $$ >"$0"; exec sleep $((30 * SLOW))' "$TMP/big.pid"; big=$LAST; until_ok 5 held big; until_ok 5 test -s "$TMP/big.pid"
  bg_run run -n small -w 3 --owner own-small -- true; small=$LAST; until_ok 5 waiting small
  st="$("$HL" status --all)"
  check "status --all lists budget use, holder and waiter" "$(grep -q '^budget: 8 of 10 units in use (bg 0 of 4), 1 running, 1 waiting' <<<"$st" && grep -q "^running: 'big' 8u own-big (pid $big, .*cmd bash -c echo .*)" <<<"$st" && grep -q "^waiting: 'small' 3u own-small .* - waiting for units" <<<"$st" && echo ok)" "$st"
  st="$("$HL" status)"; rc1=$?; st2="$("$HL" status big)"; rc2=$?
  check "status and status NAME keep their output" "$([ "$st" = free ] && [ $rc1 = 0 ] && [ $rc2 = 1 ] && grep -q "^'big' held by own-big (pid $big, since " <<<"$st2" && echo ok)" "$st / $st2"
  check "a job waiting for units does not hold its name" "$([ "$("$HL" status small)" = free ] && echo ok)" "$("$HL" status small)"
  until_ok 3 grep -q waiting "$TMP/err"
  check "waiting message says what is missing and who has it" "$(grep -q "waiting for 3 of 10 machine units (8 in use, held by 'big' 8u own-big (pid $big" "$TMP/err" && echo ok)" "$(cat "$TMP/err")"
  t0=$(now); kill -9 "$big"; until_ok 6 grep -q "acquired 'small'" "$TMP/err"; wait "$small"; rc=$?; dt=$(since "$t0")
  p="$(mine "$TMP/big.pid")" && kill "$p"; wait "$big" 2>/dev/null   # the orphaned `sleep`
  check "kill -9 of the holder frees its units in <=3s (${dt}s)" "$([ $rc = 0 ] && within "$dt" 3 && "$HL" status --all | grep -q '^budget: 0 of 10' && echo ok)" "rc=$rc $("$HL" status --all)"
}
head_gone() { # the waiter at the head is killed or suspended
  bg_run run -n x -w 6 -- "$TILL" x; until_ok 5 held x
  bg_run run -n head -w 10 -- true; head=$LAST; until_ok 5 waiting head
  bg_run run -n y -w 2 -- "$J" "$LOG" y 2 0; y=$LAST; until_ok 5 waiting y
  sleep 1.5; before="$(cat "$LOG")"
  kill -9 "$head"; t0=$(now); wait "$y"; dt=$(since "$t0"); wait "$head" 2>/dev/null
  check "a small job waits behind the big one, and runs once that waiter is killed -9 (${dt}s)" "$([ -z "$before" ] && grep -q 'y end' "$LOG" && within "$dt" 3 && echo ok)" "before=$before log=$(cat "$LOG")"
  # a suspended waiter (stops refreshing its record) does not block the queue
  bg_run run -n head -w 10 -- true; until_ok 5 waiting head
  rec="$(grep -l '^NAME=head$' "$HEAVY_LOCK_DIR"/.budget/[0-9]*)"; hp="${rec##*.}"
  kill -STOP "$hp"; touch -t 202001010000 "$rec"
  HEAVY_LOCK_TIMEOUT=$((5 * SLOW)) "$HL" run -n y -w 2 -- true 2>/dev/null; rc=$?
  kill -CONT "$hp"
  check "a suspended waiter is passed over" "$([ $rc = 0 ] && until_ok 5 waiting head && echo ok)" "rc=$rc"
}
starvation() { # a heavy job is not overtaken by small jobs that keep arriving: when s0 ends there is room for one of them
  local i; more run -n s0 -w 3 -- "$J" "$LOG" s0 3 =s0; until_ok 5 held s0; more run -n s1 -w 3 -- "$J" "$LOG" s1 3 =s1; until_ok 5 held s1
  more run -n heavy -w 10 -- "$J" "$LOG" HEAVY 10 0.3; until_ok 5 waiting heavy
  for i in 2 3 4 5; do more run -n "s$i" -w 3 -- "$J" "$LOG" "s$i" 3 0.5; until_ok 5 waiting "s$i"; done; end s0; until_ok 5 grep -q "s0 end" "$LOG"; sleep 2; end s1; join
  check "heavy job starts before small jobs that came later" "$([ "$(order "$LOG" | awk '{print $3}')" = HEAVY ] && [ "$(grep -c end "$LOG")" = 7 ] && le "$(peak "$LOG")" 10 && echo ok)" "$(order "$LOG")"
}
busy_name() { # a waiter whose NAME is busy does not hold back other names
  bg_run run -n x -w 2 -- "$TILL" x; until_ok 5 held x; bg_run run -n x -w 10 -- true; until_ok 5 waiting x
  t0=$(now); HEAVY_LOCK_TIMEOUT=$((5 * SLOW)) "$HL" run -n y -w 2 -- true 2>/dev/null; rc=$?; dt=$(since "$t0")
  check "a waiter for a busy name does not block other names (${dt}s)" "$([ $rc = 0 ] && within "$dt" 1.5 && echo ok)" "rc=$rc"
}
timeout_units() {
  bg_run run -n x -w 8 --owner own-x -- "$TILL" x; hold=$LAST; until_ok 5 held x
  HEAVY_LOCK_TIMEOUT=2 "$HL" run -n y -- echo never >"$TMP/o" 2>"$TMP/e"; rc=$?
  check "timeout on units: exit 75 naming the holder, CMD not run" "$([ $rc = 75 ] && [ ! -s "$TMP/o" ] && grep -q "timed out after 2s waiting for 4 of 10 machine units (8 in use, held by 'x' 8u own-x" "$TMP/e" && echo ok)" "rc=$rc $(cat "$TMP/e")"
  check "a timed-out waiter leaves no record" "$("$HL" status --all | grep -q '1 running, 0 waiting' && echo ok)" "$("$HL" status --all)"
  kill "$hold"; wait "$hold" 2>/dev/null
  check "SIGTERM of the holder frees its units" "$("$HL" status --all | grep -q '^budget: 0 of 10 .* 0 running, 0 waiting' && echo ok)" "$("$HL" status --all)"
}
background() { # share of 4 units, clamp, normal jobs pass them
  local i; for i in 1 2 3; do more run --bg -n "g$i" -w 2 -- "$J" "$LOG" "g$i" 2 =g; done; state '2 running, 1 waiting'; until_ok 5 sh -c "[ \"\$(grep -c start '$LOG')\" -ge 2 ]"
  t0=$(now); HEAVY_LOCK_TIMEOUT=$((5 * SLOW)) "$HL" run -n normal -w 6 -- "$HL" status --all >"$TMP/o" 2>&1; dt=$(since "$t0"); w="$("$HL" status --all)"; end g; join
  check "3 bg jobs of 2 units: at most 4 units at once" "$(grep -q 'waiting for bg units' <<<"$w" && [ "$(peak "$LOG")" = 4 ] && [ "$(grep -c end "$LOG")" = 3 ] && echo ok)" "$w $(cat "$LOG")"
  check "a normal job passes a bg job that waits for bg units (${dt}s)" "$(grep -q '^budget: 10 of 10 units in use (bg 4 of 4), 3 running, 1 waiting' "$TMP/o" && within "$dt" 1.5 && echo ok)" "$(cat "$TMP/o")"
  out="$("$HL" run --bg -w 9 -- "$HL" status --all)"
  check "--bg -w 9 is clamped to 4" "$(grep -q 'units in use (bg 4 of 4)' <<<"$out" && echo ok)" "$out"
}
priority() { # only ever lowered, so what is expected depends on where this suite runs (it may itself be a queued job)
  nice_of='ps -o ni= -p $$ | tr -d " "'; base="$(bash -c "$nice_of")"; low() { if [ "$base" -gt "$1" ]; then echo "$base"; else echo "$1"; fi; }
  a="$("$HL" run -- bash -c "$nice_of")"; b="$("$HL" run --bg -- bash -c "$nice_of")"; c="$("$HL" run -n o -- "$HL" run -n i -- bash -c "$nice_of")"
  check "nice: normal 5, --bg 15, nested not stacked" "$([ "$a" = "$(low 5)" ] && [ "$b" = "$(low 15)" ] && [ "$c" = "$(low 5)" ] && echo ok)" "$a $b $c, this suite runs at $base"
}

nested() { # nested runs take no units, even when the outer job has the whole budget
  out="$(HEAVY_LOCK_TIMEOUT=$((5 * SLOW)) "$HL" run -n out -w 10 -- "$HL" run -n in -w 8 --bg -- "$HL" run -n out -- "$HL" status --all 2>&1)"; rc=$?
  check "nested under a full budget: runs, no extra units" "$([ $rc = 0 ] && grep -q '^budget: 10 of 10 units in use (bg 0 of 4), 2 running' <<<"$out" && grep -q "^running: 'in' nested" <<<"$out" && echo ok)" "rc=$rc $out"
  bg_run run -n in -w 2 -- "$TILL" in; until_ok 5 held in; p1=$LAST
  bg_run run -n out -w 8 -- "$HL" run -n in -- "$J" "$LOG" nested 0 0; p2=$LAST; until_ok 5 waiting in
  bg_run run -n in -w 1 -- "$J" "$LOG" outsider 1 0; p3=$LAST; until_ok 5 sh -c "[ \"\$('$HL' status --all | grep -c \"^waiting: 'in' \")\" = 2 ]"; end in; wait "$p1"; wait "$p2"; rc=$?; wait "$p3"
  check "nested run of another name waits for it and goes before outsiders" "$([ $rc = 0 ] && [ "$(order "$LOG")" = "nested outsider " ] && echo ok)" "rc=$rc $(cat "$LOG")"
}
crossed() { # a -> b in one job, b -> a in another: one gives up at once, the other completes (no wait until the timeout)
  t0=$(now); then_() { echo "until [ -f '$HEAVY_LOCK_DIR/$1.lock.info' ]; do sleep 0.05; done; exec '$HL' run -n $1 -- true"; }
  bg_run run -n a -- bash -c "$(then_ b)"; p1=$LAST; bg_run run -n b -- bash -c "$(then_ a)"; p2=$LAST
  wait "$p1"; r1=$?; wait "$p2"; r2=$?; dt=$(since "$t0")
  check "crossed nested names: one exits 75, the other 0 (${dt}s)" "$([ "$(printf '%s\n' $r1 $r2 | sort -n | tr '\n' ' ')" = "0 75 " ] && within "$dt" 8 && grep -q "deadlock: " "$TMP/err" && echo ok)" "$r1 $r2 $(cat "$TMP/err")"
}

memory() { # 101 % minimum = always low. (A wait of 2 s: heavy-lock counts whole seconds, so it can be over after little more than 1 s.)
  if [ -r /proc/meminfo ] || /usr/sbin/sysctl -n kern.memorystatus_level >/dev/null 2>&1; then
    t0=$(now); out="$(HEAVY_LOCK_MEM_MIN=101 HEAVY_LOCK_MEM_WAIT=2 "$HL" run -- echo ran 2>&1)"; rc=$?; dt=$(since "$t0")
    check "low memory: waits, then starts with a warning (${dt}s)" "$([ $rc = 0 ] && le 1 "$dt" && within "$dt" 6 && grep -q 'waiting for memory to recover ([0-9]*% available)' <<<"$out" && grep -q 'warning: memory still low' <<<"$out" && grep -qx ran <<<"$out" && echo ok)" "rc=$rc $out"
    out="$(HEAVY_LOCK_TIMEOUT=1 HEAVY_LOCK_MEM_MIN=101 "$HL" run -- echo ran 2>&1)"; rc=$?
    check "low memory never turns into a timeout failure" "$([ $rc = 0 ] && grep -qx ran <<<"$out" && echo ok)" "rc=$rc $out"
  else echo "SKIP memory: this system does not tell"; fi
}
cleared() { # clearing the cache directory under a waiter does not strand it
  bg_run run -n x -w 10 -- "$TILL" x; hold=$LAST; until_ok 5 held x
  bg_run run -n y -- "$J" "$LOG" y 4 0; y=$LAST; until_ok 5 waiting y
  rm -f "$HEAVY_LOCK_DIR"/.budget/[0-9]*; wait "$y"; rc=$?; end x; wait "$hold"
  check "a waiter whose record was deleted joins again" "$([ $rc = 0 ] && grep -q 'y end' "$LOG" && echo ok)" "rc=$rc $(cat "$TMP/err")"
}

side crowd starvation head_gone shared_budget background status nested crossed small_budget memory timeout_units cleared busy_name clamp priority
finish

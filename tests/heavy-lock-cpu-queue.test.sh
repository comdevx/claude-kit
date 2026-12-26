#!/bin/bash
# heavy-lock's CPU and memory check with several jobs in line: the waits do not add up, the end of the wait releases no burst, nobody
# is overtaken, and hung tools do not hold up the queue. Fake machine (heavy-lock-lib.sh), `sleep` jobs only.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/heavy-lock-lib.sh" machine
export HEAVY_LOCK_TIMEOUT=$((60 * SLOW)) HEAVY_LOCK_CPU_SETTLE=4
cat >"$TMP/job" <<'J'
#!/bin/sh
perl -MTime::HiRes=time -e 'printf "%.2f start %s\n", time, $ARGV[0]' "$1" >>"$2"; sleep "$3"
J
chmod +x "$TMP/job"
line() { # SECONDS WEIGHT NAME...: queue these jobs in this order, each running SECONDS; pids in LINE
  local s="$1" w="$2" n; shift 2; LINE=(); for n in "$@"; do bg_run run -n "$n" -w "$w" -- "$TMP/job" "$n" "$LOG" "$s"; LINE+=("$LAST"); until_ok 5 sh -c "grep -q ' $n\$' '$LOG' || HEAVY_LOCK_CORES=0 HEAVY_LOCK_CPU_TOOLS='$TMP/tools' '$HL' status --all | grep -q \"^waiting: '$n' \""; done
}
join() { local p; CODES=""; for p in "${LINE[@]}"; do wait "$p"; CODES="$CODES$? "; done; }
order() { sort -n "$LOG" | awk '{printf "%s ", $3}'; }
gap() { sort -n "$LOG" | awk 'NR > 1 && (m == "" || $1 - t < m) {m = $1 - t} {t = $1} END {print m + 0}'; } # shortest time between two starts

# 0. these suites cannot reach the live queue
bad=""; for d in "" "$LIVE" "$LIVE/x"; do HEAVY_LOCK_DIR="$d" "$HL" --help >/dev/null 2>&1; [ $? = 99 ] || bad="$bad '$d'"; done
(unset HEAVY_LOCK_DIR; "$HL" --help >/dev/null 2>&1); [ $? = 99 ] || bad="$bad unset"
check "the test guard refuses the live queue and an unset HEAVY_LOCK_DIR" "$([ -z "$bad" ] && echo ok)" "$bad"

# 1. a job that never measured (-w 1, an old version) does not cancel the reservation of another
fresh 4; bg_run run -n a -w 6 -- sleep "$(x 30)"; a=$LAST; until_ok 6 held a; bg_run run -n light -w 1 -- sleep "$(x 30)"; l=$LAST; until_ok 6 held light
rm -f "$HEAVY_LOCK_DIR/.budget/load"; bg_run run -n b -w 3 -- true; b=$LAST; until_ok 6 grep -q "waiting for free CPU" "$TMP/err"
check "a young job without a reading of its own cancels no reservation" "$(waiting b && grep -q 'free CPU: 11.0 of 12 cores are in use (7.0 of them reserved' "$TMP/err" && echo ok)" "$(cat "$TMP/err") $(queue)"; stop "$a" "$l" "$b"

# 2. the waits do not add up
fresh 6; t0=$(now); line 0 10 a b c d; join; dt=$(since "$t0")
check "-w 10 needs 6 free cores: four in a row start without waiting (${dt}s)" "$([ "$CODES" = "0 0 0 0 " ] && ! grep -q "free CPU" "$TMP/err" && within "$dt" 20 && echo ok)" "$CODES $(cat "$TMP/err")"
fresh 11; export HEAVY_LOCK_CPU_WAIT=8 HEAVY_LOCK_CPU_SETTLE=1; t0=$(now); line 0 10 a b c d; join; dt=$(since "$t0")
check "busy for good: the four share one longest wait of 8 s (${dt}s, one each would be 32)" "$([ "$CODES" = "0 0 0 0 " ] && le 7 "$dt" && within "$dt" 25 && [ "$(grep -c 'warning: CPU still busy' "$TMP/err")" = 4 ] && echo ok)" "$CODES $(cat "$TMP/err")"
export HEAVY_LOCK_CPU_WAIT=3; fresh 11; line 0 4 a; join; echo 1 >"$FAKE/busy"; sleep 1.5; line 0 4 b; join; echo 11 >"$FAKE/busy"; rm -f "$HEAVY_LOCK_DIR/.budget/load"; sleep 1.2; t0=$(now); line 0 4 c; join; dt=$(since "$t0")
check "a reading with enough free cores ends the shortage: later a full wait again (${dt}s)" "$(le 2 "$dt" && [ "$(grep -c warning "$TMP/err")" = 2 ] && echo ok)" "$(cat "$TMP/err")"
fresh 11; export HEAVY_LOCK_CPU_WAIT=300 HEAVY_LOCK_CPU_SETTLE=4 HEAVY_LOCK_TIMEOUT=4; t0=$(now); line 0 10 a b c d; join; dt=$(since "$t0")
check "waiting for CPU never ends in exit 75, also not for jobs behind the first (${dt}s)" "$([ "$CODES" = "0 0 0 0 " ] && [ "$(order)" = "a b c d " ] && le 3 "$dt" && within "$dt" 14 && echo ok)" "$CODES $(order) $(cat "$TMP/err")"
check "... and each says that it starts on a busy machine" "$([ "$(grep -c 'warning: CPU still busy (11.0 of 12 cores, this job needs 6) after' "$TMP/err")" = 4 ] && echo ok)" "$(cat "$TMP/err")"
fresh 11; HEAVY_LOCK_TIMEOUT=$((60 * SLOW)); line 0 4 a; t0=$(now); HEAVY_LOCK_TIMEOUT=3 "$HL" run -n b -- "$TMP/job" b "$LOG" 0 2>/dev/null; rc=$?; dt=$(since "$t0"); join
check "a job at its timeout gets those ahead of it started, then starts (${dt}s)" "$([ $rc = 0 ] && [ "$CODES" = "0 " ] && [ "$(order)" = "a b " ] && le 2 "$dt" && within "$dt" 10 && echo ok)" "rc=$rc $CODES $(order)"
fresh 11; export HEAVY_LOCK_CPU_WAIT=$((4 * SLOW)); line $((4 * SLOW)) 10 a; HEAVY_LOCK_TIMEOUT=$((7 * SLOW)) "$HL" run -n b -w 10 -- true 2>"$TMP/e"; rc=$?; join
check "time lost to the CPU wait of the job ahead does not count towards the timeout" "$([ $rc = 0 ] && echo ok)" "rc=$rc $(cat "$TMP/e")"
fresh 1; line 30 10 a; t0=$(now); HEAVY_LOCK_TIMEOUT=3 "$HL" run -n b -- true 2>"$TMP/e"; rc=$?; dt=$(since "$t0")
check "a running job in the way still does (${dt}s)" "$([ $rc = 75 ] && within "$dt" 6 && grep -q "timed out after 3s waiting for 4 of 10 machine units (10 in use" "$TMP/e" && echo ok)" "rc=$rc $(cat "$TMP/e")"; stop "${LINE[@]}"
export HEAVY_LOCK_TIMEOUT=$((60 * SLOW))

# 3. no burst, no overtaking
fresh 11; export HEAVY_LOCK_CPU_WAIT=4; line 1 3 a b c; join
last="$(sort -n "$LOG" | tail -1 | cut -d' ' -f1)"; prev="$(sort -n "$LOG" | sed -n 2p | cut -d' ' -f1)"
new="$(awk -v a="$prev" -v b="$last" '$2 == "start" && $1 >= a + 3 && $1 < b' "$FAKE/calls" | wc -l | tr -d ' ')"
check "the end of the wait lets one job go at a time, in order ($(gap)s apart)" "$([ "$CODES" = "0 0 0 " ] && [ "$(order)" = "a b c " ] && le 3 "$(gap)" && echo ok)" "$(cat "$LOG" "$TMP/err")"
check "... each after a new reading that can show the job before it" "$([ "$new" -ge 1 ] && echo ok)" "readings=$new $(cat "$FAKE/calls")"
fresh 11; bg_run run -n a -w 4 -- "$TMP/job" a "$LOG" 0; a=$LAST; until_ok 5 waiting a; HEAVY_LOCK_CPU_WAIT=1 HEAVY_LOCK_TIMEOUT=2 "$HL" run -n b -w 2 -- "$TMP/job" b "$LOG" 0 2>/dev/null; rc=$?; wait "$a"
check "a job with a shorter limit does not overtake either" "$([ $rc = 0 ] && [ "$(order)" = "a b " ] && echo ok)" "rc=$rc $(order)"
fresh 11; line 0 4 a b; until_ok 10 grep -q ' a$' "$LOG"; echo 2 >"$FAKE/busy"; join
check "if the CPU is free by then, the next one starts without a warning" "$([ "$(order)" = "a b " ] && [ "$(grep -c warning "$TMP/err")" = 1 ] && le 3 "$(gap)" && echo ok)" "$(cat "$TMP/err")"

# 4. HEAVY_LOCK_CORES is a limit, not the size of the machine
fresh 6; echo "501 1 6 search" >"$FAKE/procs"; st="$(HEAVY_LOCK_CORES=6 "$HL" status --all)"; HEAVY_LOCK_CORES=6 HEAVY_LOCK_CPU_WAIT=2 "$HL" run -w 3 -- true 2>"$TMP/e"
check "6 of 12 cores busy stays 6 with HEAVY_LOCK_CORES=6" "$(grep -q '^cpu: 6.0 of 12 cores busy (limit 6)$' <<<"$st" && grep -q 'CPU still busy (6.0 of 6 cores, this job needs 3)' "$TMP/e" && echo ok)" "$st $(cat "$TMP/e")"

# 5. tools that hang
hang="97.$$"; mkdir -p "$TMP/hung"; cp "$TMP/tools/"* "$TMP/hung/"; printf '#!/bin/sh\nsleep %s\necho never\n' "$hang" >"$TMP/hung/ps"
left() { pgrep -f "[s]leep $hang"; } # (the brackets keep the pattern from finding the shell that runs pgrep)
export HEAVY_LOCK_CPU_TOOLS="$TMP/hung"
fresh 3; t0=$(now); out="$("$HL" run -- echo ran 2>&1)"; dt=$(since "$t0")
check "ps hangs: the job starts after one limit of about 3 s, nothing is left (${dt}s)" "$([ "$out" = ran ] && within "$dt" 5.5 && ! left && echo ok)" "$out $(left)"
fresh 3; t0=$(now); out="$(HEAVY_LOCK_TIMEOUT=1 "$HL" run -- echo ran 2>&1)"; dt=$(since "$t0")
check "... and not later than its timeout, with a warning (${dt}s)" "$(grep -qx ran <<<"$out" && grep -q "warning: no time left to check free CPU and memory after 1s; starting anyway" <<<"$out" && within "$dt" 2.8 && ! left && echo ok)" "$out"
for s in TERM KILL; do
  fresh 3; bg_run run -n a -- true; a=$LAST; until_ok 5 left; t0=$(now); kill "-$s" "$a"; wait "$a" 2>/dev/null; until_ok 2 sh -c "! pgrep -f '[s]leep $hang'"; dt=$(since "$t0")
  check "... $s meanwhile: gone at once, with the tool and its children (${dt}s)" "$(within "$dt" 2 && ! left && queue | grep -q '0 running, 0 waiting' && echo ok)" "left=$(left) $(queue)"
done
cp "$TMP/tools/ps" "$TMP/hung/ps"; printf '#!/bin/sh\ni=0; while [ $i -lt 150 ]; do echo x; sleep 0.1; i=$((i+1)); done # %s\n' "$hang" >"$TMP/hung/iostat"
fresh 3; t0=$(now); out="$("$HL" run -- echo ran 2>&1)"; dt=$(since "$t0"); st="$("$HL" status --all)"
check "iostat never stops talking: the same limit (${dt}s)" "$([ "$out" = ran ] && within "$dt" 5.5 && grep -q "^cpu: could not be measured" <<<"$st" && ! pgrep -f "$TMP/hung/iostat" && echo ok)" "$out $st"
# the memory check asks sysctl; everything together has one limit, and the queue goes on meanwhile
export HEAVY_LOCK_MEM_MIN=10; printf '#!/bin/sh\nfor n; do case $n in hw.logicalcpu) echo 12 ;; kern.*) sleep %s ;; esac; done\n' "$hang" >"$TMP/hung/sysctl"
printf '#!/bin/sh\nsleep %s\n' "$hang" | tee "$TMP/hung/ps" >"$TMP/hung/iostat"
fresh 3; t0=$(now); out="$("$HL" run -- echo ran 2>&1)"; dt=$(since "$t0")
check "memory and CPU tools all hang: one limit of about 3 s for the job (${dt}s)" "$([ "$out" = ran ] && within "$dt" 4.5 && ! left && echo ok)" "$out"
printf '#!/bin/sh\nsleep %s\n' "$hang" >"$TMP/hung/sysctl"; fresh 3; t0=$(now); line 0 1 a b c; join; dt=$(since "$t0")
check "sysctl hangs: three -w 1 jobs do not wait for each other (${dt}s)" "$([ "$CODES" = "0 0 0 " ] && within "$dt" 5.5 && echo ok)" "$CODES"
for i in 1 2 3; do # (the tool hangs for 3 s only, then it is given up: a machine too slow for that gets another try)
  fresh 3; bg_run run -n a -w 4 -- true; a=$LAST; until_ok 5 left; t0=$(now); st="$(queue)"; HEAVY_LOCK_MEM_MIN=0 "$HL" run -n b -w 1 -- true; dt=$(since "$t0"); w=no; left >/dev/null && w=yes
  [ $w = no ] || break; wait "$a"
done
check "while the tool of one job hangs, the queue is free for others (${dt}s)" "$([ $w = yes ] && within "$dt" 1.5 && grep -q "^waiting: 'a'" <<<"$st" && echo ok)" "hanging=$w $st"; wait "$a"
fresh 3; t0=$(now); line 0 4 a b c; join; dt=$(since "$t0")
check "three -w 4 jobs, each with hung tools: at most one limit each, in order (${dt}s)" "$([ "$CODES" = "0 0 0 " ] && [ "$(order)" = "a b c " ] && within "$dt" 13 && echo ok)" "$CODES $(order)"
export HEAVY_LOCK_MEM_MIN=0; cp "$TMP/tools/"* "$TMP/hung/"; printf '#!/bin/sh\nsleep %s\necho 12\n' "$([ "$SLOW" = 1 ] && echo 1.5 || echo 0.7)" >"$TMP/hung/sysctl"
fresh 11; HEAVY_LOCK_CPU_WAIT=1 "$HL" run -- true 2>"$TMP/e"
check "a slow start of the tools on a loaded machine does not turn the check off" "$(grep -q 'CPU still busy' "$TMP/e" && echo ok)" "$(cat "$TMP/e")"
export HEAVY_LOCK_CPU_TOOLS="$TMP/tools"

# 6. the memory check follows the same rules
fresh 1; echo 5 >"$FAKE/mem"; export HEAVY_LOCK_MEM_MIN=10 HEAVY_LOCK_MEM_WAIT=8 HEAVY_LOCK_CPU_SETTLE=1 HEAVY_LOCK_CORES=0; t0=$(now); line 0 10 a b c d; join; dt=$(since "$t0")
check "low memory: four jobs share one longest wait of 8 s (${dt}s)" "$([ "$CODES" = "0 0 0 0 " ] && le 7 "$dt" && within "$dt" 25 && [ "$(grep -c 'warning: memory still low (5% available)' "$TMP/err")" = 4 ] && echo ok)" "$CODES $(cat "$TMP/err")"
fresh 1; echo 5 >"$FAKE/mem"; export HEAVY_LOCK_MEM_WAIT=3 HEAVY_LOCK_CPU_SETTLE=4; line 1 2 a b c; join
check "low memory: no burst, no overtaking ($(gap)s apart)" "$([ "$(order)" = "a b c " ] && le 3 "$(gap)" && echo ok)" "$(cat "$LOG" "$TMP/err")"
fresh 1; echo 5 >"$FAKE/mem"; export HEAVY_LOCK_MEM_WAIT=300 HEAVY_LOCK_TIMEOUT=4; line 0 10 a b c; join
check "low memory never ends in exit 75, also not for jobs behind the first" "$([ "$CODES" = "0 0 0 " ] && echo ok)" "$CODES"
fresh 1; echo 5 >"$FAKE/mem"; export HEAVY_LOCK_TIMEOUT=$((60 * SLOW)); line 0 4 a b; sleep 1.5; w="$(queue | grep -c '^waiting')"; echo 50 >"$FAKE/mem"; t0=$(now); join; dt=$(since "$t0")
check "memory recovers: both start without a warning (${dt}s)" "$([ "$w" = 2 ] && within "$dt" 6 && ! grep -q warning "$TMP/err" && echo ok)" "waiting=$w $(cat "$TMP/err")"

finish

#!/bin/bash
# heavy-lock's CPU and memory check with several jobs in line: the waits do not add up, the end of the wait releases no burst, nobody
# is overtaken, and hung tools do not hold up the queue. Fake machine (heavy-lock-lib.sh), `sleep` jobs only.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/heavy-lock-lib.sh" machine
export HEAVY_LOCK_TIMEOUT=$((60 * SLOW)) HEAVY_LOCK_CPU_SETTLE=4
# A job notes when it started, how many readings there were by then and which jobs the queue lists as running. SECONDS "till": it runs until `end all`
export JOB="$TMP/job"; cat >"$JOB" <<'J'
#!/bin/sh
r="$(HEAVY_LOCK_CORES=0 HEAVY_LOCK_CPU_TOOLS="$TOOLS" "$HL" status --all | sed -n "s/^running: '\([a-z]*\)'.*/\1/p" | tr '\n' ,)"
perl -MTime::HiRes=time -e 'printf "%.2f start %s %d ,%s\n", time, @ARGV' "$1" "$(grep -c start "$FAKE/calls")" "$r" >>"$2"
if [ "$3" = till ]; then exec "$TILL" all; else exec sleep "$3"; fi
J
chmod +x "$JOB"
started() { grep -q " start $1 " "$LOG"; }
line() { # SECONDS WEIGHT NAME...: queue these jobs in this order, each running SECONDS; pids in LINE
  local s="$1" w="$2" n; shift 2; LINE=(); for n in "$@"; do bg_run run -n "$n" -w "$w" -- "$JOB" "$n" "$LOG" "$s"; LINE+=("$LAST"); until_ok 5 queued "$n"; done
}
queued() { started "$1" || waiting "$1"; }
join() { local p; CODES=""; for p in "${LINE[@]}"; do wait "$p"; CODES="$CODES$? "; done; }
together() { local n; for n in "$@"; do until_ok 30 started "$n"; done; end all; join; } # NAME...: for jobs that run "till" all of them have started
# How to tell what the queue did although a program may start seconds late on a busy machine: `order` is for jobs that cannot run at the same time.
# Of others each must have found the ones before it running (in_order), and how far apart they were let go is in the warnings, by the clock of the queue.
order() { sort -n "$LOG" | awk '{printf "%s ", $3}'; }
in_order() { # NAME...
  local n before=","; for n in "$@"; do case "$(sed -n "s/^.* start $n [0-9]* //p" "$LOG")" in *"$before"*) ;; *) return 1 ;; esac; before="$before$n,"; done
}
afters() { sed -n 's/.*warning: .* after \([0-9]*\)s; starting anyway/\1/p' "$TMP/err"; }
apart() { # N: N jobs were let go with a warning, each at least $HEAVY_LOCK_CPU_SETTLE seconds after the one before (1 s less: whole seconds)
  afters | awk -v n="$1" -v s="$HEAVY_LOCK_CPU_SETTLE" 'NR > 1 && $1 < t + s - 1 { bad = 1 } { t = $1 } END { exit(NR != n || bad) }'
}
shared() { # SECONDS: do the warnings of the four jobs all count from the same moment? If each had waited on its own, the number would be about SECONDS for
  # the last one too, while it started 3 x SECONDS after the first. (12 s for a slow start of the jobs)
  local first last; first="$(sort -n "$LOG" | sed -n 1p)"; last="$(sort -n "$LOG" | sed -n 4p)"
  afters | awk -v w="$1" -v d="$(perl -e 'print $ARGV[1] - $ARGV[0]' "${first%% *}" "${last%% *}")" '$1 < w { bad = 1 } { a = $1 } END { exit(NR != 4 || bad || a < w + d - 12) }'
}

# --- these suites cannot reach the live queue
bad=""; for d in "" "$LIVE" "$LIVE/x"; do HEAVY_LOCK_DIR="$d" "$HL" --help >/dev/null 2>&1; [ $? = 99 ] || bad="$bad '$d'"; done
(unset HEAVY_LOCK_DIR; "$HL" --help >/dev/null 2>&1); [ $? = 99 ] || bad="$bad unset"
check "the test guard refuses the live queue and an unset HEAVY_LOCK_DIR" "$([ -z "$bad" ] && echo ok)" "$bad"

never_measured() { # a job that never measured (-w 1, an old version) does not cancel the reservation of another
  fresh 4; bg_run run -n a -w 6 -- "$TILL" a; until_ok 6 held a; bg_run run -n light -w 1 -- "$TILL" a; until_ok 6 held light
  rm -f "$HEAVY_LOCK_DIR/.budget/load"; bg_run run -n b -w 3 -- true; until_ok 6 grep -q "waiting for free CPU" "$TMP/err"
  check "a young job without a reading of its own cancels no reservation" "$(waiting b && grep -q 'free CPU: 11.0 of 12 cores are in use (7.0 of them reserved' "$TMP/err" && echo ok)" "$(cat "$TMP/err") $(queue)"
}

# --- the waits do not add up
four_fit() {
  fresh 6; t0=$(now); line 0 10 a b c d; join; dt=$(since "$t0")
  check "-w 10 needs 6 free cores: four in a row start without waiting (${dt}s)" "$([ "$CODES" = "0 0 0 0 " ] && ! grep -q "free CPU" "$TMP/err" && within "$dt" 20 && echo ok)" "$CODES $(cat "$TMP/err")"
}
four_wait() {
  fresh 11; export HEAVY_LOCK_CPU_WAIT=8 HEAVY_LOCK_CPU_SETTLE=1; t0=$(now); line 0 10 a b c d; join; dt=$(since "$t0")
  check "busy for good: the four share one longest wait of 8 s (${dt}s, one each would be 32)" "$([ "$CODES" = "0 0 0 0 " ] && le 7 "$dt" && within "$dt" 25 && [ "$(grep -c 'warning: CPU still busy' "$TMP/err")" = 4 ] && shared 8 && echo ok)" "$CODES $(cat "$LOG" "$TMP/err")"
}
wait_again() {
  export HEAVY_LOCK_CPU_WAIT=3 HEAVY_LOCK_CPU_SETTLE=1; fresh 11; line 0 4 a; join; echo 1 >"$FAKE/busy"; sleep 1.5; line 0 4 b; join; echo 11 >"$FAKE/busy"; rm -f "$HEAVY_LOCK_DIR/.budget/load"; sleep 1.2; t0=$(now); line 0 4 c; join; dt=$(since "$t0")
  check "a reading with enough free cores ends the shortage: later a full wait again (${dt}s)" "$(le 2 "$dt" && [ "$(grep -c warning "$TMP/err")" = 2 ] && echo ok)" "$(cat "$TMP/err")"
}
never_75() {
  fresh 11; export HEAVY_LOCK_CPU_WAIT=300 HEAVY_LOCK_TIMEOUT=$((3 + 2 * SLOW)); t0=$(now); line 0 10 a b c d; join; dt=$(since "$t0")
  check "waiting for CPU never ends in exit 75, also not for jobs behind the first (${dt}s)" "$([ "$CODES" = "0 0 0 0 " ] && [ "$(order)" = "a b c d " ] && le 3 "$dt" && within "$dt" 14 && echo ok)" "$CODES $(order) $(cat "$TMP/err")" # (three jobs run within the timeout of the fourth: that is time in which its units are taken)
  # (a job whose time is up right after another one started names that job instead)
  check "... and each says that it starts on a busy machine" "$(w="$(grep 'warning: ' "$TMP/err")"; grep -q 'CPU still busy' <<<"$(head -1 <<<"$w")" && [ "$(grep -c . <<<"$w")" = 4 ] && [ "$(grep -cE "warning: (CPU still busy \(11\.0 of 12 cores, this job needs 6\)|job '[abc]' started on a busy machine less than 4s before) after [0-9]+s; starting anyway" <<<"$w")" = 4 ] && echo ok)" "$(cat "$TMP/err")"
}
at_timeout() {
  fresh 11; export HEAVY_LOCK_CPU_WAIT=300; line till 4 a; t0=$(now); HEAVY_LOCK_TIMEOUT=3 "$HL" run -n b -- "$JOB" b "$LOG" 0 2>/dev/null; rc=$?; dt=$(since "$t0"); together a
  check "a job at its timeout gets those ahead of it started, then starts (${dt}s)" "$([ $rc = 0 ] && [ "$CODES" = "0 " ] && in_order a b && le 2 "$dt" && within "$dt" 10 && echo ok)" "rc=$rc $CODES $(cat "$LOG")"
}
lost_time() { # a waits longer for the CPU than b may wait; b has all of its time left for what else holds it up
  fresh 11; export HEAVY_LOCK_CPU_WAIT=$((5 + SLOW)); line 0.5 10 a; HEAVY_LOCK_TIMEOUT=$((4 + SLOW)) "$HL" run -n b -w 10 -- true 2>"$TMP/e"; rc=$?; join
  check "time lost to the CPU wait of the job ahead does not count towards the timeout" "$([ $rc = 0 ] && grep -q "warning: CPU still busy" "$TMP/err" && echo ok)" "rc=$rc $(cat "$TMP/e" "$TMP/err")"
}
in_the_way() {
  fresh 1; bg_run run -n a -w 10 -- "$TILL" a; until_ok 5 held a; t0=$(now); HEAVY_LOCK_TIMEOUT=3 "$HL" run -n b -- true 2>"$TMP/e"; rc=$?; dt=$(since "$t0")
  check "a running job in the way still does (${dt}s)" "$([ $rc = 75 ] && within "$dt" 6 && grep -q "timed out after 3s waiting for 4 of 10 machine units (10 in use" "$TMP/e" && echo ok)" "rc=$rc $(cat "$TMP/e")"
}

# --- no burst, no overtaking
no_burst() {
  fresh 11; export HEAVY_LOCK_CPU_WAIT=4 HEAVY_LOCK_CPU_SETTLE=$((3 + SLOW)); line till 3 a b c; together a b c; set -- $(sort -n "$LOG" | awk '{print $4}')
  check "the end of the wait lets one job go at a time, in order (after$(afters | tr '\n' ' ' | sed 's/^/ /')s)" "$([ "$CODES" = "0 0 0 " ] && in_order a b c && apart 3 && echo ok)" "$(cat "$LOG" "$TMP/err")"
  check "... each after a new reading that can show the job before it" "$([ $# = 3 ] && [ "$2" -gt "$1" ] && [ "$3" -gt "$2" ] && echo ok)" "readings before each: $* $(cat "$FAKE/calls")"
}
shorter_limit() {
  export HEAVY_LOCK_CPU_WAIT=4; fresh 11; line till 4 a; HEAVY_LOCK_CPU_WAIT=1 HEAVY_LOCK_TIMEOUT=2 "$HL" run -n b -w 2 -- "$JOB" b "$LOG" 0 2>/dev/null; rc=$?; together a
  check "a job with a shorter limit does not overtake either" "$([ $rc = 0 ] && in_order a b && echo ok)" "rc=$rc $(cat "$LOG")"
}
free_by_then() {
  export HEAVY_LOCK_CPU_WAIT=4 HEAVY_LOCK_CPU_SETTLE=$((3 + SLOW)); fresh 11; line till 4 a b; until_ok 10 started a; echo 2 >"$FAKE/busy"; together a b
  check "if the CPU is free by then, the next one starts without a warning, but not at once" "$(in_order a b && [ "$(afters | grep -c .)" = 1 ] && grep -q "waiting for the load of job 'a' to show" "$TMP/err" && echo ok)" "$(cat "$LOG" "$TMP/err")"
}
cores_limit() { # HEAVY_LOCK_CORES is a limit, not the size of the machine
  fresh 6; echo "501 1 6 search" >"$FAKE/procs"; st="$(HEAVY_LOCK_CORES=6 "$HL" status --all)"; HEAVY_LOCK_CORES=6 HEAVY_LOCK_CPU_WAIT=2 "$HL" run -w 3 -- true 2>"$TMP/e"
  check "6 of 12 cores busy stays 6 with HEAVY_LOCK_CORES=6" "$(grep -q '^cpu: 6.0 of 12 cores busy (limit 6)$' <<<"$st" && grep -q 'CPU still busy (6.0 of 6 cores, this job needs 3)' "$TMP/e" && echo ok)" "$st $(cat "$TMP/e")"
}

# --- tools that hang
hung() { # N TOOL...: the fake machine, but these tools hang; N: another number for every case, to recognize what it leaves behind
  hang="97.$$$1"; shift; export HEAVY_LOCK_CPU_TOOLS="$TMP/hung"; mkdir -p "$TMP/hung"; cp "$TOOLS/"* "$TMP/hung/"
  local t; for t in "$@"; do printf '#!/bin/sh\nsleep %s\necho never\n' "$hang" >"$TMP/hung/$t"; done; fresh 3
}
left() { pgrep -f "[s]leep $hang\$"; } # (the brackets keep the pattern from finding the shell that runs pgrep)
export -f left
nothing_left() { until_ok 2 bash -c '! left'; }
ps_hangs() {
  hung 1 ps; export hang; t0=$(now); out="$("$HL" run -- echo ran 2>&1)"; dt=$(since "$t0")
  check "ps hangs: the job starts after one limit of about 3 s, nothing is left (${dt}s)" "$([ "$out" = ran ] && within "$dt" 5.5 && nothing_left && echo ok)" "$out $(left)"
  fresh 3; t0=$(now); out="$(HEAVY_LOCK_TIMEOUT=1 "$HL" run -- echo ran 2>&1)"; dt=$(since "$t0")
  check "... and not later than its timeout, with a warning (${dt}s)" "$(grep -qx ran <<<"$out" && grep -q "warning: no time left to check free CPU and memory after [0-9]*s; starting anyway" <<<"$out" && within "$dt" 2.8 && nothing_left && echo ok)" "$out"
}
leaves() { # SIGNAL N
  local i; hung "$2" ps; export hang; for i in 1 2 3; do # (the tool hangs for 3 s only, then it is given up: a machine too slow for that gets another try)
    fresh 3; bg_run run -n a -- true; a=$LAST; until_ok 5 left; t0=$(now); kill "-$1" "$a"; wait "$a" 2>/dev/null; rc=$?; nothing_left; dt=$(since "$t0"); [ $rc = 0 ] || break
  done
  check "... $1 meanwhile: gone at once, with the tool and its children (${dt}s)" "$([ $rc -gt 128 ] && within "$dt" 2 && ! left && queue | grep -q '0 running, 0 waiting' && echo ok)" "rc=$rc left=$(left) $(queue)"
}
endless() {
  hung 4; printf '#!/bin/sh\ni=0; while [ $i -lt 150 ]; do echo x; sleep 0.1; i=$((i+1)); done\n' >"$TMP/hung/iostat"
  t0=$(now); out="$("$HL" run -- echo ran 2>&1)"; dt=$(since "$t0"); st="$("$HL" status --all)"
  check "iostat never stops talking: the same limit (${dt}s)" "$([ "$out" = ran ] && within "$dt" 5.5 && grep -q "^cpu: could not be measured" <<<"$st" && until_ok 2 sh -c "! pgrep -f '$TMP/hung/[i]ostat'" && echo ok)" "$out $st"
}
# the memory check asks sysctl; everything together has one limit, and the queue goes on meanwhile
half_sysctl() { export HEAVY_LOCK_MEM_MIN=10; printf '#!/bin/sh\nfor n; do case $n in hw.logicalcpu) echo 12 ;; kern.*) sleep %s ;; esac; done\n' "$hang" >"$TMP/hung/sysctl"; }
all_hang() {
  hung 5 ps iostat; export hang; half_sysctl; t0=$(now); out="$("$HL" run -- echo ran 2>&1)"; dt=$(since "$t0")
  check "memory and CPU tools all hang: one limit of about 3 s for the job (${dt}s)" "$([ "$out" = ran ] && within "$dt" 4.5 && nothing_left && echo ok)" "$out"
}
light_hang() {
  hung 6 ps iostat sysctl; export HEAVY_LOCK_MEM_MIN=10; t0=$(now); line 0 1 a b c; join; dt=$(since "$t0")
  check "sysctl hangs: three -w 1 jobs do not wait for each other (${dt}s)" "$([ "$CODES" = "0 0 0 " ] && within "$dt" 5.5 && echo ok)" "$CODES"
}
others_go_on() {
  local i; hung 7 ps iostat sysctl; export hang HEAVY_LOCK_MEM_MIN=10
  for i in 1 2 3; do # (the tool hangs for 3 s only, then it is given up: a machine too slow for that gets another try)
    fresh 3; bg_run run -n a -w 4 -- true; a=$LAST; until_ok 5 left; t0=$(now); st="$(queue)"; HEAVY_LOCK_MEM_MIN=0 "$HL" run -n b -w 1 -- true; dt=$(since "$t0"); w=no; left >/dev/null && w=yes
    [ $w = no ] || break; wait "$a"
  done
  check "while the tool of one job hangs, the queue is free for others (${dt}s)" "$([ $w = yes ] && within "$dt" 1.5 && grep -q "^waiting: 'a'" <<<"$st" && echo ok)" "hanging=$w $st"; wait "$a"
}
each_hangs() {
  hung 8 ps iostat sysctl; export HEAVY_LOCK_MEM_MIN=10; t0=$(now); line till 3 a b c; together a b c; dt=$(since "$t0")
  check "three -w 3 jobs, each with hung tools: at most one limit each, in order (${dt}s)" "$([ "$CODES" = "0 0 0 " ] && in_order a b c && within "$dt" 13 && echo ok)" "$CODES $(cat "$LOG")"
}
slow_tools() {
  local i; hung 9; echo 11 >"$FAKE/busy"; printf '#!/bin/sh\nsleep %s\necho 12\n' "$([ "$SLOW" = 1 ] && echo 1.5 || echo 0.7)" >"$TMP/hung/sysctl"
  for i in 1 2 3; do HEAVY_LOCK_CPU_WAIT=1 "$HL" run -- true 2>"$TMP/e"; ! grep -q 'CPU still busy' "$TMP/e" || break; done # (the limit of 3 s for a reading does turn it off: a very slow machine gets another try)
  check "a slow start of the tools on a loaded machine does not turn the check off" "$(grep -q 'CPU still busy' "$TMP/e" && echo ok)" "$(cat "$TMP/e")"
}

# --- the memory check follows the same rules
low_memory() { fresh 1; echo 5 >"$FAKE/mem"; export HEAVY_LOCK_MEM_MIN=10 HEAVY_LOCK_CORES=0; }
mem_shared() {
  low_memory; export HEAVY_LOCK_MEM_WAIT=8 HEAVY_LOCK_CPU_SETTLE=1; t0=$(now); line 0 10 a b c d; join; dt=$(since "$t0")
  check "low memory: four jobs share one longest wait of 8 s (${dt}s)" "$([ "$CODES" = "0 0 0 0 " ] && le 7 "$dt" && within "$dt" 25 && [ "$(grep -c 'warning: memory still low (5% available)' "$TMP/err")" = 4 ] && shared 8 && echo ok)" "$CODES $(cat "$LOG" "$TMP/err")"
}
mem_no_burst() {
  low_memory; export HEAVY_LOCK_MEM_WAIT=3 HEAVY_LOCK_CPU_SETTLE=$((3 + SLOW)); line till 2 a b c; together a b c
  check "low memory: no burst, no overtaking (after$(afters | tr '\n' ' ' | sed 's/^/ /')s)" "$(in_order a b c && apart 3 && echo ok)" "$(cat "$LOG" "$TMP/err")"
}
mem_never_75() {
  low_memory; export HEAVY_LOCK_MEM_WAIT=300 HEAVY_LOCK_TIMEOUT=$((3 + 2 * SLOW)); line 0 10 a b c; join
  check "low memory never ends in exit 75, also not for jobs behind the first" "$([ "$CODES" = "0 0 0 " ] && echo ok)" "$CODES"
}
mem_recovers() {
  low_memory; export HEAVY_LOCK_MEM_WAIT=300; line 0 4 a b; until_ok 5 grep -q "waiting for memory to recover" "$TMP/err"; w="$(queue | grep -c '^waiting')"; echo 50 >"$FAKE/mem"; t0=$(now); join; dt=$(since "$t0")
  check "memory recovers: both start without a warning (${dt}s)" "$([ "$w" = 2 ] && within "$dt" 6 && ! grep -q warning "$TMP/err" && echo ok)" "waiting=$w $(cat "$TMP/err")"
}

side four_wait mem_shared no_burst mem_no_burst free_by_then never_75 mem_never_75 lost_time wait_again each_hangs ps_hangs "leaves TERM 2" "leaves KILL 3" endless \
  all_hang light_hang others_go_on slow_tools four_fit at_timeout in_the_way shorter_limit never_measured cores_limit mem_recovers
finish

#!/bin/bash
# heavy-lock reads the machine: the size of the budget from cores and RAM (macOS and Linux, containers), and on Linux CPU use and memory
# from /proc and /sys. The machines are fake (a sysctl, or a directory with /proc and /sys files), so all of it runs on both systems.
# HEAVY_LOCK_OLD=<path>: a copy with a fixed budget of 10, for the case with both in one queue.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/heavy-lock-lib.sh" machine
export HEAVY_LOCK_TIMEOUT=$((60 * SLOW)) HEAVY_LOCK_CORES=0; unset HEAVY_LOCK_CPU_TOOLS HEAVY_LOCK_BUDGET HEAVY_LOCK_BG_BUDGET
# numbers that depend on how steadily the counters of the fake Linux move: exact enough only on a fast machine
u4='[34]\.[0-9]'; u6='[56]\.[0-9]'; u1='[01]\.[0-9]'; g3='\(2\.[89]\|3\.[0-2]\)'; [ "$SLOW" = 1 ] || { u4='[0-9]\.[0-9]'; u6="$u4"; u1="$u4"; g3='[1-4]\.*[0-9]*'; }
units() { "$HL" status --all | sed -n 's/^budget: 0 of \([0-9]*\) units in use (bg 0 of \([0-9]*\)).*/\1 \2/p'; }
table() { # NAME COMMAND, then lines "ARGS... = BUDGET BG" on stdin: COMMAND ARGS makes the machine
  local name="$1" make="$2" args want got bad="" n=0
  while IFS='=' read -r args want; do n=$((n+1)); $make $args; got="$(units)"; [ "$got" = "${want# }" ] || bad="$bad [$args:$got, not$want]"; done
  check "$name ($n machines)" "$([ -z "$bad" ] && [ $n -gt 0 ] && echo ok)" "$bad"
}

# --- macOS
export HEAVY_LOCK_CPU_TOOLS="$TMP/tools"
mac() { echo "$1" >"$FAKE/cores"; perl -e 'print $ARGV[0] * 2**30' "$2" >"$FAKE/ram"; }
fresh 1
table "macOS: 0.85 per core, 1 per 1.5 GB, the smaller counts; 0.4 of it for --bg" mac <<'M'
4 8 = 3 1
8 8 = 5 2
8 16 = 6 2
12 18 = 10 4
24 64 = 20 8
10 16 = 8 3
20 128 = 17 6
1 1 = 1 1
2 4 = 1 1
M
mac 12 18; st="$("$HL" status --all)"
check "status --all shows the machine and where the budget comes from" "$(grep -qx 'machine: 12 cores, 18 GB RAM; budget from it: 10 (cores: 10, RAM: 12)' <<<"$st" && echo ok)" "$st"
rm -f "$FAKE/ram"; a="$(units)"; : >"$FAKE/cores"; b="$(units)"; st="$("$HL" status --all)"
check "unknown machine: 10 and 4" "$([ "$a" = "10 4" ] && [ "$b" = "10 4" ] && grep -q '^machine: unknown cores, unknown RAM; budget from it: 10 (the default for an unknown machine: 10)$' <<<"$st" && echo ok)" "$a / $b / $st"
mkdir -p "$TMP/hung"; printf '#!/bin/sh\nexec sleep 20\n' >"$TMP/hung/sysctl"; chmod +x "$TMP/hung/sysctl"
t0=$(now); out="$(HEAVY_LOCK_CPU_TOOLS="$TMP/hung" "$HL" run -w 9 -- "$HL" status --all 2>&1)"; dt=$(since "$t0")
check "sysctl hangs: the job runs after about 2 s, with the default budget (${dt}s)" "$(grep -q '^budget: 9 of ' <<<"$out" && grep -q "^running: 'build' 9u" <<<"$out" && within "$dt" 8 && echo ok)" "$out"

mac 4 8; out="$("$HL" run -w 9 -- "$HL" status --all)"; bg="$("$HL" run --bg -- "$HL" status --all)"
check "a weight above the budget is clamped to it" "$(grep -q '^budget: 3 of 3 units in use (bg 0 of 1)' <<<"$out" && grep -q '^budget: 1 of 3 units in use (bg 1 of 1)' <<<"$bg" && echo ok)" "$out $bg"
a="$(HEAVY_LOCK_BUDGET=20 units)"; b="$(HEAVY_LOCK_BG_BUDGET=2 units)"; c="$(HEAVY_LOCK_BUDGET=7 HEAVY_LOCK_BG_BUDGET=9 units)"; st="$(HEAVY_LOCK_BUDGET=20 HEAVY_LOCK_BG_BUDGET=2 "$HL" status --all)"
out="$(HEAVY_LOCK_BUDGET=20 "$HL" run -w 15 -- env HEAVY_LOCK_BUDGET=20 "$HL" status --all)"
check "HEAVY_LOCK_BUDGET and HEAVY_LOCK_BG_BUDGET override, and status says so" "$([ "$a" = "20 8" ] && [ "$b" = "3 2" ] && [ "$c" = "7 6" ] && grep -q 'budget from it: 3 (.*; HEAVY_LOCK_BUDGET sets 20; HEAVY_LOCK_BG_BUDGET sets 2 for --bg$' <<<"$st" && grep -q '^budget: 15 of 20' <<<"$out" && echo ok)" "$a / $b / $c / $st / $out"
bad=""; for v in x 0 -1; do for n in HEAVY_LOCK_BUDGET HEAVY_LOCK_BG_BUDGET; do env "$n=$v" "$HL" run -- echo ran >"$TMP/o" 2>&1; [ $? = 2 ] && ! grep -qx ran "$TMP/o" || bad="$bad $n=$v"; done; done
check "a typo in either is a usage error" "$([ -z "$bad" ] && echo ok)" "$bad"

# --- small budgets: a --bg job must not keep ordinary jobs out, and clamping to 1 must not switch the CPU check off
printf '#!/bin/sh\nn=0; while [ ! -e "$TMP/end.$1" ] && [ $n -lt $((300 * SLOW)) ]; do sleep 0.1; n=$((n+1)); done\n' >"$TMP/till"; chmod +x "$TMP/till" # runs until told to end
sized() { # CORES GB BUDGET BG ("-": not set) COMMAND...: with that machine and environment
  mac "$1" "$2"; local b="${3#-}" g="${4#-}"; shift 4; HEAVY_LOCK_BUDGET="$b" HEAVY_LOCK_BG_BUDGET="$g" "$@"
}
bad=""; n=0
while IFS='=' read -r m want; do # the units taken by: a default job, -w 1, 2, 6, 7, 99, --bg, --bg -w 1, --bg -w 99
  got=""; n=$((n+1)); for a in "" "-w 1" "-w 2" "-w 6" "-w 7" "-w 99" "--bg" "--bg -w 1" "--bg -w 99"; do
    got="$got $(sized $m "$HL" run $a -- "$HL" status --all | sed -n "s/^running: 'build' \([0-9]*\)u.*/\1/p")"; done
  [ "$got" = "$want" ] || bad="$bad [$m:$got, not$want]"
done <<'M'
12 18 - - = 4 1 2 6 7 10 4 1 4
8 8 - - = 3 1 2 3 5 5 2 1 2
4 8 - - = 2 1 2 2 3 3 1 1 1
3 4 - - = 1 1 1 1 2 2 1 1 1
2 4 - - = 1 1 1 1 1 1 1 1 1
12 18 08 08 = 1 1 1 1 7 8 4 1 7
12 18 10 9 = 1 1 1 1 7 10 4 1 9
12 18 5 - = 3 1 2 3 5 5 2 1 2
M
check "weights: up to 6 at most what the --bg share leaves, above 6 the budget ($n machines and overrides)" "$([ -z "$bad" ] && [ $n = 8 ] && echo ok)" "$bad"
beside() { # MACHINE...: prints the exit code of a default job that has 3 s while --bg jobs hold all they can get
  fresh 1; rm -f "$TMP"/end.*; local b1 b2 rc
  sized "$@" "$HL" run --bg -n soak -w 99 -- "$TMP/till" soak 2>/dev/null & b1=$!; until_ok 5 held soak
  sized "$@" "$HL" run --bg -n more -w 99 -- "$TMP/till" soak 2>/dev/null & b2=$!; until_ok 5 waiting more
  HEAVY_LOCK_TIMEOUT=$((3 * SLOW)) sized "$@" "$HL" run -n suite -- true 2>"$TMP/e"; rc=$?; : >"$TMP/end.soak"; wait "$b1"; wait "$b2"; echo "$rc"
}
bad=""; for m in "12 18 - -" "8 8 - -" "4 8 - -" "3 4 - -" "12 18 4 4" "12 18 10 10" "12 18 2 99"; do rc="$(beside $m)"; [ "$rc" = 0 ] || bad="$bad [$m: $rc]"; done
check "a long --bg job does not keep a default job out, also with overrides (7 budgets)" "$([ -z "$bad" ] && echo ok)" "$bad $(cat "$TMP/e")"
rc="$(beside 2 4 - -)"
check "... only with a budget of 1 they take turns" "$([ "$rc" = 75 ] && grep -q "waiting for 1 of 1 machine units (1 in use, held by 'soak' 1u bg" "$TMP/e" && echo ok)" "$rc $(cat "$TMP/e")"
bad=""; for m in "4 8 - - --bg" "4 8 - - --bg -w 9" "2 4 - -" "2 4 - - --bg" "3 4 - -"; do set -- $m; fresh 12
  HEAVY_LOCK_CORES= HEAVY_LOCK_CPU_WAIT=2 sized "$1" "$2" "$3" "$4" "$HL" run "${@:5}" -- echo ran >"$TMP/o" 2>&1
  [ "$(measured)" -ge 1 ] && grep -q "waiting for free CPU: $1.0 of $1 cores are in use, this job needs 1" "$TMP/o" && grep -q "warning: CPU still busy" "$TMP/o" && grep -qx ran "$TMP/o" || bad="$bad [$m: $(cat "$TMP/o")]"; done
check "a job clamped to 1 unit still waits for free CPU (5 cases)" "$([ -z "$bad" ] && echo ok)" "$bad"
bad=""; for m in "4 8 - - --bg" "2 4 - -"; do set -- $m; fresh 1
  HEAVY_LOCK_CORES= HEAVY_LOCK_CPU_WAIT=20 sized "$1" "$2" "$3" "$4" "$HL" run "${@:5}" -- echo ran >"$TMP/o" 2>&1; [ "$(measured)" = 1 ] && [ "$(cat "$TMP/o")" = ran ] || bad="$bad [$m: $(cat "$TMP/o")]"; done
for m in "4 8 - - -w 1" "2 4 - - -w 1" "4 8 - - --bg -w 1"; do set -- $m; fresh 12
  HEAVY_LOCK_CORES= HEAVY_LOCK_CPU_WAIT=2 sized "$1" "$2" "$3" "$4" "$HL" run "${@:5}" -- echo ran >"$TMP/o" 2>&1; [ "$(measured)" = 0 ] && [ "$(cat "$TMP/o")" = ran ] || bad="$bad [$m: $(cat "$TMP/o")]"; done
check "... it starts at once when a core is free, and one started with -w 1 does not measure (5 cases)" "$([ -z "$bad" ] && echo ok)" "$bad"

# --- a job of an old copy (budget 10) and new ones (budget 3 here) in one queue
OLD="${HEAVY_LOCK_OLD:-$HL}"; old() { HEAVY_LOCK_BUDGET=10 HEAVY_LOCK_BG_BUDGET=4 "$OLD" "$@" 2>>"$TMP/err" & LAST=$!; }
fresh 1; mac 4 8; rm -f "$TMP"/end.*; old run -n o1 -w 4 -- "$TMP/till" o1; o1=$LAST; until_ok 5 held o1; bg_run run -n n1 -w 9 -- "$TMP/till" n1; n1=$LAST; until_ok 5 waiting n1; old run -n o2 -w 4 -- "$TMP/till" o2; o2=$LAST; until_ok 5 waiting o2
st="$(queue)"; : >"$TMP/end.o1"; wait "$o1"; r1=$?; next=n1; until_ok 8 sh -c "[ -f '$HEAVY_LOCK_DIR/n1.lock.info' ] || [ -f '$HEAVY_LOCK_DIR/o2.lock.info' ]"
[ "$OLD" = "$HL" ] || held n1 || next=o2 # (a real old copy may win this race, see heavy-lock)
st2="$(queue)"; if [ $next = o2 ]; then sleep 1.5; held n1 && next=both; fi; : >"$TMP/end.n1"; : >"$TMP/end.o2"; wait "$n1"; r2=$?; wait "$o2"; r3=$?
check "old and new copies share a queue: a new one waits for its own budget and is not overtaken, all run" "$(grep -q "^budget: 4 of 3 .* 1 running, 2 waiting" <<<"$st" && grep -q "^waiting: 'n1' 3u .*for units" <<<"$st" && grep -q "^running: '$next'" <<<"$st2" && { [ "$OLD" != "$HL" ] || grep -q "^running: 'n1'" <<<"$st2"; } && ! grep -q "^running: 'o1'" <<<"$st2" && [ "$r1$r2$r3" = 000 ] && ! grep -q "warning\|failed" "$TMP/err" && echo ok)" "$next $r1$r2$r3 $st / $st2 / $(cat "$TMP/err")"
fresh 1; mac 24 64; rm -f "$TMP"/end.*; bg_run run -n n1 -w 9 -- "$TMP/till" n; until_ok 5 held n1; bg_run run -n n2 -w 9 -- "$TMP/till" n; until_ok 5 held n2; old run -n o1 -w 4 -- true; until_ok 5 waiting o1; st="$(queue)"; : >"$TMP/end.n"; wait "$LAST"; rc=$?; wait $(jobs -p)
check "... also when the new budget is the larger one" "$(grep -q "^budget: 18 of 20 .* 2 running, 1 waiting" <<<"$st" && [ $rc = 0 ] && echo ok)" "rc=$rc $st"

# --- Linux
unset HEAVY_LOCK_CPU_TOOLS; export HEAVY_LOCK_ROOT="$TMP/root"; R="$HEAVY_LOCK_ROOT"; C="$R/sys/fs/cgroup"
box() { # CORES REPORTED-GB [CPUS-ALLOWED]
  local i; rm -rf "$R" "$HEAVY_LOCK_DIR"; mkdir -p "$R/proc/self" "$C"
  { echo "cpu  1 0 1 9 0 0 0 0 0 0"; i=0; while [ $i -lt "$1" ]; do echo "cpu$i 1 0 1 9 0 0 0 0 0 0"; i=$((i+1)); done; echo "intr 5 0 1"; echo "btime 1700000000"; } >"$R/proc/stat"
  perl -e 'printf "MemTotal:       %d kB\nMemFree:  1 kB\nMemAvailable:   %d kB\n", ($ARGV[0] * 2**20) x 2' "$2" >"$R/proc/meminfo"
  printf 'Name:\tperl\nCpus_allowed:\tff\nCpus_allowed_list:\t%s\nMems_allowed_list:\t0\n' "${3:-0-$(($1 - 1))}" >"$R/proc/self/status"
}
table "Linux: the same rule" box <<'M'
4 8 = 3 1
8 8 = 5 2
8 16 = 6 2
12 18 = 10 4
24 64 = 20 8
1 0.5 = 1 1
M
table "Linux reports less RAM than was sold: no unit is lost" box <<'M'
64 7.63 = 5 2
64 3.71 = 2 1
64 5.72 = 4 1
64 11.5 = 8 3
64 15.4 = 10 4
64 17.2 = 12 4
64 23.4 = 16 6
64 30.75 = 21 8
64 46.9 = 32 12
64 61.8 = 42 16
96 94.2 = 64 25
96 125.6 = 81 32
M
table "... and an odd size is not rounded up" box <<'M'
64 2.2 = 1 1
64 4.4 = 2 1
64 7.2 = 4 1
M
table "CPUs this process may use: a set, numbers that do not exist, lxcfs numbering" box <<'M'
64 64 3-5,9 = 3 1
8 16 0-127 = 6 2
4 64 12-15 = 3 1
4 64 2-5 = 3 1
M
cg2() { box 64 251 "$3"; echo "0::$4" >"$R/proc/self/cgroup"; mkdir -p "$C$5"; echo "$1" | tr _ ' ' >"$C$5/cpu.max"; echo "$2" >"$C$5/memory.max"; }
g=$((1024 * 1024 * 1024))
table "container, cgroup v2: limits at the top, in the own group, in a parent, for a path that is not there; none" cg2 <<M
400000_100000 $((8*g)) 0-63 / / = 3 1
800000_100000 $((8*g)) 0-63 /a/b /a/b = 5 2
1200000_100000 $((18*g)) 0-63 /a/b /a = 10 4
250000_100000 $((8*g)) 0-63 /../x / = 2 1
max_100000 $((16*g)) 0-63 / / = 10 4
400000_100000 max 0-63 / / = 3 1
50000_100000 $((g/2)) 0-63 / / = 1 1
max_100000 max 0-63 / / = 54 21
800000_100000 $((8*g)) 0-1 / / = 1 1
M
cg2 250000_100000 $((8*g)) 0-63 / /; st="$("$HL" status --all)"
check "status --all shows the limits and the whole machine" "$(grep -qx 'machine: 2.5 cores, 8 GB RAM (limits of this container; the whole machine: 64 cores, 256 GB RAM); budget from it: 2 (cores: 2, RAM: 5)' <<<"$st" && echo ok)" "$st"
cg1() { # QUOTA MEMORY PATH WHERE
  box 64 64; printf '12:cpu,cpuacct:%s\n5:memory:%s\n1:name=systemd:/x\n0::/x\n' "$3" "$3" >"$R/proc/self/cgroup"; mkdir -p "$C/cpu$4" "$C/memory$4"
  echo "$1" >"$C/cpu$4/cpu.cfs_quota_us"; echo 100000 >"$C/cpu$4/cpu.cfs_period_us"; echo "$2" >"$C/memory$4/memory.limit_in_bytes"
}
table "container, cgroup v1; no limits" cg1 <<M
800000 $((8*g)) /docker/x / = 5 2
400000 $((8*g)) /docker/x /docker/x = 3 1
-1 9223372036854771712 /docker/x / = 42 16
M
box 8 16; rm "$R/proc/meminfo"; a="$(units)"; box 64 64; rm "$R/proc/meminfo"; b="$(units)"; box 64 8; rm "$R/proc/stat"; c="$(units)"; rm -rf "$R/proc"; d="$(units)"; out="$(HEAVY_LOCK_CORES= HEAVY_LOCK_MEM_MIN=10 "$HL" run -- echo ran 2>&1)"
check "a part is unknown: never above 10; all of it: 10 and 4, and the job starts unchecked" "$([ "$a / $b / $c / $d" = "6 2 / 10 4 / 5 2 / 10 4" ] && [ "$out" = ran ] && echo ok)" "$a / $b / $c / $d $out"

# --- Linux: use of CPU and memory. A process that keeps the counters of the fake machine going:
# lines "cpu BUSY WAITING-FOR-DISK" (one per CPU), "proc PID PARENT CORES NAME", "group DIR CORES"
cat >"$TMP/tick" <<'P'
use Time::HiRes qw(time sleep); my ($r, $spec) = @ARGV; my $t0 = time - 50;
sub put { my ($f, $x) = @_; open(my $o, ">", "$r/tmp") or return; print $o $x; close $o; rename "$r/tmp", "$r/$f"; }
while (getppid() > 1 && open(my $h, "<", $spec)) {
  my $t = time - $t0; my ($n, $stat) = (0, "cpu  0 0 0 0 0 0 0 0 0 0\n");
  while (<$h>) {
    my ($k, @f) = split " ";
    if ($k eq "cpu") { my ($b, $w) = map { int 100 * $t * $_ } @f; $stat .= sprintf "cpu%d %d 0 %d %d %d 0 0 0 7 0\n", $n++, $b / 2, $b - int($b / 2), 100 * $t - $b - $w, $w; }
    if ($k eq "proc") { mkdir "$r/proc/$f[0]"; put("proc/$f[0]/stat", sprintf "%d (%s) S %d 1 1 0 -1 0 1 2 3 4 %d %d 0 0 20 0 1 0 5 0 0\n", @f[0, 3, 1], int(50 * $t * $f[2]), int(50 * $t * $f[2])); }
    if ($k eq "group") { put("sys/fs/cgroup$f[0]/cpu.stat", sprintf "usage_usec %d\nuser_usec 1\n", 1e6 * $t * $f[1]); }
  }
  put("proc/stat", $stat); sleep 0.04;
}
P
go() { [ -z "${TICK:-}" ] || stop "$TICK"; rm -f "$HEAVY_LOCK_DIR/.budget/load"; perl "$TMP/tick" "$R" "$TMP/spec" & TICK=$!; sleep 0.3; } # with the lines in $TMP/spec
cpus() { local i; for i in $(seq 1 "$1"); do echo "cpu $2 ${3:-0}"; done; }
export HEAVY_LOCK_CORES=
box 8 16; { cpus 5 1; cpus 1 0.5; cpus 2 0 1; echo "proc 1 0 0 init"; echo "proc 501 1 4 a)b"; echo "proc 502 1 0.1 idle"; } >"$TMP/spec"; go; st="$("$HL" status --all)"
check "Linux: busy cores (waiting for the disk is not busy) and who uses them" "$(grep -q '^cpu: 5\.[4-6] of 8 cores busy$' <<<"$st" && grep -q "^outside the queue: 'a)b' $u4 cores (pid 501)\$" <<<"$st" && ! grep -q "'idle'" <<<"$st" && echo ok)" "$st"
{ cpus 6 1; cpus 2 0; echo "proc 1 0 0 init"; echo "proc 501 1 6 search"; } >"$TMP/spec"; go; t0=$(now); out="$(HEAVY_LOCK_CPU_WAIT=3 "$HL" run -- echo ran 2>&1)"; dt=$(since "$t0")
check "... a job waits for free cores as on macOS (${dt}s)" "$(grep -q "waiting for free CPU: 6\.0 of 8 cores are in use, this job needs 4; top users: 'search' $u6 cores (pid 501) outside the queue" <<<"$out" && grep -q 'warning: CPU still busy (6\.0 of 8 cores, this job needs 4) after [0-9]*s' <<<"$out" && grep -qx ran <<<"$out" && echo ok)" "$out"
rm -rf "$HEAVY_LOCK_DIR"; { cpus 1 1; cpus 7 0; echo "proc 1 0 0 init"; } >"$TMP/spec"; go; t0=$(now); out="$("$HL" run -- echo ran 2>&1)"; dt=$(since "$t0")
check "... and starts at once when they are (${dt}s)" "$([ "$out" = ran ] && le 0.9 "$dt" && within "$dt" 4 && echo ok)" "$out"
bg_run run -n a -w 2 -- sleep "$(x 30)"; a=$LAST; until_ok 6 held a; job="$(sed -n 's/^JOB=//p' "$HEAVY_LOCK_DIR"/.budget/[0-9]*)"
{ cpus 6 1; cpus 2 0; echo "proc 1 0 0 init"; echo "proc $a 1 0 bash"; echo "proc 601 $a 0 sh"; echo "proc 602 601 2 cc1"; echo "proc 603 1 3 ld"; echo "proc 604 1 1 other"; } >"$TMP/spec"; go
printf 'PATH=/bin\0HEAVY_LOCK_JOBS=:zz:%s\0TERM=x\0' "$job" >"$R/proc/603/environ"; printf 'PATH=/bin\0XHEAVY_LOCK_JOBS=:%s\0' "$job" >"$R/proc/604/environ"; st="$("$HL" status --all)"
check "... children of a job and those whose parent has died belong to it" "$([ -n "$job" ] && grep -q "^outside the queue: 'other' $u1 cores (pid 604)" <<<"$st" && [ "$(grep -c '^outside' <<<"$st")" = 1 ] && grep -q '^cpu: 6.0 of 8' <<<"$st" && echo ok)" "$st"
rm "$R/proc/604/environ"; mkfifo "$R/proc/604/environ"; t0=$(now); "$HL" status --all >"$TMP/o" & s=$!; until_ok 8 sh -c "! kill -0 $s"; dt=$(since "$t0"); hung="$(jobs -pr | grep -x "$s")"; (exec 3<>"$R/proc/604/environ"; sleep 0.3); stop "$s"; rm "$R/proc/604/environ" # (opening it frees a reader that hangs)
check "... a process whose environment cannot be read (it hangs) costs 3 s, not for ever (${dt}s)" "$([ -z "$hung" ] && grep -qx 'cpu: could not be measured' "$TMP/o" && echo ok)" "hung=$hung $(cat "$TMP/o")"; stop "$a"

cg2 400000_100000 $((8*g)) 0-63 / /; { cpus 40 0.5; cpus 24 0; echo "proc 1 0 3 make"; echo "group / 3"; } >"$TMP/spec"; go; st="$("$HL" status --all)"
check "container with a CPU limit: its own use counts, not that of the machine" "$(grep -q "^cpu: $g3 of 4 cores busy\$" <<<"$st" && echo ok)" "$st"
cg2 400000_100000 $((8*g)) 0-63 / /; { cpus 63 1; cpus 1 0; echo "proc 1 0 0 init"; echo "group / 0.5"; } >"$TMP/spec"; go; st="$("$HL" status --all)"
check "... unless the machine itself has fewer cores free" "$(grep -q "^cpu: $g3 of 4 cores busy\$" <<<"$st" && echo ok)" "$st"
export HEAVY_LOCK_CORES=0 HEAVY_LOCK_MEM_MIN=10; stop "$TICK"; TICK=""
low() { HEAVY_LOCK_MEM_WAIT=1 "$HL" run -- echo ran 2>&1; }
box 8 16; a="$(low)"; printf 'MemTotal: 16000000 kB\nMemFree: 9 kB\nMemAvailable: 800000 kB\n' >"$R/proc/meminfo"; b="$(low)"; printf 'MemTotal: 16000000 kB\nMemFree: 9 kB\n' >"$R/proc/meminfo"; c="$(low)"
check "Linux: low memory holds a job up; a kernel that does not tell does not" "$([ "$a" = ran ] && grep -q 'memory to recover (5% available)' <<<"$b" && grep -q 'warning: memory still low (5% available)' <<<"$b" && grep -qx ran <<<"$b" && [ "$c" = ran ] && echo ok)" "$a / $b / $c"
cg2 max_100000 1000000 0-63 / /; echo 950000 >"$C/memory.current"; printf 'anon 1\ninactive_file 100000\nactive_file 100000\n' >"$C/memory.stat"; a="$(low)"; printf 'anon 1\ninactive_file 10000\nactive_file 10000\n' >"$C/memory.stat"; b="$(low)"
cg1 -1 1000000 /docker/x /; echo 950000 >"$C/memory/memory.usage_in_bytes"; printf 'inactive_file 0\ntotal_inactive_file 100000\ntotal_active_file 100000\n' >"$C/memory/memory.stat"; c="$(low)"; : >"$C/memory/memory.stat"; d="$(low)"
check "... in a container its own limit counts, file cache is available (v2 and v1)" "$([ "$a" = ran ] && grep -q '(7% available)' <<<"$b" && [ "$c" = ran ] && grep -q '(5% available)' <<<"$d" && echo ok)" "$a / $b / $c / $d"
unset HEAVY_LOCK_ROOT

# --- missing programs and modules
export HEAVY_LOCK_CORES= HEAVY_LOCK_MEM_MIN=0; rm -rf "$HEAVY_LOCK_DIR"
mkdir -p "$TMP/noh/Time"; echo 'die "not here";' >"$TMP/noh/Time/HiRes.pm"
t0=$(now); out="$(PERL5LIB="$TMP/noh" HEAVY_LOCK_CPU_WAIT=1 "$HL" run -w 2 -- env PERL5LIB="$TMP/noh" "$HL" status --all 2>&1)"; dt=$(since "$t0")
check "perl without Time::HiRes (minimal Debian): runs and measures (${dt}s)" "$(grep -q "^running: 'build' " <<<"$out" && grep -q '^cpu: [0-9.]* of [0-9.]* cores busy' <<<"$out" && within "$dt" 9 && echo ok)" "$out"
if [ -r /proc/self/stat ]; then
  mkdir -p "$TMP/bin"; for p in sh env perl awk cat sed head sleep mkdir mkfifo mktemp rm mv cut tr id date nice; do ln -s "$(command -v $p)" "$TMP/bin/$p"; done # no ps, lsof, pgrep, tty
  end() { # SIGNAL group|wrapper: `sh` starts a child and waits; is the child gone when heavy-lock is?
    rm -f "$TMP/k.pid"; perl -e 'setpgrp(0, 0); exec @ARGV' env PATH="$TMP/bin" HEAVY_LOCK_KILL_WAIT=5 "$HL" run -- sh -c 'sleep $((25 * SLOW)) & echo $! >"$TMP/k.pid"; wait; true' 2>>"$TMP/err" & local g=$! t k
    until_ok 6 test -s "$TMP/k.pid"; k="$(cat "$TMP/k.pid")"; sleep 0.2; t=$SECONDS
    if [ "$2" = group ]; then kill "-$1" "-$g"; else kill "-$1" "$g"; fi; wait "$g"; RC=$?; kill -0 "$k" 2>/dev/null && RC="$RC, child alive"; [ $((SECONDS - t)) -le $((4 * SLOW)) ] || RC="$RC, slow"; }
  : >"$TMP/err"; end TERM wrapper; a="$RC"; end TERM group; b="$RC"
  check "Linux without ps and lsof: a signal still ends the whole job" "$([ "$a / $b" = "143 / 143" ] && ! grep -v '^$' "$TMP/err" | grep -q 'not found' && echo ok)" "$a / $b $(cat "$TMP/err")"
else echo "SKIP Linux without ps and lsof: not Linux"; fi

finish

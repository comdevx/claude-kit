# Shared by the heavy-lock suites (sourced after helpers.sh, never run). Bash 3.2 compatible.
# TMP: the temp directory of the suite. HL: the script under test behind a guard that refuses to run it against the live queue,
# also in subshells and scripts. HL_REAL: the script itself (HEAVY_LOCK_BIN=<path> tests another copy, e.g. an old one for red runs).
# How the suites deal with time. A test that depends on it is right on a fast machine and red on a busy one, hence:
#   - wait for the event, not for a while (until_ok); a job that has to be there when a check looks runs until it is told to end ($TILL)
#   - no check needs two things to happen in a certain time of each other (e.g. a message that comes after three readings, and the end of a
#     wait of 3 s): one that has to see a state keeps that state until it has seen it
#   - upper limits are there for hangs only. SLOW stretches all of them:
#   within A B    is A <= B x SLOW?             until_ok S CMD...   poll until CMD succeeds, for at most S x SLOW seconds
#   "$TILL" NAME  a program that runs until `end NAME`
# Nearly all they do is wait, so independent cases run side by side: see side in helpers.sh.
case "${OSTYPE:-}" in msys*|cygwin*) echo "SKIP $(basename "$0"): heavy-lock has no queue on Windows (what it does there: heavy-windows.test.sh)"; finish; exit $? ;; esac
if ! command -v perl >/dev/null 2>&1; then echo "SKIP $(basename "$0"): needs perl"; finish; exit $?; fi
set -uo pipefail
LIVE="$HOME/.cache/heavy-lock"; export LIVE BASH_BIN HOME="$HOME_T"   # (a second guard: the default queue is in the temp HOME)
TMP="$T/hl"; mkdir -p "$TMP" || exit 2
HL_REAL="${HEAVY_LOCK_BIN:-$REPO/bin/heavy-lock}"; HL="$TMP/heavy-lock"; export HL_REAL HL TMP
unset HEAVY_LOCK_HELD HEAVY_LOCK_JOBS HEAVY_LOCK_ROOT HEAVY_LOCK_TIMEOUT HEAVY_LOCK_MEM_WAIT HEAVY_LOCK_KILL_WAIT HEAVY_LOCK_CPU_WAIT \
  HEAVY_LOCK_CPU_WARM HEAVY_LOCK_CPU_SETTLE HEAVY_LOCK_CPU_TOOLS CLAUDE_CODE_SESSION_ID BASH_ENV
# The suites count in units of 10 and 4, whatever this machine is (its real size: heavy-lock-machine.test.sh).
export HEAVY_LOCK_DIR="$TMP/locks" HEAVY_LOCK_BUDGET=10 HEAVY_LOCK_BG_BUDGET=4 HEAVY_LOCK_POLL=1 HEAVY_LOCK_MEM_MIN=0 HEAVY_LOCK_CORES=0
cat >"$HL" <<'G'
#!/bin/sh
case "${HEAVY_LOCK_DIR:-}" in ""|"$LIVE"|"$LIVE"/*) bad=1 ;; *) bad="" ;; esac
[ "${HEAVY_LOCK_DIR:-}" -ef "$LIVE" ] && bad=1
if [ -n "$bad" ]; then echo "test guard: HEAVY_LOCK_DIR is unset or the live queue" >&2; exit 99; fi
[ "${GUARD_ONLY:-}" ] || exec "$BASH_BIN" "$HL_REAL" "$@"
G
chmod +x "$HL"
guard() { GUARD_ONLY=1 "$HL" || { fail "test guard" "suite stopped"; finish; exit 99; }; }; guard

SLOW=$(slowness 4); [ $((JOBS / CPUS)) -lt 3 ] || SLOW=$((SLOW * JOBS / CPUS / 2)); export SLOW # (on few cores the cases also slow each other down)
[ "$SLOW" = 1 ] || echo "# time limits x $SLOW"
now() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time'; }
since() { perl -MTime::HiRes=time -e 'printf "%.1f", time - $ARGV[0]' "$1"; }
le() { perl -e 'exit($ARGV[0] <= $ARGV[1] ? 0 : 1)' "$1" "$2"; }
within() { perl -e 'exit($ARGV[0] <= $ARGV[1] * $ENV{SLOW} ? 0 : 1)' "$1" "$2"; }
until_ok() { local n=$(( $1 * 20 * SLOW )); shift; while [ "$n" -gt 0 ]; do "$@" >/dev/null 2>&1 && return 0; sleep 0.05; n=$((n-1)); done; return 1; }

check() { if [ "$2" = ok ]; then pass "$1"; else fail "$1" "$3"; fi; }   # name, "ok" or anything else, detail
held() { [ -f "$HEAVY_LOCK_DIR/$1.lock.info" ]; }                       # NAME is running
queue() { HEAVY_LOCK_CORES=0 "$HL" status --all; }                      # without a measurement of its own
look() { # status --all with a measurement; again if this machine was too slow for the 3 s that one may take
  local i o; for i in 1 2 3; do o="$("$HL" status --all 2>&1)"; case "$o" in *"cpu: could not be measured"*) ;; *) break ;; esac; done; printf '%s\n' "$o"
}
waiting() { queue | grep -q "^waiting: '$1' "; }                        # NAME is queued
bg_run() { "$HL" "$@" 2>>"$TMP/err" & LAST=$!; }                        # start in the background, pid in LAST

TILL="$TMP/till"; export TILL; cat >"$TILL" <<'P'
#!/usr/bin/perl
for (1 .. 2400 * $ENV{SLOW}) { exit 0 if -e "$ENV{TMP}/end.$ARGV[0]"; select undef, undef, undef, 0.05; } exit 3;
P
chmod +x "$TILL"; end() { : >"$TMP/end.$1"; }

# Signals go only to processes that are still ours: a pid whose process has ended may belong to someone else by now.
stop() { # PID...: end those that are running children of this shell
  local p r; r=" $(jobs -pr | tr '\n' ' ') "; for p in "$@"; do case "$r" in *" $p "*) kill "$p" 2>/dev/null ;; esac; done; for p in "$@"; do wait "$p" 2>/dev/null; done
}
stop_jobs() { stop $(jobs -pr); }
# bash 3.2 keeps the exit codes of all children, and `wait PID` finds the oldest one with this pid: once the pids of the machine have
# gone round (100,000 processes later), a job can get the code of some earlier `sleep`. `wait` without a pid forgets them all.
forget() { jobs -pr >"$TMP/running"; [ -s "$TMP/running" ] || wait; }   # only where no job is left whose code is still wanted
mine() { # FILE: print the pid in it if that is still the process that wrote it, i.e. started before the file was written
  [ -s "$1" ] && perl -MTime::Local -e 'open(my $f, "<", $ARGV[0]) or exit 1; my ($p) = <$f> =~ /^(\d+)$/ or exit 1; exit 1 if $p < 2; $ENV{LC_ALL} = "C";
    my ($m, $d, $h, $i, $s, $y) = `ps -o lstart= -p $p` =~ /^\w+ +(\w+) +(\d+) +(\d+):(\d+):(\d+) +(\d+)/ or exit 1;
    my $t = timelocal($s, $i, $h, $d, index("JanFebMarAprMayJunJulAugSepOctNovDec", $m) / 3, $y); exit 1 if $t > (stat $f)[9] + 1; print "$p\n"' "$1"
}
export -f mine
trap 'stop_jobs; rm -rf "$T"' EXIT

# What every case of `side` (helpers.sh) gets of its own: $TMP, and in it a queue and a fake machine. $ALONE_END: a command for its end
alone() { trap "stop_jobs; ${ALONE_END:-:}" EXIT; TMP="$1"; HEAVY_LOCK_DIR="$TMP/locks"; FAKE="$TMP/fake"; LOG="$TMP/log"; export FAKE; : >"$LOG"; : >"$TMP/err"; }

if [ "${1:-}" = machine ]; then
# The fake machine: $FAKE/busy = busy cores of 12; $FAKE/next = readings to give first, one per line;
# $FAKE/procs = "PID PARENT CORES NAME [JOB-MARK]"; $FAKE/len = seconds a reading takes;
# $FAKE/cores = cores it has; $FAKE/mem = % of memory available; $FAKE/ram = bytes of RAM.
export HEAVY_LOCK_CORES=12 HEAVY_LOCK_CPU_TOOLS="$TMP/tools" FAKE="$TMP/fake"
queue() { HEAVY_LOCK_CORES=0 HEAVY_LOCK_CPU_TOOLS="$TOOLS" "$HL" status --all; } # nor with tools that hang
measured() { grep -c start "$FAKE/calls"; }
export TOOLS="$TMP/tools"; mkdir -p "$TOOLS"
printf '#!/bin/sh\nfor n; do case $n in hw.logicalcpu) cat "$FAKE/cores" ;; hw.memsize) cat "$FAKE/ram" 2>/dev/null ;; kern.memorystatus_level) cat "$FAKE/mem" ;; kern.*) echo 1 ;; esac; done\n' >"$TMP/tools/sysctl"
cat >"$TMP/tools/iostat" <<'P'
#!/usr/bin/perl
use Time::HiRes qw(time sleep); my $f = $ENV{FAKE}; $| = 1;
sub get { open(my $h, "<", "$f/$_[0]") or return; my @l = <$h>; chomp @l; @l }
sub say_ { open(my $h, ">>", "$f/calls"); syswrite $h, sprintf("%.3f %s %d\n", time, $_[0], $$); }
say_("start"); my @n = get("next"); my ($b) = get("busy");
if (@n) { $b = shift @n; open(my $h, ">", "$f/next"); print $h map { "$_\n" } @n; }
print "      cpu    load average\n us sy id   1m   5m   15m\n  1  1 98  9.99 9.99 9.99\n";
sleep((get("len"))[0]); say_("end"); exit 1 if $b eq "fail"; my $id = 100 - int($b / 12 * 100 + 0.5);
printf " %d 0 %d  9.99 9.99 9.99\n", 100 - $id, $id;
P
cat >"$TMP/tools/ps" <<'P'
#!/usr/bin/perl
use Time::HiRes qw(time); my $f = $ENV{FAKE}; my $t = time - (stat "$f/base")[9] + 100; my $env = "@ARGV" =~ /-wwE/;
print "    1     0   1:00.00 /sbin/launchd\n" unless $env;
open(my $h, "<", "$f/procs"); while (<$h>) {
  my ($pid, $pp, $c, $name, $mark) = split; my $s = $c * $t;
  if ($env) { print "$pid /x/$name PATH=/bin HEAVY_LOCK_JOBS=:$mark TERM=x\n" if $mark; next; }
  printf "%5d %5d %3d:%05.2f /some dir/%s\n", $pid, $pp, int($s / 60), $s - 60 * int($s / 60), $name;
}
P
chmod +x "$TMP/tools/"*
fresh() { # BUSY-CORES: an empty queue on a machine this busy
  forget; rm -rf "$HEAVY_LOCK_DIR" "$FAKE"; mkdir -p "$FAKE"; echo "$1" >"$FAKE/busy"; echo 0.3 >"$FAKE/len"; echo 12 >"$FAKE/cores"; echo 50 >"$FAKE/mem"
  : >"$FAKE/next"; : >"$FAKE/procs"; : >"$FAKE/base"; : >"$FAKE/calls"; : >"$TMP/err"; LOG="$TMP/log"; : >"$LOG"
}
fresh 1; echo 0 >"$FAKE/len"; "$TMP/tools/ps" >/dev/null; "$TMP/tools/iostat" >/dev/null; "$TMP/tools/sysctl" hw.logicalcpu >/dev/null # (the first start of a new file is slow)
fi

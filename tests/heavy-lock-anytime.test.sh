#!/bin/bash
# heavy-lock: a signal at any moment of its life. It must never leave the wrapper hanging, its units held, CMD running or a temp
# directory behind, and a later signal must still work. `sleep` jobs only.
#   1. single windows, forced: a hook that runs before every command of the script sends the signal at a chosen one
#   2. the same before every command, one job each, also inside its $(...) and pipes
#   3. the same while the wrapper waits for an external command, for every one of them up to the start of CMD
#   4. signals to the group at random moments of the first half second
# Usage: heavy-lock-anytime.test.sh [stress N]   only 4, N jobs. KIT_TEST_STRESS=<n>: the parts that depend on chance (4, and CMD that ends at
#   the instant of a signal) n times over, and 2 with every kind of signal at every command. That is for changes to heavy-lock; a few minutes.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/heavy-lock-lib.sh"
export HEAVY_LOCK_TIMEOUT=$((60 * SLOW)); MANY="${KIT_TEST_STRESS:-1}"; ALL="${KIT_TEST_STRESS:-}"

# The hook. A place is "<subshell depth> <function>:<line>:<command>"; $HOOK_LOG: write down every place, those behind the first signal
# with "after"; $HOOK_AT and $HOOK_N: the place and which time, or $HOOK_IN: a pattern for "<function>:<line>:<command>", where
# $HOOK_SIG goes to the "group" or to the wrapper "alone" ($HOOK_TO). (In a trap bash does not tell the command, only the line.)
export HOOK="$TMP/hook"; cat >"$HOOK" <<'H'
_n=0
_hook() {
  [ "$0" = "$HL_REAL" ] || return 0
  local in="${FUNCNAME[1]:-}:${BASH_LINENO[0]}:$1"; in="${in%%$'\n'*}"
  [ -z "${HOOK_LOG:-}" ] || printf '%s\t%s\n' "${got_sig:+after}" "$BASH_SUBSHELL $in" >>"$HOOK_LOG"
  if [ "$BASH_SUBSHELL $in" = "${HOOK_AT:-}" ]; then _n=$((_n+1)); [ "$_n" = "$HOOK_N" ] || return 0
  else case "$in" in ${HOOK_IN:--}*) ;; *) return 0 ;; esac; fi
  [ ! -e "$HOOK_DIR/fired" ] || return 0
  echo "$in" >"$HOOK_DIR/fired"
  if [ "$HOOK_TO" = group ]; then kill "-$HOOK_SIG" "-$$"; else kill "-$HOOK_SIG" "$$"; fi
}
set -T; trap '_hook "$BASH_COMMAND"' DEBUG
H
# One job with its own queue and temp directory, as leader of a process group with default signal handling. Its parent is a perl, which tells its
# pid and then notes in $DIR/ended how it ended: only a parent can tell that a signal has ended it, bash gives 137 for that and for `exit 137`.
LAUNCH='my $d = shift; my $p = fork // die;
  if (!$p) { setpgrp(0, 0); $SIG{$_} = "DEFAULT" for qw(INT QUIT HUP TERM); open(my $f, ">", "$d/pid") or die; print $f "$$\n"; close $f; exec @ARGV or die }
  $SIG{TERM} = sub { kill "TERM", $p if $p }; waitpid $p, 0; $p = 0; open(my $f, ">", "$d/ended.new") or die; print $f "$?\n"; close $f; rename "$d/ended.new", "$d/ended"'
launch() { # DIR [VAR=VALUE ...] -- CMD...
  local d="$1" v; v=(); shift; while [ "$1" != -- ]; do v[${#v[@]}]="$1"; shift; done; shift; mkdir -p "$d/t"
  env HEAVY_LOCK_DIR="$d/q" TMPDIR="$d/t" HOOK_DIR="$d" ${v[@]+"${v[@]}"} perl -e "$LAUNCH" "$d" "$HL" run -w 10 -- "$@" 2>"$d/err" &
}
pid_in() { local n=$((1000 * SLOW)); until [ -s "$1/pid" ]; do [ "$n" -gt 0 ] || { LAST=none; return 1; }; sleep 0.01; n=$((n-1)); done; read -r LAST <"$1/pid"; } # DIR: sets LAST, the pid of the job there
job() { launch "$@"; pid_in "$1"; }
dead() { case "$(ps -o stat= -p "$1")" in ""|Z*) ;; *) return 1 ;; esac; } # PID (Z: as in a container whose process 1 does not care)
gone() { # SECONDS DIR: has the job there ended?
  local n=$(( $1 * 20 * SLOW )); while [ ! -e "$2/ended" ]; do [ "$n" -gt 0 ] || return 1; sleep 0.05; n=$((n-1)); done; return 0
}
helper() { # DIR: pid of the live helper of the job there: the name of its queue record, which it keeps locked
  perl -MFcntl=:flock -e 'for (glob "$ARGV[0]/q/.budget/*.*") { open(my $h, "<", $_) or next; print /\.(\d+)$/ if !flock($h, LOCK_SH | LOCK_NB) }' "$1"
}
let_go() { # PID DIR: end a job that hangs, without kill -9: give it the FIFO partner or the end of the helper it waits for
  local f h
  for f in "$2"/t/heavy-lock.*/ch; do [ ! -p "$f" ] || perl -MFcntl -e 'sysopen(my $h, $ARGV[0], O_RDWR | O_NONBLOCK); select undef, undef, undef, 0.3' "$f"; done
  h="$(helper "$2")"; [ -z "$h" ] || kill -USR1 "$h"
  gone 3 "$2" || { kill -TERM "$1"; gone 8 "$2"; }
}
# A CMD with a child, which ends only through a signal. Not a shell: that can itself drop an INT, with heavy-lock or without, for some
# milliseconds while it starts a child (dash: about 1 in 100 of those sent in the first 0.3 s of a job on a busy machine).
LONG='my $p = fork // die; if (!$p) { open(my $f, ">", "$ENV{HOOK_DIR}/kid"); print $f "$$\n"; close $f; exec "sleep", 60 * $ENV{SLOW} } waitpid $p, 0'
# bash itself can crash when a signal comes in the instant in which it forks or its `wait` begins. A script of a few lines, without heavy-lock,
# crashed 106 times in 100,000 signals with the bash 3.2 of macOS and 2 times in 72,000 with 5.3. No script can prevent that, and this suite
# sends hundreds of signals: one crash per run is only told. The units must come free and CMD must not run even so (a temp directory may be left).
# It has to be a crash, though, and not an exit code that looks like one: a signal has ended the wrapper, and one that nobody sends here. The bash
# of macOS mostly crashes with KILL, like after a `kill -9`. That one counts only if macOS has written a crash report about this pid. (It does not
# write one for each if there are many: then this suite can fail although only bash has crashed. Look for "by KILL" in what it prints.)
CRASHED="$TMP/bash-crashed"; REPORT_WAIT=30; BEGAN="$TMP/began"; : >"$BEGAN"
REPORTS="$(perl -e 'print +(getpwuid $<)[7]')/Library/Logs/DiagnosticReports" # (HOME is a temp directory)
reported() { find "$REPORTS" -name 'bash*.ips' -newer "$BEGAN" -exec grep -lE "\"pid\" ?: ?$1," {} + 2>/dev/null | grep -q .; }
bash_crashed() { # SIGNAL PID DIR
  case "$(kill -l "$1")" in SEGV|BUS|ILL|ABRT|TRAP|FPE|SYS) ;; KILL) [ -d "$REPORTS" ] && [ ! -d "$CRASHED" ] && until_ok "$REPORT_WAIT" reported "$2" || return 1 ;; *) return 1 ;; esac
  mkdir "$CRASHED" 2>/dev/null || return 1
  echo "# bash crashed, $(kill -l "$1") ($(cat "$3/fired" 2>/dev/null))" >&2; until_ok 5 no_helper "$3"; rm -rf "$3"/t/heavy-lock.*
}
result() { # PID DIR "CODES" [hangs]: prints what is wrong with this job, which has ended or hangs; nothing if all is well
  local rc out="" want="$3" pid="$1" d="$2" k="" sig=0
  if [ -n "${4:-}" ]; then out=" hangs"; let_go "$pid" "$d" || { echo "[hangs, cannot be ended: pid $pid $(cat "$d/fired" 2>/dev/null)]"; return; }; fi
  read -r rc <"$d/ended"; sig=$((rc & 127)); rc=$((rc >> 8)); [ "$sig" = 0 ] || rc=$((128 + sig))
  case " $want " in *" $rc "*) ;; *) [ "$sig" != 0 ] && bash_crashed "$sig" "$pid" "$d" || { out="$out, exit $rc"; [ "$sig" = 0 ] || out="$out by $(kill -l "$sig")"; } ;; esac
  # (first the files: if nothing is left, as it should be, that costs no process)
  set -- "$d"/q/.budget/*.*; [ ! -e "$1" ] || { k="$(helper "$d")"; [ -z "$k" ] || out="$out, units held by $k"; }
  set -- "$d"/t/*; [ ! -e "$1" ] || out="$out, left in TMPDIR: $(ls "$d/t")"
  k=""; [ ! -s "$d/kid" ] || read -r k <"$d/kid"
  if [ -n "$k" ] && kill -0 "$k" 2>/dev/null && k="$(mine "$d/kid")" && ! dead "$k"; then out="$out, CMD still runs"; kill "$k"; fi
  [ -z "$out" ] || echo "[${out#, }: $(cat "$d/fired" 2>/dev/null) $(tail -1 "$d/err" | cut -c1-200)]"
}
ends() { # SECONDS PID DIR "CODES": the same for a job that may take so long
  local h=""; gone "$1" "$3" || h=hangs; result "$2" "$3" "$4" $h
}
several() { # LINES: how many, and the first few
  [ -z "$1" ] || { echo "$(grep -c '^\[' <<<"$1") bad:"; head -6 <<<"$1"; }
}
kind() { # NAME: sets where the signal goes, which one, the exit codes allowed, CMD, and a signal to follow
  TO=group; SIG=TERM; CODES=143; CMD=(perl -e "$LONG"); THEN=""
  case "$1" in
    term) ;; int) SIG=INT; CODES=130 ;; alone) TO=alone ;;
    ignored) SIG=INT; CODES="130 143"; CMD=(perl -e "\$SIG{INT} = 'IGNORE'; $LONG"); THEN=TERM ;;      # CMD ignores INT; a later TERM must work
    short) CMD=(sh -c "exit 7"); CODES="7 143" ;; shortint) SIG=INT; CMD=(sh -c "exit 7"); CODES="7 130" ;;   # up to the last command
  esac
}
nothing() { :; }

# Runs jobs, $JOBS at once, and prints what is wrong. NEXT [ARG...] launches one of them and sets DIR, CODES, and
#   UP     what to do when CMD runs ($DIR/kid is there), a function that gets PID and DIR; PAUSE: so many rounds later (1 round: 0.03 s or more)
#   THEN   a signal to follow the one of the hook, when CMD runs and that one has had time to work
# It fails if there are no more. A place of the hook that is not reached although CMD has run for some time: TERM ends that job. $DONE DIR: at the end
# of a job. Every wait has a limit, but a job that hangs takes that long: hence no new jobs after some failures.
pool() { # NEXT [ARG...]
  local i n t more=1 live=0 wrong=0 bad dir codes up then_ pause late; dir=(); codes=(); up=(); then_=(); pause=(); late=()
  while :; do
    while [ -n "$more" ] && [ "$live" -lt "$JOBS" ]; do
      UP=nothing; THEN=""; PAUSE=0; [ "$wrong" -lt 6 ] && "$@" || { more=""; break; }
      i=0; while [ -n "${dir[i]:-}" ]; do i=$((i+1)); done; live=$((live+1))
      dir[i]="$DIR"; codes[i]="$CODES"; up[i]="$UP"; then_[i]="$THEN"; pause[i]=$PAUSE; late[i]=$((SECONDS + 14 * SLOW))
    done
    [ "$live" != 0 ] || return 0
    sleep 0.03
    for i in "${!dir[@]}"; do [ -n "${dir[i]}" ] || continue; t=$SECONDS
      if [ ! -e "${dir[i]}/ended" ]; then
        if [ -s "${dir[i]}/kid" ]; then pid_in "${dir[i]}"; pause[i]=$((pause[i] - 1))
          if [ "${pause[i]}" -ge 0 ]; then :
          elif [ -n "${up[i]}" ]; then "${up[i]}" "$LAST" "${dir[i]}"; up[i]=""; pause[i]=16
          elif [ -n "${then_[i]}" ] && [ -e "${dir[i]}/fired" ]; then kill "-${then_[i]}" "$LAST"; then_[i]=""
          elif [ ! -e "${dir[i]}/fired" ] && [ "${pause[i]}" = -80 ]; then kill -TERM "$LAST"; codes[i]="${codes[i]} 143"; fi
        fi
        [ "$SECONDS" -ge "${late[i]}" ] || continue; pid_in "${dir[i]}"; bad="$(result "$LAST" "${dir[i]}" "${codes[i]}" hangs)"
      else pid_in "${dir[i]}"; bad="$(result "$LAST" "${dir[i]}" "${codes[i]}")"; fi
      [ -z "$bad" ] || { echo "$bad"; wrong=$((wrong+1)); }
      "${DONE:-nothing}" "${dir[i]}"; rm -rf "${dir[i]}"; dir[i]=""; live=$((live-1))
      t=$((SECONDS - t)); [ "$t" -lt 2 ] || for n in "${!late[@]}"; do late[n]=$((late[n] + t)); done # (the others have waited for this one)
    done
  done
}

random_moment() { # N: TERM and INT to the group, N jobs, delays spread evenly over 0 to 0.5 s
  [ "$NR" -lt "$1" ] || return 1; NR=$((NR+1)); local s=TERM; [ $((NR % 2)) = 0 ] || s=INT; CODES=143; [ $s = TERM ] || CODES=130
  DIR="$TMP/s$NR"; launch "$DIR" -- perl -e "$LONG"
  perl -e 'my ($p, $s, $n, $f) = @ARGV; for (1 .. 2000) { last if -s $p; select(undef, undef, undef, 0.005); } open(my $h, "<", $p) or die; $p = <$h>; chomp $p;
    my $t = $n * 0.618034; $t = ($t - int $t) / 2; select(undef, undef, undef, $t);
    open($h, ">", $f); printf $h "%s after %.3f s", $s, $t; close $h; kill "-$s", $p' "$DIR/pid" "$s" "$NR" "$DIR/fired" &
}
stressed() { # N
  NR=0; bad="$(pool random_moment "$1")"
  check "TERM and INT to the group in the first 0.5 s, $1 jobs: all end with the right exit code, nothing is left" "$([ -z "$bad" ] && echo ok)" "$(several "$bad")"
}
if [ "${1:-}" = stress ]; then stressed "${2:?stress needs a number of jobs}"; finish; exit $?; fi

# --- 1. single windows
at() { # "KIND FUNCTION:COMMAND"...: a job of this kind, hit there
  local a; [ "$NR" -lt $# ] || return 1; NR=$((NR+1)); a="${!NR}"; kind "${a%% *}"; DIR="$TMP/w$NR"
  launch "$DIR" BASH_ENV="$HOOK" HOOK_IN="${a#* }" HOOK_SIG="$SIG" HOOK_TO="$TO" -- "${CMD[@]}"
}
was_hit() { [ -e "$1/fired" ] || echo "[a place was not reached]"; }
window() { # NAME PLACE...
  local name="$1" bad; shift; NR=0; bad="$(DONE="${DONE:-was_hit}"; pool at "$@")"; check "$name" "$([ -z "$bad" ] && echo ok)" "$bad"
}
early() { window "a signal before the helper has opened its channel: the wrapper ends" 'term cmd_run:*:helper_pid=$!' 'int cmd_run:*:helper_pid=$!' 'ignored cmd_run:*:helper_pid=$!'; }
starting() {
  not_started() { was_hit "$1"; [ ! -e "$1/kid" ] || echo "[CMD was started: $(cat "$1/fired")]"; }
  DONE=not_started window "a signal while CMD is being started, when it may still ignore INT: CMD does not run at all" \
    'int cmd_run:*:word=$!' 'int cmd_run:*:? ! -e "$sf.ready"*' 'term cmd_run:*:word=$!' 'alone cmd_run:*:word=$!' 'alone cmd_run:*:child=' 'int cmd_run:*::'
}
reading() { window "a signal while the exit code of CMD is read: it is not lost" 'short *:rc=$?' 'shortint *:rc=$?'; }
# CMD ends with a code of its own at the same instant as the signal arrives: bash loses that end in a `wait`
CODE7='$SIG{TERM} = sub { exit 7 }; open(my $f, ">", "$ENV{HOOK_DIR}/kid"); print $f "$$\n"; close $f; sleep 60 * $ENV{SLOW}'
to_group() { kill -TERM "-$1"; }
to_both() { perl -e 'my ($w, $f) = @ARGV; open(my $h, "<", $f); my $c = <$h>; chomp $c; kill "TERM", $c; select undef, undef, undef, rand(0.0006); kill "TERM", $w' "$1" "$2/kid"; }
code7() { # N HOW: N jobs whose CMD answers TERM with exit 7. TERM to the group, or to CMD and up to 0.6 ms later to the wrapper, at many moments of the first second
  [ "$NR" -lt "$1" ] || return 1; NR=$((NR+1)); DIR="$TMP/$2$NR"; CODES=7; UP="$2"; PAUSE=$((NR * 7 % 25)); launch "$DIR" -- perl -e "$CODE7"
}
instant() {
  NR=0; bad="$(pool code7 $((48 * MANY)) to_both)"; NR=0; bad2="$(pool code7 $((16 * MANY)) to_group)"
  check "CMD ends with 7 at the instant of a signal: $((48 * MANY)) jobs, and $((16 * MANY)) where TERM goes to the group, give 7" "$([ -z "$bad$bad2" ] && echo ok)" "$(several "$bad") / $(several "$bad2")"
}
# Now and then the wrapper makes sure with a perl that CMD is still there. Here CMD ends meanwhile: that perl is held up until it is gone.
# And bash can lose the end of a child: it is gone, but bash still counts it as running and a `wait` for it never returns. That cannot be forced, so
# with $HOOK_DIR/lost the perl says that CMD, which runs, is gone; for the wrapper that is the same.
HELD="$TMP/held"; mkdir "$HELD"; cat >"$HELD/perl" <<'P'
#!/usr/bin/perl
if (@ARGV == 3 && $ARGV[0] eq "-e" && $ARGV[1] =~ /^kill 0, / && open(my $f, "<", "$ENV{HOOK_DIR}/kid")) {
  my $p = <$f> // 0; chomp $p;
  if ($p eq $ARGV[2]) { open(my $h, ">", "$ENV{HOOK_DIR}/looks"); close $h; exit 3 if -e "$ENV{HOOK_DIR}/lost"; for (1 .. 1000 * $ENV{SLOW}) { last unless kill 0, $p; select undef, undef, undef, 0.01; } }
}
exec("/usr/bin/perl", @ARGV) or die;
P
chmod +x "$HELD/perl"
while_looking() {
  d="$TMP/quiet"; job "$d" PATH="$HELD:$PATH" -- perl -e "${CODE7%sleep*}"'for (1 .. 500 * $ENV{SLOW}) { last if -e "$ENV{HOOK_DIR}/looks"; select undef, undef, undef, 0.02; } exit 7'; ends 14 "$LAST" "$d" 7 >"$TMP/bad"; was_looked "$d"
  d="$TMP/signal"; job "$d" PATH="$HELD:$PATH" -- perl -e "$CODE7"; p=$LAST; until_ok 10 test -e "$d/looks"; to_both "$p" "$d"; ends 14 "$p" "$d" 7 >>"$TMP/bad"; was_looked "$d"
  bad="$(cat "$TMP/bad")"; check "CMD ends with 7 while the wrapper makes sure that it is there: 7, without a signal and with one" "$([ -z "$bad" ] && echo ok)" "$bad"
}
lost_by_bash() {
  local how bad="" b
  for how in 127 143; do
    d="$TMP/$how"; mkdir "$d"; : >"$d/lost"
    job "$d" PATH="$HELD:$PATH" HEAVY_LOCK_KILL_WAIT=1 -- perl -e '$SIG{TERM} = "IGNORE"; open(my $f, ">", "$ENV{HOOK_DIR}/kid"); print $f "$$\n"; close $f; exec $ENV{TILL}, "lost"'
    p=$LAST; [ $how = 127 ] || { until_ok 10 test -s "$d/kid"; kill -TERM "$p"; }
    b=""; gone 20 "$d" || b="[it waits for CMD]"; [ -e "$d/looks" ] || b="$b[it did not look]"
    end lost; until_ok 5 dead "$(cat "$d/kid")"; rm "$TMP/end.lost"; bad="$bad$b$(ends 5 "$p" "$d" $how)"
  done
  check "bash has lost the end of CMD: the wrapper does not wait for ever, 127, after a signal 143" "$([ -z "$bad" ] && echo ok)" "$bad"
}
was_looked() { [ -e "$1/looks" ] || echo "[the wrapper did not look]" >>"$TMP/bad"; }

# The helper stops working while CMD runs: a signal must still get through, and the units must come back
started() { until_ok 10 test -s "$1/kid"; sleep 0.2; }
helper_stopped() {
  d="$TMP/h"; job "$d" -- perl -e "$LONG"; p=$LAST; started "$d"; h="$(helper "$d")"
  [ -z "$h" ] || kill -STOP "$h"; sleep 0.3; kill -TERM "$p"; ends 16 "$p" "$d" 143 >"$TMP/bad"; bad="$(cat "$TMP/bad")"
  [ -z "$bad" ] || kill -CONT "$h" 2>/dev/null
  check "helper stopped (kill -STOP), then TERM: the wrapper ends, the units are free" "$([ -n "$h" ] && [ -z "$bad" ] && echo ok)" "helper $h $bad"
}
helper_killed() {
  d="$TMP/h2"; job "$d" -- perl -e "$LONG"; p=$LAST; started "$d"; kill -KILL "$(helper "$d")"; sleep 0.3; kill -TERM "$p"; ends 16 "$p" "$d" 143 >"$TMP/bad"
  d="$TMP/h3"; job "$d" -- sh -c 'echo $$ >"$HOOK_DIR/kid"; "$TILL" h3; exit 7'; p=$LAST; started "$d"; kill -KILL "$(helper "$d")"; sleep 1; end h3; ends 10 "$p" "$d" 7 >>"$TMP/bad"; bad="$(cat "$TMP/bad")"
  check "helper killed: a later TERM still works; without one CMD goes on and its exit code counts" "$([ -z "$bad" ] && echo ok)" "$bad"
}
channel_full() { # the wrapper stands still until the channel is full, then it is killed: the helper must see that
  d="$TMP/h5"; job "$d" -- sh -c 'echo $$ >"$HOOK_DIR/kid"; exec "$TILL" h5'; p=$LAST; started "$d"; h="$(helper "$d")"; kill -STOP "$p"
  perl -MFcntl -e 'sysopen(my $h, $ARGV[0], O_WRONLY | O_NONBLOCK) or die; for my $n (4096, 1) { 1 while syswrite($h, "x" x $n) }' "$d"/t/heavy-lock.*/ch
  sleep 1.2; kill -KILL "$p"; gone 5 "$d"; until_ok 5 no_helper "$d"; left="$(helper "$d")"; end h5
  check "wrapper stopped until its channel is full, then killed: the units are free" "$([ -n "$h" ] && [ -z "$left" ] && echo ok)" "helper $h still there: $left"
  [ -z "$left" ] || kill -USR2 "$left" # USR1 and TERM only set a flag, which a helper stuck in a write never reads
}
no_helper() { [ -z "$(helper "$1")" ]; }
looks_like_a_crash() { # what bash_crashed lets pass, and what not
  local HL="$TMP/sham" REPORTS="$TMP/reports" CRASHED="$TMP/crashed" REPORT_WAIT=1 code how want n=0 bad=""; mkdir "$REPORTS"; printf '#!/bin/sh\nshift 4; eval "$1"\n' >"$HL"; chmod +x "$HL"
  while IFS='|' read -r code how want; do
    n=$((n+1)); d="$TMP/$code"; job "$d" -- "$how"; case "$(ends 9 "$LAST" "$d" 143 2>&1)" in "[$want:"*) ;; *) bad="$bad[$how passes]" ;; esac
  done <<<$'137|exit 137|exit 137\n139|exit 139|exit 139\n9|kill -KILL $$; sleep 9|exit 137 by KILL'
  [ $n = 3 ] || bad="$bad[$n of 3]"
  # the wait status of a real one (without the crash itself: macOS would write a report every time)
  printf '{\n  "pid" : 4321,\n  "procName" : "bash"\n}\n' >"$REPORTS/bash-x.ips"
  for how in "11 1" "9 4321"; do
    d="$TMP/crash${how% *}"; CRASHED="$d.crashed"; mkdir -p "$d/t"; echo "${how% *}" >"$d/ended"; : >"$d/err"
    [ "$how" = "11 1" ] || case "$(result 432 "$d" 143 2>&1)" in "[exit 137 by KILL:"*) ;; *) bad="$bad[KILL without a report passes]" ;; esac
    [ -z "$(result "${how#* }" "$d" 143 2>/dev/null)" ] || bad="$bad[crash $how does not pass]"
    [ -n "$(result "${how#* }" "$d" 143 2>/dev/null)" ] || bad="$bad[a second crash $how passes]"
  done
  check "only a crash of bash is let pass, once: not exit 137 or 139, not a kill -9" "$([ -z "$bad" ] && echo ok)" "$bad"
}
lsof_hangs() {
  mkdir "$TMP/shim"; printf '#!/bin/sh\necho $$ >>"%s"\nexec sleep %s\n' "$TMP/lsof.pids" "$((60 * SLOW))" >"$TMP/shim/lsof"; chmod +x "$TMP/shim/lsof"
  d="$TMP/h4"; job "$d" PATH="$TMP/shim:$PATH" -- perl -e "$LONG"; p=$LAST; started "$d"; kill -TERM "$p"; ends 25 "$p" "$d" 143 >"$TMP/bad"; bad="$(cat "$TMP/bad")"
  left=""; for p in $(cat "$TMP/lsof.pids"); do ! kill -0 "$p" 2>/dev/null || { left="$left $p"; kill "$p"; }; done
  check "lsof hangs: the wrapper ends all the same" "$([ -s "$TMP/lsof.pids" ] && [ -z "$bad$left" ] && echo ok)" "$bad left:$left"
}
case "$OSTYPE" in darwin*) LSOF=lsof_hangs ;; *) LSOF=""; echo "SKIP lsof hangs: not used on Linux" ;; esac
side $LSOF helper_stopped helper_killed channel_full while_looking lost_by_bash looks_like_a_crash early starting reading
instant

# --- 2. before every command. CMD that runs until it is signalled: all places up to its start and those after a first signal, which
# it gets as soon as it runs. CMD that ends at once: all places to the end.
places() { # KIND: one line per place of an undisturbed run: "after" or nothing, which time, place. A command that is repeated in a loop only once (KIT_TEST_STRESS: twice)
  local d="$TMP/w" max=1; [ -z "$ALL" ] || max=2
  kind "$1"; rm -rf "$d"; job "$d" BASH_ENV="$HOOK" HOOK_LOG="$d/log" -- "${CMD[@]}"
  if [ "${CMD[2]}" != "exit 7" ]; then started "$d"; kill -TERM "$LAST"; fi
  gone 20 "$d" || { let_go "$LAST" "$d"; return; } # (no places: the case fails)
  # (in the cleanup, a trap, bash 5 does not tell the command: there every time counts)
  awk -F'\t' -v max="$max" '{ n = ++seen[$2]; if (n <= max || n <= 12 && $2 ~ /:exit "\$rc"$/ && $2 !~ / running:/) print $1 "\t" n "\t" $2 }' "$d/log"
}
place() { # KIND...: the next place, the kinds in turn
  local l first n; [ "$NR" -lt "${#PLACES[@]}" ] || return 1; l="${PLACES[NR]}"; first="${l%%$'\t'*}"; l="${l#*$'\t'}"; n=$((NR % $# + 1)); NR=$((NR+1)); kind "${!n}"
  DIR="$TMP/p$NR"; launch "$DIR" BASH_ENV="$HOOK" HOOK_AT="${l#*$'\t'}" HOOK_N="${l%%$'\t'*}" HOOK_SIG="$SIG" HOOK_TO="$TO" -- "${CMD[@]}"
  [ -z "$first" ] || { UP=term; CODES="$CODES 143"; }
}
term() { kill -TERM "$1"; }
count_hit() { [ ! -e "$1/fired" ] || echo x >>"$TMP/hit"; }
swept() { # NAME KIND...
  local name="$1" l bad hit; shift; PLACES=(); while IFS= read -r l; do PLACES+=("$l"); done <<<"$(places "$1")"; : >"$TMP/hit"
  NR=0; bad="$(DONE=count_hit; pool place "$@")"; hit="$(grep -c x "$TMP/hit")"
  check "$name ($hit of ${#PLACES[@]} places hit)" "$([ -z "$bad" ] && [ "${#PLACES[@]}" -ge 60 ] && [ $((hit * 10)) -ge $((${#PLACES[@]} * 9)) ] && echo ok)" "$(several "$bad")"
}
if [ -n "$ALL" ]; then
  for k in term int alone ignored; do swept "a signal ($k) before every command, CMD runs until then: it ends" $k; done
  for k in short shortint; do swept "a signal ($k) before every command, CMD ends by itself: it ends, nothing is left" $k; done
else
  swept "a signal before every command, CMD runs until then: it ends, a later signal works" ignored term int alone
  swept "a signal before every command, CMD ends by itself: it ends, nothing is left" short shortint
fi

# --- 3. while the wrapper waits for an external command. bash itself drops an INT then: before a trap is set whenever the command
# survives it, with a trap when a $(...) has closed its output, or, for some microseconds, when any plain command ends. That last
# instant cannot be hit at will, so the undisturbed run looks how each command is started: in the background bash gives it an ignored
# INT, and the wrapper is then in the `wait` builtin, which loses nothing. Stand-ins in PATH number the commands; number $EXT_AT
# survives the signal it sends: "before" it does its work, or "after" that, with its output closed.
# (In a stand-in only builtins and absolute paths: a plain name would be the stand-in again, without end.)
mkdir "$TMP/ext"; cat >"$TMP/ext/any" <<'X'
#!/bin/sh
EXT_DEPTH=$((${EXT_DEPTH:-0}+1)); export EXT_DEPTH; [ "$EXT_DEPTH" -le 4 ] || { echo "stand-in calls itself" >&2; exit 99; }
n="${0##*/}"; r=""; for p in /bin /usr/bin /usr/sbin /sbin; do [ -z "$r" ] && [ -x "$p/$n" ] && r="$p/$n"; done; [ -n "$r" ] || exit 127
case "$*" in *"$HL run -w"*|*state.ready*|*'"LOCKED\n"'*) exec "$r" "$@" ;; esac # the start of the job; its children in the background
[ -n "${EXT_AT:-}" ] || /usr/bin/perl -e 'exit(($SIG{INT} // "") ne "IGNORE")' || n="$n: not in the background"
echo "$n" >>"$HOOK_DIR/calls"; k=0; while read -r l; do k=$((k+1)); done <"$HOOK_DIR/calls"
[ "$k" = "${EXT_AT:-}" ] && [ ! -e "$HOOK_DIR/fired" ] || exec "$r" "$@"
trap '' INT TERM; echo "$HOOK_SIG $EXT_HOW $n (command $k)" >"$HOOK_DIR/fired"
if [ "$EXT_HOW" = after ]; then "$r" "$@"; rc=$?; exec >&-; /bin/sleep 0.15; kill "-$HOOK_SIG" 0; /bin/sleep 0.15; exit "$rc"; fi
/bin/sleep 0.15; kill "-$HOOK_SIG" 0; /bin/sleep 0.15; trap - INT TERM; exec "$r" "$@"
X
chmod +x "$TMP/ext/any"; for c in perl tty id mkdir mktemp mkfifo rm ps awk date cat mv sed head tr cut sleep; do ln -s any "$TMP/ext/$c"; done
ext_job() { # DIR [VAR=VALUE ...]: the size of the budget and the owner are to be asked for too
  local d="$1"; shift; mkdir -p "$d/q"; [ -z "$QUEUE" ] || ln -s "$QUEUE"/* "$d/q" # (its own queue, but the name is held)
  launch "$d" PATH="$TMP/ext:$PATH" HEAVY_LOCK_BUDGET= HEAVY_LOCK_BG_BUDGET= CLAUDE_CODE_SESSION_ID= "$@" -- \
    sh -c 'echo CMD >>"$HOOK_DIR/calls"; echo $$ >"$HOOK_DIR/kid"; exec /bin/sleep $((60 * SLOW))'
}
command_() { # "COMMAND:HOW:SIGNAL"...
  local n how s; [ "$NR" -lt $# ] || return 1; NR=$((NR+1)); IFS=: read -r n how s <<<"${!NR}"; CODES=130; [ "$s" = INT ] || CODES=143
  DIR="$TMP/x$NR"; ext_job "$DIR" EXT_AT="$n" EXT_HOW="$how" HOOK_SIG="$s"
}
during() { # LEAST [CALLS]: a signal during each command, at least so many; prints what is wrong. Not again for the commands it has in common with
  # an earlier run, up to the first difference (CALLS: their list). $TMP/calls: the list of this run, $TMP/all: how many jobs
  local d="$TMP/w" n k=0 how s l todo=""; rm -rf "$d"; ext_job "$d"; pid_in "$d"
  if [ -n "$QUEUE" ]; then until_ok 10 grep -q "waiting for" "$d/err"; n="$(grep -c . "$d/calls")"
  else started "$d"; n="$(sed -n '/^CMD$/=' "$d/calls")"; n=$((${n:-1} - 1)); fi
  kill -TERM "$LAST"; ends 12 "$LAST" "$d" 143; [ "$n" -ge "$1" ] || echo "[only $n commands]"
  head -n "$n" "$d/calls" >"$TMP/calls"; sed -n 's/.*: not in the background$/[&]/p' "$TMP/calls"
  if [ -n "${2:-}" ]; then while IFS= read -r l && [ "$l" = "$(sed -n "$((k+1))p" "$TMP/calls")" ]; do k=$((k+1)); done <"$2"; fi
  while [ "$k" -lt "$n" ]; do k=$((k+1)); for how in before after; do for s in INT TERM; do todo="$todo $k:$how:$s"; done; done; done
  set -- $todo; echo $# >"$TMP/all"; NR=0; DONE=was_hit; pool command_ "$@"
}
QUEUE=""; bad="$(during 10)"; mv "$TMP/calls" "$TMP/calls.free"
check "a signal during every external command up to the start of CMD ($(cat "$TMP/all") jobs): it is not lost, CMD does not run" "$([ -z "$bad" ] && echo ok)" "$(several "$bad")"
QUEUE="$TMP/hq"; mkdir "$QUEUE"; : >"$QUEUE/build.lock"; printf 'OWNER=me\nPID=1\nCMD=x\n' >"$QUEUE/build.lock.info"
perl -MFcntl=:flock -e 'open(my $h, ">>", $ARGV[0]) or die; flock($h, LOCK_EX) or die; open(my $p, ">", $ARGV[1]) or die; print $p "$$\n"; close $p; sleep 600 * $ENV{SLOW}' "$QUEUE/build.lock" "$TMP/holder" & holder=$!
until_ok 5 test -s "$TMP/holder"
bad="$(during 8 "$TMP/calls.free")"; stop "$holder"
check "the same for a job that waits for the name, from there on ($(cat "$TMP/all") jobs)" "$([ -z "$bad" ] && [ "$(cat "$TMP/all")" -ge 4 ] && echo ok)" "$(several "$bad")"
# bash 5.2 loses any signal that comes just before a $(...) in the main shell (it runs the trap while its parser looks for the ")").
# That instant cannot be forced from outside, so look at the text: none in cmd_run but the one in release, which ignores signals.
bad="$(awk '/^cmd_run\(\)/ { on = 1 } on && !/^ *#/ { gsub(/\$\(\(/, ""); sub(/[ ;]# .*/, ""); if (/\$\(/ && !/info_get "\$info" PID/) print "[" FNR ": " $0 "]" } on && /^}/ { exit }' "$HL_REAL")"
check "no \$(...) in cmd_run" "$([ -z "$bad" ] && grep -q '^cmd_run()' "$HL_REAL" && echo ok)" "$(several "$bad")"
# A `wait` for a child that still runs loses its end in bash 5.2 if a signal comes at that moment (rule 2 there), only now and then: so the same here
bad="$(awk '/^cmd_run\(\)/ { on = 1 } on && !/^ *#/ { sub(/[ ;)]#? *\(?`wait`.*/, ""); if (/(^|[;&|({] *|do |then )wait( |$)/ && !/wait "\$step_pid"; r=/ && !/wait "\$1" 2>\/dev\/null; rc=/) print "[" FNR ": " $0 "]" } on && /^}/ { exit }' "$HL_REAL")"
check "no \`wait\` in cmd_run but for a command before CMD and for a child that has ended" "$([ -z "$bad" ] && [ "$(grep -c 'wait "\$step_pid"; r=\|wait "\$1" 2>/dev/null; rc=' "$HL_REAL")" = 2 ] && echo ok)" "$(several "$bad")"

# --- 4. random moments
stressed $((60 * MANY))
finish

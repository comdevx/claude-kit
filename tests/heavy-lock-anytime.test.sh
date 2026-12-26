#!/bin/bash
# heavy-lock: a signal at any moment of its life. It must never leave the wrapper hanging, its units held, CMD running or a temp
# directory behind, and a later signal must still work. `sleep` jobs only.
#   1. single windows, forced: a hook that runs before every command of the script sends the signal at a chosen one
#   2. the same before every command, one job each, also inside its $(...) and pipes
#   3. the same while the wrapper waits for an external command, for every one of them up to the start of CMD
#   4. signals to the group at random moments of the first half second
# Usage: heavy-lock-anytime.test.sh [all | stress N]   all = 2 with every kind of signal at every command (some minutes); stress N =
#   only 4, N jobs. HEAVY_LOCK_TEST_JOBS=<n>: jobs at once (6)
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/heavy-lock-lib.sh"
export HEAVY_LOCK_TIMEOUT=$((60 * SLOW)); JOBS="${HEAVY_LOCK_TEST_JOBS:-6}"

# The hook. A place is "<commands so far in the main shell>.<subshell depth>.<commands so far in this subshell>".
# $HOOK_LOG: write down every place; $HOOK_AT: the place, or $HOOK_IN: the start of "<function>:<line>:<command>", where
# $HOOK_SIG goes to the "group" or to the wrapper "alone" ($HOOK_TO). (In a trap bash does not tell the command, only the line.)
cat >"$TMP/hook" <<'H'
_k=0; _j=0
_hook() {
  [ "$0" = "$HL_REAL" ] || return 0
  if [ "$BASH_SUBSHELL" = 0 ]; then _k=$((_k+1)); _j=0; else _j=$((_j+1)); fi
  local at="$_k.$BASH_SUBSHELL.$_j" in="${FUNCNAME[1]:-}:${BASH_LINENO[0]}:$1"
  [ -z "${HOOK_LOG:-}" ] || echo "$at ${in%%$'\n'*}" >>"$HOOK_LOG"
  [ ! -e "$HOOK_DIR/fired" ] || return 0
  if [ "$at" != "${HOOK_AT:-}" ]; then case "$in" in ${HOOK_IN:--}*) ;; *) return 0 ;; esac; fi
  echo "$at $in" >"$HOOK_DIR/fired"
  if [ "$HOOK_TO" = group ]; then kill "-$HOOK_SIG" "-$$"; else kill "-$HOOK_SIG" "$$"; fi
}
set -T; trap '_hook "$BASH_COMMAND"' DEBUG
H
# One job with its own queue and temp directory, as leader of a process group with default signal handling.
job() { # DIR [VAR=VALUE ...] -- CMD...: sets LAST
  local d="$1" v; v=(); shift; while [ "$1" != -- ]; do v[${#v[@]}]="$1"; shift; done; shift; mkdir -p "$d/t"
  env HEAVY_LOCK_DIR="$d/q" TMPDIR="$d/t" HOOK_DIR="$d" ${v[@]+"${v[@]}"} \
    perl -e 'setpgrp(0, 0); $SIG{$_} = "DEFAULT" for qw(INT QUIT HUP TERM); exec @ARGV or die' "$HL" run -w 10 -- "$@" 2>"$d/err" &
  LAST=$!
}
gone() { # SECONDS PID
  local n=$(( $1 * 20 * SLOW )); while kill -0 "$2" 2>/dev/null; do [ "$n" -gt 0 ] || return 1; sleep 0.05; n=$((n-1)); done; return 0
}
helper() { # DIR: pid of the live helper of the job there: the name of its queue record, which it keeps locked
  perl -MFcntl=:flock -e 'for (glob "$ARGV[0]/q/.budget/*.*") { open(my $h, "<", $_) or next; print /\.(\d+)$/ if !flock($h, LOCK_SH | LOCK_NB) }' "$1"
}
let_go() { # PID DIR: end a job that hangs, without kill -9: give it the FIFO partner or the end of the helper it waits for
  local f h
  for f in "$2"/t/heavy-lock.*/ch; do [ ! -p "$f" ] || perl -MFcntl -e 'sysopen(my $h, $ARGV[0], O_RDWR | O_NONBLOCK); select undef, undef, undef, 0.3' "$f"; done
  h="$(helper "$2")"; [ -z "$h" ] || kill -USR1 "$h"
  gone 3 "$1" || { kill -TERM "$1"; gone 8 "$1"; }
}
LONG='sh -c "echo \$\$ >\"\$HOOK_DIR/kid\"; exec sleep $((25 * SLOW))"; true'   # ends only through a signal
result() { # PID DIR SECONDS "CODES": prints what is wrong with this job, nothing if all is well (call it in the shell that started it)
  local rc out="" want="$4" u k
  if ! gone "$3" "$1"; then out=" hangs"; let_go "$1" "$2" || { echo "[hangs, cannot be ended: pid $1 $(cat "$2/fired" 2>/dev/null)]"; return; }; fi # (a `wait` for it would hang this suite)
  wait "$1" 2>/dev/null; rc=$?; case " $want " in *" $rc "*) ;; *) out="$out, exit $rc" ;; esac
  u="$(HEAVY_LOCK_DIR="$2/q" "$HL" status --all | sed -n 's/^budget: \([0-9]*\) of.*/\1/p')"; [ "$u" = 0 ] || out="$out, units held: $u"
  [ -z "$(ls "$2/t")" ] || out="$out, left in TMPDIR: $(ls "$2/t")"
  if k="$(mine "$2/kid")"; then case "$(ps -o stat= -p "$k")" in ""|Z*) ;; *) out="$out, CMD still runs"; kill "$k" ;; esac; fi # (Z: as in a container whose process 1 does not care)
  [ -z "$out" ] || echo "[${out#, }: $(cat "$2/fired" 2>/dev/null) $(tail -1 "$2/err" | cut -c1-200)]"
}
# Every wait here has a limit, but with a job that hangs it is up to 25 s; hence after some failures no new jobs, and no patience.
noted() { # like result, and counts for enough
  if enough; then set -- "$1" "$2" 1 "$4"; fi; result "$@" >"$TMP/one"; cat "$TMP/one"; cat "$TMP/one" >>"$TMP/bads"
}
enough() { [ "$(grep -c '^\[' "$TMP/bads")" -ge 6 ]; }
several() { # LINES: how many, and the first few
  [ -z "$1" ] || { echo "$(grep -c '^\[' <<<"$1") bad:"; head -6 <<<"$1"; }
}
kind() { # NAME: sets where the signal goes, which one, the exit codes allowed, CMD, and a signal to follow
  TO=group; SIG=TERM; CODES=143; CMD="$LONG"; THEN=""
  case "$1" in
    term) ;; int) SIG=INT; CODES=130 ;; alone) TO=alone ;;
    ignored) SIG=INT; CODES="130 143"; CMD="trap '' INT; $LONG"; THEN=TERM ;;      # CMD ignores INT; a later TERM must work
    short) CMD="exit 7"; CODES="7 143" ;; shortint) SIG=INT; CMD="exit 7"; CODES="7 130" ;;   # up to the last command
  esac
}

stress() { # N: TERM and INT to the group, N jobs, delays spread evenly over 0 to 0.5 s; prints what is wrong
  local n=0 i d s ps ds; : >"$TMP/bads"
  while [ "$n" -lt "$1" ] && ! enough; do forget
    ps=(); ds=()
    for ((i = 0; i < JOBS && n < $1; i++, n++)); do
      d="$TMP/s$n"; s=TERM; [ $((n % 2)) = 0 ] || s=INT; job "$d" -- sh -c "$LONG"; ps[i]=$LAST; ds[i]="$d"; echo "$s" >"$d/sig"
      perl -e 'my ($p, $s, $n, $f) = @ARGV; for (1 .. 200) { last if getpgrp($p) == $p; select(undef, undef, undef, 0.005); }
        my $t = $n * 0.618034; $t = ($t - int $t) / 2; select(undef, undef, undef, $t);
        open(my $h, ">", $f); printf $h "%s after %.3f s", $s, $t; close $h; kill "-$s", $p' "$LAST" "$s" "$n" "$d/fired" &
    done
    for i in "${!ps[@]}"; do s=143; [ "$(cat "${ds[i]}/sig")" = TERM ] || s=130; noted "${ps[i]}" "${ds[i]}" 14 "$s"; rm -rf "${ds[i]}"; done
  done
}
stressed() { # N
  local bad; bad="$(stress "$1")"
  check "TERM and INT to the group in the first 0.5 s, $1 jobs: all end with the right exit code, nothing is left" "$([ -z "$bad" ] && echo ok)" "$(several "$bad")"
}
if [ "${1:-}" = stress ]; then stressed "${2:?stress needs a number of jobs}"; finish; exit $?; fi

# --- 1. single windows
at() { # KIND FUNCTION:COMMAND [SECONDS]: a job of this kind, hit there; prints what is wrong
  local d="$TMP/w"; kind "$1"; rm -rf "$d"; job "$d" BASH_ENV="$TMP/hook" HOOK_IN="$2" HOOK_SIG="$SIG" HOOK_TO="$TO" -- sh -c "$CMD"
  [ -z "$THEN" ] || { nap 1.5; ! kill -0 "$LAST" 2>/dev/null || kill "-$THEN" "$LAST"; }
  result "$LAST" "$d" "${3:-10}" "$CODES"; [ -e "$d/fired" ] || echo "[no command $2]"
}
bad="$(at term 'cmd_run:*:helper_pid=$!'; at int 'cmd_run:*:helper_pid=$!'; at ignored 'cmd_run:*:helper_pid=$!')"
check "a signal before the helper has opened its channel: the wrapper ends" "$([ -z "$bad" ] && echo ok)" "$bad"

bad="$(at int 'cmd_run:*:word=$!'; at int 'cmd_run:*:? ! -e "$sf.ready"*'; at term 'cmd_run:*:word=$!'; at alone 'cmd_run:*:word=$!'; at alone 'cmd_run:*:child='; at int 'cmd_run:*::')"
check "a signal while CMD is being started, when it may still ignore INT: CMD does not run on" "$([ -z "$bad" ] && echo ok)" "$bad"
bad="$(at short '*:rc=$?'; at shortint '*:rc=$?')"
check "a signal while the exit code of CMD is read: it is not lost" "$([ -z "$bad" ] && echo ok)" "$bad"
# CMD ends with a code of its own at the same instant as the signal arrives: bash loses that end in a `wait`
codes() { # group|instant: 8 jobs at once whose CMD answers TERM with exit 7. TERM to the group, or to CMD and up to
  # 0.6 ms later to the wrapper. Prints what is wrong
  local i d ps; ps=(); forget; ! enough || return
  for i in 0 1 2 3 4 5 6 7; do job "$TMP/c$i" -- perl -e '$SIG{TERM} = sub { exit 7 }; open(my $f, ">", "$ENV{HOOK_DIR}/up"); print $f "$$\n"; close $f; sleep 25 * $ENV{SLOW}'; ps[i]=$LAST; done
  d=$((SECONDS + 20 * SLOW)); for i in 0 1 2 3 4 5 6 7; do while [ ! -s "$TMP/c$i/up" ] && [ "$SECONDS" -lt "$d" ]; do sleep 0.05; done; done; sleep 0.3
  for i in 0 1 2 3 4 5 6 7; do
    if [ "$1" = group ]; then kill -TERM "-${ps[i]}"
    else perl -e 'my ($w, $c) = @ARGV; kill "TERM", $c if $c; select undef, undef, undef, rand(0.0006); kill "TERM", $w' "${ps[i]}" "$(mine "$TMP/c$i/up")"; fi
  done
  for i in 0 1 2 3 4 5 6 7; do noted "${ps[i]}" "$TMP/c$i" 14 7; rm -rf "$TMP/c$i"; done
}
: >"$TMP/bads"; bad="$(for i in 1 2 3 4 5 6; do codes instant; done)"; bad2="$(for i in 1 2; do codes group; done)"
check "CMD ends with 7 at the instant of a signal: 48 jobs, and 16 where TERM goes to the group, give 7" "$([ -z "$bad$bad2" ] && echo ok)" "$(several "$bad") / $(several "$bad2")"

# The helper stops working while CMD runs: a signal must still get through, and the units must come back
started() { local n=$((200 * SLOW)); while [ ! -s "$1/kid" ] && [ "$n" -gt 0 ]; do sleep 0.05; n=$((n-1)); done; sleep 0.2; }
d="$TMP/h1"; job "$d" -- sh -c "$LONG"; p=$LAST; started "$d"; h="$(helper "$d")"
[ -z "$h" ] || kill -STOP "$h"; sleep 0.3; kill -TERM "$p"; result "$p" "$d" 16 143 >"$TMP/bad"; bad="$(cat "$TMP/bad")"
[ -z "$bad" ] || kill -CONT "$h" 2>/dev/null
check "helper stopped (kill -STOP), then TERM: the wrapper ends, the units are free" "$([ -n "$h" ] && [ -z "$bad" ] && echo ok)" "helper $h $bad"
d="$TMP/h2"; job "$d" -- sh -c "$LONG"; p=$LAST; started "$d"; kill -KILL "$(helper "$d")"; sleep 0.3; kill -TERM "$p"; result "$p" "$d" 16 143 >"$TMP/bad"
d="$TMP/h3"; job "$d" -- sh -c 'echo $$ >"$HOOK_DIR/kid"; sleep $((2 * SLOW)); exit 7'; p=$LAST; started "$d"; kill -KILL "$(helper "$d")"; result "$p" "$d" 10 7 >>"$TMP/bad"; bad="$(cat "$TMP/bad")"
check "helper killed: a later TERM still works; without one CMD goes on and its exit code counts" "$([ -z "$bad" ] && echo ok)" "$bad"
# The wrapper stands still until the channel is full, then it is killed: the helper must see that
d="$TMP/h5"; job "$d" -- sh -c 'echo $$ >"$HOOK_DIR/kid"; exec sleep $((6 * SLOW))'; p=$LAST; started "$d"; h="$(helper "$d")"; kill -STOP "$p"
perl -MFcntl -e 'sysopen(my $h, $ARGV[0], O_WRONLY | O_NONBLOCK) or die; for my $n (4096, 1) { 1 while syswrite($h, "x" x $n) }' "$d"/t/heavy-lock.*/ch
sleep 1.2; kill -KILL "$p"; wait "$p" 2>/dev/null; nap 1.5; left="$(helper "$d")"
check "wrapper stopped until its channel is full, then killed: the units are free" "$([ -n "$h" ] && [ -z "$left" ] && echo ok)" "helper $h still there: $left"
[ -z "$left" ] || kill -USR2 "$left" # USR1 and TERM only set a flag, which a helper stuck in a write never reads
case "$OSTYPE" in darwin*)
  mkdir "$TMP/shim"; printf '#!/bin/sh\necho $$ >>"%s"\nexec sleep 60\n' "$TMP/lsof.pids" >"$TMP/shim/lsof"; chmod +x "$TMP/shim/lsof"
  d="$TMP/h4"; job "$d" PATH="$TMP/shim:$PATH" -- sh -c "$LONG"; p=$LAST; started "$d"; kill -TERM "$p"; result "$p" "$d" 25 143 >"$TMP/bad"; bad="$(cat "$TMP/bad")"
  left=""; for p in $(cat "$TMP/lsof.pids"); do ! kill -0 "$p" 2>/dev/null || { left="$left $p"; kill "$p"; }; done
  check "lsof hangs: the wrapper ends all the same" "$([ -s "$TMP/lsof.pids" ] && [ -z "$bad$left" ] && echo ok)" "$bad left:$left" ;;
*) echo "SKIP lsof hangs: not used on Linux" ;; esac

# --- 2. before every command. CMD that runs until it is signalled: all places up to its start and a few after it;
# CMD that ends at once: all places to the end. (Places that come only after a signal, as in settle, get a second one:
# a job that has not been hit after 3 s gets a TERM.)
places() { # KIND: one line per place of an undisturbed run; a command that is repeated in a loop only once ("all": twice)
  local d="$TMP/w" max=1; [ -z "$ALL" ] || max=2
  kind "$1"; rm -rf "$d"; job "$d" BASH_ENV="$TMP/hook" HOOK_LOG="$d/log" -- sh -c "$CMD"
  if [ "$CMD" != "exit 7" ]; then started "$d"; kill -TERM "$LAST"; fi
  gone 20 "$LAST" || { let_go "$LAST" "$d"; return; } # (no places: the case fails)
  wait "$LAST" 2>/dev/null
  # (in the cleanup, a trap, bash does not tell the command: there every place counts)
  awk -v max="$max" '{ split($1, at, "."); k = at[2] " " substr($0, index($0, " ") + 1) } /:exit "\$rc"$/ && !/ running:/ || seen[k]++ < max { print $1 }' "$d/log" | sort -t. -n -k1,1 -k2,2 -k3,3 | uniq
}
sweep() { # KIND...: every place once, the kinds in turn; prints what is wrong. $TMP/hit counts the jobs that were hit
  local kinds nk n=0 i j k p list ps ds cs; kinds=("$@"); nk=$#; : >"$TMP/hit"; : >"$TMP/bads"
  list="$(places "$1")"; [ -n "$list" ] || echo "[no places]"; set -- $list
  while [ $# -gt 0 ] && ! enough; do forget
    ps=(); ds=(); cs=(); i=0
    while [ $# -gt 0 ] && [ "$i" -lt "$JOBS" ]; do
      k="${kinds[n % nk]}"; kind "$k"; ds[i]="$TMP/p$n"; cs[i]="$CODES"
      job "${ds[i]}" BASH_ENV="$TMP/hook" HOOK_AT="$1" HOOK_SIG="$SIG" HOOK_TO="$TO" -- sh -c "$CMD"; ps[i]=$LAST; echo "$THEN" >"${ds[i]}/then"
      shift; i=$((i+1)); n=$((n+1))
    done
    k=$((60 * SLOW)); for j in "${!ps[@]}"; do while [ ! -e "${ds[j]}/fired" ] && [ "$k" -gt 0 ] && kill -0 "${ps[j]}" 2>/dev/null; do sleep 0.05; k=$((k-1)); done; done
    [ -z "$(cat "$TMP"/p*/then)" ] || nap 0.6
    for j in "${!ps[@]}"; do # a second signal: the one to follow, or for a job that did not get to its place
      p="$(cat "${ds[j]}/then")"; [ -e "${ds[j]}/fired" ] && echo x >>"$TMP/hit" || { p=TERM; cs[j]="${cs[j]} 143"; }
      [ -z "$p" ] || ! kill -0 "${ps[j]}" 2>/dev/null || kill "-$p" "${ps[j]}"
    done
    for j in "${!ps[@]}"; do noted "${ps[j]}" "${ds[j]}" 12 "${cs[j]}"; rm -rf "${ds[j]}"; done
  done
  echo "$n" >"$TMP/all"
}
swept() { # NAME KIND...
  local name="$1" bad; shift; bad="$(sweep "$@")"; local all hit; all="$(cat "$TMP/all")"; hit="$(grep -c x "$TMP/hit")"
  check "$name ($hit of $all places hit)" "$([ -z "$bad" ] && [ "$all" -ge 60 ] && [ $((hit * 10)) -ge $((all * 8)) ] && echo ok)" "$(several "$bad")"
}
ALL="${1:-}"; if [ "$ALL" = all ]; then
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
  job "$d" PATH="$TMP/ext:$PATH" HEAVY_LOCK_BUDGET= HEAVY_LOCK_BG_BUDGET= CLAUDE_CODE_SESSION_ID= "$@" -- \
    sh -c 'echo CMD >>"$HOOK_DIR/calls"; echo $$ >"$HOOK_DIR/kid"; exec /bin/sleep $((25 * SLOW))'
}
during() { # LEAST: a signal during each command, at least so many; prints what is wrong. $TMP/all: how many jobs
  local d="$TMP/w" n k=0 i how s ps ds cs todo; rm -rf "$d"; ext_job "$d"; : >"$TMP/bads"
  if [ -n "$QUEUE" ]; then i=$((100 * SLOW)); while ! grep -q "waiting for" "$d/err" && [ "$i" -gt 0 ]; do sleep 0.05; i=$((i-1)); done; n="$(grep -c . "$d/calls")"
  else started "$d"; n="$(sed -n '/^CMD$/=' "$d/calls")"; n=$((${n:-1} - 1)); fi
  kill -TERM "$LAST"; result "$LAST" "$d" 12 143; [ "$n" -ge "$1" ] || echo "[only $n commands]"
  head -n "$n" "$d/calls" | sed -n 's/.*: not in the background$/[&]/p'
  todo=""; while [ "$k" -lt "$n" ]; do k=$((k+1)); for how in before after; do for s in INT TERM; do todo="$todo $k:$how:$s"; done; done; done
  set -- $todo; echo $# >"$TMP/all"; k=0
  while [ $# -gt 0 ] && ! enough; do forget
    ps=(); ds=(); cs=(); i=0
    while [ $# -gt 0 ] && [ "$i" -lt "$JOBS" ]; do
      IFS=: read -r n how s <<<"$1"; ds[i]="$TMP/x$k"; cs[i]=130; [ "$s" = INT ] || cs[i]=143
      ext_job "${ds[i]}" EXT_AT="$n" EXT_HOW="$how" HOOK_SIG="$s"; ps[i]=$LAST; shift; i=$((i+1)); k=$((k+1))
    done
    for i in "${!ps[@]}"; do
      noted "${ps[i]}" "${ds[i]}" 12 "${cs[i]}"; [ -e "${ds[i]}/fired" ] || echo "[command not reached]" | tee -a "$TMP/bads"; rm -rf "${ds[i]}"
    done
  done
}
QUEUE=""; bad="$(during 10)"
check "a signal during every external command up to the start of CMD ($(cat "$TMP/all") jobs): it is not lost, CMD does not run" "$([ -z "$bad" ] && echo ok)" "$(several "$bad")"
QUEUE="$TMP/hq"; mkdir "$QUEUE"; : >"$QUEUE/build.lock"; printf 'OWNER=me\nPID=1\nCMD=x\n' >"$QUEUE/build.lock.info"
(
  perl -MFcntl=:flock -e 'open(my $h, ">>", $ARGV[0]) or die; flock($h, LOCK_EX) or die; open(my $p, ">", $ARGV[1]) or die; print $p "$$\n"; close $p; sleep 600' "$QUEUE/build.lock" "$TMP/holder" & # (no job of this shell: see forget)
)
until_ok 5 test -s "$TMP/holder"
bad="$(during 8)"; p="$(mine "$TMP/holder")" && kill "$p"
check "the same for a job that waits for the name ($(cat "$TMP/all") jobs)" "$([ -z "$bad" ] && echo ok)" "$(several "$bad")"
# bash 5.2 loses any signal that comes just before a $(...) in the main shell (it runs the trap while its parser looks for the ")").
# That instant cannot be forced from outside, so look at the text: none in cmd_run but the one in release, which ignores signals.
bad="$(awk '/^cmd_run\(\)/ { on = 1 } on && !/^ *#/ { gsub(/\$\(\(/, ""); sub(/[ ;]# .*/, ""); if (/\$\(/ && !/info_get "\$info" PID/) print "[" FNR ": " $0 "]" } on && /^}/ { exit }' "$HL_REAL")"
check "no \$(...) in cmd_run" "$([ -z "$bad" ] && grep -q '^cmd_run()' "$HL_REAL" && echo ok)" "$(several "$bad")"

# --- 4. random moments
stressed 60
finish

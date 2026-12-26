#!/bin/bash
# heavy-lock: one holder at a time per name, exit codes, nesting, status, lost wakeup lines. The machine budget: heavy-lock-budget.test.sh.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
. "$(dirname "${BASH_SOURCE[0]}")/heavy-lock-lib.sh"

wait_for() { until_ok "$3" grep -q "$2" "$1"; }   # file pattern timeout-seconds
wait_held() { until_ok 5 held "$1"; }
# job script: logs start/end timestamps then sleeps
cat >"$TMP/job.sh" <<'JOB'
#!/usr/bin/env bash
echo "$1 start $(perl -MTime::HiRes=time -e 'printf "%.3f", time')" >>"$2"
sleep "$3"
echo "$1 end $(perl -MTime::HiRes=time -e 'printf "%.3f", time')" >>"$2"
JOB
chmod +x "$TMP/job.sh"
overlap() { # logfile a b -> prints "disjoint" or "overlap"
  local as ae bs be
  as=$(awk '$1=="'"$2"'"&&$2=="start"{print $3}' "$1"); ae=$(awk '$1=="'"$2"'"&&$2=="end"{print $3}' "$1")
  bs=$(awk '$1=="'"$3"'"&&$2=="start"{print $3}' "$1"); be=$(awk '$1=="'"$3"'"&&$2=="end"{print $3}' "$1")
  [ -n "$as$ae$bs$be" ] && [ -n "$as" ] && [ -n "$ae" ] && [ -n "$bs" ] && [ -n "$be" ] || { echo "missing"; return; }
  if perl -e 'exit(($ARGV[1] <= $ARGV[2] || $ARGV[3] <= $ARGV[0]) ? 0 : 1)' "$as" "$ae" "$bs" "$be"; then echo disjoint; else echo overlap; fi
}

# 1. serialization
L="$TMP/ser.log"; : >"$L"
"$HL" run -- "$TMP/job.sh" A "$L" "$(x 1.5)" & pa=$!
wait_held build
"$HL" run -- "$TMP/job.sh" B "$L" "$(x 1.5)" 2>"$TMP/ser.err" & pb=$!
wait $pa; wait $pb
check "serialization: disjoint intervals" "$([ "$(overlap "$L" A B)" = disjoint ] && echo ok)" "$(cat "$L")"

# 2. waiter prints holder line
check "waiter prints holder line" "$(grep -q "^\[heavy-lock\] waiting for 'build' held by .* (pid [0-9]*, since 20.*Z, dir .*, cmd .*job.sh A" "$TMP/ser.err" && echo ok)" "$(cat "$TMP/ser.err")"
check "waiter prints it once" "$([ "$(grep -c 'waiting for' "$TMP/ser.err")" = 1 ] && echo ok)" "$(cat "$TMP/ser.err")"

# 3. kill -9 of the holder lets the waiter in within ~3 s
rm -rf "$HEAVY_LOCK_DIR"
"$HL" run -- bash -c 'echo $$ >"$0"; exec sleep 60' "$TMP/k9.pid" & hp=$!
wait_held build
"$HL" run -- bash -c 'echo got' >"$TMP/k9.out" 2>/dev/null & wp=$!
nap 1
kill -9 "$hp"; t0=$(now)
wait_for "$TMP/k9.out" got 6; t1=$(now)
p="$(mine "$TMP/k9.pid")" && kill "$p"   # orphaned `sleep 60` of the wrapper we started
wait "$wp" 2>/dev/null
dt=$(perl -e 'printf "%.1f", $ARGV[1]-$ARGV[0]' "$t0" "$t1")
check "kill -9 of holder: waiter acquires in <=3s (${dt}s)" "$(within "$dt" 3 && grep -q got "$TMP/k9.out" && echo ok)" "dt=$dt"

# 4. timeout -> 75 + message naming the holder
rm -rf "$HEAVY_LOCK_DIR"
"$HL" run --owner holder-x -- sleep "$(x 20)" & hp=$!
wait_held build
HEAVY_LOCK_TIMEOUT=2 "$HL" run -- echo never >"$TMP/to.out" 2>"$TMP/to.err"; rc=$?
check "timeout exit code 75" "$([ $rc = 75 ] && echo ok)" "rc=$rc"
check "timeout message names holder" "$(grep -q "timed out after 2s waiting for 'build' held by holder-x" "$TMP/to.err" && [ ! -s "$TMP/to.out" ] && echo ok)" "$(cat "$TMP/to.err")"
kill "$hp"; wait "$hp" 2>/dev/null

# 5. different names run in parallel
L="$TMP/par.log"; : >"$L"
"$HL" run -n one -- "$TMP/job.sh" A "$L" "$(x 1.5)" & p1=$!
"$HL" run -n two -- "$TMP/job.sh" B "$L" "$(x 1.5)" & p2=$!
wait $p1; wait $p2
check "different names run in parallel" "$([ "$(overlap "$L" A B)" = overlap ] && echo ok)" "$(cat "$L")"

# 6. nested HEAVY_LOCK_HELD does not deadlock
out="$(HEAVY_LOCK_TIMEOUT=$((5 * SLOW)) "$HL" run -- bash -c "echo held=\$HEAVY_LOCK_HELD; '$HL' run -- echo inner-ran" 2>&1)"; rc=$?
check "nested run does not deadlock" "$([ $rc = 0 ] && grep -q inner-ran <<<"$out" && grep -q 'held=build' <<<"$out" && echo ok)" "rc=$rc out=$out"
out="$("$HL" run -n a -- "$HL" run -n b -- bash -c 'echo held=$HEAVY_LOCK_HELD' 2>&1)"
check "HEAVY_LOCK_HELD lists nested names" "$(grep -q 'held=a b' <<<"$out" && echo ok)" "$out"

# 7. exit code passes through
"$HL" run -- bash -c 'exit 42'; rc=$?
check "exit code passes through (42)" "$([ $rc = 42 ] && echo ok)" "rc=$rc"

# 8. SIGTERM to the wrapper stops CMD and releases the lock
rm -rf "$HEAVY_LOCK_DIR"
"$HL" run -- bash -c 'echo $$ >"'"$TMP"'/cmd.pid"; exec sleep 60' & hp=$!
wait_held build; wait_for "$TMP/cmd.pid" . 3; cp_=$(cat "$TMP/cmd.pid")
kill -TERM "$hp"; wait "$hp" 2>/dev/null; rc=$?
sleep 0.3
alive=no; kill -0 "$cp_" 2>/dev/null && alive=yes
st="$("$HL" status)"; src=$?
check "SIGTERM: wrapper exits 143, CMD gone, lock free (rc=$rc alive=$alive)" "$([ $rc = 143 ] && [ $alive = no ] && [ $src = 0 ] && [ "$st" = free ] && [ ! -f "$HEAVY_LOCK_DIR/build.lock.info" ] && echo ok)" "st=$st"
[ $alive = yes ] && p="$(mine "$TMP/cmd.pid")" && kill "$p"

# 9. CMD has no fd open on the lock file
if command -v lsof >/dev/null 2>&1; then
rm -rf "$HEAVY_LOCK_DIR"
"$HL" run -- bash -c 'echo $$ >"'"$TMP"'/cmd2.pid"; exec sleep 30' & hp=$!
wait_held build; wait_for "$TMP/cmd2.pid" . 3; cp_=$(cat "$TMP/cmd2.pid")
CMDFD="$(lsof -p "$cp_" 2>/dev/null | grep -c 'build.lock')"
HOLDERS="$(lsof "$HEAVY_LOCK_DIR/build.lock" 2>/dev/null | awk 'NR>1{print $2}' | sort -u | tr '\n' ' ')"
check "CMD (pid $cp_) has no fd on the lock file; lock is held by another process ($HOLDERS)" "$([ "$CMDFD" = 0 ] && [ -n "$HOLDERS" ] && echo ok)" "cmdfd=$CMDFD"
kill "$hp"; wait "$hp" 2>/dev/null
else echo "SKIP CMD has no fd on the lock file: needs lsof"; fi

# 10. status
rm -rf "$HEAVY_LOCK_DIR"
st="$("$HL" status)"; check "status free (exit 0)" "$([ "$st" = free ] && echo ok)" "$st"
"$HL" run --owner o1 -- sleep "$(x 5)" & hp=$!; wait_held build
st="$("$HL" status)"; src=$?
check "status held (exit 1, names holder)" "$([ $src = 1 ] && grep -q 'held by o1' <<<"$st" && echo ok)" "src=$src $st"
kill "$hp"; wait "$hp" 2>/dev/null

# 11. interop: raw perl flock holder (as in a shell script, on fd 9) blocks heavy-lock run
rm -rf "$HEAVY_LOCK_DIR"; mkdir -p "$HEAVY_LOCK_DIR"
( exec 9>"$HEAVY_LOCK_DIR/build.lock"; perl -e '$|=1; use Fcntl qw(:flock); open(my $f, ">&=", 9) or die; flock($f, LOCK_EX|LOCK_NB) or die "busy"; print "held\n"; sleep 4 * $ENV{SLOW};' ) >"$TMP/raw.out" & rp=$!
wait_for "$TMP/raw.out" held 3
printf 'OWNER=other-tool\nPID=%s\nSINCE=2026-01-01T00:00:00Z\nWS_DIR=/x/other\nCMD=cargo build\n' "$rp" >"$HEAVY_LOCK_DIR/build.lock.info"
t0=$(now); "$HL" run -- echo after-raw >"$TMP/raw2.out" 2>"$TMP/raw2.err"; t1=$(now)
waited=$(perl -e 'printf "%.1f", $ARGV[1]-$ARGV[0]' "$t0" "$t1")
check "raw perl flock holder blocks heavy-lock (waited ${waited}s) and holder line printed" "$(perl -e 'exit($ARGV[0] >= 2.0 ? 0 : 1)' "$waited" && grep -q 'held by other-tool (pid .*dir /x/other, cmd cargo build' "$TMP/raw2.err" && grep -q after-raw "$TMP/raw2.out" && echo ok)" "$(cat "$TMP/raw2.err")"
wait "$rp" 2>/dev/null

# 12-14: lost helper lines. A `read -t` that times out in the middle of a line discards
# the bytes it already consumed (bash 3.2; bash 5 keeps them as a partial line), so the wrapper can miss LOCKED or
# TIMEOUT. A perl shim first in PATH removes one `print "<LINE>\n";` from the helper source to simulate that.
mkdir -p "$TMP/shim"
cat >"$TMP/shim/perl" <<'SHIM'
#!/usr/bin/perl
if (@ARGV >= 2 && $ARGV[0] eq '-e' && defined $ENV{HEAVY_LOCK_TEST_DROP}) {
  my $d = $ENV{HEAVY_LOCK_TEST_DROP};
  if ($ARGV[1] =~ s/print "\Q$d\E\\n";//g) { open(my $h, '>>', $ENV{HEAVY_LOCK_TEST_HIT}) or die; print $h "$d\n"; close $h; }
}
exec('/usr/bin/perl', @ARGV) or die "shim: $!\n";
SHIM
chmod +x "$TMP/shim/perl"
HIT="$TMP/shim.hit"
bounded() { # seconds cmd... -> CMD's exit code, or 124 after killing it at the deadline (a hang must not hang the suite)
  local s="$1" p i; shift; "$@" & p=$!
  for i in $(seq 1 $((s * 20 * SLOW))); do kill -0 "$p" 2>/dev/null || { wait "$p"; return $?; }; sleep 0.05; done
  kill "$p" 2>/dev/null; sleep 1; kill -9 "$p" 2>/dev/null; wait "$p" 2>/dev/null; return 124
}

# 12. lost LOCKED line: the wrapper still writes .info, runs CMD and releases the lock (was: spun forever, lock held)
rm -rf "$HEAVY_LOCK_DIR"; : >"$HIT"
t0=$(now)
bounded 10 env PATH="$TMP/shim:$PATH" HEAVY_LOCK_TEST_DROP=LOCKED HEAVY_LOCK_TEST_HIT="$HIT" \
  "$HL" run -- bash -c 'cat "$HEAVY_LOCK_DIR/build.lock.info"; echo cmd-ran' >"$TMP/lost.out" 2>"$TMP/lost.err"; rc=$?
t1=$(now); dt=$(perl -e 'printf "%.1f", $ARGV[1]-$ARGV[0]' "$t0" "$t1")
st="$("$HL" status)"
check "lost LOCKED line: CMD runs with .info written (rc=$rc, ${dt}s)" "$([ $rc = 0 ] && grep -qx LOCKED "$HIT" && grep -q '^PID=[0-9]' "$TMP/lost.out" && grep -q cmd-ran "$TMP/lost.out" && within "$dt" 3 && echo ok)" "hit=$(cat "$HIT") out=$(cat "$TMP/lost.out") err=$(cat "$TMP/lost.err")"
check "lost LOCKED line: lock released, no .info left" "$([ "$st" = free ] && [ ! -f "$HEAVY_LOCK_DIR/build.lock.info" ] && echo ok)" "st=$st"

# 13. lost TIMEOUT line: still exit 75 naming the holder (was: "helper failed", exit 2)
rm -rf "$HEAVY_LOCK_DIR"; : >"$HIT"
"$HL" run --owner holder-y -- sleep "$(x 20)" & hp=$!
wait_held build
bounded 10 env PATH="$TMP/shim:$PATH" HEAVY_LOCK_TEST_DROP=TIMEOUT HEAVY_LOCK_TEST_HIT="$HIT" HEAVY_LOCK_TIMEOUT=2 \
  "$HL" run -- echo never >"$TMP/lto.out" 2>"$TMP/lto.err"; rc=$?
check "lost TIMEOUT line: exit 75 naming the holder (rc=$rc)" "$([ $rc = 75 ] && grep -qx TIMEOUT "$HIT" && grep -q "timed out after 2s waiting for 'build' held by holder-y" "$TMP/lto.err" && [ ! -s "$TMP/lto.out" ] && echo ok)" "err=$(cat "$TMP/lto.err")"
kill "$hp"; wait "$hp" 2>/dev/null

# 14. a helper that dies without locking is "helper failed" (exit 2), never mistaken for LOCKED
rm -rf "$HEAVY_LOCK_DIR"; mkdir -p "$HEAVY_LOCK_DIR/build.lock"   # a directory: the helper cannot open it
bounded 10 "$HL" run -- echo never >"$TMP/hf.out" 2>"$TMP/hf.err"; rc=$?
check "helper dies before locking: exit 2 'helper failed', CMD not run (rc=$rc)" "$([ $rc = 2 ] && grep -q 'helper failed' "$TMP/hf.err" && [ ! -s "$TMP/hf.out" ] && echo ok)" "err=$(cat "$TMP/hf.err")"
rm -rf "$HEAVY_LOCK_DIR"


# 15. no locale in the environment, as under launchd or cron: `LC_ALL=C cmd` made Homebrew's bash crash in a subshell in 1 of 20 runs
bad="$(grep -nE '(^|[;|&({]|then|else|do) *LC_[A-Z]+=[^ ]* +[^ #]' "$HL_REAL")"
out="$(for i in $(seq 1 20); do env -i LIVE="$LIVE" HL_REAL="$HL_REAL" BASH_BIN="$BASH_BIN" HOME="$HOME" PATH="$PATH" HEAVY_LOCK_DIR="$HEAVY_LOCK_DIR" HEAVY_LOCK_CORES=0 HEAVY_LOCK_MEM_MIN=0 "$HL" run -n locale -- echo ran; done 2>&1 | sort | uniq -c | tr -s ' ')"
check "no locale set: 20 runs without a crash" "$([ -z "$bad" ] && [ "$out" = " 20 ran" ] && echo ok)" "$bad $out"

# 16. the queue directory cannot be made or written (a sandbox, a read-only home): CMD runs directly, with one notice and its own exit code
printf '#!/bin/sh\nfor a in "$@"; do printf "<%%s>" "$a"; done; cat; echo " held=$HEAVY_LOCK_HELD"; exit 7\n' >"$TMP/cmd"; chmod +x "$TMP/cmd"
: >"$TMP/file"; mkdir -p "$TMP/ro/kept" "$TMP/ro2/.budget" "$TMP/ro3/.budget" "$TMP/t16"; : >"$TMP/ro/build.lock"; : >"$TMP/ro3/.budget/mutex"; chmod 555 "$TMP/ro" "$TMP/ro2/.budget" "$TMP/ro3/.budget"
dirs="$TMP/file $TMP/file/a/b" # ro3: only the entry of a job cannot be made, so status still reads the queue
if [ "$(id -u)" != 0 ]; then dirs="$dirs $TMP/ro $TMP/ro/a/b $TMP/ro2 $TMP/ro3"; else echo "SKIP directories without write permission: root may write everywhere"; fi
for d in $dirs; do n="${d#"$TMP/"}"
  out="$(printf in | TMPDIR="$TMP/t16" HEAVY_LOCK_DIR="$d" "$HL" run -n build -w 6 -- "$TMP/cmd" 'a  b' '' 2>"$TMP/nq.err")"; rc=$?
  check "queue directory $n: CMD runs, with its arguments, input and exit code (rc=$rc)" "$([ $rc = 7 ] && [ "$out" = '<a  b><>in held=build' ] && echo ok)" "$out $(cat "$TMP/nq.err")"
  check "... one short notice" "$([ "$(wc -l <"$TMP/nq.err" | tr -d ' ')" = 1 ] && grep -q "^\[heavy-lock\] the queue directory $d cannot be written (.*): running the command directly$" "$TMP/nq.err" && echo ok)" "$(cat "$TMP/nq.err")"
  out="$(HEAVY_LOCK_DIR="$d" "$HL" status 2>&1)"; rc=$?; all="$(HEAVY_LOCK_DIR="$d" "$HL" status --all 2>&1)"
  [ "$n" = ro3 ] || check "... status: free, and --all says why" "$([ "$rc$out" = 0free ] && grep -q "^the queue directory $d cannot be written (.*): commands run directly$" <<<"$all" && echo ok)" "$rc $out $all"
done
check "... no temp directory left" "$([ -z "$(ls -A "$TMP/t16")" ] && echo ok)" "$(ls -A "$TMP/t16")"
out="$(HEAVY_LOCK_DIR="$TMP/file" "$HL" run -n a -- "$HL" run -n b -- "$TMP/cmd" 2>&1 </dev/null)"
check "... nested runs: still one notice" "$([ "$(grep -c directly <<<"$out")" = 1 ] && grep -q 'held=a b' <<<"$out" && echo ok)" "$out"
HEAVY_LOCK_DIR="$TMP/file" "$HL" run -- bash -c 'echo $$ >"'"$TMP"'/nq.pid"; exec sleep 20' 2>/dev/null & hp=$!; wait_for "$TMP/nq.pid" . 5; kill -TERM "$hp"; wait "$hp" 2>/dev/null; rc=$?
check "... SIGTERM reaches CMD (rc=$rc)" "$([ $rc = 143 ] && ! mine "$TMP/nq.pid" >/dev/null && echo ok)" "$(cat "$TMP/nq.pid")"
chmod 755 "$TMP/ro" "$TMP/ro2/.budget" "$TMP/ro3/.budget"
# without HOME there is no place for it either (HL_REAL: without HOME it cannot find the live queue)
out="$(env -i PATH="$PATH" TMPDIR="$TMP/t16" "$HL_REAL" run -- "$TMP/cmd" 2>&1 </dev/null)"; rc=$?
check "no HOME: CMD runs directly (rc=$rc)" "$([ $rc = 7 ] && grep -q '^\[heavy-lock\] no job queue without HOME: running the command directly$' <<<"$out" && grep -q 'held=build' <<<"$out" && echo ok)" "$out"
# any other trouble is still an error: here .budget is a file (and in 14 the lock is a directory)
mkdir -p "$TMP/odd"; : >"$TMP/odd/.budget"; bounded 10 env HEAVY_LOCK_DIR="$TMP/odd" "$HL" run -- echo never >"$TMP/odd.out" 2>"$TMP/odd.err"; rc=$?
check "a queue that is broken otherwise: still exit 2, CMD not run (rc=$rc)" "$([ $rc = 2 ] && grep -q 'helper failed' "$TMP/odd.err" && [ ! -s "$TMP/odd.out" ] && echo ok)" "$(cat "$TMP/odd.err")"

# 17. `bash -c heavy-lock run -- CMD` runs heavy-lock without arguments: that must not look like a success
"$HL" >"$TMP/na.out" 2>"$TMP/na.err"; rc=$?; "$HL" --help >"$TMP/help.out" 2>&1; hrc=$?
check "no arguments: exit 2 and a hint; --help: exit 0 (rc=$rc, $hrc)" "$([ $rc = 2 ] && [ ! -s "$TMP/na.out" ] && grep -q -- --help "$TMP/na.err" && [ $hrc = 0 ] && grep -q 'heavy-lock run \[-n NAME\]' "$TMP/help.out" && grep -q 'HEAVY_LOCK_HELD' "$TMP/help.out" && ! grep -q pipefail "$TMP/help.out" && echo ok)" "$(cat "$TMP/na.err") $(tail -2 "$TMP/help.out")"

finish

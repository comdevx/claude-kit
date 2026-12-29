# Shared test helpers (sourced by *.test.sh). Bash 3.2 compatible.
REPO="${KIT_TEST_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
BASH_BIN="${BASH:-/bin/bash}"
JQ_EXE="$(command -v jq 2>/dev/null)"   # the jq program itself: fixtures put THIS on the product's PATH
REAL_JQ="$JQ_EXE"                       # jq for the tests' own checks (binary-mode wrapper on Windows, below)
PASSES=0; FAILS=0

T=$(mktemp -d "${TMPDIR:-/tmp}/kit-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
KIT="$T/kit"; STATE="$T/state"; HOME_T="$T/home"; mkdir -p "$HOME_T" "$STATE"
unset CLAUDE_CONFIG_DIR CLAUDE_KIT_OS CLAUDE_STOP_GATE_CHILD

pass() { PASSES=$((PASSES + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAILS=$((FAILS + 1)); printf 'FAIL %s -- %s\n' "$1" "$2"; }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected [$2] got [$3]"; fi; }
assert_has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1" "missing [$3] in [$(printf '%s' "$2" | head -c 200)]" ;; esac; }
assert_not_has() { case "$2" in *"$3"*) fail "$1" "unexpected [$3]" ;; *) pass "$1" ;; esac; }
assert_empty() { if [ -z "$2" ]; then pass "$1"; else fail "$1" "expected empty, got [$(printf '%s' "$2" | head -c 200)]"; fi; }
finish() { printf '# %s passed, %s failed\n' "$PASSES" "$FAILS"; [ "$FAILS" -eq 0 ]; }

# Kit fixture: copies the real scripts, writes FAKE rules (the real rules are never used).
mk_kit() {
  rm -rf "$KIT"; mkdir -p "$KIT/hooks" "$KIT/rules"
  cp "$REPO"/hooks/*.sh "$REPO"/hooks/*.json "$KIT/hooks/"
  printf 'CORE-RULES\n' > "$KIT/rules/core.md"
  printf 'DISC-RULES\n' > "$KIT/rules/discipline.md"
  printf 'CODE-RULES\n' > "$KIT/rules/code.md"
  printf 'PLAT-MACOS\n' > "$KIT/rules/platform-macos.md"
  printf 'PLAT-LINUX\n' > "$KIT/rules/platform-linux.md"
  printf 'PLAT-WINDOWS\n' > "$KIT/rules/platform-windows.md"
  rm -rf "$STATE"; mkdir -p "$STATE"
}

# PATHs without some programs.
#   tools DIR NAME...       sets TOOLS_PATH: a PATH with every program of the system except these (names or patterns; jq means jq.exe too)
#   only_tools DIR NAME...  sets TOOLS_PATH: a PATH with these programs and no other
# DIR, a new directory, gets a link to each program. Not in Git Bash: `ln -s` makes a copy there where links are not allowed, and a copied
# program does not find its libraries. There TOOLS_PATH is the system's own directories if they have none of the programs (so it is with jq), and
# otherwise DIR gets a script for each program that starts the real one by its absolute path. KIT_TEST_TOOLS=link, real or script chooses.
# If one of the programs then does not start, or one that must not be there is found, the suite ends at once and says so: it used to go on,
# and 691 checks failed without the reason (a new Git for Windows, in which the copies no longer started).
SYSTEM=()
for d in /usr/bin /bin /usr/sbin /sbin; do [ ! -d "$d" ] || SYSTEM+=("$d"); done
SYSTEM_PATH="$(IFS=:; echo "${SYSTEM[*]}")"
case "${OSTYPE:-}" in msys*|cygwin*) TOOLS_BY="${KIT_TEST_TOOLS:-real}" ;; *) TOOLS_BY="${KIT_TEST_TOOLS:-link}" ;; esac
add_tools() { # DIR FILE...: of two with the same name the first counts, as in a PATH
  local dir="$1" f n; shift
  if [ "$TOOLS_BY" = link ]; then ln -s "$@" "$dir/" 2>/dev/null; return 0; fi
  for f in "$@"; do
    n="${f##*/}"; n="${n%.exe}"; case "$n" in *.dll) continue ;; esac
    [ ! -f "$f" ] || [ ! -x "$f" ] || [ -e "$dir/$n" ] || printf '#!/bin/sh\nexec "%s" "$@"\n' "$f" > "$dir/$n"
  done
  chmod +x "$dir"/*
}
tools() {
  local dir="$1" d n; shift; mkdir "$dir" || exit 2; TOOLS_PATH="$dir"
  if [ "$TOOLS_BY" = real ]; then
    TOOLS_PATH="$SYSTEM_PATH"; for d in "${SYSTEM[@]}"; do for n in "$@"; do ! compgen -G "$d/$n" >/dev/null && ! compgen -G "$d/$n.exe" >/dev/null || TOOLS_PATH="$dir"; done; done
  fi
  if [ "$TOOLS_PATH" = "$dir" ]; then
    for d in "${SYSTEM[@]}"; do add_tools "$dir" "$d"/*; done
    for n in "$@"; do rm -f "$dir"/$n; done # (a pattern: no quotes)
    tools_start "$SYSTEM_PATH" awk basename bash cat chmod cksum cp cut date dirname env find grep head id ls mkdir mktemp mv readlink rm sed sh sleep sort stat tail tr uname wc
  fi
  for n in "$@"; do ! (PATH="$TOOLS_PATH"; unset -f "$n"; command -v "$n") >/dev/null 2>&1 || bad_tools "$n is there"; done
}
only_tools() {
  local dir="$1" n f; shift; mkdir "$dir" || exit 2; TOOLS_PATH="$dir"
  for n in "$@"; do f="$(type -P "$n")"; case "$f" in /*) add_tools "$dir" "$f" ;; *) bad_tools "$n is no program: $f" ;; esac; done
  tools_start "$PATH" "$@"
}
tools_start() { # PATH NAME...: does each answer like the real one, which is in PATH? (Not every program knows --version, but then it says no.)
  local n path="$1"; shift
  for n in "$@"; do
    [ "$(answer "$path" "$n")" = "$(answer "$TOOLS_PATH" "$n")" ] || bad_tools "$n does not start: $(PATH="$TOOLS_PATH"; "$n" --version 2>&1 </dev/null)"
  done
}
answer() { # PATH NAME: only in a $(...), as it sets PATH. (GNU sed answers with the path that it was called by.)
  local o w; PATH="$1"; hash -r; o="$("$2" --version 2>/dev/null </dev/null; echo "exit $?")"; w="${o%% *}"; echo "${w##*/}${o#"$w"}"
}
bad_tools() { fail "the programs for the tests, in $TOOLS_PATH" "$1"; finish; exit 1; }

tools "$T/nojq-bin" jq; NOJQ_BIN="$TOOLS_PATH"   # a PATH without jq

# Git Bash on Windows runs a native jq.exe: it writes CRLF line ends in text mode, and MSYS rewrites
# path-like arguments (--arg p /tmp/x reaches it as C:/...). Either would corrupt the tests' own
# checks, so they use a wrapper: binary mode, no rewriting, file operands converted with cygpath.
# The product never sees this wrapper: fixtures give it $JQ_EXE.
case "${OSTYPE:-}" in msys*|cygwin*)
  if [ -n "$JQ_EXE" ] && "$JQ_EXE" -b -n 1 >/dev/null 2>&1; then
    mkdir -p "$T/check-jq"
    { printf '#!/bin/bash\nJQ_EXE="%s"\n' "$JQ_EXE"; cat <<'WRAP'
a=(); f=0
while [ $# -gt 0 ]; do
  case "$1" in
    --arg|--argjson) a+=("$1" "$2" "$3"); shift 3 ;;
    --slurpfile|--rawfile) a+=("$1" "$2" "$(cygpath -m -- "$3")"); shift 3 ;;
    -?*) a+=("$1"); shift ;;
    *) if [ "$f" = 0 ]; then a+=("$1"); f=1; else case "$1" in /*) a+=("$(cygpath -m -- "$1")") ;; *) a+=("$1") ;; esac; fi; shift ;;
  esac
done
MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' exec "$JQ_EXE" -b "${a[@]}"
WRAP
    } > "$T/check-jq/jq"; chmod +x "$T/check-jq/jq"
    REAL_JQ="$T/check-jq/jq"
  fi
  # Plain `ln -s` in Git Bash silently makes a COPY (and fails for a missing target). Fixtures need
  # real symlinks, the same kind the installer makes (it sets this MSYS mode itself), when the
  # system allows them (Developer Mode or an elevated runner).
  mkdir -p "$T/ln-probe/t"
  if MSYS="${MSYS:+$MSYS }winsymlinks:nativestrict" ln -s "$T/ln-probe/t" "$T/ln-probe/l" 2>/dev/null && [ -L "$T/ln-probe/l" ]; then
    export MSYS="${MSYS:+$MSYS }winsymlinks:nativestrict"
  fi
  rm -rf "$T/ln-probe" ;;
esac

MODES="jq nojq"; [ -n "$REAL_JQ" ] || MODES="nojq"

# run_hook <jq|nojq> <script-path> [args...]   payload in $PAYLOAD -> OUT ERR RC
run_hook() {
  local mode="$1" p="$PATH"; shift
  [ "$mode" = nojq ] && p="$NOJQ_BIN"
  OUT=$(printf '%s' "$PAYLOAD" | env PATH="$p" HOME="$HOME_T" CLAUDE_KIT_STATE="$STATE" ${CLAUDE_KIT_OS:+CLAUDE_KIT_OS="$CLAUDE_KIT_OS"} ${EXTRA_ENV:-} "$BASH_BIN" "$@" 2>"$T/err")
  RC=$?
  ERR=$(cat "$T/err")
}

# valid_json <text> -> 0 when valid (needs real jq; otherwise returns 0 = unchecked)
valid_json() { [ -n "$REAL_JQ" ] || return 0; printf '%s' "$1" | "$REAL_JQ" -e . >/dev/null 2>&1; }
ctx_of() { [ -n "$REAL_JQ" ] && printf '%s' "$1" | "$REAL_JQ" -r '.hookSpecificOutput.additionalContext // empty'; }

# Project fixtures under $T/work
mk_projects() {
  W="$T/work"; rm -rf "$W"; mkdir -p "$W"
  mkdir -p "$W/gitnode/.git" "$W/media/.git" "$W/nogit" "$W/gitsrc/.git" "$W/gitplain/.git" "$HOME_T/.git"
  echo '{}' > "$W/gitnode/package.json"
  echo '{}' > "$W/nogit/package.json"
  : > "$W/media/clip.mp4"; : > "$W/media/subs.srt"; : > "$W/media/notes.md"
  echo 'print(1)' > "$W/gitsrc/main.py"
  echo 'hi' > "$W/gitplain/README.md"
  echo '{}' > "$HOME_T/package.json"
  mkdir -p "$W/gitnode/pkg/sub"
}

# kill_tree PID...: ends these processes, which must be children of the shell, and everything below them, and nothing else. Each is stopped as
# soon as it is seen: then none can start another, or end and leave its pid to a stranger, before all of them are known.
# (What has lost its parent before is not found.)
kill_tree() {
  local all="" now n=0
  while now="$(tree_of "$@")"; [ "$now" != "$all" ] && [ "$n" -lt 50 ]; do all="$now"; n=$((n + 1)); [ -z "$all" ] || kill -STOP $all 2>/dev/null; done
  [ -z "$all" ] || kill -KILL $all 2>/dev/null
}
tree_of() { # PID...: those that are there, and everything below them. (The ps of Git Bash has no -o, but there is a /proc.)
  { ps -A -o pid= -o ppid= 2>/dev/null || cat /proc/[0-9]*/stat 2>/dev/null | sed -n 's/^\([0-9]*\) (.*) [A-Za-z] \([0-9]*\) .*/\1 \2/p'; } |
    awk -v roots="$*" '{ there[$1] = 1; kids[$2] = kids[$2] " " $1 }
      END { n = split(roots, q, " "); for (i = 1; i <= n; i++) if (q[i] in there && !seen[q[i]]++) { print q[i]; m = split(kids[q[i]], k, " "); for (j = 1; j <= m; j++) q[++n] = k[j] } }'
}

# with_timeout <seconds> <cmd...>: run cmd in the background with a watchdog (bash 3.2, no `timeout`
# binary needed). Output -> WD_OUT, status -> WD_RC (124 = killed by the watchdog). A hang fails the
# calling test instead of hanging the suite; the whole process tree is killed.
with_timeout() {
  local s="$1" pid n=0 lim; shift
  lim=$((s * 20))
  ( "$@" ) > "$T/wd.out" 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$n" -ge "$lim" ]; then kill_tree "$pid"; wait "$pid" 2>/dev/null; WD_RC=124; WD_OUT=$(cat "$T/wd.out"); return 124; fi
    sleep 0.05; n=$((n + 1))
  done
  wait "$pid"; WD_RC=$?; WD_OUT=$(cat "$T/wd.out")
  return "$WD_RC"
}

# slowness [LEAST]: a factor for time limits, 1 to 8: how much slower than a fast laptop this machine starts processes right now; at
# least LEAST on a CI runner, which can be held up at any moment. KIT_TEST_SLOW=<n> sets it. (Needs perl; 4 without.)
slowness() {
  local s="${KIT_TEST_SLOW:-}"
  [ -n "$s" ] || s=$(LEAST="${1:-1}" perl -e 'use Time::HiRes "time"; my @t; for (1 .. 3) { my $t = time; system("/bin/sh", "-c", "exit 0") for 1 .. 20; push @t, time - $t; }
    my ($best) = sort { $a <=> $b } @t; my $s = int($best / 0.12 + 0.5); my $least = $ENV{CI} ? $ENV{LEAST} : 1; print $s < $least ? $least : $s > 8 ? 8 : $s' 2>/dev/null)
  case "$s" in ''|*[!0-9]*|0) s=4 ;; esac; echo "$s"
}

# as_fast NAME RC SCRIPT INPUT [MOST]: the script answers this input with RC, and in less than 100 ms on a fast laptop. A time limit alone would measure the
# machine: whatever else it does stretches 50 ms to 400, and how much changes from one second to the next, so a factor measured before is no help.
# So a job that takes 50 ms on that laptop (it starts the same programs as a guard) runs in turns with the script, and the script may take less than twice as
# long: a slow or a busy machine slows both. Best of 5 each, as load only ever adds time; up to 25 (or MOST) where 5 are not enough. (Needs perl.)
# So a wait of a fixed length shows only where programs start fast: a script that slept for 200 ms passed in Git Bash. What has to fail
# on every machine must be made of the job itself: $AS_FAST_JOB, for "$BASH" -c.
AS_FAST_JOB='i=$(cat); d=$(cd "$(dirname /tmp)" && pwd); "$BASH" -n -c "a; b"; printf x | perl -e "my \$x = 0; for (1 .. 330000) { \$x += length(qq(a\$_)) if qq(k\$_) =~ /7\$/ } print \$x"'
as_fast() {
  local rc ms than ok
  read -r rc ms than ok <<<"$(perl -MTime::HiRes=time -e 'my ($bash, $script, $input, $job, $most) = @ARGV; my ($ms, $than, $rc, $n) = (1e9, 1e9, "none", 0);
    my $run = sub { my $t = time; system(@_); 1000 * (time - $t) };
    while ($n < 5 or $n < $most and $ms >= 2 * $than) { $n++;
      my $w = $run->("/bin/sh", "-c", "exec \"\$0\" -c \"\$1\" <\"\$2\" >/dev/null", $bash, $job, $input); $than = $w if $w < $than;
      $w = $run->("\"$bash\" \"$script\" <\"$input\" >/dev/null 2>&1"); ($ms, $rc) = ($w, $? >> 8) if $w < $ms }
    printf "%s %d %d %s", $rc, $ms, $than, $ms < 2 * $than ? "yes" : "no"' "$BASH_BIN" "$3" "$4" "$AS_FAST_JOB" "${5:-25}")"
  if [ "$rc" = "$2" ] && [ "$ok" = yes ]; then pass "$1"; else fail "$1" "exit code $rc, $ms ms; a job of 50 ms on a fast laptop takes $than ms here"; fi
  echo "# $1: $ms ms for $(wc -c <"$4" | tr -d ' ') bytes, $than ms for the job of 50 ms"
}

# guard_limit COMMAND: $HOOK is a guard that denies this command (json makes its input). It gives up after 2 s and allows the call, so that it never
# holds one up; CLAUDE_KIT_GUARD_LIMIT=<1 to 9999> is another limit, for tests, and no other value of it may count: 0 would be no limit at all.
# A module that perl loads first writes down what the guard sets, and sets nothing, so that no answer depends on how busy the machine is. With STUCK=1
# it does set the limit, and then keeps the guard busy for a minute.
guard_limit() {
  local v want name got t; mkdir -p "$T/pm"
  cat > "$T/pm/SeenAlarm.pm" <<'PM'
package SeenAlarm;
BEGIN { *CORE::GLOBAL::alarm = sub { open my $f, ">>", $ENV{SEEN} or die; print $f "$_[0]\n"; close $f; $ENV{STUCK} or return; CORE::alarm($_[0]); my $end = time + 60; select undef, undef, undef, 0.1 while time < $end } }
1;
PM
  limited() { : > "$T/seen"; OUT="$(json "$1" | env PERL5OPT="-I$T/pm -MSeenAlarm" SEEN="$T/seen" ${2+"$2"} ${3+"$3"} "$BASH_BIN" "$HOOK" 2>&1)"; RC=$?; }
  limited "$1"; assert_eq "limit: 2 s when CLAUDE_KIT_GUARD_LIMIT is not set" 2 "$(cat "$T/seen")"
  while IFS='|' read -r v want name; do
    limited "$1" "CLAUDE_KIT_GUARD_LIMIT=$v"; got=$(cat "$T/seen"); assert_eq "limit: $name counts as $want" "$want" "$got"
    case "$got" in 2|7|60|9999) assert_eq "limit: $name, the command is still denied" 2 "$RC" ;; esac
  done <<'V'
|2|empty
0|2|0
00|2|00
0000|2|0000
007|2|007
-1|2|-1
+7|2|+7
1.5|2|1.5
1e3|2|1e3
0x10|2|0x10
 7|2|a number after a space
7 |2|a number before a space
7s|2|7s
abc|2|a word
10000|2|10000 (too long)
99999999999999999999999999|2|a huge number
7|7|7
60|60|60
9999|9999|9999
V
  for v in 0 abc 99999999999999999999999999 1; do
    t=$SECONDS; limited "$1" "CLAUDE_KIT_GUARD_LIMIT=$v" STUCK=1; t=$((SECONDS - t))
    if [ "$RC" = 0 ] && [ -z "$OUT" ] && [ "$t" -lt 50 ]; then pass "limit: with $v a guard that is stuck gives up and allows the call"; else fail "limit: with $v a guard that is stuck gives up and allows the call" "rc=$RC after $t s, $OUT"; fi
  done
}

# side CASE...: runs these functions (with arguments: "name arg") side by side and then prints what they printed, in the order given. For cases
# that do not depend on each other: each has a shell of its own, so what it sets is gone after it, and a directory of its own, which the
# function `alone` of the suite gets as its argument first. KIT_TEST_JOBS=<n>: at most so many at once. KIT_TEST_TIMES=1 shows how long each took.
# A case that does nothing must not look like one that passes: it fails if there is no such function, if it ends early, if it prints no result
# (a PASS, FAIL or SKIP line), and if it hangs: no new output for KIT_TEST_LIMIT seconds (300, times $SLOW of the suite, or 4 on a CI runner). Then
# it is ended with everything it has started (kill_tree), and the other cases go on. The limit counts from the last output, not from the start: a
# case with many steps takes minutes on a busy machine and hangs no more than a short one. Ten times the limit in all is the end in any case.
CPUS="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null)"; case "$CPUS" in ''|*[!0-9]*|0) CPUS=2 ;; esac
JOBS="${KIT_TEST_JOBS:-$((CPUS < 5 ? CPUS * 2 + 2 : 12))}"
alone() { :; }
side() {
  local _slow="${SLOW:-${CI:+4}}" _limit _dir="$T/side.$RANDOM" _next=1 _live _i _c f p q _why _running _pid _start _last _size _tick=""; _pid=(); _start=(); _last=(); _size=(); _why=(); _limit="${KIT_TEST_LIMIT:-$((300 * ${_slow:-1}))}"
  [ $# -gt 0 ] || fail "side" "no case given"
  while :; do
    _running=" $(jobs -pr) "; _running="${_running//$'\n'/ }"; _live=0; _i=0
    while _i=$((_i + 1)); [ "$_i" -lt "$_next" ]; do
      case "$_running" in *" ${_pid[_i]:-none} "*) ;; *) _pid[_i]=""; continue ;; esac
      if [ "$_tick" != "$SECONDS" ]; then   # (once a second)
        q=$(($(wc -c <"$_dir/$_i.out"))); [ "$q" = "${_size[_i]}" ] || { _size[_i]=$q; _last[_i]=$SECONDS; }
      fi
      if [ $((SECONDS - _start[_i])) -ge $((10 * _limit)) ]; then _why[_i]="not done after $((10 * _limit)) s, stopped"
      elif [ $((SECONDS - _last[_i])) -ge "$_limit" ]; then _why[_i]="no new result for $_limit s, stopped"
      else _live=$((_live + 1)); continue; fi
      kill_tree "${_pid[_i]}"; wait "${_pid[_i]}" 2>/dev/null; _pid[_i]=""
    done
    _tick=$SECONDS
    while [ "$_next" -le $# ] && [ "$_live" -lt "$JOBS" ]; do
      _i=$_next; _next=$((_next + 1)); _c="${!_i}"; mkdir -p "$_dir/$_i"; : >"$_dir/$_i.out"
      declare -F "${_c%% *}" >/dev/null || { _why[_i]="there is no such case"; continue; }
      ( SECONDS=0; alone "$_dir/$_i"; $_c; echo "$SECONDS" >"$_dir/$_i.end" ) >"$_dir/$_i.out" 2>&1 & _pid[_i]=$!; _start[_i]=$SECONDS; _last[_i]=$SECONDS; _size[_i]=0; _live=$((_live + 1))
    done
    [ "$_live" -gt 0 ] || break
    sleep 0.05
  done
  [ -n "$(jobs -pr)" ] || wait # (bash forgets the exit codes of the cases)
  _i=0; for _c in "$@"; do
    _i=$((_i + 1)); f="$_dir/$_i.out"; cat "$f"; p=$(grep -c '^PASS ' "$f"); q=$(grep -c '^FAIL ' "$f"); PASSES=$((PASSES + p)); FAILS=$((FAILS + q))
    if [ -n "${_why[_i]:-}" ]; then fail "all of: $_c" "${_why[_i]}"
    elif [ ! -s "$_dir/$_i.end" ]; then fail "all of: $_c" "the case ended early"
    elif [ $((p + q)) = 0 ] && ! grep -q '^SKIP ' "$f"; then fail "all of: $_c" "the case printed no result"
    elif [ -n "${KIT_TEST_TIMES:-}" ]; then echo "# $(cat "$_dir/$_i.end") s: $_c"; fi
  done; rm -rf "$_dir"
}

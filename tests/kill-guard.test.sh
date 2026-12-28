#!/bin/bash
# hooks/kill-guard.sh. No process is ever signalled: the hook only reads command TEXT as JSON and nothing in these strings is executed.
# (Never "try out" a pkill or killall here, not even with a harmless-looking pattern.) HOOK=<path> tests another copy.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
case "${OSTYPE:-}" in msys*|cygwin*) echo "SKIP kill-guard: the guard allows everything on Windows (tested in heavy-windows.test.sh)"; finish; exit $? ;; esac
command -v perl >/dev/null 2>&1 || { echo "SKIP kill-guard: needs perl (without it the guard allows everything: heavy-windows.test.sh)"; finish; exit $?; }
HOOK="${HOOK:-$REPO/hooks/kill-guard.sh}"; unset KILL_GUARD_OFF; LINUX=""; [ "$(uname -s)" != Linux ] || LINUX=1
# json COMMAND [background] [description]: the hook payload. (perl, so that these tests need no jq either; ASCII=1 escapes everything else)
json() {
  perl -e 'use Encode; my ($cwd, $c, $b, $d) = @ARGV; my $q = sub { my $s = decode("UTF-8", $_[0]); $s =~ s/(["\\])/\\$1/g; $s =~ s/\n/\\n/g; $s =~ s/\t/\\t/g; $s =~ s/([\x00-\x1f])/sprintf "\\u%04x", ord $1/ge;
      $s =~ s/([^\x00-\x7f])/join "", map { sprintf "\\u%04x", $_ } unpack "n*", encode("UTF-16BE", $1)/ge if $ENV{ASCII}; "\"" . encode("UTF-8", $s) . "\"" };
    printf "{\"session_id\":\"s\",\"cwd\":%s,\"tool_name\":\"Bash\",\"tool_input\":{\"command\":%s,\"run_in_background\":%s%s}}\n", $q->($cwd), $q->($c), $b, $d eq "" ? "" : ",\"description\":" . $q->($d)' \
    /tmp "$1" "${2:-false}" "${3:-Stop my server}"
}
NL=$'\n'
hook() { # (the guard gives up after 2 s and allows the command: once more if this machine was that slow)
  local t i; for i in 1 2 3; do t=$SECONDS; OUT="$(json "$1" | "$BASH_BIN" "$HOOK" 2>&1)"; RC=$?; [ $((SECONDS - t)) -ge 2 ] || break; done
}
allow() { local c; for c in "$@"; do hook "$c"; if [ $RC = 0 ] && [ -z "$OUT" ]; then pass "allow: ${c//$NL/\\n}"; else fail "allow: ${c//$NL/\\n}" "rc=$RC $OUT"; fi; done; }
deny() { local c; for c in "$@"; do hook "$c"; if [ $RC = 2 ] && [[ "$OUT" == kill-guard:* ]]; then pass "deny: ${c//$NL/\\n}"; else fail "deny: ${c//$NL/\\n}" "rc=$RC $OUT"; fi; done; }

# The sections are functions: nearly all the time goes into starting the hook some 500 times, so they run side by side (side, below).

# --- by name: pkill and killall
by_name() {
deny "pkill -TERM -f 'server.js --port 1' -g 0" 'pkill node' 'pkill -9 -f vite' 'pkill -f "a b" || true' '/usr/bin/pkill x' '\pkill x' "'pkill' x" 'pkill -u x' 'pkill -g 0' 'pkill -v -P 12' 'pkill -F f.pid' \
  'killall node' 'killall -9 node' 'killall -u x' 'killall -TERM Google\ Chrome' 'cd /x && pkill -f y; echo done' 'true;pkill x' 'ls | pkill x' '(pkill x)' '{ pkill x; }' 'if pkill x; then :; fi' '! pkill x' 'sleep 1 & pkill x' \
  $'echo a\npkill x\necho b' $'pkill \\\n  -f x' 'x=$(pkill x)' 'echo "`pkill x`"' 'echo "${A:-$(pkill x)}"' 'case $a in b) pkill x;; esac' 'while pkill x; do sleep 1; done' 'for ((i=0;i<3;i++)); do pkill x; done' \
  'f() { pkill x; }; f' 'function f { pkill x; }; f' "trap 'pkill x' EXIT" 'A=1 pkill x' 'pkill x 2>/dev/null' '2>/dev/null pkill x' 'pkill -f x &>/dev/null &' '[ -f a ] && pkill x' '[[ -f a ]] && pkill x'
# options behind the pattern are patterns for this pkill, not options
deny 'pkill node -P 123' 'pkill x -0' 'killall x -s'
# killall -s: "only show" on macOS, the signal to send on Linux
if [ -n "$LINUX" ]; then deny 'killall -s TERM node' 'killall -s node' 'killall --signal KILL node'; allow 'killall -s 0 node' 'killall -s0 node' 'killall --signal=0 node'; else allow 'killall -s node'; fi
# a parent that is not a recorded one
deny 'pkill -P 1' 'pkill -P 0 node' 'pkill -P $(pgrep -f x)' 'P=$(pgrep x); pkill -P $P' 'pkill -P 12,1' 'pkill --parent 1' 'pkill --parent $(pgrep x)'
}
# --- whole group, every process
wrapped() {
deny 'kill 0' 'kill -1' 'kill -- -1' 'kill -9 -1' 'kill -TERM 0' 'kill -s TERM -- -1' 'kill -9 0' 'kill -KILL -- 0' 'kill 123 0' 'kill "0"' '/bin/kill -9 -1' "trap 'kill 0' EXIT" "trap \"kill 0\" INT TERM" 'trap "trap - TERM; kill -- -1" EXIT'
# --- wrappers
deny 'sudo pkill x' 'sudo -n -u root pkill x' 'env pkill x' 'env -i A=1 pkill x' 'timeout 5 pkill x' 'timeout -k 1 5 pkill x' 'gtimeout 5s killall x' 'nohup pkill x &' 'command pkill x' 'exec pkill x' 'time pkill x' 'nice -n 5 pkill x' 'sudo env A=1 timeout 3 pkill x' \
  'bash -c "pkill x"' "sh -c 'sleep 1; pkill x'" 'zsh -lc "killall x"' "bash -euo pipefail -c 'pkill x'" 'eval "pkill x"' 'eval pkill x' "bash -c \"bash -c 'pkill x'\"" "sudo bash -c 'kill -- -1'" \
  'find . -name x -exec pkill y \;' 'find . -exec true {} \; -exec killall y +' 'echo x | xargs pkill' 'echo x | xargs -n1 -I{} pkill -f {}' "echo x | xargs -I{} sh -c 'pkill {}'" \
  $'bash <<EOF\npkill x\nEOF' $'bash -s <<\'EOF\'\nkill 0\nEOF' 'bash <<< "pkill x"' 'echo "pkill x" | sh' 'heavy-lock run -n a -- pkill x' $'cat <<EOF\n$(pkill x)\nEOF'
}
# a script written and run by the same command
scripts() {
deny $'V=/tmp/hlv; cat > $V/v2.sh <<\'E\'\n. /tmp/hlv/lib.sh\nJ g 4 0 --bg & sleep 6; st; pkill -TERM -f "heavy-lock run -n g -w 4 --bg" -g 0 2>/dev/null; wait\nE\nbash $V/v2.sh 2>&1 | grep -v Killed | tee $V/v2.log' \
  $'cat > /tmp/s.sh <<\'E\'\n#!/bin/zsh\nP=$(pgrep -f x); [[ -n $P ]] && kill -TERM ${=P}\nE\nchmod +x /tmp/s.sh; /tmp/s.sh' $'cd /tmp && cat > s.sh <<E\nkill 0\nE\n./s.sh' $'cat <<E >s.sh\npkill x\nE\nPATH=/bin timeout 9 bash -x ./s.sh a' $'tee s.sh <<\'E\' >/dev/null\nkillall x\nE\nheavy-lock run -n a -- s.sh' \
  "echo 'pkill x' > s.sh; sh s.sh" $'cat > s.sh <<\'E\'\nkill $1\nE\nbash s.sh $(pgrep x)' $'cat > s.sh <<\'E\'\necho a\nE\ncat >> s.sh <<\'E\'\npkill x\nE\n. s.sh'
allow $'cat > s.sh <<\'E\'\npkill x\nE\nchmod +x s.sh; cat s.sh; bash -n s.sh; bash other.sh; grep pkill s.sh' $'cat > s.sh <<\'E\'\nkill "$1"\nE\nbash s.sh 12' $'cat > s.sh <<\'E\'\npkill x\nE\nscp s.sh h:; ssh h bash s.sh' $'cat > s.sh <<\'E\'\npkill x\nE\nKILL_GUARD_OFF=1 bash s.sh' $'cat > s.md <<\'E\'\npkill x\nE\ngit commit -F s.md' $'cat > s.sh <<\'E\'\npkill x\nE\ncat > s.sh <<\'E\'\nls\nE\nbash s.sh'
deny $'cat <<EOF | sh\npkill x\nEOF' $'cat <<\'EOF\' | bash -s\nkill 0\nEOF' 'if [[ -n "$(pkill x)" ]]; then :; fi' 'xargs kill <<< "$(pgrep x)"' 'read -ra A <<<"$(pgrep x)"; kill "${A[0]}"' 'while true; do kill $P; P=$(pgrep x); done' 'P=$(pgrep x); (kill $P)'
allow "grep 'pkill x' f | sh" 'pgrep x | xargs -I{} echo kill {}' 'for p in $(pgrep x); do echo "kill $p"; done' "git log -S'pkill x'" 'for f in *.pid; do kill "$(cat "$f")"; done' 'read P < s.pid; kill $P' 'kill $(lsof -a -p $P -d cwd -t)' "python3 - <<'E'\nprint('pkill x')\nE" "[[ \$x == 'pkill x' ]]"
}
# --- a search fed to kill
searched() {
deny 'pgrep x | xargs kill' 'pgrep -f x | xargs -r kill -9' 'pgrep x | head -1 | xargs -I{} kill {}' 'pgrep x | xargs -I % sh -c "kill %"' "pgrep x | xargs sh -c 'kill \"\$@\"' _" 'pgrep x | kill' \
  "ps aux | grep x | grep -v grep | awk '{print \$2}' | xargs kill" "ps -axo pid,command | awk '/x/{print \$1}' | xargs sudo kill -9" 'lsof -ti :3000 | xargs kill' 'lsof -ti tcp:3000 -sTCP:LISTEN | xargs kill -9 2>/dev/null; true' \
  'kill $(pgrep x)' 'kill -9 "$(pgrep -n x)"' 'kill `pgrep x`' 'kill -TERM $(lsof -t -i:3000)' "kill \$(ps aux | grep x | awk '{print \$2}')" 'kill -- -$(pgrep x)' 'sudo kill $(sudo lsof -ti:80)' 'kill $(command pgrep x)' 'kill $(bash -c "pgrep x")' 'kill 12 $(pgrep x)' \
  'for p in $(pgrep x); do kill $p; done' 'for p in `lsof -ti:1`; do echo $p; kill -9 "$p"; done' 'pgrep x | while read p; do kill $p; done' 'pgrep x | while IFS= read -r p; do kill "$p" || true; done' 'while read -r p; do kill "$p"; done < <(pgrep x)' $'while read -r p c; do\n  kill $p\ndone <<< "$(ps ax | grep x)"' \
  'PID=$(pgrep x); kill $PID' 'PID=$(pgrep x | head -1) && [ -n "$PID" ] && kill -9 "${PID}"' $'PIDS=$(lsof -ti:3000)\nfor p in $PIDS; do\n kill $p\ndone' 'P=`pgrep x`; Q=$P; kill $Q' 'P=$(pgrep x); Q=$(echo $P | tr " " ,); kill $Q' 'A=($(pgrep x)); kill "${A[@]}"' 'export P=$(pgrep x); kill $P' 'f() { local p=$(pgrep x); kill $p; }; f' \
  'read p < <(pgrep x); kill $p' 'mapfile -t A < <(pgrep x); kill "${A[@]}"' 'set -- $(pgrep x); kill $1' 'f() { kill "$1"; }; f $(pgrep x)' 'f() { pgrep x; }; kill $(f)' 'P=$(pgrep x); bash -c "kill $P"' 'bash -c "kill $(pgrep x)"' "P=\$(pgrep x); trap 'kill \$P' EXIT" 'P=; [ -z "$P" ] && P=$(pgrep x); kill $P' \
  'pgrep x > /tmp/p; kill $(cat /tmp/p)' 'pgrep x | tee /tmp/p; xargs kill < /tmp/p' 'pgrep x > /tmp/p; while read p; do kill $p; done < /tmp/p' 'pgrep x >/tmp/p; kill $(</tmp/p)' \
  "ps aux | awk '/x/{print \"kill \" \$2}' | sh" "ps aux | awk '/x/{system(\"kill \" \$2)}'" 'P=$!; P=$(pgrep x); kill $P' 'if P=$(pgrep x); then kill $P; fi' '(pgrep x; pgrep y) | xargs kill' '{ pgrep x; lsof -ti:1; } | sort -u | xargs kill' 'pgrep -P 1 x | xargs kill' 'P=$(pgrep x); for p in $=P; do kill $p; done' 'P=$(pgrep x); kill ${=P}' 'P=$(pgrep x); kill ${(f)P}' 'kill ${(f)"$(pgrep x)"}'
}

# options in one word, the last one with its value behind it; an option of one wrapper means something else in another
odd_forms() {
deny 'sudo -nu root pkill x' 'sudo -Eu root kill 0' 'sudo -Hu deploy pkill x' 'sudo -uroot pkill x' 'sudo --user root pkill x' 'env -iu F pkill x' "env -iS 'pkill x'" 'timeout -vk 1 5 pkill x' 'timeout -k1 -sKILL 5 pkill x' 'caffeinate -i pkill x' 'caffeinate -dit 5 pkill x' '/usr/bin/time -lo f pkill x' 'nice -n5 pkill x' 'ionice -c 3 pkill x' 'taskpolicy -bc utility pkill x' 'arch -arm64 pkill x' 'arch -arch arm64 pkill x' 'stdbuf -oL pkill x' \
  'pgrep x | xargs -rn 1 kill' "pgrep x | xargs -tI % sh -c 'kill %'" "bash -ce 'pkill x'" "bash -c -e 'pkill x'" "bash --rcfile f -c 'pkill x'" 'kill $(lsof -stcp:listen -ti:3000)' 'kill $(lsof -ti:3000 -sTCP:LISTEN -Fp)' 'kill $(lsof -tc node)'
allow 'sudo -nu root kill 12' 'sudo -Eu root kill -0 0' 'env -iu F kill 12' 'timeout -vk 1 5 kill 12' 'caffeinate -it 5 kill 12' 'sudo -u pkill ls' 'xargs -rn 1 kill < s.pid' "bash -ce 'kill 12'" 'kill $(lsof -tp 12)' 'kill $(lsof -stcp:listen -ap $P -t)' "bash -nc 'pkill x'"
# PIDs as arguments of shell code
deny "pgrep x | xargs -n1 sh -c 'kill \"\$0\"'" "pgrep x | xargs sh -c 'for p; do kill \$p; done' _" "pgrep x | xargs sh -c 'for p in \"\$@\"; do kill \$p; done' _" "bash -c 'kill \$0' \$(pgrep x)" 'f() { for p; do kill $p; done; }; f $(pgrep x)' "pgrep x | xargs sh -c 'while [ \$# -gt 0 ]; do kill \$1; shift; done' _"
allow "xargs -n1 sh -c 'kill \"\$0\"' < s.pid" "sh -c 'for p; do kill \$p; done' _ 12 13" 'f() { for p; do kill $p; done; }; pgrep x; f 12' "pgrep x | xargs -n1 sh -c 'echo \$0'" "pgrep x | xargs -n1 sh -c 'kill -0 \$0'"
# other ways to write and run a script in one command
W=$'cat > s.sh <<\'E\'\npkill x\nE\n'
deny "${W}bash < s.sh" "${W}cat s.sh | bash" "${W}cat s.sh | sudo bash -s" "${W}cat a.sh s.sh | sh" "${W}cat s.sh > t.sh; sh t.sh" $'cat <<\'E\' | tee s.sh >/dev/null\npkill x\nE\nbash s.sh' "echo 'pkill x' | tee -a s.sh; bash s.sh" $'bash /dev/stdin <<\'E\'\npkill x\nE' \
  "printf '#!/bin/bash\\npkill x\\n' > s.sh; bash s.sh" 'printf "#!/bin/bash\npkill x\n" > s.sh; bash s.sh' "printf '%s\\n' '#!/bin/bash' 'pkill x' > s.sh; bash s.sh" "echo -e '#!/bin/bash\\npkill x' > s.sh; bash s.sh" "printf 'pkill %s\\n' a b | sh"
allow "${W}cat s.sh | ssh h bash" "${W}ssh h bash < s.sh" "${W}container exec -i c bash < s.sh" "${W}cat s.sh | grep pkill" "${W}bash -n < s.sh" "${W}cat s.sh | bash -n" "${W}bash < t.sh" "printf 'a\\npkill x\\n' > notes.txt; cat notes.txt" "printf '# a\\n# pkill x\\n' > s.sh; bash s.sh" "echo '- never pkill x' | tee -a a.md; bash b.sh" "printf '100%%\\n%s' 'kill 12' > s.sh; bash s.sh" "echo \"a\\\"b\"; kill 12"
}

# --- PIDs the caller knows
known_pids() {
allow 'kill 1234' 'kill -9 1234 5678' 'kill -1 1234' 'kill -HUP 1234' 'kill -s TERM 1234' 'npm start & sleep 2; kill $!' 'npm start & P=$!; sleep 1; kill $P' 'kill $PID' 'kill "${PID:-}"' 'kill %1' 'kill $(jobs -p)' 'kill $(cat s.pid)' 'kill -TERM "$(<s.pid)"' 'xargs kill < s.pid' 'cat s.pid | xargs kill' \
  'kill -TERM -- -4321' 'kill -- -$PGID' 'kill -9 -4321' 'kill -- "-$$"' 'kill -- -$((P))' 'kill -0 1234' 'kill -0 $(pgrep x)' 'kill -s 0 0' 'kill -l' 'kill -l 9' 'for p in 11 12; do kill $p; done' 'for p in $A $B; do kill $p 2>/dev/null; done' 'while read p; do kill $p; done < my.pids' 'echo $! > /tmp/p; kill $(cat /tmp/p)' "trap 'kill \$SRV' EXIT" 'f() { kill "$1"; }; f $!' \
  'kill $(ps -o ppid= -p 1234)' "kill -- -\$(ps -o pgid= -p \$P | tr -d ' ')" 'kill 12 && pgrep x' 'if pgrep x; then kill 12; fi' '[ -n "$(pgrep x)" ] && kill $P' 'kill 12; sleep 1; ps aux | grep x' 'P=$(pgrep x); echo $P; Q=12; kill $Q' 'P=$(lsof -ti:1); echo "$P"; npm start & P=$!; kill $P' 'log() { echo "$1"; }; stop() { kill "$1"; }; log "$(pgrep x)"; stop $!' 'while kill -0 $P; do pgrep x; done; kill $P'
# children of a recorded parent
allow 'pkill -P 1234' 'pkill -TERM -P $$' 'pkill -P "$SRV" node' 'pkill -9 -P1234' 'kill $(pgrep -P $SRV)' 'pgrep -P 1234 | xargs kill' 'pkill -P $(cat s.pid)' 'pkill -fP 1234 x' 'pkill --parent $$' 'pkill --parent=1234 node' 'kill $(pgrep --parent $SRV)' 'kill $(ps -q $P -o ppid=)' 'kill $(ps --quick-pid=12 -o ppid=)'
# ... with the signal in any spelling: a long option is not a row of letters, and the value of an option is not a pattern
allow 'pkill --signal TERM -P 1234' 'pkill -s TERM -P 1234' 'pkill --signal=TERM -P 1234' 'pkill -TERM -P 1234' 'pkill -SIGTERM -P 1234' 'pkill -15 -P 1234' 'pkill --signal TERM --parent 1234' 'pkill --signal=TERM --parent=1234' 'pkill --sig TERM --par 1234' 'pkill -P 1234 --signal TERM' 'pkill -P 1234 -KILL' 'pkill -PIPE -P 1234' 'pkill -f -PIPE -P $SRV x' \
  'pkill --signal "$SIG" -P "$SRV"' 'sudo pkill --signal KILL -P $!' 'pkill --echo --signal TERM -P 12' 'pkill --exact -P 12 node' 'pkill --newest --full -P 12 x' 'pkill --count --parent 12,13' 'pkill --euid x -P 12' 'pkill -u x -P 12' 'pkill -r S -O 5 -P 12' 'pkill -eP 12' 'kill $(pgrep --list-name --parent $SRV)' 'pgrep --newest -P 1234 | xargs kill' 'P=$(pgrep --full --parent 1234 x); kill $P'
deny 'pkill --signal TERM node' 'pkill --signal=TERM -f node' 'pkill -s TERM node' 'pkill --signal TERM -P 1' 'pkill --signal TERM -P $(pgrep x)' 'pkill --signal TERM node -P 1234' 'pkill --signal TERM -v -P 1234' 'pkill --inverse -P 1234' 'pkill --inv --parent 1234' 'pkill --parent=1' 'pkill --parent' 'pkill --signal -P 1234' 'pkill --exact node' 'pkill --euid x node' 'pkill --unknown -P 1234' \
  'pkill -PIPE node' 'pkill -POLL node' 'pkill -PROF -f node' 'pkill -f -PIPE node' 'pkill -PWR x' 'pkill -P node' 'kill $(pgrep --full node)' 'kill $(pgrep --exact node)' 'pgrep --inverse -P 12 | xargs kill'
# ... and signal 0, which only looks
allow 'pkill --signal 0 x' 'pkill --signal=0 -f x' 'pkill -f -0 x' 'kill --signal 0 $(pgrep x)' 'kill --signal=0 $(pgrep x)' 'kill -s0 $(pgrep x)' 'kill --signal TERM 1234' 'kill --signal=TERM 1234' 'kill -sTERM 1234' 'kill -n 0 $(pgrep x)'
deny 'pkill --signal 9 -0 x' 'kill --signal TERM $(pgrep x)' 'kill --signal=TERM $(pgrep x)' 'kill -sTERM $(pgrep x)' 'kill --signal=TERM -- -1' 'kill -sKILL 0' 'kill --signal KILL 0'
}
# only looks
only_looks() {
allow 'pgrep -fl node' 'pgrep x' 'ps aux | grep node' 'lsof -i :3000' 'lsof -ti:3000 | xargs ps -p' 'pkill -0 -f x' 'pkill -0 x' 'killall -0 x' 'killall -l' 'pkill --help' 'for p in $(pgrep x); do lsof -a -p $p -d cwd; done' 'P=$(pgrep x); kill -0 $P && echo up' 'which pkill' 'command -v pkill' 'type killall' 'man kill' 'pgrep x | wc -l'
# other tools
allow 'container stop x' 'container kill x' 'docker kill x' 'container ls -q | xargs container kill' 'launchctl kill TERM gui/501/x' 'launchctl bootout gui/501/x' 'systemctl stop x' 'systemctl kill x' 'tmux kill-session -t x' 'tmux kill-server' 'npm run kill' './kill.sh' 'ls skills'
# another machine
allow 'ssh h pkill x' 'ssh h "pkill -f x; kill \$(pgrep y)"' "ssh h 'pgrep x | xargs kill'" $'ssh h bash <<\'EOF\'\npkill x\nEOF' 'container exec c pkill x' "container exec c sh -c 'kill -9 -1'" 'docker exec c killall x' "timeout 9 ssh h 'pkill x'" "container exec c ps aux | grep x | xargs container exec c kill"
# text that only mentions it
allow 'echo "pkill x"' "echo 'kill 0'" 'echo pkill x' 'ls # pkill x' $'# pkill x\nls' 'git commit -m "Ban pkill -f and killall"' $'git commit -F - <<\'EOF\'\npkill x\n`killall y`\nEOF' $'cat > a.sh <<\'EOF\'\npkill x\nkill 0\nEOF' $'cat > a.md <<EOF\npkill x\nEOF\nls' "grep -rnE 'pkill|killall|kill 0' ." 'grep pkill f | head' 'rg "kill -- -1" hooks' 'ps aux | grep pkill' \
  "sed -n '/pkill/p' f" "awk '/pkill/{print \"kill \" \$2}' f" 'python3 -c "print(\"pkill x\")"' 'git log --grep=pkill' "jq -nc --arg c 'pkill x' '{c:\$c}' | bash hook.sh" 'A=(pkill x)' 'A="pkill x"' "printf 'pkill x' > f" 'case $x in pkill) echo 1;; kill|killall) echo 2;; esac' '[[ $x =~ (pkill|kill) ]]' 'pkill() { :; }; pkill x' 'echo a; echo "b; pkill x"'
# not understood = not blocked
allow "echo 'pkill x" 'pkill x )' 'pkill x; if' 'ls *(N) && pkill x' 'pkill x; foreach a (b c) { ls }' 'pkill x; echo "${a"'
}

# --- the one override covers its own command only
the_rest() {
allow 'KILL_GUARD_OFF=1 pkill x' 'cd /x && KILL_GUARD_OFF=1 pkill -f x' 'env KILL_GUARD_OFF=1 pkill x' 'KILL_GUARD_OFF=1 sudo pkill x' "KILL_GUARD_OFF=1 bash -c 'pkill x'" 'KILL_GUARD_OFF=1 pgrep x | xargs kill' 'pgrep x | KILL_GUARD_OFF=1 xargs kill' 'KILL_GUARD_OFF=1 kill $(pgrep x)' 'for p in $(pgrep x); do KILL_GUARD_OFF=1 kill $p; done'
deny 'KILL_GUARD_OFF=1 pkill x; pkill y' 'KILL_GUARD_OFF=0 pkill x' 'pkill x KILL_GUARD_OFF=1' 'echo KILL_GUARD_OFF=1; pkill x' 'KILL_GUARD_OFF=1; pkill x' 'export KILL_GUARD_OFF=1; pkill x'
OUT="$(json 'pkill x' | KILL_GUARD_OFF=1 "$BASH_BIN" "$HOOK" 2>&1)"; [ "$?$OUT" = 0 ] && pass "KILL_GUARD_OFF=1 in the environment turns it off" || fail "KILL_GUARD_OFF=1 in the environment turns it off" "$OUT"
KILL_GUARD_OFF=0 hook 'pkill x'; [ $RC = 2 ] && pass "KILL_GUARD_OFF=0 does not" || fail "KILL_GUARD_OFF=0 does not" "$OUT"

# --- message: how to do it right, short
hook 'pkill -f x'
for s in "pgrep -f$([ -n "$LINUX" ] && echo a || echo l)" "$([ -n "$LINUX" ] && echo 'ss -ltnp' || echo 'lsof -i')" 'cwd' 'kill <pid>' 'KILL_GUARD_OFF=1' 'only if the user asked'; do case "$OUT" in *"$s"*) pass "message has: $s" ;; *) fail "message has: $s" "$OUT" ;; esac; done
[ "${#OUT}" -lt 700 ] && pass "message is short" || fail "message is short" "${#OUT} characters"
# a JSON encoder that escapes everything outside ASCII
ASCII=1 hook 'echo "déjà vu 🎬" && pkill x'; [ $RC = 2 ] && pass "\\u escapes" || fail "\\u escapes" "$OUT"

# --- fail open
try() { local name="$1"; shift; OUT="$("$@" 2>&1)"; RC=$?; if [ $RC = 0 ] && [ -z "$OUT" ]; then pass "$name"; else fail "$name" "rc=$RC $OUT"; fi; }
raw() { printf '%s' "$1" | "$BASH_BIN" "$HOOK"; }
try "empty input" raw ''
try "not JSON" raw 'pkill x'
try "no command field" raw '{"tool_name":"Read","tool_input":{"file_path":"pkill"}}'
try "truncated JSON" raw '{"tool_input":{"command":"pkill'
mkdir "$T/bin"; printf '#!/bin/sh\necho broken >&2; exit 2\n' >"$T/bin/perl"; chmod +x "$T/bin/perl"
badperl() { json 'pkill x' | PATH="$T/bin:$PATH" "$BASH_BIN" "$HOOK"; }; try "perl failing with exit 2 is not a denial" badperl
}

side by_name wrapped scripts searched odd_forms known_pids only_looks the_rest

# --- speed of ordinary calls: about 10 ms without the word "kill", 25 ms with it. The 100 ms here is a test bound with
# room for a slow machine; best of 5, because load only ever adds time.
json "$(printf 'cat > f <<EOF\n%s\nEOF\npkill x' "$(for i in $(seq 1 400); do echo "line $i: \"pkill x\" and it's a long here-document"; done)")" >"$T/big.json"
json 'for p in $(pgrep x); do kill $p; done' >"$T/small.json"; json 'ls -la' >"$T/none.json"
SLOW=$(slowness 5)
for f in none small big; do
  best=$(for i in 1 2 3 4 5; do perl -MTime::HiRes=time -e 'my $t = time; system("$ARGV[0] $ARGV[1] <$ARGV[2] 2>/dev/null"); print $? >> 8, " ", int(1000 * (time - $t)), "\n"' "$BASH_BIN" "$HOOK" "$T/$f.json"; done | sort -k2n | head -1)
  want=2; [ $f = none ] && want=0
  if [ "${best% *}" = $want ] && [ "${best#* }" -lt $((100 * SLOW)) ]; then pass "speed ($f): <$((100 * SLOW)) ms"; else fail "speed ($f): <$((100 * SLOW)) ms" "$best"; fi
  echo "# speed ($f, $(wc -c <"$T/$f.json" | tr -d ' ') bytes): ${best#* } ms"
done

# the real limit: the hook gives up after 2 s and allows the command, however strange the text is
json "$(printf 'eval %.0s' $(seq 1 20000)) pkill x" >"$T/odd.json"
s=$(perl -MTime::HiRes=time -e 'my $t = time; system("$ARGV[0] $ARGV[1] <$ARGV[2] >/dev/null 2>&1"); print int(1000 * (time - $t))' "$BASH_BIN" "$HOOK" "$T/odd.json")
[ "$s" -lt $((3000 + 1000 * SLOW)) ] && pass "gives up after 2 s" || fail "gives up after 2 s" "$s ms"
echo "# speed (odd, limit 2 s): $s ms"

finish

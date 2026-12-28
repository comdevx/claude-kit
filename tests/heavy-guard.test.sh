#!/bin/bash
# hooks/heavy-guard.sh. Nothing heavy runs: the hook only reads JSON, and the suggested commands are executed with stub tools that print
# their arguments. Every command is sent with several descriptions: the hook has a fast filter over the whole JSON, so a description
# (or directory) that contains a tool name would hide a command that the filter lets through. GUARD_UNDER_TEST=<path> tests another copy.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
case "${OSTYPE:-}" in msys*|cygwin*) echo "SKIP heavy-guard: the guard allows everything on Windows (tested in heavy-windows.test.sh)"; finish; exit $? ;; esac
command -v perl >/dev/null 2>&1 || { echo "SKIP heavy-guard: needs perl (without it the guard allows everything: heavy-windows.test.sh)"; finish; exit $?; }
rm -rf "$T"; T=$(mktemp -d "/tmp/hg.XXXXXX"); trap 'rm -rf "$T"' EXIT # a path without tool names
alone() { # DIR: the fixture. Every section below has one of its own there, because its commands leave their marks in it
T="$1"
export HOME="$T/home"; KIT="$HOME/.claude-kit"; HOOK="$KIT/hooks/heavy-guard.sh"; mkdir -p "$KIT/bin" "$KIT/hooks" "$T/proj/sub" "$T/proj/a" "$T/proj/web" "$T/proj/.git" "$T/stubs"; unset HEAVY_GUARD_OFF HEAVY_LOCK_HELD
cp "${GUARD_UNDER_TEST:-$REPO/hooks/heavy-guard.sh}" "$HOOK"
# Like the real one: without arguments only a help text and exit code 0 here; needs a PATH with bash, and the HOME of its queue.
# $T/in is there while its command runs; the stub tools note in $T/ran whether it was.
cat >"$KIT/bin/heavy-lock" <<STUB
#!/usr/bin/env bash
[ \$# -gt 0 ] || { echo help; exit 0; }
[ "\$HOME" = "$HOME" ] || { echo "queue of another home: \$HOME"; exit 99; }
while [ \$# -gt 0 ] && [ "\$1" != -- ]; do shift; done; [ \$# -gt 1 ] || exit 2
shift; : >"$T/in"; "\$@"; r=\$?; /bin/rm -f "$T/in"; exit \$r
STUB
chmod +x "$KIT/bin/heavy-lock"
cat >"$T/stubs/x" <<STUB
#!/bin/sh
if [ -e "$T/in" ]; then echo queued; else echo loose; fi >>"$T/ran"
o="\${0##*/}"; for a in "\$@"; do o="\$o <\$a>"; done; echo "\$o FOO=\$FOO HOME=\$HOME"
STUB
chmod +x "$T/stubs/x"; mkdir "$T/only"; cp "$T/stubs/x" "$T/only/make"
# these two run what they are given, sudo with another home and little else
printf '#!/bin/sh\nwhile :; do case "$1" in -[ug]) shift 2 ;; -*) shift ;; *) break ;; esac; done\nexec env -i PATH="$PATH" HOME=/another "$@"\n' >"$T/stubs/sudo"
printf '#!/bin/sh\nwhile :; do case "$1" in -[ks]|--signal) shift 2 ;; -*) shift ;; *) break ;; esac; done\nshift; exec "$@"\n' >"$T/stubs/timeout"; chmod +x "$T/stubs/sudo" "$T/stubs/timeout"
for s in npm pnpm yarn bun npx node vitest jest playwright cargo go make cmake ninja mvn pytest python3 uv tox bundle docker container podman container-compose ffmpeg HandBrakeCLI dotnet swift xcodebuild ionice xvfb-run next turbo tsc phpunit bats karma x264 fd parallel; do ln -s x "$T/stubs/$s"; done; cp "$T/stubs/x" "$T/proj/gradlew"
cat >"$T/proj/package.json" <<'JSON'
{ "name": "x", "scripts": { "test": "vitest run", "build": "tsc -p . && vite build", "hello": "echo hi", "typecheck": "tsc --noEmit",
  "test:e2e": "playwright test", "test:wrapped": "~/.claude-kit/bin/heavy-lock run -n build -- cargo test",
  "gate": "npm run hello && npm run build", "test:hooks": "echo \"no {tests}\"", "loop": "npm run loop",
  "dev": "tsc && vite", "start": "vite build && node dist/server.js", "server": "npm run build && node s.js", "preview": "vite build && vite preview",
  "test:watch": "vitest --watch", "tw": "vitest --watch", "ck": "npm run build && node s.js", "local": "npm run build && next start", "build:dev": "vite build --mode dev",
  "e2e": "bash e2e.sh", "e2e:all": "bash self.sh", "all": "run-s hello build",
  "build:live": "vite build && vite preview", "ci": "vite build --watch & npm run hello", "deploy": "npm run build && ./publish" },
  "devDependencies": { "vitest": "1" } }
JSON
echo '{ "scripts": { "test": "echo none" } }' >"$T/proj/web/package.json"
echo 'exec ~/.claude-kit/bin/heavy-lock run -- true' >"$T/proj/self.sh"; echo 'true' >"$T/proj/e2e.sh"
echo '{ "compilerOptions": { "outDir": "dist" } }' >"$T/proj/tsconfig.json"
echo '{ "compilerOptions": { "outDir": "dist", "noEmit": true } }' >"$T/proj/tsconfig.check.json"
}
HL='$HOME/.claude-kit/bin/heavy-lock run' # as it stands in the message
# json COMMAND [background] [description]: the hook payload. (perl, so that these tests need no jq either; ASCII=1 escapes everything else)
json() {
  perl -e 'use Encode; my ($cwd, $c, $b, $d) = @ARGV; my $q = sub { my $s = decode("UTF-8", $_[0]); $s =~ s/(["\\])/\\$1/g; $s =~ s/\n/\\n/g; $s =~ s/\t/\\t/g; $s =~ s/([\x00-\x1f])/sprintf "\\u%04x", ord $1/ge;
      $s =~ s/([^\x00-\x7f])/join "", map { sprintf "\\u%04x", $_ } unpack "n*", encode("UTF-16BE", $1)/ge if $ENV{ASCII}; "\"" . encode("UTF-8", $s) . "\"" };
    printf "{\"session_id\":\"s\",\"cwd\":%s,\"tool_name\":\"Bash\",\"tool_input\":{\"command\":%s,\"run_in_background\":%s%s}}\n", $q->($cwd), $q->($c), $b, $d eq "" ? "" : ",\"description\":" . $q->($d)' \
    "$T/proj" "$1" "${2:-false}" "${3:-}"
}
NL=$'\n'
hook() { # (the guard gives up after 2 s and allows the command: once more if this machine was that slow)
  local t i; for i in 1 2 3; do t=$SECONDS; OUT="$(json "$@" | "$BASH_BIN" "$HOOK" 2>&1)"; RC=$?; [ $((SECONDS - t)) -ge 2 ] || break; done
}
DESCRIPTIONS=('' 'Look around' 'npm test and cargo build, then check the page')
# the suggested command: "" if the message has none
suggested() { printf '%s\n' "$OUT" | awk 'f&&/^Set run_in_background/{exit} f{print} /^heavy-guard: .*Run exactly this instead:$/{f=1}' | sed '1d;$d'; }
run() { (cd "$T/proj" && PATH="$T/stubs:/usr/bin:/bin" /bin/bash -c "$1" 2>/dev/null </dev/null | sort; echo "rc=${PIPESTATUS[0]}"); }
same() { # original, suggestion: valid shell that runs the same programs with the same arguments, at least one of them in the queue
  local a b; rm -f "$T/ran"; a="$(run "$1")"; [ ! -e "$T/ran" ] || a="$a, in the queue"
  rm -f "$T/ran"; b="$(run "$2")"; ! grep -qs queued "$T/ran" || b="$b, in the queue"
  if /bin/bash -n -c "$2" 2>/dev/null && [ "$a" = "$b" ]; then pass "same effect: ${1//$NL/\\n}"; else fail "same effect: ${1//$NL/\\n}" "[$2] gives [$b], original [$a]"; fi
}
allow() { local c d; for c in "$@"; do for d in "${DESCRIPTIONS[@]}"; do hook "$c" false "$d"; [ $RC = 0 ] && [ -z "$OUT" ] || break; done
  if [ $RC = 0 ] && [ -z "$OUT" ]; then pass "allow: ${c//$NL/\\n}"; else fail "allow: ${c//$NL/\\n}" "rc=$RC $OUT"; fi; done; }
denies() { local c d g; for c in "$@"; do for d in "${DESCRIPTIONS[@]}"; do hook "$c" false "$d"; [ $RC = 2 ] || break; done
  if [ $RC = 2 ]; then pass "deny: ${c//$NL/\\n}"; g="$(suggested)"; [ -z "$g" ] || same "$c" "$g"; else fail "deny: ${c//$NL/\\n}" "rc=$RC (description '$d') $OUT"; fi; done; }
deny() { # command, exact replacement ("" = general instruction only)
  denies "$1"; local got; got="$(suggested)"
  if [ "$got" = "$2" ] && { [ -n "$2" ] || [[ "$OUT" == *"directly in front of the heavy step"* ]]; }; then pass "suggestion for: ${1//$NL/\\n}"; else fail "suggestion for: ${1//$NL/\\n}" "got [$got] want [$2] $OUT"; fi
}

# The sections are functions: nearly all the time goes into starting the hook some 1500 times, so they run side by side (side, below).

# --- exact replacement
exact() {
deny 'npm test' "$HL -n test-proj -- npm test"
deny 'cd sub && npm test' "cd sub && $HL -n test-proj -- npm test"
deny 'cd "/no/my app"; npx jest' "cd \"/no/my app\"; $HL -n test-my-app -- npx jest"
deny 'cd /x; FOO=1 vitest run 2>&1 | tail -5' "cd /x; FOO=1 $HL -n test-x -- vitest run 2>&1 | tail -5"
deny 'cargo build --release' "$HL -n build -w 6 -- cargo build --release"
deny 'timeout 600 cargo test > "$LOG" 2>&1; echo $?' "$HL -n build -w 6 -- timeout 600 cargo test > \"\$LOG\" 2>&1; echo \$?"
deny 'npm run build && npm test' "$HL -n build -- npm run build && $HL -n test-proj -- npm test"
deny 'bash -c "cd a && cargo build"' "bash -c \"cd a && $HL -n build -w 6 -- cargo build\""
deny "bash -c 'cargo build && ./server'" "bash -c '$HL -n build -w 6 -- cargo build && ./server'"
deny 'timeout 60 bash -c "cargo build"' "$HL -n build -w 6 -- timeout 60 bash -c \"cargo build\""
deny 'time npx playwright test' "time $HL -n test-proj -- npx playwright test"
deny 'if npm test; then echo ok; fi' "if $HL -n test-proj -- npm test; then echo ok; fi"
deny 'out="$(npm test 2>&1)"; echo "$out"' "out=\"\$($HL -n test-proj -- npm test 2>&1)\"; echo \"\$out\""
deny 'nohup cargo build' "nohup $HL -n build -w 6 -- cargo build"
deny 'ffmpeg -y -i a.mov -c:v libx264 out.mp4' "$HL -n video --bg -- ffmpeg -y -i a.mov -c:v libx264 out.mp4"
deny 'find . -name "*.mov" -exec ffmpeg -i {} {}.mp4 \; && echo ok' "$HL -n video --bg -- find . -name \"*.mov\" -exec ffmpeg -i {} {}.mp4 \\; && echo ok"
deny 'echo "déjà vu 🎬" && npx tsc -p .' "echo \"déjà vu 🎬\" && $HL -n tsc-proj -w 2 -- npx tsc -p ."
deny $'cat > x.txt <<\'E\'\nit\'s npm test\nE\npytest -q' $'cat > x.txt <<\'E\'\nit\'s npm test\nE\n'"$HL -n test-proj -- pytest -q"
deny 'case $FOO in "") cargo build;; make|npm) make;; esac' "case \$FOO in \"\") $HL -n build -w 6 -- cargo build;; make|npm) $HL -n build -w 6 -- make;; esac"
# eval, and code whose text is not what stands in the command
deny 'eval "npm test"' "eval \"$HL -n test-proj -- npm test\""
deny 'eval npm test' ''
}

# --- a shell takes ONE word as code: `bash -c heavy-lock run ... -- make` would run heavy-lock without arguments, and make never. So
# where the wrapper cannot go inside quotes, the whole call goes behind it
Q="$HL -n build -w 6 --"
whole() { local c; for c in "$@"; do deny "$c" "$Q $c"; grep -qs queued "$T/ran" && pass "runs in the queue: $c" || fail "runs in the queue: $c" "$OUT"; done; }
one_word() {
whole 'bash -c make' 'sh -c make' 'bash -lc ./gradlew\ build' 'sh -ec make' 'bash -c -e make' "bash -c \"make \"'all'" 'bash -c make\ all' "bash -c \$'make'" 'bash -c make all y' 'bash -o pipefail -c make' 'bash --norc -c make' \
  'bash -c "FOO=\"a b\" cargo build"' "bash -c 'cd a && '\"cargo build\"" "bash -c 'cargo build --config '\\''a b'\\'" 'env bash -c make' 'env FOO=2 sh -c make' 'nice -n 1 bash -c make' 'timeout 9 bash -c make' 'timeout --signal KILL 9 bash -c "make all"' \
  'sudo bash -c make' 'sudo -u me sh -c make' 'sudo FOO=3 make' 'sudo bash -c "make all"' 'find sub -maxdepth 0 -exec sh -c make \;' 'env -u FOO make' "env -i PATH=\"\$PATH\" bash -c 'make all'" "env -u HOME bash -c 'make all'" "env PATH=$T/only:/bin bash -c 'make all'"
[ -z "$(command -v zsh)" ] || whole 'zsh -c make' 'zsh -fc make'
[ "$(uname -s)" != Linux ] || whole 'env --unset HOME bash -c "make all"' 'nice --adjustment 1 make'
deny 'cd a && bash -c make' "cd a && $Q bash -c make"
deny 'FOO=2 bash -c make 2>&1 | cat' "FOO=2 $Q bash -c make 2>&1 | cat"
deny 'x=$(bash -c make); echo "$x"' "x=\$($Q bash -c make); echo \"\$x\""
deny 'if sh -c make; then echo ok; fi' "if $Q sh -c make; then echo ok; fi"
deny 'nohup bash -c make' "nohup $Q bash -c make"
deny '(exec bash -c make)' "(exec $Q bash -c make)"
deny 'echo "a b" | xargs bash -c make' "echo \"a b\" | $Q xargs bash -c make"
deny 'echo a | xargs -I{} sh -c "make {}x all"' "echo a | $Q xargs -I{} sh -c \"make {}x all\""
deny 'bash -c "bash -c make"' "bash -c \"$Q bash -c make\""
deny "bash -c 'bash -c make && echo ok'" "bash -c '$Q bash -c make && echo ok'"
deny 'sh -c "bash -c \"make all y\""' "$Q sh -c \"bash -c \\\"make all y\\\"\""
}
# the code stands there letter for letter: inside
inside() {
deny 'bash -euo pipefail -c "cd a && make"' "bash -euo pipefail -c \"cd a && $Q make\""
deny "bash -lc './gradlew build x'" "bash -lc '$Q ./gradlew build x'"
deny "env FOO=2 bash -c 'make'" "env FOO=2 bash -c '$Q make'"
# eval joins its words, so there one word may become several; it is no program, so it cannot go behind the wrapper
deny 'eval make' "eval $Q make"
deny "bash -c 'eval cargo build'" "$Q bash -c 'eval cargo build'"
# not exact: a server may follow in code that could only be wrapped as a whole
deny 'bash -c "FOO=\"a b\" cargo build && ./server"' ''
allow 'bash -c ls' 'bash -nc make' 'bash -n -c "make"' 'bash -c "HEAVY_GUARD_OFF=1 make"' 'HEAVY_GUARD_OFF=1 bash -c make' "bash -c 'heavy-lock run -- make'"
}
# heavy-lock needs the real PATH and HOME (its queue is there): an assignment that replaces one goes behind it
own_path() {
deny "PATH=$T/only make all" "$Q env PATH=$T/only make all"
deny "cd a; FOO=2 PATH=\"$T/only:/bin\" bash -c 'make all'" "cd a; $Q env FOO=2 PATH=\"$T/only:/bin\" bash -c 'make all'"
deny 'PATH="$PATH:/x" make' "PATH=\"\$PATH:/x\" $Q make"
deny 'PATH=$FOO make' ''
deny 'HOME=/x exec make' ''
deny "env HOME=/x bash -c 'make all'" "${Q/\$HOME/$HOME} env HOME=/x bash -c 'make all'"
# the same through a JSON encoder that escapes everything outside ASCII
ASCII=1 hook 'echo "déjà vu 🎬" && cargo build'; [ "$(suggested)" = "echo \"déjà vu 🎬\" && $HL -n build -w 6 -- cargo build" ] && pass "\\u escapes keep the text" || fail "\\u escapes keep the text" "$OUT"
}

# --- hint
hints() {
hook 'npm test'; case "$OUT" in *"run_in_background: true"*) pass "background hint" ;; *) fail "background hint" "$OUT" ;; esac
hook 'npm test' true; case "$RC$OUT" in 2*"Set run_in_background"*) fail "no hint when already in background" "$OUT" ;; 2*) pass "background call is still denied" ;; *) fail "background call is still denied" "$RC" ;; esac
}

# --- heavy
heavy_1() {
denies 'npm t' 'npm run gate' 'npm run all' 'npm run e2e' 'npm run build:dev' 'pnpm test' 'yarn build' 'npm run test:e2e' 'npm --prefix sub/.. run build' 'cd sub/.. && npm run build' \
  'pnpm --filter client build' 'npm test --workspace client' 'npm run test -w @acme/client' 'npm test --workspaces --if-present' 'npm test -- --coverage' 'npx --yes jest --coverage' 'pnpm vitest run' 'pnpm exec vitest run --reporter dot' 'npx vitest@2 run' 'vitest run --maxWorkers 2' \
  'bun test' 'node --test' 'node --test "test/**/*.test.js"' 'npx vitest run src/' 'npx vitest' 'vitest run a.test.ts b.test.ts c.test.ts d.test.ts e.test.ts f.test.ts' \
  'playwright test' 'npx playwright test --project=chromium --workers 2' 'npx playwright test e2e/' 'npx cypress run' 'next build' 'npx vite build' 'npx rollup -c' 'turbo run build test' 'npx nx run-many -t test' 'npx nx run web:build' \
  'cargo check' 'cargo +nightly clippy' 'cargo test my_test' 'cargo --color never build' 'go build ./...' 'go test ./...' 'dotnet test' 'swift build -c release' 'xcodebuild -scheme A build'
}
heavy_2() {
denies 'make' 'make -j8 all' 'make -C sub build' 'ninja -C out' 'cmake --build build' './gradlew :app:assembleDebug' 'mvn -q package' 'nice -n 10 cargo build' 'env A=1 cargo build' 'npx tsc -b --force -p tsconfig.json' \
  'pytest' 'python3 -m pytest tests/' 'uv run pytest -x' 'tox' 'bundle exec rspec' 'phpunit' 'bats' 'npx karma start --single-run' 'x264 -o a b' \
  'docker build -t x .' 'docker --context x build .' 'docker image build .' 'container build -t x .' 'podman buildx build .' 'docker compose up -d --build' 'docker compose -f run.yml --profile a build web' 'container-compose build' \
  '(cd sub; cargo build)' 'for i in 1 2; do cargo build; done' 'x=`cargo build`; echo "$x"' $'echo a\ncargo build' 'nohup cargo build >/dev/null 2>&1' 'echo x | xargs -n 1 cargo build' \
  'find . -name "*.mov" -print0 | xargs -0 -I{} ffmpeg -i {} {}.mp4' "find . -type f -exec sh -c 'ffmpeg -i \"\$1\" \"\$1.mp4\"' _ {} \;" 'find . -exec echo {} \; -execdir ffmpeg -i {} -c:v libx265 {}.mkv +' 'fd -e mov -x ffmpeg -i {} {.}.mp4' 'parallel -j 2 ffmpeg -i {} {.}.mp4 ::: a.mov b.mov'
}
heavy_3() {
denies 'HandBrakeCLI -i a -o b.mp4' 'npx remotion render src/index.ts Main out.mp4' '"cargo" build' $'cargo \\\n  build' 'f() { cargo build; }; f' \
  $'for f in a; do\n  case $f in\n    # comment )\n    (make) echo 1;;\n    a) cargo build ;;\n  esac\ndone' 'x=$(case a in (a) cargo build;; esac); echo "$x"' '[[ a =~ (make|b) ]] || cargo build' 'echo "${x:-"a b"}" ${y:-'"'c }'"'}; cargo build' "echo \$'it\\'s'; cargo build" \
  'npx vite preview & npx vite build' 'docker compose up -d && npx playwright test'
denies 'cargo build & wait' # (a job in the background is still a job)
}

# --- never told to queue: things that do not end
endless() {
allow 'docker compose up --build' 'docker compose up' 'docker-compose -f a.yml up --build web' 'container-compose up -b' 'docker compose watch' 'npx tsc -w' 'npx tsc -b --watch' 'npx vitest --watch' 'npx vitest watch' 'vitest --ui' 'npx vite build --watch' 'npx vite build -w' 'npx jest --watchAll' \
  'npm run test:watch' 'npm run tw' 'npm run dev' 'npm run start' 'npm start' 'npm run server' 'npm run preview' 'npm run ck' 'npm run local' 'npm run build:live' 'npm run ci' 'npm test -- --watch' 'npm run dev > /tmp/build.log 2>&1 &' 'npx svelte-check --watch' 'npx rollup -c -w' 'node --test --watch' 'bun --watch test' \
  'npx next dev' 'npx playwright test --ui' 'npx playwright test --debug' 'npx cypress open' 'npx karma start' './gradlew build --continuous' './gradlew bootRun' 'make build run' 'make dev' 'npx turbo run build dev' 'npx nx serve web' 'nodemon --exec "npm test"' 'cargo watch -x test' 'flutter run' 'timeout 20 npm run dev' 'timeout 20 bash -c "npm run build && npx vite preview"' \
  'ffmpeg -f avfoundation -i 1 out.mp4'
}

# --- type checks and small test runs
small() {
allow 'npx tsc --noEmit' 'yarn tsc --noEmit' 'npx tsc --noEmit -p .' 'npx tsc -p tsconfig.check.json' 'npx tsc -p nowhere.json' 'npx vue-tsc --noEmit' 'npx svelte-check' 'npm run typecheck' 'npx tsc --version' 'tsc -v' 'go vet ./...' \
  'npm test -- src/a.test.ts' 'npm test src/a.test.ts' 'npm test -w web' 'npx vitest run src/a.test.ts' 'npx vitest run src/a.test.ts src/b.test.ts test/c.test.ts' 'npx vitest run src/ledger' 'vitest run -t "adds two"' 'npx vitest run --bail src/a.test.ts' 'jest a.test.js' 'jest -o' 'node --test tests/a.test.js' 'bun test a.test.ts' \
  'playwright test a.spec.ts' 'npx playwright test tests/a.spec.ts tests/b.spec.ts --project=chromium' 'npx playwright test --config=x.config.ts tests/a.spec.ts:12' 'npx playwright test -g "pays once"' 'npm run test:e2e -- tests/a.spec.ts' 'npx cypress run --spec cypress/a.cy.ts' \
  'pytest tests/test_a.py::test_x' 'pytest -v tests/test_a.py' 'pytest -k name' 'go test ./pkg/a' 'bats a.bats'
}

# --- light
light_1() {
allow 'ls -la' 'npm install' 'npm ci' 'npm run hello' 'npm run test:hooks' 'npm run loop' 'npm run test:wrapped' 'npm run e2e:all' 'npm view vitest' 'pnpm install' 'yarn add -D vitest' \
  'vitest --version' 'npx vitest list' 'node build.js' 'pytest --collect-only' 'npx playwright install chromium' 'npx playwright test --list' 'playwright-cli open x' 'vite --port 3000' 'npx turbo run lint --filter=test' 'npx nx lint build' \
  'cargo --version' 'cargo fmt' 'cargo tree' 'cargo build --help' 'xcodebuild -version' 'xcodebuild -list' 'make clean' 'make -n build' 'make -C build clean' 'cmake -S . -B build' 'docker build --help' 'docker ps' 'docker compose up -d' 'container ls' \
  'npm run deploy' 'ffmpeg -version' 'ffmpeg -i a.mp4' 'ffmpeg -i a.mp4 2>&1 | grep Duration' 'ffmpeg -hide_banner -i a.mov -i b.mp4' 'ffmpeg -i a.mp4 -af volumedetect -f null -' 'find . -name "*.mp4" -exec ffmpeg -i {} \;' 'find . -name "*.mov" -exec ls {} +' 'find . -name build -exec rm -r {} \;' 'find . -name ffmpeg' 'ffmpeg -i a.mp4 -c copy b.mp4' 'ffmpeg -i a.mp4 -frames:v 1 f.png' 'ffmpeg -i a.mp4 -vn a.wav' 'ffprobe a.mp4' \
  'docker compose exec web npm run build' 'container-compose run app build' 'docker compose run --rm web up --build' 'docker exec web make' 'container run --rm img build' 'docker compose logs build'
}
light_2() {
allow 'git commit -m "npm test and cargo build"' "echo 'cargo build'" 'grep -rn "npm test" docs' 'which cargo build' 'command -v cargo build' 'ls # cargo build' 'ssh host "docker build ."' 'cat package.json | grep build' 'pgrep -f "vitest run"' 'pkill -f "cargo build"' 'test -f build && echo yes' 'FILES=(cargo build)' 'echo $((1<<2)) build' \
  $'cat > a.sh <<EOF\ncargo build\nnpm test\nEOF' $'git commit -F - <<-\'EOF\'\n\tcargo build\n\tEOF\necho done' $'cat > a.sh <<\'A\' && cat > b.sh <<\'B\'\nnpm test\nA\ncargo build\nB' $'cat > a.sh <<EOF\ncargo build' \
  '~/.claude/bin/heavy-lock run -n build -- cargo build' "$HOME/.claude/bin/heavy-lock run -w 6 -- bash -c 'cargo build && npm test'" 'cd x && heavy-lock run -- npm test 2>&1 | tail' 'nohup ~/.claude/bin/heavy-lock run -- cargo build &' 'heavy-lock status --all # build' 'bash -c "heavy-lock run -- npm test"' \
  'HEAVY_GUARD_OFF=1 npm test' 'cd x && HEAVY_GUARD_OFF=1 cargo build' 'env HEAVY_GUARD_OFF=1 cargo build' 'export HEAVY_GUARD_OFF=1; cargo build'
}
# words that stand where a command could, but are not one
no_command() {
allow 'case $f in make) echo 1;; esac' $'case "$1" in\n  build)\n   ls ;;\n  make|test) ls ;;\n  pytest) ls;;\nesac' $'for f in a; do\n  case $f in\n    (make) echo 1;;\n  esac\ndone' 'x=$(case a in make) echo 1;; esac)' 'make() { :; }; echo' 'make() { :; }; make' '[[ $x =~ (make|test) ]]' '(( make > test ))' \
  "x=\$'it\\'s; npm test; '" "printf \$'don\\'t\\nmake all\\n'" $'arr=(\n make\n test\n)' 'declare -a X=(make test)' "echo \${x:-'a b'} make; echo \"\${y:-\"make\"}\""
# not understood = not blocked: broken or foreign syntax
allow "echo 'cargo build" 'echo $(( $( ` cargo' 'cargo build )' 'cargo build; if' 'ls *(make) && cargo build' 'cargo build; foreach x (a b) { ls }' 'case x; in cargo build'
}
# the inline opt-out covers its own command only
opt_out() {
denies 'HEAVY_GUARD_OFF=1 cargo build; cargo test' 'HEAVY_GUARD_OFF=0 cargo build' 'heavy-lock run -- cargo build; cargo test'

# --- environment opt-out, nested under heavy-lock
OUT="$(json 'npm test' | HEAVY_GUARD_OFF=1 "$BASH_BIN" "$HOOK" 2>&1)" && [ -z "$OUT" ] && pass "HEAVY_GUARD_OFF=1 in the environment" || fail "HEAVY_GUARD_OFF=1 in the environment" "$OUT"
OUT="$(json 'npm test' | HEAVY_LOCK_HELD=build "$BASH_BIN" "$HOOK" 2>&1)" && [ -z "$OUT" ] && pass "session already under heavy-lock" || fail "session already under heavy-lock" "$OUT"
}

# --- the guard accepts any copy of heavy-lock, and the message names the one of its own kit home
other() { # DIR WANTED COMMAND SUGGESTION: a kit home elsewhere
  mkdir -p "$1/hooks" "$1/bin"; cp "$HOOK" "$1/hooks/"; cp "$KIT/bin/heavy-lock" "$1/bin/"; HOOK="$1/hooks/heavy-guard.sh" hook "$3"
  local got; got="$(suggested)"; if [ $RC = 2 ] && [ "$got" = "$4" ] && [[ "$OUT" == *"$2 run"* ]]; then pass "kit home $1: $3"; else fail "kit home $1: $3" "rc=$RC [$got] $OUT"; fi
  [ -z "$got" ] || same "$3" "$got"
}
other_homes() {
allow '/opt/tools/heavy-lock run -- cargo build' '"$HOME/my kit/bin/heavy-lock" run -- npm test' '$HOME/.claude-kit/bin/heavy-lock run -n build -- cargo build' '"$HL" run -- ls; ./heavy-lock run -- npm test'
deny 'HOME=/x cargo build' "${HL/\$HOME/$HOME} -n build -w 6 -- env HOME=/x cargo build"   # (the absolute path: $HOME may be another directory there)
deny "HOME=/x bash -c 'make all'" "${HL/\$HOME/$HOME} -n build -w 6 -- env HOME=/x bash -c 'make all'"
deny 'xvfb-run -a -s "-screen 0 1x1x8" npx playwright test' "$HL -n test-proj -- xvfb-run -a -s \"-screen 0 1x1x8\" npx playwright test"
deny 'ionice -c 3 nice -n 5 make' "$HL -n build -w 6 -- ionice -c 3 nice -n 5 make"
other "$T/elsewhere" "$T/elsewhere/bin/heavy-lock" 'cargo build' "$T/elsewhere/bin/heavy-lock run -n build -w 6 -- cargo build"
Q='"$HOME/my kit/bin/heavy-lock"'
other "$HOME/my kit" "$Q" 'cd a && cargo build' "cd a && $Q run -n build -w 6 -- cargo build"
other "$HOME/my kit" "$Q" "bash -c 'cargo build'" "bash -c '$Q run -n build -w 6 -- cargo build'"
other "$HOME/my kit" "$Q" 'x="$(cargo build)"; echo "$x"' "x=\"\$($Q run -n build -w 6 -- cargo build)\"; echo \"\$x\""
other "$HOME/my kit" "$Q" 'bash -c "cargo build"' "$Q run -n build -w 6 -- bash -c \"cargo build\""   # its quotes would end those of the command
other "$HOME/my kit" "$Q" 'bash -c make' "$Q run -n build -w 6 -- bash -c make"
other "$HOME/my kit" "$Q" "bash -c 'bash -c \"cargo build\"'" "bash -c '$Q run -n build -w 6 -- bash -c \"cargo build\"'"
other "$HOME/my kit" "$Q" "eval 'cargo build'" "eval '$Q run -n build -w 6 -- cargo build'"
other "$HOME/my kit" "$Q" 'eval make' ''   # eval would split the path
}

# --- the allow rules in the README match what the guard writes for these commands, and nothing else. (A `*` stands for any text; a rule
# that ends in " *" also matches the command without arguments: code.claude.com/docs/en/permissions.)
readme() {
mkdir -p "$T/shop/.git"; RULES="$(sed -n 's/^  "Bash(\(.*heavy-lock run.*\))",*$/\1/p' "$REPO/README.md")"
ruled() { local r c="$1"; while IFS= read -r r; do [ -n "$r" ] || continue; case "$c" in ${r//\$/\\$}) return 0 ;; esac; [ "$c" != "${r% \*}" ] || return 0; done <<<"$RULES"; return 1; }
for c in 'npm test' 'npm test -- --coverage' 'cargo build' 'cargo build --release'; do
  hook "cd $T/shop && $c"; got="$(suggested)"; got="${got#"cd $T/shop && "}"
  if [ -n "$got" ] && ruled "$got"; then pass "README: an allow rule covers the wrapped form of: $c"; else fail "README: an allow rule covers the wrapped form of: $c" "[$got] rules: $RULES"; fi
  ruled "$c" && fail "README: these rules are only for the wrapped form: $c" "$RULES" || pass "README: these rules are only for the wrapped form: $c"
done
for c in "$HL -n test-shop -- rm -rf x" "$HL -n x -- rm x -- npm test" "$HL -n build -w 6 -- cargo run"; do ruled "$c" && fail "README: no rule covers: $c" "$RULES" || pass "README: no rule covers: $c"; done
}

# --- fail open
fail_open() {
try() { local name="$1"; shift; OUT="$("$@" 2>&1)"; RC=$?; if [ $RC = 0 ] && [ -z "$OUT" ]; then pass "$name"; else fail "$name" "rc=$RC $OUT"; fi; }
raw() { printf '%s' "$1" | "$BASH_BIN" "$HOOK"; }
try "empty input" raw ''
try "not JSON" raw 'npm test build'
try "no command field" raw '{"tool_name":"Read","tool_input":{"file_path":"build"}}'
try "truncated JSON" raw '{"tool_input":{"command'
nohl() { chmod -x "$KIT/bin/heavy-lock"; hook 'npm test'; chmod +x "$KIT/bin/heavy-lock"; printf '%s' "$OUT"; return "$RC"; }; try "no heavy-lock in the kit home" nohl
mkdir "$T/bin"; printf '#!/bin/sh\necho broken >&2; exit 2\n' >"$T/bin/perl"; chmod +x "$T/bin/perl"
badperl() { json 'npm test' | PATH="$T/bin:$PATH" "$BASH_BIN" "$HOOK"; }; try "perl failing with exit 2 is not a denial" badperl
}

side exact one_word inside own_path hints heavy_1 heavy_2 heavy_3 endless small light_1 light_2 no_command opt_out other_homes readme fail_open

# --- speed: best of 5 (load on the machine only ever adds time)
alone "$T"; SLOW=$(slowness 5)
json "$(printf 'cat > f <<EOF\n%s\nEOF\ncargo build' "$(for i in $(seq 1 400); do echo "line $i: \"npm test\" and \$(cargo build) it's a long here-document"; done)")" >"$T/big.json"
json 'cd sub && npm run gate 2>&1 | tail -5' >"$T/small.json"
for f in small big; do
  best=$(for i in 1 2 3 4 5; do perl -MTime::HiRes=time -e 'my $t = time; system("\"$ARGV[0]\" \"$ARGV[1]\" <$ARGV[2] 2>/dev/null"); print $? >> 8, " ", int(1000 * (time - $t)), "\n"' "$BASH_BIN" "$HOOK" "$T/$f.json"; done | sort -k2n | head -1)
  if [ "${best% *}" = 2 ] && [ "${best#* }" -lt $((100 * SLOW)) ]; then pass "speed ($f): <$((100 * SLOW)) ms"; else fail "speed ($f): <$((100 * SLOW)) ms" "$best"; fi
  echo "# speed ($f, $(wc -c <"$T/$f.json" | tr -d ' ') bytes): ${best#* } ms"
done

finish

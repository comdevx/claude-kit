#!/bin/bash
# PreToolUse hook (Bash): a heavy command (full test suite, full e2e run, compile, image build, video encode) must go
# through bin/heavy-lock of the kit, the machine-wide queue. An unwrapped one is denied (exit 2, stderr goes to the
# model) with the wrapped command to run instead, or with a general instruction when no exact rewrite is certain.
#
# Allowed: commands already under heavy-lock (any copy of it, whatever its path), type checks without output, test runs
# limited to a few files or a test name, --version/--help/--list/dry runs, text that only mentions a tool (quoted
# strings, comments, here-documents, ssh), and anything prefixed with HEAVY_GUARD_OFF=1 (also after `export HEAVY_GUARD_OFF=1` earlier in the command).
# Off for good: HEAVY_GUARD_OFF=1 in the environment of Claude Code, e.g. under "env" in settings.json.
# Never told to queue: processes that do not end (dev servers, watchers, `compose up` in the foreground), because they
# would hold the queue for their whole life. npm/pnpm/yarn/bun scripts are looked up in package.json for this; one that
# may end in a server, or that calls heavy-lock itself, is allowed.
# Fails open: anything this parser or `bash -n` does not understand, a missing perl or heavy-lock, never blocks. Needs no jq.
# macOS and Linux; on Windows (Git Bash) there is no queue, so everything is allowed.
# Accepted gap: a script whose name does not promise an end (`npm run deploy`) passes when an unknown program follows
# its heavy step, because that program could be a server.
# Not seen (a guardrail against forgetting, not a sandbox): heavy work inside script files (`bash build.sh`,
# `make deploy`), `cargo run`, commands run inside containers (`container exec`) and names built from variables.
case "${CLAUDE_KIT_OS:-}:$OSTYPE" in windows:*) exit 0 ;; macos:*|linux:*) ;; *:msys*|*:cygwin*) exit 0 ;; esac # (the first for tests)
[ "${HEAVY_GUARD_OFF:-}" = 1 ] && exit 0
[ -n "${HEAVY_LOCK_HELD:-}" ] && exit 0
input="$(cat 2>/dev/null)" || exit 0
# Fast exit: most commands contain none of these words. Package managers are here because a script can have any name.
case "$input" in
  *npm*|*yarn*|*bun*|*npx*|*pnpx*) ;;
  *test*|*build*|*jest*|*mocha*|*jasmine*|*karma*|*ava*|*spec*|*pest*|*phpunit*|*bats*|*tox*|*nox*|*playwright*|*cypress*) ;;
  *tsc*|*tsgo*|*webpack*|*rollup*|*cargo*|*cross*|*xcode*|*gradle*|*mvn*|*make*|*ninja*|*bazel*|*dotnet*|*compile*|*turbo*|*nx*|*lerna*|*bake*) ;;
  *ffmpeg*|*HandBrake*|*remotion*|*x264*|*x265*|*av1*|*Av1*|*aomenc*|*rav1e*) ;;
  *) exit 0 ;;
esac
KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 0
[ -x "$KIT_ROOT/bin/heavy-lock" ] || exit 0

read -r -d '' GUARD <<'PERL'
use strict; use warnings;
my $root = shift; my $input = do { local $/; <STDIN> } // "";
$SIG{ALRM} = sub { exit 0 }; alarm(($ENV{CLAUDE_KIT_GUARD_LIMIT} // "") =~ /^([1-9]\d{0,3})$/ ? $1 : 2); # never hang a tool call (the variable is for tests on a busy machine)

sub jstr { # decoded value of the first JSON string at key $_[1]
  my ($j, $k) = @_; return undef unless $j =~ /"\Q$k\E"\s*:\s*"/g;
  my %e = (n => "\n", t => "\t", r => "\r", b => "\b", f => "\f"); my $o = "";
  while (1) {
    if ($j =~ /\G([^"\\]+)/gc) { $o .= $1; }
    elsif ($j =~ /\G\\u([0-9a-fA-F]{4})/gc) {
      my $c = hex $1;
      $c = 0x10000 + (($c & 0x3ff) << 10) + (hex($1) & 0x3ff) if ($c & 0xfc00) == 0xd800 && $j =~ /\G\\u([dD][c-fC-F][0-9a-fA-F]{2})/gc;
      my $u = chr $c; utf8::encode($u); $o .= $u;
    }
    elsif ($j =~ /\G\\(.)/gcs) { $o .= $e{$1} // $1; }
    else { return $o; }
  }
}

# ---------------------------------------------------------------- shell parsing
# parse(text) -> simple commands, each a list of words {t => text without quotes, p => offset, e => end offset}.
# unsure() gives up on the whole command, which allows it.
sub unsure { exit 0 }
my $DQ = qr/"(?:[^"\\]|\\.)*"/s; my $SQ = qr/'[^']*'/;
my $PARAM = qr/\$\{(?:[^{}'"\\`]|\\.|$SQ|$DQ|\{[^{}]*\})*\}/s;
my $PATTERN = qr/\(?(?:[^()'"\\]|\\.|$SQ|$DQ|\([^()]*\))+\)/s; # of a case branch
my $KEYWORD = qr/^(?:if|then|elif|else|do|while|until|!|\{|time)$/;
our ($S, @CMDS, %FUNC, $HL);
sub scan {
  my $term = shift; my (@w, $cur, $start, $redir, @here, $case, $pat); $case = 0;
  my $endw = sub {
    if (defined $cur) {
      if (!$redir) { push @w, {t => $cur, p => $start, e => pos($S)}; }
      elsif ($redir =~ /^<<-?$/) { push @here, [$cur, $redir eq "<<-"]; }
      undef $redir;
      if (@w == 1 && $w[0]{t} eq "esac" && $case) { $case--; }
      elsif (@w >= 3 && $w[-1]{t} eq "in" && $w[-3]{t} eq "case" && !grep { $_->{t} !~ $KEYWORD } @w[0 .. $#w - 3]) { $case++; $pat = 1; @w = (); }
    }
    undef $cur;
  };
  my $endc = sub {
    $endw->(); unsure() if @w && $w[0]{t} eq "case"; # `in` on another line
    push @CMDS, [@w] if @w; @w = (); undef $redir;
  };
  my $first = sub { !defined $cur && !grep { $_->{t} !~ $KEYWORD } @w }; # at the start of a command?
  my $add = sub { my ($s, $len) = @_; $start = pos($S) - $len unless defined $cur; $cur = ($cur // "") . $s; };
  my $sub = sub { # $( ) or backticks inside a word: its commands are commands too
    my ($t, $len) = @_; $add->("", $len); scan($t); $cur .= "\$()";
  };
  while (pos($S) < length $S) {
    if ($pat) { # between `in` or `;;` and the end of a branch pattern
      $S =~ /\G(?:\s+|#[^\n]*)+/gc; $pat = 0;
      if ($S =~ /\G(?=esac(?![\w-]))/gc) { next; }
      $S =~ /\G$PATTERN/gc or unsure(); next;
    }
    if ($term && $S =~ /\G\Q$term\E/gc) { pos($S)--; $endc->(); pos($S)++; return; }
    if ($first->() && $S =~ /\G\[\[\s/gc) { $S =~ /\G(?:[^\]'"\\]|\\.|$SQ|$DQ|\](?!\]))*\]\]/gcs or unsure(); $add->("[[", 0); }
    elsif ($first->() && $S =~ /\G\(\(/gc) { $S =~ /\G.*?\)\)/gcs or unsure(); $add->("((", 0); }
    elsif ($S =~ /\G([^\s'"\\`\$;&|()<>#]+)/gc) { $add->($1, length $1); }
    elsif ($S =~ /\G\\\n/gc) { }
    elsif ($S =~ /\G\\(.)/gcs) { $add->($1, 2); }
    elsif ($S =~ /\G\$'((?:[^'\\]|\\.)*)'/gcs) { my ($t, $l) = ($1, length($1) + 3); $t =~ s/\\n/\n/g; $t =~ s/\\(.)/$1/gs; $add->($t, $l); }
    elsif ($S =~ /\G'([^']*)'/gc) { $add->($1, length($1) + 2); }
    elsif ($S =~ /\G"/gc) {
      $add->("", 1); my $closed;
      while (pos($S) < length $S) {
        if ($S =~ /\G([^"\\`\$]+)/gc) { $cur .= $1; }
        elsif ($S =~ /\G\\(.)/gcs) { $cur .= $1; }
        elsif ($S =~ /\G"/gc) { $closed = 1; last; }
        elsif ($S =~ /\G\$\(\(.*?\)\)/gcs) { $cur .= "0"; }
        elsif ($S =~ /\G\$\(/gc) { $sub->(")", 2); }
        elsif ($S =~ /\G`/gc) { $sub->("`", 1); }
        elsif ($S =~ /\G(\$\{(?:[^{}"\\`]|\\.|$DQ|\{[^{}]*\})*\})/gcs) { $cur .= $1; }
        elsif ($S =~ /\G\$\{/gc) { unsure(); }
        else { $S =~ /\G(.)/gcs; $cur .= $1; }
      }
      unsure() unless $closed;
    }
    elsif ($S =~ /\G\$\(\(.*?\)\)/gcs) { $add->("0", $+[0] - $-[0]); }
    elsif ($S =~ /\G\$\(/gc) { $sub->(")", 2); }
    elsif ($S =~ /\G`/gc) { $sub->("`", 1); }
    elsif ($S =~ /\G($PARAM)/gc) { $add->($1, length $1); }
    elsif ($S =~ /\G\$\{/gc) { unsure(); }
    elsif ($S =~ /\G\$/gc) { $add->("\$", 1); }
    elsif ($S =~ /\G#/gc) { if (defined $cur) { $cur .= "#"; } else { $S =~ /\G[^\n]*/gc; } }
    elsif ($S =~ /\G[<>]\(/gc) { $sub->(")", 2); }
    elsif ($S =~ /\G(&>>?|<<<|<<-?|<>|>>|>\||[<>]&?)/gc) {
      my $r = $1; pos($S) -= length $r;
      if (defined $cur && $cur =~ /^\d+$/) { undef $cur; } # 2>
      $endw->(); pos($S) += length $r; $redir = $r;
    }
    elsif ($S =~ /\G\(/gc) {
      if (defined $cur && $cur =~ /=$/) { my $n = @CMDS; scan(")"); splice @CMDS, $n; } # array literal
      elsif ($S =~ /\G\s*\)/gc) { pos($S)--; $endw->(); pos($S)++; $FUNC{$w[-1]{t}} = 1 if @w; @w = (); } # name() { ...; }
      elsif (defined $cur || @w && !$first->()) { unsure(); } # a glob pattern, not a subshell
      else { pos($S)--; $endc->(); pos($S)++; scan(")"); }
    }
    elsif ($S =~ /\G\n/gc) {
      pos($S)--; $endc->(); pos($S)++;
      for my $h (splice @here) {
        my ($d, $tabs) = @$h; my $end;
        while (pos($S) < length $S && $S =~ /\G([^\n]*)(?:\n|\z)/gc) {
          my $l = $1; $l =~ s/^\t+// if $tabs; if ($l eq $d) { $end = 1; last; }
        }
        # (a here-document without its last line runs to the end of the text, as in the shell)
      }
    }
    elsif ($S =~ /\G(;;&?|;&)/gc) { my $l = length $1; pos($S) -= $l; $endc->(); pos($S) += $l; $pat = 1 if $case; }
    elsif ($S =~ /\G\)/gc) { unsure(); }
    elsif ($S =~ /\G[;&|]/gc) { pos($S)--; $endc->(); pos($S)++; }
    elsif ($S =~ /\G\s/gc) { pos($S)--; $endw->(); pos($S)++; }
    else { $S =~ /\G./gcs; }
  }
  unsure() if $term; # unclosed
  $endc->();
}
sub parse { local $S = shift; local @CMDS = (); pos($S) = 0; scan(""); return @CMDS; }

# ---------------------------------------------------------------- classification
# A heavy job is {what, kind (build|test|tsc|video), w (weight), bg}; "endless" = does not end by itself; undef = light.
sub job { my ($what, $kind, $w, $bg) = @_; return {what => $what, kind => $kind, w => $w, bg => $bg}; }
sub build { job($_[0], "build", $_[1] // 4) }
sub suite { job("a full test suite ($_[0])", "test", 4) }
sub e2e { job("a full e2e run ($_[0])", "test", 4) }
sub rel { my ($d, $p) = @_; $p =~ s/^~(?=\/|$)/$ENV{HOME}/; $p =~ /^\// ? $p : "$d/$p" }
sub slurp { my $f = shift; -f $f && -s _ < 200_000 or return ""; open(my $h, "<", $f) or return ""; local $/; return <$h> // ""; }
sub subcommand { # words from the first one that is not an option; $_[0] = regex of options that take a value
  my ($v, @a) = @_; while (@a && $a[0] =~ /^[-+]/) { my $o = shift @a; shift @a if $o =~ /^(?:$v)$/; } return @a;
}

my %VAL = map { $_ => 1 } qw(--reporter --reporters --project --pool --maxWorkers --minWorkers --max-workers --environment
  --shard --retry --retries --bail --testTimeout --coverageDirectory --outputFile --rootdir -n --numprocesses -p -o --timeout
  --cov --cov-report --durations --maxfail --max-failures --tb -W -w --jobs -j --workers --test-reporter
  --test-reporter-destination --test-concurrency --test-timeout --env-file --log-level --logger --output --trace
  --repeat-each --global-timeout --grep-invert -gv --browser);
my %FILEVAL = map { $_ => 1 } qw(--config -c --root --require -r --import --loader --tsconfig --config-file --setupFiles);
sub narrow { # do the arguments select a few spec files or tests, not the whole suite?
  my @a = @_; my $n = 0;
  while (@a) {
    my $a = shift @a;
    return 1 if $a =~ /^(-t|-g|-k|--grep|--testNamePattern|--testPathPatterns?|--test-name-pattern|--filter|--changed|--only-?[cC]hanged|--lf|--last-failed)(=|$)/;
    if ($a =~ /^-/) { shift @a if @a && ($FILEVAL{$a} || $VAL{$a} && $a[0] !~ /::|\.([cm]?[jt]sx?|py|rb|php|bats|dart)$/); next; }
    next if $a =~ /^\.{0,2}\/?((src|tests?|__tests__|specs?|e2e|packages|apps)\/?)?$/ || $a =~ /^\d+$/
      || $a =~ /\*\*|\.\.\.|(^|\/)\*[^\/]*$/; # everything below a directory
    $n++;
  }
  return $n > 0 && $n <= 5;
}
sub compose { return subcommand('-f|--file|-p|--project-name|--profile|--env-file|--project-directory|--progress|--ansi|--parallel|--cwd', @_); }

sub endless { # servers, watchers, interactive tools
  my ($b, @o) = @_; my ($s) = grep { !/^-/ } @o; $s //= "";
  return 1 if grep { /^--(watch|watchAll|watch-all|ui|continuous|hot)(=true)?$/ } @o;
  return 1 if $b =~ /^(tsc|tsgo|vue-tsc|vite|vitest|rollup|webpack|mocha|ava|tsup|babel|sass|postcss|tailwindcss)$/ && grep { $_ eq "-w" } @o;
  return 1 if $b =~ /^(nodemon|ts-node-dev|tsnd|http-server|live-server|serve|browser-sync|webpack-dev-server|start-storybook|uvicorn|gunicorn|watchexec|entr|watch|json-server|concurrently)$/;
  return $s !~ /^(build|optimize)$/ if $b eq "vite";
  return $s =~ /^(watch|dev)$/ if $b eq "vitest";
  return $s =~ /^(dev|start|serve|server|preview|develop|watch|studio|web|ios|android)$/
    if $b =~ /^(next|nuxt|nuxi|astro|remix|gatsby|ng|expo|storybook|vinxi|react-scripts|tauri|webpack|wrangler|tsx|cargo|remotion|trunk|parcel|mdbook|docusaurus)$/;
  return grep { /(^|:)(dev|start|serve|watch|preview)$/ } @o if $b =~ /^(turbo|nx|lerna)$/;
  return $s =~ /^(run|serve|dev|watch|start|up|server)$/ || grep { /^(run|serve|dev|watch|start|up|server)([-_].*)?$/ } @o if $b =~ /^g?make$/;
  return $s eq "open" || $s eq "codegen" || $s eq "show-report" || $s eq "test" && grep { $_ eq "--debug" } @o if $b =~ /^(playwright|cypress)$/;
  return $s eq "start" && !grep { $_ eq "--single-run" } @o if $b eq "karma";
  return $s =~ /^(run|watch)$/ if $b =~ /^(flutter|dotnet)$/;
  return grep { /(^|:)(bootRun|run|spring-boot:run)$/ || $_ eq "-t" } @o if $b =~ /^(gradlew?|mvnw?)$/;
  if ($b =~ /-compose$/ || $b =~ /^(docker|podman|nerdctl)$/ && $s eq "compose") {
    my @c = $b =~ /-compose$/ ? @o : @o; shift @c while $b !~ /-compose$/ && @c && $c[0] ne "compose"; shift @c if $b !~ /-compose$/;
    my ($v, @r) = compose(@c); $v //= "";
    return $v eq "watch" || $v eq "up" && !grep { /^(-d|--detach|--wait)$/ } @r;
  }
  return 1 if $b eq "ffmpeg" && " @o " =~ / -f (avfoundation|flv) | -stream_loop -1 /;
  return 0;
}

sub script { # text of a package.json script, "" if package.json or the script does not exist
  my ($d, $n) = @_; my $j = slurp(package_dir($d) . "/package.json");
  return "" unless $j =~ /"scripts"\s*:\s*\{((?:[^"{}]|"(?:[^"\\]|\\.)*")*)\}/;
  return jstr($1, $n) // "";
}
sub package_dir { my $d = shift; $d =~ s/\/[^\/]*$// while $d =~ /\// && !-f "$d/package.json"; return $d; } # nearest one, like npm
sub run_script { # $known: the script is in the package.json of $dir (not in some other workspace)
  my ($dir, $n, $depth, $known, @extra) = @_; shift @extra if @extra && $extra[0] eq "--";
  return "endless" if $n =~ /^(dev|start|serve|server|preview|watch|storybook|studio|open)([:_-]|$)|[:_-]watch([:_-]|$)/;
  my $text = $known ? script($dir, $n) : "";
  if ($text ne "") {
    return undef if $depth > 3 || $text =~ /heavy-lock/;
    my $q = join " ", $text, map { my $x = $_; $x =~ s/'/'\\''/g; "'$x'" } @extra;
    my ($j, $endless, $open) = analyze($q, package_dir($dir), $depth + 1);
    return "endless" if $endless;
    # after the heavy step an unknown program runs: a server? Only names that promise an end are certain
    return $j if $j && (!$open || $n =~ /^(test|build|e2e|check|verify|ci|gate|validate|compile|release|bundle|prepare|prepublish\w*|all)([:_-]|$)/);
    return undef if $j;
    # nothing recognized: only a script that hands over to a script file can still be heavy, unless that file queues itself
    return undef unless $n =~ /^(test|build|e2e|test:e2e|e2e:all|test:all)$/ && $text =~ /([\w.\/-]+\.(?:sh|[cm]?js|ts|py))\b/;
    return undef if slurp(rel(package_dir($dir), $1)) =~ /heavy-lock/;
  }
  return undef if $n !~ /^(test|build|e2e)([:_-]|$)/ || $n =~ /[:_-](ui|lint|types?|typecheck|clean|serve|server|preview|report|debug|dev|update|setup|storybook)([:_-]|$)/ || narrow(@extra);
  return $n =~ /^build/ ? build("a build (script '$n')") : $n =~ /e2e/ ? e2e("script '$n'") : suite("script '$n'");
}
sub tsc { # only a compile that is known to write output; everything else is a type check
  my ($b, $dir, @a) = @_; return undef if $b ne "tsc" && $b ne "tsgo" && $b ne "vue-tsc";
  return undef if grep { /^(--noEmit|--init|-v|--showConfig|--clean)$/ } @a;
  my ($solution, $file) = (0, "tsconfig.json");
  while (@a) { my $o = shift @a; if ($o =~ /^(-p|--project)$/) { $file = shift(@a) // return undef; } elsif ($o =~ /^(-b|--build)$/) { $solution = 1; } elsif ($o !~ /^-/) { return undef unless $solution; $file = $o; } }
  $file = rel($dir, $file); $file .= "/tsconfig.json" if -d $file; my $c = slurp($file);
  return undef if $c =~ /"noEmit"\s*:\s*true/ || $c !~ ($solution ? qr/"(outDir|references)"\s*:/ : qr/"outDir"\s*:/);
  return job("a TypeScript compile ($b)", "tsc", 2);
}

sub classify { # base command, directory, depth, arguments
  my ($b, $dir, $depth, @a) = @_;
  my @own = @a; for my $i (0 .. $#own) { if ($own[$i] eq "--") { $#own = $i - 1; last; } }
  return undef if grep { /^(--version|--help|-h|--dry-run|--list|--listTests|--collect-only|--co|--showConfig|--show-config)$/ } @own;
  return undef if $b !~ /^(ctest|mvnw?|make|gmake)$/ && grep { $_ eq "-V" } @own;
  return "endless" if endless($b, @own);
  my @pos = grep { !/^-/ } @own; my $s = $pos[0] // "";

  if ($b =~ /^(npm|pnpm|yarn|bun)$/) {
    my $known = 1; my @r = @a;
    my $option = sub { # an option of the package manager itself, with its value
      my $o = shift @r;
      if ($o =~ /^(--prefix|-C|--cwd|--dir)(?:=(.*))?$/) { $dir = rel($dir, $2 // shift(@r) // "."); }
      elsif ($o =~ /^(--filter|-F|--workspace)(=.*)?$/ || $o eq "-w" && $b eq "npm") {
        my $v = $2 ? substr($2, 1) : shift(@r) // "";
        if ($o !~ /^(--filter|-F)/ && -f rel($dir, $v) . "/package.json") { $dir = rel($dir, $v); } else { $known = 0; }
      }
      elsif ($o =~ /^(-r|--recursive|--workspaces|-ws)$/) { $known = 0; }
    };
    $option->() while @r && $r[0] =~ /^-/;
    my $c = shift(@r) // return undef;
    if ($c =~ /^(exec|dlx|x)$/) {
      while (@r && $r[0] =~ /^-/) { my $o = shift @r; last if $o eq "--"; return undef if $o eq "-c"; shift @r if $o =~ /^(-p|--package|-w|--workspace)$/; }
      return @r ? classify(base(shift @r), $dir, $depth, @r) : undef;
    }
    return narrow(@r) ? undef : suite("bun test") if $b eq "bun" && $c eq "test";
    return undef if $b eq "bun" && $c eq "build";
    my $n = $c;
    if ($c =~ /^(run|run-script|rum)$/) { $option->() while @r && $r[0] =~ /^-/; $n = shift(@r) // return undef; }
    elsif ($c =~ /^(t|tst|test)$/) { $n = "test"; }
    elsif ($b eq "npm") { return undef; }
    elsif (!$known || script($dir, $n) eq "") { # pnpm vitest, yarn tsc: the binary; else maybe a script of another package
      return undef if $n =~ /^(install|i|ci|add|remove|why|list|ls|config|store|update|up|info|audit|link|pack|publish|create|init)$/;
      my $j = classify(base($n), $dir, $depth, @r); return $j if $j;
    }
    if ($b eq "npm") { # npm reads options up to `--` itself; only words and what follows `--` reach the script
      my @pass; while (@r) { if ($r[0] eq "--") { shift @r; push @pass, @r; last; } if ($r[0] =~ /^-/) { $option->(); } else { push @pass, shift @r; } }
      @r = @pass;
    }
    return run_script($dir, $n, $depth, $known, @r);
  }
  if ($b =~ /^(run-s|run-p|npm-run-all)$/) {
    my $top; for my $n (@pos) { next if $n =~ /[*{\s]/; my $j = run_script($dir, $n, $depth + 1, 1) or next; return $j unless ref $j; $top = $j if !$top || $j->{w} > $top->{w}; }
    return $top;
  }
  if ($b =~ /^(vitest|jest|ava|mocha|jasmine|karma)$/) {
    shift @a if $b eq "vitest" && @a && $a[0] eq "run" or $b eq "karma" && @a && $a[0] eq "start";
    return undef if $b eq "vitest" && $s =~ /^(list|related|init|bench)$/ || $b eq "jest" && grep { $_ eq "-o" } @a;
    return narrow(@a) ? undef : suite($b);
  }
  if ($b eq "node") {
    return undef unless grep { $_ eq "--test" } @own;
    return narrow(grep { $_ ne "--test" } @a) ? undef : suite("node --test");
  }
  if ($b eq "playwright") { shift @a while @a && $a[0] ne "test"; shift @a; return $s ne "test" || narrow(@a) ? undef : e2e("playwright"); }
  if ($b eq "cypress") {
    for my $i (0 .. $#own) { my ($v) = $own[$i] =~ /^--spec(?:=(.*))?$/s or next; $v //= $own[$i + 1] // ""; return undef if narrow(split /,/, $v); }
    return $s eq "run" ? e2e("cypress") : undef;
  }
  return tsc($b, $dir, @own) if $b =~ /^(tsc|tsgo|vue-tsc)$/;
  return $s eq "build" ? build("a $b build") : undef if $b =~ /^(next|vite|nuxt|nuxi|astro|remix|gatsby|ng|expo|tauri|wasm-pack|trunk|storybook|vinxi|parcel|react-scripts)$/;
  return build("a $b build") if $b =~ /^(webpack|electron-builder)$/;
  return @own ? build("a rollup build") : undef if $b eq "rollup";
  if ($b =~ /^(turbo|nx|lerna)$/) {
    my @r = subcommand('--cwd|--filter|-F|--scope', @a); my $v = shift(@r) // ""; my @tasks;
    if ($v =~ /^(build|test|e2e|compile)$/) { push @tasks, $v; }
    elsif ($v eq "run") {
      while (@r) { my $x = shift @r; last if $x eq "--"; if ($x =~ /^(--filter|-F|--cwd|--scope|--concurrency)$/) { shift @r; } elsif ($x !~ /^-/) { push @tasks, $b eq "nx" ? (split /:/, $x)[1] // "" : $x; } }
    }
    elsif ($v =~ /^(run-many|affected)$/) {
      my $on = 0; for (@r) { if (/^(?:-t|--targets?)(?:=(.*))?$/) { $on = !defined $1; push @tasks, split /,/, $1 if defined $1; } elsif (/^-/) { $on = 0; } elsif ($on) { push @tasks, split /,/; } }
    }
    return undef unless grep { /^(build|test|e2e|compile)([:_-]|$)/ } @tasks;
    return (grep { /^(build|compile)/ } @tasks) ? build("a workspace build ($b)") : suite($b);
  }

  if ($b =~ /^(cargo|cross)$/) {
    ($s) = subcommand('--manifest-path|--color|--config|-Z|-C', @own); $s //= "";
    return undef unless $s =~ /^(build|b|test|t|check|c|clippy|bench|nextest|install|doc|rustc|llvm-cov|tarpaulin|zigbuild)$/;
    return build("a Rust compile ($b $s)", 6);
  }
  return $s eq "build" || $s eq "test" && (grep { /\.\.\./ } @own) ? build("a Go compile (go $s)") : undef if $b eq "go";
  return $s =~ /^(build|test|publish|pack|msbuild|rebuild)$/ ? build("a .NET compile (dotnet $s)", 4) : undef if $b eq "dotnet";
  return build("an MSBuild compile") if $b eq "msbuild";
  return $s =~ /^(build|test)$/ ? build("a Swift compile (swift $s)", 6) : undef if $b eq "swift";
  if ($b eq "xcodebuild") { return (!@own || grep { /^-(list|version|show\w+|exportArchive|checkFirstLaunchStatus|runFirstLaunch|license)$/ } @own) ? undef : build("an Xcode build", 6); }
  if ($b =~ /^g?make$/) {
    my @t = grep { !/=/ && !/^\d+$/ } @pos;
    for my $i (0 .. $#own) { @t = grep { $_ ne ($own[$i + 1] // "") } @t if $own[$i] =~ /^-[CfIoW]$/; }
    return undef if grep { /^(-n|-q|-p|--just-print|--question)$/ } @own;
    return (!@t || grep { /^(all|build|tests?|check|release|e2e|compile|dist|bundle)([-_:]|$)/ } @t) ? build("a make build", 6) : undef;
  }
  return (grep { /^(-n|-t)$/ } @own) ? undef : build("a ninja build", 6) if $b eq "ninja";
  return (grep { $_ eq "--build" } @own) ? build("a CMake build", 6) : undef if $b eq "cmake";
  return (grep { /^(-N|--show-only.*)$/ } @own) || narrow(map { /^-[RL]$/ ? "-k" : $_ } grep { /^-[RL]$/ } @own) ? undef : suite("ctest") if $b eq "ctest";
  return $s eq "compile" || $s eq "test" ? build("a meson build", 6) : undef if $b eq "meson";
  return $s =~ /^(build|test|coverage)$/ ? build("a Bazel build", 6) : undef if $b =~ /^bazel(isk)?$/;
  if ($b =~ /^gradlew?$/) {
    my @t = @own; my @g; while (@t) { my $x = shift @t; if ($x =~ /^(-x|-p|-b|-I|-g|--exclude-task|--project-dir|--tests)$/) { shift @t; } elsif ($x !~ /^-/) { push @g, $x; } }
    return (grep { /(^|:)(build|test|check|assemble|bundle|compile|install|connected)(?![a-z])/ } @g) ? build("a Gradle build", 6) : undef;
  }
  if ($b =~ /^mvnw?$/) {
    my @t = @own; my @g; while (@t) { my $x = shift @t; if ($x =~ /^(-pl|-f|-P|-s|-rf|-T)$/) { shift @t; } elsif ($x !~ /^-/) { push @g, $x; } }
    return (grep { /^(package|install|test|verify|compile|deploy)$/ } @g) ? build("a Maven build") : undef;
  }
  return $s =~ /^(build|test)$/ && !($s eq "test" && narrow(@a[1 .. $#a])) ? build("a Flutter/Dart compile") : undef if $b eq "flutter";

  if ($b =~ /^(pytest|py\.test)$/) { return narrow(@a) ? undef : suite("pytest"); }
  if ($b =~ /^python[\d.]*$/) {
    return undef unless ($own[0] // "") eq "-m"; my ($m, @r) = @a[1 .. $#a];
    return classify("pytest", $dir, $depth, @r) if ($m // "") eq "pytest";
    return ($m // "") eq "unittest" && (!@r || $r[0] eq "discover") ? suite("unittest") : undef;
  }
  return $s =~ /^(list|l)$/ ? undef : suite($b) if $b =~ /^(tox|nox)$/;
  return narrow(@a) ? undef : suite($b) if $b =~ /^(phpunit|pest|rspec|bats)$/;
  if ($b =~ /^(rails|rake|mix|deno|php)$/) {
    shift @a if $b eq "php" && @a && $a[0] =~ /(^|\/)artisan$/;
    return undef unless ($a[0] // "") eq "test"; return narrow(@a[1 .. $#a]) ? undef : suite("$b test");
  }

  if ($b =~ /^(docker|podman|container|container-compose|docker-compose|podman-compose|buildah|nerdctl)$/) {
    my @r = @own; # only the subcommand counts: `compose exec web npm run build` works inside a container
    if ($b !~ /-compose$/) {
      @r = subcommand('--context|-c|-H|--host|--config|-l|--log-level|--connection|--url|--root|--storage-driver', @r);
      @r = subcommand('--builder', @r[1 .. $#r]) if @r && $r[0] =~ /^(image|buildx|builder)$/;
      my $v = shift(@r) // "";
      return build("an image build ($b)", 6) if $v =~ /^(build|bake|bud)$/;
      return undef unless $v eq "compose";
    }
    my ($v, @o) = compose(@r); $v //= "";
    return $v eq "build" || $v eq "up" && (grep { /^(--build|-b)$/ } @o) ? build("an image build ($b)", 6) : undef;
  }

  if ($b eq "ffmpeg") {
    my $out = $own[-1] // ""; my $all = " @own ";
    return undef if @own > 1 && $own[-2] eq "-i"; # no output file: only prints what the input is
    return undef unless $out =~ /\.(mp4|m4v|mov|mkv|webm|avi|ts|m3u8|mpg|flv)$/i && $all =~ / -i /;
    return undef if $all =~ / -(c|codec|c:v|codec:v|vcodec)(:v:?\d*)? copy / || $all =~ / -vn / || $all =~ / -(frames:v|vframes) 1 /;
    return job("a video encode (ffmpeg)", "video", 4, 1);
  }
  return job("a video encode ($b)", "video", 4, 1) if $b =~ /^(HandBrakeCLI|x264|x265|av1an|SvtAv1EncApp|aomenc|rav1e)$/ && @own;
  return $s =~ /^(render|renderMedia)$/ ? job("a video render (remotion)", "video", 4, 1) : undef if $b eq "remotion";
  return undef;
}
sub base { my $c = shift; $c =~ s/@[\w.^~-]+$// if $c !~ /^@/; $c =~ s/.*\///; $c }

# Programs that surely end; anything else after a heavy step might be a server.
my $ENDS = qr/^(echo|printf|true|false|test|\[|\[\[|exit|cd|export|set|cat|grep|sed|awk|head|tail|ls|cp|mv|rm|mkdir|touch|chmod|tar|zip|gzip|rimraf|cpx|copyfiles|shx
  |eslint|prettier|biome|stylelint|tsc|tsgo|vue-tsc|svelte-check|svelte-kit|esbuild|tsup|size-limit|publint|attw|vitest|jest|mocha|ava|playwright|npm|pnpm|yarn|prisma|drizzle-kit|postcss|tailwindcss|esac|fi|done|\})$/x;

my $MOVES = qr/^(HOME=|PATH=(?!.*\$\{?PATH\b))/s; # an assignment that takes away the directories heavy-lock needs
sub movable { # do these assignments mean the same as arguments of env, and stand right in front of the command?
  my ($text, $at, @set) = @_; my $all = substr($text, $set[0]{p}, $at - $set[0]{p}); return 0 if $all =~ /\+=/ || $all =~ /\n/;
  my %name = map { $_->{t} =~ /^(\w+)/ ? ($1 => 1) : () } @set; return 0 if grep { $name{$_} } $all =~ /\$\{?(\w+)/g; # A=1 PATH=$A
  return 0 if substr($text, $set[-1]{e}, $at - $set[-1]{e}) !~ /^\s+$/; # nohup, exec or a redirection in between
  $all =~ s/$DQ|$SQ//g; return $all =~ m{^[\w\s/.:,\@%+=-]*$};
}
# analyze(shell text, directory, depth, hits, base): (heaviest job, does anything in it run endlessly, does it end in an
# unknown program). Pushes [insert offset or undef, job, directory] to @$hits; $base = offset of the text in the whole
# command, undef if an offset inside it means nothing there (escapes, joined words).
sub analyze {
  my ($text, $dir, $depth, $hits, $base) = @_; my ($top, $endless, $open) = (undef, 0, 0);
  my @c = parse($text);
  CMD: for my $c (@c) {
    my @w = @$c; my @set; # assignments in front of the command
    while (@w) { # what must stay in front of the wrapper: keywords, assignments, exec, nohup (which must cover heavy-lock too)
      my $t = $w[0]{t};
      next CMD if $t eq "HEAVY_GUARD_OFF=1";
      if ($t =~ $KEYWORD) { shift @w; shift @w if $t eq "time" && @w && $w[0]{t} eq "-p"; }
      elsif ($t =~ /^[A-Za-z_]\w*\+?=/) { push @set, shift @w; }
      elsif ($t =~ /^(command|exec|nohup)$/) { next CMD if @w > 1 && $w[1]{t} =~ /^-[vV]$/; shift @w; next CMD if @w && $w[0]{t} =~ /^-/; }
      else { last; }
    }
    next unless @w; my $at = $w[0]{p}; my @t = map { $_->{t} } @w; my $env = "";
    my $spot = sub { defined $base && defined $at ? $base + $at : undef }; # where the wrapper goes, undef if nowhere
    # heavy-lock needs the real PATH and HOME (its queue is there): `PATH=/x make` becomes `heavy-lock run ... -- env PATH=/x make`
    my $moved = grep { $_->{t} =~ $MOVES } @set;
    if ($moved) { ($at, $env) = movable($text, $at, @set) ? ($set[0]{p}, "env ") : (undef, ""); }
    $open = 0;
    if ($t[0] eq "cd" || $t[0] eq "pushd") { $dir = rel($dir, $t[1]) if @t > 1 && $t[1] !~ /[\$`]|^-/; next; }
    if ($t[0] eq "export") { last if grep { $_ eq "HEAVY_GUARD_OFF=1" } @t; next; }
    my $tail = 0; # words cut off behind the command of find -exec and the like
    my $outer = $moved; # the wrapper cannot go inside: a time limit would count the queueing, sudo has another home
    while (@t) { # wrappers that run another program
      my $b = base($t[0]);
      next CMD if $b eq "heavy-lock";
      my $opts = sub { my $v = shift; while (@t && $t[0] =~ /^-/) { my $o = shift @t; last if $o eq "--"; shift @t if $o =~ /^(?:$v)$/; } };
      if ($b eq "env" || $b eq "cross-env") {
        shift @t; next CMD if @t && $t[0] =~ /^(-S|--split-string)/; my @e = @t; $opts->("-u|-C|-P|--unset|--chdir");
        while (@t && $t[0] =~ /^\w+=/) { next CMD if $t[0] eq "HEAVY_GUARD_OFF=1"; shift @t; }
        $#e -= @t; $outer = 1 if grep { /^(-|-\w*i|--ignore-environment)$/ || $_ =~ $MOVES } @e or "@e" =~ /(^| )(-u|--unset)[ =]?(HOME|PATH)( |$)/;
      }
      elsif ($b =~ /^g?timeout$/) { shift @t; $opts->("-k|-s|--signal|--kill-after"); shift @t; $outer = 1; }
      elsif ($b eq "nice") { shift @t; $opts->("-n|--adjustment"); }
      elsif ($b eq "ionice") { shift @t; $opts->("-c|-n|--class|--classdata"); }
      elsif ($b eq "xvfb-run") { shift @t; $opts->("-e|-f|-n|-p|-s|-w|--error-file|--auth-file|--server-num|--xauth-protocol|--server-args|--wait"); }
      elsif ($b eq "taskpolicy") { shift @t; $opts->("-c|-d|-g|-t|-l"); }
      elsif ($b eq "sudo") { shift @t; $opts->("-u|-g|-h|-p|-C|-D|-R|-T|-U|--user|--group|--host|--prompt|--chdir"); shift @t while @t && $t[0] =~ /^\w+=/; $outer = 1; }
      elsif ($b eq "caffeinate") { shift @t; $opts->("-t|-w"); }
      elsif ($b =~ /^(find|fd|parallel)$/) { # the command it runs for every match; of several, the heavy one
        my $from = $b eq "find" ? qr/^-(exec|execdir|ok|okdir)$/ : $b eq "fd" ? qr/^(-x|-X|--exec|--exec-batch)$/ : qr/^\S*parallel$/; my @pick;
        for my $i (0 .. $#t) {
          next unless $t[$i] =~ $from; my $k = $i + 1;
          if ($b eq "parallel") { while ($k < @t && $t[$k] =~ /^-/) { $k += $t[$k] =~ /^(-j|-P|-n|-N|-I|--jobs|--joblog|--delay|--timeout|--retries)$/ ? 2 : 1; } }
          my $end = $k; $end++ while $end < @t && $t[$end] !~ ($b eq "parallel" ? qr/^:::/ : $b eq "find" ? qr/^(;|\+)$/ : qr/^;$/);
          next if $end <= $k; my ($c, @a) = @t[$k .. $end - 1];
          @pick = ($k, $end) if !@pick || ref classify(base($c), $dir, $depth, @a);
        }
        last unless @pick; $tail += @t - $pick[1]; @t = @t[$pick[0] .. $pick[1] - 1]; $outer = 1;
      }
      elsif ($b eq "xargs") { shift @t; $opts->("-n|-P|-I|-L|-s|-J|-R|-S|-a|-d|-E|--arg-file|--delimiter|--max-args|--max-procs"); $outer = 1; }
      elsif ($b =~ /^(nohup|time|stdbuf|arch|unbuffer|setsid)$/) { shift @t; $opts->("-i|-o|-e"); }
      elsif ($b =~ /^(npx|bunx|pnpx)$/) { shift @t; next CMD if "@t" =~ /^(-\S+ )*(-c|--call)\b/; $opts->("-p|--package"); }
      elsif ($b =~ /^(uv|poetry|pipenv|hatch|rye|pdm)$/ && @t > 1 && $t[1] eq "run") { splice @t, 0, 2; $opts->("--with|--python|-p|--group|--extra|--directory|--project"); }
      elsif ($b eq "bundle" && @t > 1 && $t[1] eq "exec") { splice @t, 0, 2; }
      elsif ($b =~ /^(dotenv|dotenvx|doppler|op)$/ && grep { $_ eq "--" } @t) { shift @t while $t[0] ne "--"; shift @t; }
      else { last; }
    }
    next unless @t; my $b = base($t[0]); next if $FUNC{$t[0]}; # a function of that name
    shift @t; my $r;
    my $inner; my $shell = $b =~ /^(ba|z|da|k)?sh$/; # word whose text is shell code; of a shell (or of eval)?
    if ($shell) { # the first word behind the options, if -c is one of them
      my ($k, $code, $check) = (0);
      while ($k < @t && $t[$k] =~ /^[-+]/) {
        my $o = $t[$k++]; last if $o eq "-" || $o eq "--"; if ($o =~ /^--/) { $k++ if $o =~ /^--(rcfile|init-file)$/; next; }
        $code = 1 if $o =~ /^-\w*c/; $check = 1 if $o =~ /^-\w*n/; $k++ if $o =~ /[oO]$/;
      }
      next if $check; # only checks the syntax
      $inner = $w[$k - @t - $tail] if $code && $k < @t;
      if (!$inner) { $open = 1; next; }
    }
    elsif ($b eq "eval" && @t == 1) { $inner = $w[-1 - $tail]; }
    if ($inner || $b eq "eval") {
      next if $depth > 3; my $code = $inner ? $inner->{t} : "@t"; my $o;
      if ($inner && defined $base) {
        my $raw = substr($text, $inner->{p}, $inner->{e} - $inner->{p});
        $o = $base + $inner->{p} + 1 if $raw eq "'$code'" || $raw eq "\"$code\"" && $HL !~ /"/;
        # `eval make` can become `eval heavy-lock run ... -- make`, because eval joins its words; but a shell takes ONE word as code:
        # `bash -c heavy-lock run ... -- make` runs heavy-lock without arguments, and make never
        $o = $base + $inner->{p} if $raw eq $code && !$shell && $HL !~ /"/;
      }
      my @h; my ($j, $e, $u) = analyze($code, $dir, $depth + 1, \@h, $o);
      $endless ||= $e; $open = $u;
      # The whole call goes behind the wrapper if that cannot go inside; also if the code does not stand here letter for letter (one
      # word, escapes, joined quotes), unless a server may follow in it. (Not eval, which is no program.)
      my $whole = $outer ? 1 : $shell && !$e && !$u && grep { !defined $_->[0] } @h;
      if ($whole && @h) { my ($d) = map { $_->[2] } grep { $_->[1] == $j } @h; @h = $e ? () : [$shell ? $spot->() : undef, $j, $d // $h[0][2], $env]; }
      push @$hits, @h if $hits; $top = $j if $j && (!$top || $j->{w} > $top->{w}); next;
    }
    $r = classify($b, $dir, $depth, @t);
    if (!ref $r) { $endless ||= defined $r; $open = $b !~ $ENDS; next; }
    $top = $r if !$top || $r->{w} > $top->{w};
    push @$hits, [$spot->(), $r, $dir, $env] if $hits;
  }
  return ($top, $endless, $open);
}

sub project { # name of the enclosing git checkout, else of the directory
  my $d = shift; $d =~ s/\/+$//; my $r = $d; $r =~ s/\/[^\/]*$// while $r =~ /\// && !-e "$r/.git"; $r = $d if $r eq "";
  $r =~ s/.*\///; $r =~ s/[^A-Za-z0-9._-]+/-/g; $r =~ s/^[-.]+//; return $r eq "" ? "project" : $r;
}
my $cmd = jstr($input, "command") // exit 0;
exit 0 if length $cmd > 200_000;
# How the message names heavy-lock: "$HOME/..." is the same text on every machine (unless the command itself changes HOME).
# In quotes if the path needs them; such a path cannot stand inside "..." (see analyze).
my $home = $ENV{HOME} // ""; $HL = "$root/bin/heavy-lock"; my $quote = $HL !~ m{^[\w/.,:@%+-]+$};
if ($home =~ m{^/.} && $cmd !~ /\bHOME=/) { $home =~ s/\/+$//; $HL =~ s/^\Q$home\E(?=\/)/\$HOME/; }
$HL = "\"$HL\"" if $quote;
my $cwd = jstr($input, "cwd") // "."; my @hits;
my ($top) = analyze($cmd, $cwd, 0, \@hits, 0); exit 0 unless @hits;
sub valid { # is it shell syntax? (nothing is run)
  my $pid = fork() // return 0; if (!$pid) { open(STDERR, ">", "/dev/null"); exec(-x "/bin/bash" ? "/bin/bash" : "bash", "-n", "-c", $_[0]) or exit 1; }
  waitpid($pid, 0); return $? == 0;
}
exit 0 unless valid($cmd); # another shell's syntax: not understood, so not blocked
sub wrapper {
  my ($j, $dir) = @_; # compiles share one queue (build), tests and type checks one per project
  my $name = $j->{kind} =~ /^(test|tsc)$/ ? "$1-" . project($dir) : $j->{kind};
  return "$HL run -n $name" . ($j->{w} == 4 ? "" : " -w $j->{w}") . ($j->{bg} ? " --bg" : "") . " --";
}
my $new = $cmd; my $exact = !grep { !defined $_->[0] } @hits;
if ($exact) {
  substr($new, $_->[0], 0) = wrapper($_->[1], $_->[2]) . " " . ($_->[3] // "") for sort { $b->[0] <=> $a->[0] } @hits;
  $exact = valid($new);
}
($top) = grep { $_->[1]{w} == $top->{w} } @hits;
print STDERR "heavy-guard: this runs $top->[1]{what} outside the machine-wide queue, next to the heavy jobs of other sessions. ";
print STDERR $exact ? "Run exactly this instead:\n\n$new\n\n"
  : "Put `" . wrapper($top->[1], $top->[2]) . "` directly in front of the heavy step itself (not around a server or a whole script), then run it again.\n";
print STDERR "Set run_in_background: true on that Bash call: it may wait in the queue (up to 30 min) and a foreground call would be killed while queueing.\n"
  unless $input =~ /"run_in_background"\s*:\s*true/;
print STDERR "Queue: $HL status --all. Test runs limited to a few files or a test name need no wrapper. Only if this command is really light, put HEAVY_GUARD_OFF=1 directly in front of it.\n";
exit 42;
PERL
# Only 42 means deny: perl's own failures can exit with any code, including 2.
msg="$(printf '%s' "$input" 2>/dev/null | perl -e "$GUARD" -- "$KIT_ROOT" 2>&1 >/dev/null)"
[ $? -eq 42 ] || exit 0
printf '%s\n' "$msg" >&2
exit 2

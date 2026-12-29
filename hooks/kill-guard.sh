#!/bin/bash
# PreToolUse hook (Bash): denies commands that signal processes picked by a search instead of by a PID the caller knows
# (exit 2, stderr goes to the model). Several sessions share one machine, and a search finds the processes of all of them. Seen in
# practice: `pkill -TERM -f '<pattern>' -g 0` on macOS stopped the databases and apps of other sessions, because options behind the
# pattern are taken as more patterns there.
#
# Denied, also behind sudo, env, timeout, nohup, bash -c, eval, trap, find -exec, xargs and inside functions:
# - pkill and killall;
# - kill with PIDs that come from pgrep, ps or lsof in the same command: through a pipe, xargs, $( ), backticks, a loop,
#   read, a variable, a function or a temporary file;
# - kill 0, kill -1, kill -- -1 (the whole process group, every process of the user).
# Allowed: kill <pid>, $!, variables and pid files the command does not fill from a search, negative PIDs of a named
# group, signal 0, kill -l, `pkill -P <parent>` (options before the pattern, in any spelling) and `pgrep -P <parent>`, `ps -p`, `lsof -p`,
# other tools (container, launchctl, systemctl), other machines (ssh, container exec), text that only mentions the words.
# Override: KILL_GUARD_OFF=1 directly before the command; it covers that pipeline only (an `export` in the command does nothing).
# Off for good: KILL_GUARD_OFF=1 in the environment of Claude Code, e.g. under "env" in settings.json.
# Fails open: anything this parser does not understand, or a missing perl, never blocks. Needs no jq.
# macOS and Linux; on Windows (Git Bash) everything is allowed.
# A script that the same command writes (here-document, echo) and runs is read like the command.
# Not seen (a guardrail against a mistake, not a sandbox): script files from earlier; kills inside python, node, osascript;
# tools that search by themselves (npx kill-port, fuser -k); PIDs that an earlier command searched; a script whose text passes through
# another program on its way (sed, base64, cp to a new name).
# Cost: about 10 ms, 25 ms when the call contains "kill". The limit is 2 s: a text that takes longer to read is allowed, as is
# one of more than 200,000 bytes.
# The scanner is a copy of the one in heavy-guard.sh, extended to keep pipes, loops and substitutions as a tree.
case "${CLAUDE_KIT_OS:-}:$OSTYPE" in windows:*) exit 0 ;; macos:*|linux:*) ;; *:msys*|*:cygwin*) exit 0 ;; esac # (the first for tests)
[ "${KILL_GUARD_OFF:-}" = 1 ] && exit 0
input="$(cat 2>/dev/null)" || exit 0
case "$input" in *kill*) ;; *) exit 0 ;; esac # fast exit for most commands

read -r -d '' GUARD <<'PERL'
use strict; use warnings; no warnings 'recursion';
my $input = do { local $/; <STDIN> } // ""; my $linux = $^O eq "linux";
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
    elsif ($j =~ /\G"/gc) { return $o; }
    else { return undef; } # cut off
  }
}

# ---------------------------------------------------------------- shell text -> tokens
# A word is {t => text without quotes, q => was anything quoted, v => [variables in it], s => [substitutions, as trees]}.
# A token is a simple command {w => [words], r => [redirections]} or an operator {o => ...}.
# unsure() gives up on the text being parsed.
sub unsure { die "unsure\n" }
my $DQ = qr/"(?:[^"\\]|\\.)*"/s; my $SQ = qr/'[^']*'/;
my $PARAM = qr/\$\{(?:[^{}'"\\`]|\\.|$SQ|$DQ|\{[^{}]*\})*\}/s;
my $PATTERN = qr/\(?(?:[^()'"\\]|\\.|$SQ|$DQ|\([^()]*\))+\)/s; # of a case branch
my $KEYWORD = qr/^(?:if|then|elif|else|do|while|until|!|\{|time)$/;
our ($S, @T);
sub word { return {t => $_[0] // "", q => 0, v => [], s => []}; }
sub substitution { # $( ), <( ) or backticks, up to $term: adds the tree of its commands to a word
  my ($w, $term) = @_; my $tree; { local @T = (); scan($term); ($tree) = tree(""); }
  push @{$w->{s}}, $tree; $w->{t} .= "\$()";
}
sub param { # ${...}: the variable it names, and what its default value contains
  my ($w, $p) = @_; $w->{t} .= $p; my $in = substr $p, 2, -1;
  $in =~ s/^(?:\([^()]*\))?[=~^]+|^\([^()]*\)//; # zsh: ${=P}, ${(f)P}
  push @{$w->{v}}, $2 if $in =~ s/^([#!]?)(\w+|[\@*])// && $1 ne "#";
  inside($w, $in);
}
sub quoted { # text with expansions: "..." after its opening quote, or (without $quote) a here-document
  my ($w, $quote) = @_;
  while (pos($S) < length $S) {
    if ($S =~ /\G([^"\\`\$]+)/gc) { $w->{t} .= $1; }
    elsif ($S =~ /\G\\\n/gc) { }
    elsif ($S =~ /\G\\(.)/gcs) { my $c = $1; $w->{t} .= $c =~ /[\$`\\]/ || $quote && $c eq '"' ? $c : "\\$c"; }
    elsif ($quote && $S =~ /\G"/gc) { return; }
    elsif ($S =~ /\G\$\(\(.*?\)\)/gcs) { $w->{t} .= "\$_N"; }
    elsif ($S =~ /\G\$\(/gc) { substitution($w, ")"); }
    elsif ($S =~ /\G`/gc) { substitution($w, "`"); }
    elsif ($S =~ /\G(\$\{(?:[^{}"\\`]|\\.|$DQ|\{[^{}]*\})*\})/gcs) { param($w, $1); }
    elsif ($S =~ /\G\$\{/gc) { unsure(); }
    elsif ($S =~ /\G\$(?:[=~](?=[A-Za-z_]))?([A-Za-z_]\w*|[0-9\@*])/gc) { $w->{t} .= "\$$1"; push @{$w->{v}}, $1; }
    else { $S =~ /\G(.)/gcs; $w->{t} .= $1; }
  }
  unsure() if $quote;
}
sub inside { # adds the variables and substitutions in some text to a word, but not the text
  my ($w, $t) = @_; my $x = word(); { local $S = $t; pos($S) = 0; quoted($x, 0); }
  push @{$w->{v}}, @{$x->{v}}; push @{$w->{s}}, @{$x->{s}};
}
sub scan {
  my $term = shift; my (@w, @r, $cur, $redir, @here, $pat); my $case = 0;
  my $emit = sub { push @T, {w => [@w], r => [@r]} if @w || @r; @w = @r = (); };
  my $endw = sub {
    if (defined $cur && $redir) {
      my $r = {%$redir, w => $cur}; push @r, $r; push @here, $r if $r->{o} =~ /^<<-?$/;
      undef $redir;
    }
    elsif (defined $cur) {
      push @w, $cur;
      if (@w == 1 && $cur->{t} eq "esac" && $case) { $case--; }
      elsif (@w >= 3 && $cur->{t} eq "in" && $w[-3]{t} eq "case" && !grep { $_->{t} !~ $KEYWORD } @w[0 .. $#w - 3]) {
        my $subject = $w[-2]; $#w -= 3; $emit->(); push @T, {o => "case", w => $subject}; $case++; $pat = 1;
      }
    }
    undef $cur;
  };
  my $endc = sub { $endw->(); unsure() if @w && $w[0]{t} eq "case"; undef $redir; $emit->(); push @T, {o => $_[0]} if @_; };
  my $first = sub { !defined $cur && !grep { $_->{q} || $_->{t} !~ $KEYWORD } @w }; # at the start of a command?
  my $add = sub { $cur //= word(); $cur->{t} .= $_[0]; $cur->{q} ||= $_[1] // 0; };
  while (pos($S) < length $S) {
    if ($pat) { # between `in` or `;;` and the end of a branch pattern
      $S =~ /\G(?:\s+|#[^\n]*)+/gc; $pat = 0;
      if ($S =~ /\G(?=esac(?![\w-]))/gc) { next; }
      $S =~ /\G$PATTERN/gc or unsure(); next;
    }
    if ($term && $S =~ /\G\Q$term\E/gc) { $endc->(); return; }
    if ($first->() && $S =~ /\G\[\[\s/gc) { $S =~ /\G(?:[^\]'"\\]|\\.|$SQ|$DQ|\](?!\]))*\]\]/gcs or unsure(); my $t = $&; $add->("[["); inside($cur, $t); }
    elsif (($first->() || !defined $cur && @w && $w[-1]{t} eq "for") && $S =~ /\G\(\(/gc) { $S =~ /\G.*?\)\)/gcs or unsure(); $add->("(("); }
    elsif ($S =~ /\G([^\s'"\\`\$;&|()<>#]+)/gc) { $add->($1); }
    elsif ($S =~ /\G\\\n/gc) { }
    elsif ($S =~ /\G\\(.)/gcs) { $add->($1, 1); }
    elsif ($S =~ /\G\$'((?:[^'\\]|\\.)*)'/gcs) { my $t = $1; $t =~ s/\\n/\n/g; $t =~ s/\\(.)/$1/gs; $add->($t, 1); }
    elsif ($S =~ /\G'([^']*)'/gc) { $add->($1, 1); }
    elsif ($S =~ /\G"/gc) { $add->("", 1); quoted($cur, 1); }
    elsif ($S =~ /\G\$\(\(.*?\)\)/gcs) { $add->("\$_N"); }
    elsif ($S =~ /\G(?:\$|[<>])\(/gc) { $add->(""); substitution($cur, ")"); }
    elsif ($S =~ /\G`/gc) { $add->(""); substitution($cur, "`"); }
    elsif ($S =~ /\G($PARAM)/gc) { my $p = $1; $add->(""); param($cur, $p); }
    elsif ($S =~ /\G\$\{/gc) { unsure(); }
    elsif ($S =~ /\G\$(?:[=~](?=[A-Za-z_]))?([A-Za-z_]\w*|[0-9\@*])/gc) { $add->("\$$1"); push @{$cur->{v}}, $1; }
    elsif ($S =~ /\G\$/gc) { $add->("\$"); }
    elsif ($S =~ /\G#/gc) { if (defined $cur) { $cur->{t} .= "#"; } else { $S =~ /\G[^\n]*/gc; } }
    elsif ($S =~ /\G(&>>?|<<<|<<-?|<>|>>|>\||[<>]&?)/gc) {
      my $o = $1; my $fd = "";
      if (defined $cur && !$cur->{q} && $cur->{t} =~ /^\d+$/) { $fd = $cur->{t}; undef $cur; } # 2>
      $endw->(); $redir = {o => $o, fd => $fd};
    }
    elsif ($S =~ /\G\(/gc) {
      if (defined $cur && $cur->{t} =~ /^\w+\+?=$/) { # array literal: one word with everything its elements contain
        my @in; { local @T = (); scan(")"); @in = map { @{$_->{w}} } grep { !$_->{o} } @T; }
        for my $x (@in) { push @{$cur->{v}}, @{$x->{v}}; push @{$cur->{s}}, @{$x->{s}}; }
      }
      elsif ($S =~ /\G\s*\)/gc) { # name() { ...; }
        $endw->(); my $n = pop @w or unsure(); pop @w if @w && $w[-1]{t} eq "function"; $emit->(); push @T, {o => "func", n => $n->{t}};
      }
      elsif (defined $cur || @w && !$first->()) { unsure(); } # a glob pattern, not a subshell
      else { $endc->("("); scan(")"); push @T, {o => ")"}; }
    }
    elsif ($S =~ /\G\n/gc) {
      $endc->("\n");
      for my $h (splice @here) {
        my $end = $h->{w}{t}; my $body = "";
        while (pos($S) < length $S && $S =~ /\G([^\n]*)(?:\n|\z)/gc) {
          my $l = $1; $l =~ s/^\t+// if $h->{o} eq "<<-"; last if $l eq $end; $body .= "$l\n";
        }
        # (a here-document without its last line runs to the end of the text, as in the shell)
        $h->{b} = word(); if ($h->{w}{q}) { $h->{b}{t} = $body; next; }
        local $S = $body; pos($S) = 0; my $x = word(); $h->{b} = eval { quoted($x, 0); 1 } ? $x : word($body);
      }
    }
    elsif ($S =~ /\G(;;&?|;&)/gc) { $endc->(";"); $pat = 1 if $case; }
    elsif ($S =~ /\G\)/gc) { unsure(); }
    elsif ($S =~ /\G(\|\||&&|\|&|[;&|])/gc) { my $o = $1; $endc->($o eq "|&" ? "|" : $o); }
    elsif ($S =~ /\G\s/gc) { $endw->(); }
    else { $S =~ /\G./gcs; }
  }
  unsure() if $term; # unclosed
  $endc->();
}

# ---------------------------------------------------------------- tokens -> tree
# A list is [pipelines {e => [elements], c => runs only if the one before allows it}]. An element is a simple command, a
# group {g => list, r => redirections, for => variable, in => [words], loop => 1} or a function {f => name, g => body}.
sub tree { # up to the closing word $end; returns the list and the redirections behind $end
  my $end = shift; my (@list, @els, $func, $more); my $cond = 0;
  my $flush = sub { push @list, {e => [@els], c => $cond} if @els; @els = (); $cond = $_[0]; };
  my $done = sub { my $e = shift; if (defined $func) { $e = {f => $func, g => $e}; undef $func; } push @els, $e; $more = 0; };
  my $group = sub { my ($close, %x) = @_; my ($g, $r) = tree($close); $done->({g => $g, r => $r, %x}); };
  TOKEN: while (@T) {
    my $t = shift @T;
    if (my $o = $t->{o}) {
      if ($o eq "(") { $group->(")"); }
      elsif ($o eq ")") { unsure() unless $end eq ")"; $flush->(0); return (\@list, @T && !$T[0]{o} && !@{$T[0]{w}} ? (shift @T)->{r} : []); }
      elsif ($o eq "case") { $group->("esac", in => [$t->{w}]); }
      elsif ($o eq "func") { $func = $t->{n}; }
      elsif ($o eq "|") { $more = 1; }
      elsif ($o eq "\n" && ($more || defined $func)) { } # the command goes on
      else { $flush->($o =~ /^(&&|\|\|)$/ ? 1 : 0); $more = $cond; }
      next;
    }
    my @w = @{$t->{w}};
    while (@w && !$w[0]{q}) {
      my $k = $w[0]{t};
      if ($k =~ /^(!|time|then|do|else|elif)$/) { shift @w; shift @w if $k eq "time" && @w && $w[0]{t} eq "-p"; }
      elsif ($k =~ /^(\{|while|until|if)$/) {
        shift @w; unshift @T, {w => [@w], r => $t->{r}} if @w || @{$t->{r}};
        $group->($k eq "{" ? "}" : $k eq "if" ? "fi" : "done", loop => $k =~ /^[wu]/ ? 1 : 0); next TOKEN;
      }
      elsif ($k =~ /^(for|select)$/) { my (undef, $v, $of, @in) = @w; unsure() unless $v; @in = {t => "\$\@", v => ["\@"], s => []} unless $of; $group->("done", loop => 1, for => $v->{t}, in => \@in); next TOKEN; }
      elsif ($k eq "function" && @w > 1) { $func = $w[1]{t}; splice @w, 0, 2; }
      elsif ($k =~ /^(done|fi|\}|esac)$/) { unsure() if $k ne $end || @w > 1; $flush->(0); return (\@list, $t->{r}); }
      else { last; }
    }
    $done->({w => \@w, r => $t->{r}}) if @w || @{$t->{r}};
  }
  unsure() if $end ne ""; $flush->(0); return (\@list, []);
}
sub parse { local $S = shift; local @T = (); pos($S) = 0; scan(""); return (tree(""))[0]; }

# ---------------------------------------------------------------- where do the PIDs come from?
# Every run_* returns whether the output comes from a process search ("found"). %V and %F: variables and files that hold
# such output; %SCRIPT: text of the files this command wrote, by base name. A denied command is recorded by hit(). Each word gets x => 1 when it is found.
our (%V, %F, %SCRIPT, %BODY, %OUT, %ARGS, @LATER, $HIT, $QUIET, $LOOP, $DEPTH, $TEXT, $WROTE, $CODE); $DEPTH = 0; $V{__X} = 1;
my @POS = (0 .. 9, '@', '*');
sub hit { $HIT //= $_[0] unless $QUIET; }
sub base { my $c = shift; $c =~ s/.*\///s; return $c; }

sub found { # word
  my $w = shift; $w->{sx} = 0; for my $s (@{$w->{s}}) { $w->{sx} = 1 if run_list($s, 0, 1); }
  return $w->{x} = $w->{sx} || (grep { $V{$_} } @{$w->{v}}) ? 1 : 0;
}
sub off { # is the override in front of this command?
  my $e = shift; return 0 unless $e->{w};
  for my $w (@{$e->{w}}) { return 1 if $w->{t} eq "KILL_GUARD_OFF=1"; last unless $w->{t} =~ /^(\w+=.*|-.*|env|sudo|nohup|command|exec)$/s; }
  return 0;
}
sub run_list { # list, does its input come from a search, does it run only sometimes
  my ($list, $in, $nest) = @_; my $out = 0;
  for my $p (@$list) {
    local $QUIET = $QUIET || grep { off($_) } @{$p->{e}}; local ($TEXT, $WROTE) = (""); my $x = $in;
    $x = run_element($_, $x, $nest || $p->{c} || @{$p->{e}} > 1) for @{$p->{e}};
    $out ||= $x;
  }
  return $out;
}
sub run_element {
  my ($e, $in, $nest) = @_;
  if (defined $e->{f}) { # a definition: what it prints now, what it kills at the end, when all variables are known
    $BODY{$e->{f}} = $e->{g}; local $QUIET = 1; $OUT{$e->{f}} = run_element($e->{g}, 0, 1); return 0;
  }
  my @files; local $CODE; my $out;
  for my $r (@{$e->{r}}) {
    my $x = found($r->{w}); my ($o, $t) = ($r->{o}, $r->{w}{t});
    if ($o =~ /^<<-?$/) { $CODE = $r->{b} // word(); $in = found($CODE); }
    elsif ($o eq "<<<") { $CODE = $r->{w}; $in = $x; }
    elsif ($o =~ /^<>?$/ && $r->{fd} =~ /^0?$/) { $in = $x || $F{$t} || 0; $CODE = defined $SCRIPT{base($t)} ? word($SCRIPT{base($t)}) : undef; }
    elsif ($o =~ />/ && $r->{fd} ne "2" && !($o eq ">&" && $t =~ /^(\d+|-)$/)) { push @files, [$t, $o =~ />>/]; }
  }
  if ($e->{g}) {
    my $x = 0; for (@{$e->{in} // []}) { $x = 1 if found($_); }
    $V{$e->{for}} = $x if defined $e->{for};
    if ($e->{loop} && !$LOOP) { local ($LOOP, $QUIET) = (1, 1); run_list($e->{g}, $in, 1); } # what a later round knows
    local $LOOP = $LOOP || $e->{loop}; $out = run_list($e->{g}, $in, $nest || $e->{loop} || $e->{in} ? 1 : 0);
  }
  else { found($_) for @{$e->{w}}; $out = @{$e->{w}} ? run_words($in, $nest, @{$e->{w}}) : $in; }
  my $text = $e->{g} || !@{$e->{w}} ? undef : written($CODE, @{$e->{w}});
  $WROTE = $text; # what the next command of the pipeline reads
  for (@files) {
    my ($f, $append) = @$_; next if $f =~ /^\/dev\//;
    script($f, $text, $append);
    if ($out) { $F{$f} = 1; } elsif (!$append && !$nest) { delete $F{$f}; }
  }
  return @files ? 0 : $out;
}
sub written { # the text a simple command writes to its output, if that is known
  my ($here, @w) = @_; shift @w while @w && $w[0]{t} =~ /^\w+=/; my @a = map { $_->{t} } @w; my $b = @a ? base(shift @a) : "";
  if ($b eq "cat" && (my @f = grep { !/^-/ } @a)) { @f = grep { defined } map { $SCRIPT{base($_)} } @f; return @f ? join("", @f) : undef; }
  return $here ? $here->{t} : $WROTE if $b eq "tee" || $b eq "cat";
  return undef unless $b eq "echo" || $b eq "printf" && @a;
  my $escapes = sub { my $t = shift; my %e = (n => "\n", t => "\t", "\\" => "\\"); $t =~ s/\\(.)/$e{$1} \/\/ "\\$1"/ges; return $t; };
  if ($b eq "echo") { shift @a while @a && $a[0] =~ /^-[neE]+$/; return $escapes->("@a") . "\n"; } # (zsh needs no -e)
  my $format = $escapes->(shift @a); my $out = "";
  while (1) { # the format is used again until all arguments are printed
    my $n = @a; $out .= $format =~ s/%(?:(%)|[-+ 0#]*\d*(?:\.\d+)?[a-zA-Z])/$1 ? "%" : shift(@a) \/\/ ""/ger;
    return $out if !@a || @a == $n;
  }
}
sub script { # remember what a file contains now
  my ($f, $text, $append) = @_; $f = base($f);
  if (defined $text) { $SCRIPT{$f} = ($append ? $SCRIPT{$f} // "" : "") . $text; } elsif (!$append) { delete $SCRIPT{$f}; }
}
sub run_script { # file, positional parameters, input; a process of its own, so without the variables of this command
  my ($f, $args, $in) = @_; my $t = $SCRIPT{base($f)}; return $args unless defined $t;
  local %V = (__X => 1); return run_code(word($t), $args, $in) || $args;
}
sub assign { my ($n, $x, $keep) = @_; if ($x) { $V{$n} = 1; } elsif (!$keep) { delete $V{$n}; } }
sub run_code { # a word that is shell code, its positional parameters, its input
  my ($w, $args, $in) = @_; return 0 if $DEPTH > 4; my $t = $w->{t}; $t =~ s/\$\(\)/\$__X/g if $w->{sx};
  my $list = eval { parse($t) } or return 0;
  local $DEPTH = $DEPTH + 1; local @V{@POS} = ($args) x @POS; return run_list($list, $in, 1);
}

my $SIGNAL = qr/^(?:\d+|(?:SIG)?(?:HUP|INT|QUIT|ILL|TRAP|ABRT|IOT|EMT|BUS|FPE|KILL|USR1|SEGV|USR2|PIPE|ALRM|TERM|STKFLT|CHLD|CLD|CONT|STOP|TSTP|TTIN|TTOU|URG|XCPU|XFSZ|VTALRM|PROF|WINCH|INFO|IO|POLL|PWR|SYS|RTMIN(?:\+\d+)?|RTMAX(?:-\d+)?))$/i;
# The long options of pkill and pgrep (Linux; macOS has none and stops with an error): 1 = takes a value
my %LONG = ((map { $_ => 1 } qw(signal queue parent pgroup group session terminal euid uid older pidfile runstates cgroup env ns nslist delimiter)),
  (map { $_ => 0 } qw(echo count full ignore-case inverse newest oldest exact list-name list-full lightweight logpidfile ignore-ancestors require-handler mrelease quiet shell-quote help version)));
sub options { # of pkill or pgrep, as getopt reads them: (do they select only children of a parent that is named?, do they only send signal 0?)
  my @w = @_; my ($ok, $not, $zero, $sends) = (0, 0, 0, 0);
  my $signal = sub { $_[0] =~ /^0+$/ ? $zero = 1 : ($sends = 1) };
  my $parent = sub { # a number that is not 0 or 1, or a variable; $_[0] can be missing
    my $v = shift; return $not = 1 if !$v || $v->{x} || $v->{t} eq "" || grep { !/^\d+$|\$/ || /^0*1?$/ } split /,/, $v->{t}; $ok = 1;
  };
  while (@w && $w[0]{t} =~ /^-(.+)/s) { # the first word that is not an option ends the options
    my $c = $1; my $w = shift @w; last if $c eq "-";
    if ($c =~ $SIGNAL) { $signal->($c); next; } # -TERM, -9 (not -P and "IPE" of -PIPE)
    if ($c =~ /^-([\w-]+)(?:=(.*))?$/s) { # --parent 12, --parent=12, --par 12
      my ($n, $v) = ($1, defined $2 ? {t => $2, x => $w->{x}} : undef);
      my @o = exists $LONG{$n} ? $n : grep { index($_, $n) == 0 } keys %LONG; return (0, 0) if @o != 1; my $o = $o[0];
      $not = 1 if $o eq "inverse"; next unless $LONG{$o}; $v //= shift @w;
      if ($o eq "signal") { $signal->($v ? $v->{t} : ""); } elsif ($o eq "parent") { $parent->($v); }
      next;
    }
    while ($c =~ s/^(.)//s) { # letters, the last one with its value behind it
      my $o = $1; $not = 1 if $o eq "v";
      if ($o eq "q") { if ($c =~ /^\d+$/) { last; } shift @w if $linux && $c eq "" && @w && $w[0]{t} =~ /^\d+$/; next; } # (a value for pkill on Linux)
      next unless $o =~ /[FGOPUdgrstu]/;
      my $v = $c ne "" ? {t => $c, x => $w->{x}} : shift @w; $parent->($v) if $o eq "P"; last;
    }
  }
  return ($ok && !$not, $zero && !$sends);
}
sub children { return (options(@_))[0]; }
sub search { # does this command list processes that nobody named?
  my ($b, @w) = @_; my @a = map { $_->{t} } @w;
  return !children(@w) if $b eq "pgrep";
  return 1 if $b eq "pidof";
  if ($b eq "lsof") { for my $i (0 .. $#a) { return 0 if $a[$i] =~ /^-(?:(?![AcdDeFgikmorsSTuxZ])[A-Za-z])*?p(.*)/s && ($1 ne "" ? $1 : $a[$i + 1] // "^") !~ /^\^/; } return 1; }
  if ($b eq "ps") {
    while (@a) { my $o = shift @a; return 0 if $o =~ /^(-\w*p\d*|-q\d*|--(p|quick-)?pid(=.*)?|\d[\d,]*|\$.*)$/; shift @a if $o =~ /^-\w*[oOtuUgG]$/; }
    return 1;
  }
  return 0;
}
sub on_kill {
  my ($in, @w) = @_; return if @w && $w[0]{t} =~ /^(-[lL]|--help|--version|--list)/;
  my ($sig, $only) = ("TERM");
  if (@w > 1 && $w[0]{t} =~ /^-([sn]|-signal)$/) { $sig = $w[1]{t}; splice @w, 0, 2; }
  elsif (@w && $w[0]{t} =~ /^(?:--signal=|-[sn])(\w+)$/) { $sig = $1; shift @w; }
  elsif (@w && $w[0]{t} =~ /^-(.+)/s && $1 ne "-") { $sig = $1; $only = shift @w; }
  return if $sig =~ /^(0+|(SIG)?EXIT)$/;
  shift @w if @w && $w[0]{t} eq "--";
  if (!@w) { return hit("kill gets PIDs from a process search") if $in; @w = $only // return; }
  for my $w (@w) {
    hit("kill 0 signals the whole process group") if $w->{t} =~ /^-?0+$/;
    hit("kill -1 signals every process of this user") if $w->{t} =~ /^-0*1$/;
    hit("kill gets PIDs from a process search") if $w->{x};
  }
}

my %WRAP = (nohup => "", setsid => "", unbuffer => "", arch => "", time => "of", nice => "n", ionice => "cn", stdbuf => "ioe", caffeinate => "tw", taskpolicy => "cdgjlmpSt"); # letters with a value
my $EXEC = qr/^-(exec|execdir|ok|okdir)$/;
sub run_words { # input, runs only sometimes, words of a simple command
  my ($in, $nest, @w) = @_;
  my $only = !grep { $_->{t} !~ /^[A-Za-z_]\w*(\[[^\]]*\])?\+?=/ } @w; # nothing but assignments
  while (@w && $w[0]{t} =~ /^([A-Za-z_]\w*)(?:\[[^\]]*\])?(\+?)=/) { my $w = shift @w; assign($1, $w->{x}, $nest || $2 || !$only); }
  my $opts = sub { # drops options as getopt does; letters and long names that take a value; returns the values by letter
    my ($letters, $long) = @_; my %v;
    while (@w && $w[0]{t} =~ /^-/) {
      my $o = shift @w; last if $o->{t} eq "--";
      if ($long && $o->{t} =~ /^(?:$long)$/) { shift @w; }
      elsif ($letters && $o->{t} =~ /^-[^-$letters]*([$letters])(.*)$/s) { my ($l, $rest) = ($1, $2); $v{$l} = $rest ne "" ? {%$o, t => $rest} : shift @w; }
    }
    return \%v;
  };
  while (@w) { # wrappers that run another program
    my $b = base($w[0]{t});
    if ($b =~ /^(command|builtin|exec)$/) { shift @w; return 0 if @w && $w[0]{t} =~ /^-[vV]$/; $opts->($b eq "exec" ? "a" : ""); }
    elsif ($b eq "env") { shift @w; my $code = $opts->("uCPS", "--unset|--chdir")->{S}; return run_code($code, 0, $in) if $code; shift @w while @w && $w[0]{t} =~ /^\w+=/; }
    elsif ($b eq "sudo" || $b eq "doas") { shift @w; $opts->("CDghpRTUu", "--(?:user|group|host|prompt|chdir|chroot|close-from|other-user|command-timeout)"); shift @w while @w && $w[0]{t} =~ /^\w+=/; }
    elsif ($b =~ /^g?timeout$/) { shift @w; $opts->("ks", "--signal|--kill-after"); shift @w; }
    elsif (defined(my $letters = $WRAP{$b})) { shift @w; $opts->($letters, "--adjustment|--output|--format|-arch"); }
    elsif ($b eq "heavy-lock") { shift @w while @w && $w[0]{t} ne "--"; shift @w; }
    elsif ($b eq "find" || $b eq "fd") { # every command it runs
      for my $i (0 .. $#w) {
        next unless $w[$i]{t} =~ ($b eq "find" ? $EXEC : qr/^(-x|-X|--exec|--exec-batch)$/); my $k = $i + 1; my $end = $k;
        $end++ while $end < @w && $w[$end]{t} !~ /^[;+]$/; run_words(0, 1, @w[$k .. $end - 1]) if $end > $k;
      }
      return 0;
    }
    elsif ($b eq "xargs" || $b eq "parallel") { # the words it reads become arguments
      shift @w; my $v = $opts->($b eq "xargs" ? "nPLsRSEdaIJ" : "jPnNIa", "--(?:jobs|delay|timeout|retries|joblog|max-args|max-procs|arg-file|delimiter)");
      my $mark = $v->{I} // $v->{J}; $mark &&= $mark->{t};
      return $in unless @w; my $n = $in ? "\$__X" : "\$__Y"; my $put = 0;
      $mark //= "{}" if $b eq "parallel";
      if (defined $mark && $mark ne "") { @w = map { my %c = %$_; if ($c{t} =~ s/\Q$mark\E/$n/g) { $c{x} ||= $in; $put = 1; } \%c } @w; }
      push @w, {%{word($n)}, x => $in} unless $put; $in = 0;
    }
    else { last; }
  }
  return $in unless @w;
  my $c = shift @w; my $b = base($c->{t}); my @a = map { $_->{t} } @w; my $args = (grep { $_->{x} } @w) ? 1 : 0;
  my $before = $TEXT; $TEXT = "@a";

  if ($BODY{$c->{t}}) { my $f = $ARGS{$c->{t}} //= [0, 0]; $f->[0] ||= $args; $f->[1] ||= $in; return $OUT{$c->{t}} || $args || $in; }
  if ($b eq "kill") { on_kill($in, @w); return 0; }
  if ($b eq "pkill") {
    hit("pkill picks processes by name, in every session") unless !@w || $a[0] =~ /^(--help|--version|-h)$/ || grep { $_ } options(@w);
    return 0;
  }
  if ($b eq "killall") {
    my $dry = !@w; my $show = $linux ? qr/^(-0+|-l|--list|--help|-V|--version)$/ : qr/^(-0+|-[sdl]|--?help)$/;
    for my $i (0 .. $#a) { # (-s only shows what it would do on macOS; on Linux it names the signal)
      last unless $a[$i] =~ /^-/; $dry = 1 if $a[$i] =~ $show || $linux && ($a[$i] =~ /^(-s|--signal=)0+$/ || $a[$i] =~ /^(-s|--signal)$/ && ($a[$i + 1] // "") =~ /^0+$/);
    }
    hit("killall picks processes by name, in every session") unless $dry; return 0;
  }
  if ($b =~ /^(ba|z|da|k)?sh$/) {
    my ($code, $noexec, $stdin);
    while (@w && $w[0]{t} =~ /^[-+]/) {
      my $o = (shift @w)->{t}; last if $o eq "-" || $o eq "--"; if ($o =~ /^--/) { shift @w if $o =~ /^--(rcfile|init-file)$/; next; }
      $code = 1 if $o =~ /^-\w*c/; $noexec = 1 if $o =~ /^-\w*n/; $stdin = 1 if $o =~ /^-\w*s/; shift @w if $o =~ /[oO]$/;
    }
    return $args if $noexec; # only checks the syntax
    if ($code) { my $c = shift @w; return $c ? run_code($c, (grep { $_->{x} } @w) ? 1 : 0, $in) : 0; }
    return run_script($w[0]{t}, $args, $in) if @w && !$stdin && $w[0]{t} ne "/dev/stdin";
    return run_code($CODE, 0, 0) if $CODE; # here-document, here-string or a file
    if ($in) { hit("kill commands are built from a process search") if $before =~ /\bkill\b/; }
    elsif (defined $WROTE) { run_code(word($WROTE), 0, 0); } # echo "..." | sh
    return $in;
  }
  if ($b eq "eval") { return run_code({t => "@a", sx => (grep { $_->{sx} } @w) ? 1 : 0}, 0, $in); }
  if ($b eq "trap") { push @LATER, $w[0] if @w > 1 && $a[0] !~ /^-/ && !$QUIET; return 0; }
  if ($b =~ /^(read|mapfile|readarray)$/) { for (@a) { assign($_, $in, $nest) if /^[A-Za-z_]\w*$/; } $V{REPLY} = 1 if $in; return 0; }
  if ($b =~ /^(export|local|declare|typeset|readonly)$/) { for (@w) { assign($1, $_->{x}, $nest) if $_->{t} =~ /^(\w+)\+?=/; } return 0; }
  if ($b eq "set") { if ($args) { $V{$_} = 1 for @POS; } return 0; }
  if ($b eq "tee") { for (grep { !/^-/ } @a) { $F{$_} = 1 if $in; script($_, $CODE ? $CODE->{t} : $WROTE, "@a" =~ /^-a/); } return $in; }
  if ($b =~ /^(\.|source)$/ && @w) { return defined $SCRIPT{base($a[0])} ? run_code(word($SCRIPT{base($a[0])}), $args, $in) : 0; }
  if (defined $SCRIPT{$b}) { return run_script($b, $args, $in); }
  return $args if $b eq "echo" || $b eq "printf";
  hit("kill commands are built from a process search") if $in && $b =~ /^(g?awk|mawk|perl|ruby|python[\d.]*)$/ && "@a" =~ /\bkill\b/ && "@a" =~ /system|exec|subprocess|os\.kill|\|\s*"(ba|z)?sh/;
  $TEXT = "$before $TEXT" if $in;
  return 1 if $in || $args || grep { $F{$_} } @a;
  return search($b, @w) ? 1 : 0;
}

my $cmd = jstr($input, "command") // exit 0;
exit 0 if $cmd !~ /kill/ || length $cmd > 200_000;
my $list = eval { parse($cmd) } or exit 0;
eval {
  run_list($list, 0, 0);
  for my $f (sort keys %BODY) { my $a = $ARGS{$f} // [0, 0]; local @V{@POS} = ($a->[0]) x @POS; run_element($BODY{$f}, $a->[1], 1); }
  run_code($_, 0, 0) for @LATER;
};
exit 0 unless defined $HIT;
my ($list_with, $cwd) = $linux ? ("`pgrep -fa <pattern>` or `ss -ltnp`", "readlink /proc/<pid>/cwd") : ("`pgrep -fl <pattern>` or `lsof -i :<port>`", "lsof -a -p <pid> -d cwd");
print STDERR "kill-guard: $HIT; other sessions' databases, apps and servers run on this machine too.\n",
  "Instead: 1) list with $list_with; 2) check that each PID is yours, also its cwd: `$cwd`; ",
  "3) `kill <pid>` with those numbers. For servers you start, keep \$! and kill that.\n",
  "Override, only if the user asked for exactly this: KILL_GUARD_OFF=1 directly before the command.\n";
exit 42;
PERL
# Only 42 means deny: perl's own failures can exit with any code, including 2.
msg="$(printf '%s' "$input" 2>/dev/null | perl -e "$GUARD" 2>&1 >/dev/null)"
[ $? -eq 42 ] || exit 0
printf '%s\n' "$msg" >&2
exit 2

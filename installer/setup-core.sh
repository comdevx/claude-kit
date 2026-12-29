#!/bin/bash
# claude-kit installer core: all install / uninstall / status / doctor logic.
# Bash 3.2 compatible (macOS /bin/bash), Linux bash, Git Bash on Windows.
# Runs from an extracted payload dir (CLAUDE_KIT_PAYLOAD_DIR, default: the dir above this script).
# Usage: setup-core.sh --help

# A closed descriptor: the next file or pipe that is opened would get its number, and messages would become data. (stderr first: the others report there)
UNSEEN=""    # set when a question could not be shown
( : 3>&2 ) || { exec 2>/dev/null; UNSEEN=1; }
[ ! /dev/fd/2 -ef /dev/null ] || UNSEEN=1     # (also when it comes like that: claude-kit, install.sh and the env of Ubuntu 26.04 have then replaced a closed one)
( : 3>&1 ) 2>/dev/null || exec >/dev/null
( : 3<&0 ) 2>/dev/null || exec </dev/null
trap '' XFSZ 2>/dev/null     # a limit on the size of files (ulimit -f): a write then fails like one on a full disk, and is noticed, instead of killing the shell that writes

NL='
'
TAB=$(printf '\t')
US=$(printf '\037')   # field separator that keeps empty fields (tab is IFS whitespace)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PAYLOAD="${CLAUDE_KIT_PAYLOAD_DIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"

# Items a Shared-mode secondary links to the primary.
CONFIG_ITEMS="CLAUDE.md settings.json skills commands agents output-styles hooks lessons"
HISTORY_ITEMS="projects history.jsonl plans todos file-history sessions plugins shell-snapshots paste-cache image-cache"
# Per-account identity: never linked, whatever the share level.
NEVER_SHARE=".claude.json .credentials.json settings.local.json mcp.json statsig telemetry"
PROFILE_MARKERS="settings.json .claude.json projects history.jsonl sessions"
BEGIN_MARK='<!-- claude-kit:begin -->'
END_MARK='<!-- claude-kit:end -->'
RULE_CAP=9500

# ---------------------------------------------------------------- output helpers
# Everything that the user sees goes through out; no other builtin of this shell prints to stdout or stderr. When a builtin cannot write (output closed, a log on
# a full disk, no reader), bash 3.2 keeps the text and puts it in front of all that the shell writes next, also in $( ), pipes and files: paths and lists would be
# wrong. The shell in ( ) takes the text with it, and the signal too. So output that cannot be written changes nothing: the run does its work to the end without it,
# and the exit code says how that went.
UNSAID=""    # set when something could not be written
out() { (trap '' PIPE; printf '%s' "$1") 2>/dev/null || { UNSAID=1; return 1; }; }
err() { out "$1$NL" >&2 || :; }
say() { go_on; out "$*$NL" || :; }
warn() { go_on; err "claude-kit: warning: $*"; }
die() { go_on; err "claude-kit: error: $1"; exit "${2:-1}"; }

# ---------------------------------------------------------------- the temp directory
# A run works through lists in $WORK, and bash 3.2 also puts every here-document in a file there. When the disk is full, such a list is short or
# empty, and the loop over it does nothing: an uninstall would remove the kit home and leave the links, an install would empty a settings.json. So each
# write is checked: to_list, "| save <name>", or "|| no_temp" after a loop in "{ ...; :; }" with a here-document (which then fails only when that is not there).
STARTED=""   # set once something has been changed
HALF=""      # a directory that is of no use when the run ends now
MAIN_PID=""  # set while $WORK is needed
TOLD=""      # set once this shell knows that the reason has been said
# tell [reason]: says why the run ends, once: the first shell that gets here makes $WORK/told out of $WORK/going. 1 when it cannot, so that no other shell knows
tell() {
  local gone="" rc=0
  [ -z "$TOLD" ] || return 0
  TOLD=1
  if [ -n "$MAIN_PID" ]; then
    [ -e "$WORK/going" ] || gone=1
    mv "$WORK/going" "$WORK/told" 2>/dev/null || { [ -d "$WORK" ] || mkdir -m 700 "$WORK"; mkdir "$WORK/told"; } 2>/dev/null \
      || { [ ! -e "$WORK/told" ] || return 0; rc=1; }
  fi
  if [ -n "$gone" ]; then
    err "claude-kit: error: the work directory of this run, $(disp "$WORK"), was removed or emptied while it ran. Run this again. ${STARTED:-Nothing was changed.}"
  else
    err "claude-kit: error: cannot write to the temp directory $(disp "${TMPDIR:-/tmp}")${1:+ ($1)}. Make room there or fix its permissions, or set TMPDIR to another directory. Then run this again. ${STARTED:-Nothing was changed.}"
  fi
  return $rc
}
# no_temp [reason]: ends the run, also from a subshell. The signal ends the main shell at once, but it is lost when the parent process ignores USR1: then
# go_on ends it, before the next change or line of output, because $WORK/going is not there. (Where even that could not be taken away: TERM.)
no_temp() {
  local rc=0
  tell "${1:-}" || rc=1
  if [ -n "$MAIN_PID" ]; then kill -USR1 "$MAIN_PID"; [ $rc = 0 ] || kill -TERM "$MAIN_PID"; fi
  exit 1
}
go_on() { [ -z "$MAIN_PID" ] || [ -e "$WORK/going" ] || no_temp; }
EARLY="It did not finish. So far it only cleaned up after an earlier run or made copies of items that you edited (in .claude-kit-backups)."
put() { printf '%s\n' "$2" | cat > "$1"; }       # file text. (cat: when printf itself cannot write, bash 3.2 prints the text again with the next message)
put_more() { printf '%s\n' "$2" | cat >> "$1"; }
save() { cat > "$WORK/$1" || no_temp; }   # name: stdin as $WORK/<name>
to_list() { # name command...: the output of the command as $WORK/<name>. Both must succeed
  local n="$1" rc; shift
  WHY=$( { set -o pipefail; { "$@" || exit 9; } | cat > "$WORK/$n"; } 2>&1 )
  rc=$?; WHY="${WHY##*: }"
  [ "$rc" != 9 ] || die "cannot read the install record $(disp "$MANIFEST") ($WHY). Repair it and run this again. ${STARTED:-Nothing was changed.}"
  [ "$rc" = 0 ] || no_temp "$WHY"
}

usage() {
  cat <<'EOF'
claude-kit installer

Usage: bash install.sh [options]          (Windows: powershell -ExecutionPolicy Bypass -File install.ps1 [options])
       curl -fsSL <url>/install.sh | bash -s -- [options]

Without options it shows a menu (read from the terminal). With no terminal you must pass
--profile or --all.

  --profile <dir>     install into this Claude Code config dir (repeatable)
  --all               install into every detected profile
  --mode <m>          independent (default) | shared
  --primary <dir>     Shared mode: the profile the others link to (default ~/.claude or the first)
  --share <level>     Shared mode: config (default) | config+history
  --kit-home <dir>    where the kit files live (default ~/.claude-kit, or $CLAUDE_KIT_HOME)
  --no-cli            do not link the claude-kit CLI anywhere (env CLAUDE_KIT_NO_CLI=1)
  --bin-dir <dir>     link the claude-kit CLI into this dir  (env CLAUDE_KIT_BIN_DIR)
                      (default: ~/.local/bin or ~/bin when on PATH)
  --yes, -y           answer yes to every question (installing jq, restoring backups, ...)
  --dry-run, -n       print every planned change and touch nothing
  --list-profiles     print the detected profiles and exit
  --uninstall         remove everything the kit created (asks before restoring backups)
  --custom ...        record what you removed or changed on purpose (last option; --custom --help)
  --help, -h          this help
EOF
}

# ---------------------------------------------------------------- path helpers
kit_os() {
  case "${CLAUDE_KIT_OS:-}" in macos|linux|windows) printf '%s' "$CLAUDE_KIT_OS"; return 0 ;; esac
  case "$(uname -s 2>/dev/null)" in
    Darwin*) printf 'macos' ;;
    MINGW*|MSYS*|CYGWIN*) printf 'windows' ;;
    *) printf 'linux' ;;
  esac
}
# jq_binary_mode: Git Bash on Windows runs a native jq.exe, which needs two adjustments; jq is
# then a wrapper function. Re-run after jq is installed mid-run.
#  - jq.exe writes CRLF line ends in text mode; the installer splits and compares LF text: -b.
#  - MSYS rewrites every argument that looks like a POSIX path when it starts a native program, so
#    `--arg p /c/work/.claude` reached jq as C:/work/.claude (and a multi-line list only had
#    its first line rewritten). That rewriting is switched off for jq, and only the real file
#    operands (and --slurpfile/--rawfile/--from-file files) are converted, with cygpath -m.
jq_binary_mode() {
  case "${OSTYPE:-}" in msys*|cygwin*) ;; *) return 0 ;; esac
  unset -f jq
  if command -v jq >/dev/null 2>&1 && command -v cygpath >/dev/null 2>&1 && command jq -b -n 1 >/dev/null 2>&1; then
    jq() { jq_win "$@"; }
  fi
  return 0
}
jq_win() {
  local a f=0 args=()
  while [ $# -gt 0 ]; do
    a="$1"; shift
    case "$a" in
      --arg|--argjson) args+=("$a" "$1" "$2"); shift 2 ;;
      --slurpfile|--rawfile) args+=("$a" "$1" "$(jq_win_path "$2")"); shift 2 ;;
      -f|--from-file) args+=("$a" "$(jq_win_path "$1")"); shift; f=1 ;;
      -?*) args+=("$a") ;;
      *) if [ "$f" = 0 ]; then args+=("$a"); f=1; else args+=("$(jq_win_path "$a")"); fi ;;   # the filter, then files
    esac
  done
  MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' command jq -b "${args[@]}"
}
jq_win_path() { case "$1" in /*) cygpath -m -- "$1" ;; *) printf '%s' "$1" ;; esac; }
jq_binary_mode
real_windows() { case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) return 0 ;; esac; return 1; }
# win_paths: backslash and drive-letter forms are path syntax only on Windows (elsewhere "\" is an
# ordinary file-name character)
win_paths() { [ "$(kit_os)" = windows ] || real_windows; }

# norm_path <p>: on Windows backslashes -> slashes and C:/x -> /c/x (cygpath); repeated slashes
# collapsed; trailing slashes dropped
norm_path() {
  local p="$1"
  if win_paths; then p=$(printf '%s' "$p" | tr '\\' '/'); fi
  p=$(printf '%s' "$p" | sed 's#//*#/#g')
  case "$p" in
    [A-Za-z]:/*|[A-Za-z]:)
      if command -v cygpath >/dev/null 2>&1; then p=$(cygpath -u "$p" 2>/dev/null || printf '%s' "$p"); fi ;;
  esac
  while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
  printf '%s' "$p"
}

# expand_path <raw>: strip quotes, expand ~ $HOME ${HOME} %USERPROFILE% $env:USERPROFILE $env:HOME,
# make absolute. Returns 1 (prints nothing) when an unresolvable variable remains.
expand_path() {
  local v="$1" pre winsyn=0
  v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"
  [ -n "$v" ] || return 1
  case "$v" in [A-Za-z]:\\*|[A-Za-z]:/*) winsyn=1 ;; esac
  for pre in '${HOME}' '$HOME' '%USERPROFILE%' '%HOME%' '${env:USERPROFILE}' '$env:USERPROFILE' '$env:HOME' '~'; do
    case "$v" in
      "$pre"|"$pre"/*|"$pre"\\*)
        case "$pre" in %*|*env:*) winsyn=1 ;; esac      # PowerShell / cmd syntax: "\" separates
        v="$HOME${v#"$pre"}"; break ;;
    esac
  done
  [ "$winsyn" = 1 ] && v=$(printf '%s' "$v" | tr '\\' '/')
  case "$v" in *'$'*|*%*%*) return 1 ;; esac
  v=$(norm_path "$v")
  case "$v" in /*) ;; *) v="$PWD/$v" ;; esac
  dot_norm "$v"
}

# dot_norm <absolute path>: resolve "." and ".." segments lexically (./b, sub/../b -> b)
dot_norm() {
  local IFS=/ part out=""
  set -f
  for part in $1; do
    case "$part" in
      ""|.) ;;
      ..) out="${out%/*}" ;;
      *) out="$out/$part" ;;
    esac
  done
  set +f
  printf '%s' "${out:-/}"
}

# realpath_of <path>: canonical path, following symlinks (dirs via cd -P, files via a readlink loop).
# Works for a missing leaf (prints the canonical parent + name). Portable: no readlink -f.
realpath_of() {
  local p="$1" d b t n=0
  while :; do
    if [ -d "$p" ]; then (cd -P "$p" 2>/dev/null && pwd -P) && return 0; printf '%s' "$p"; return 1; fi
    d=$(dirname "$p"); b=$(basename "$p")
    d=$(cd -P "$d" 2>/dev/null && pwd -P) || { printf '%s' "$p"; return 1; }
    [ "$d" = / ] && d=""
    p="$d/$b"
    if [ -L "$p" ]; then
      t=$(readlink "$p")
      case "$t" in /*) p="$t" ;; *) p="$d/$t" ;; esac
      n=$((n + 1)); [ "$n" -gt 40 ] && { printf '%s' "$p"; return 1; }
    else
      printf '%s' "$p"; return 0
    fi
  done
}

# vis <text>: control characters as ^X, so that a name from a record cannot steer the terminal. Only in $(...).
vis() {
  LC_ALL=C
  case "$1" in
    *[[:cntrl:]]*|*$'\302'[$'\200'-$'\237']*) printf '%s' "$1" | tr '\n' ' ' | cat -v ;;
    *) printf '%s' "$1" ;;
  esac
}
# disp <path>: ~/ form when under HOME; in --dry-run the absolute path follows in brackets, so a reader
# can see exactly which directory a planned change would touch. Only in $(...).
disp() {
  local p="$1" d
  case "$p" in
    "$HOME") d='~' ;;
    "$HOME"/*) d="~/${p#"$HOME"/}" ;;
    *)
      d="$p"
      if [ -n "$HOME_REAL" ] && [ "$HOME_REAL" != "$HOME" ]; then
        case "$p" in "$HOME_REAL"/*) d="~/${p#"$HOME_REAL"/}" ;; esac
      fi ;;
  esac
  if [ "${DRY:-0}" = 1 ] && [ "$d" != "$p" ]; then d="$d [$p]"; fi
  vis "$d"
}

# home_rel <path>: path relative to HOME (also when only the real paths match); returns 1 when outside
home_rel() {
  local r
  case "$1" in "$HOME"/*) printf '%s' "${1#"$HOME"/}"; return 0 ;; esac
  r=$(realpath_of "$1")
  case "$r" in "$HOME_REAL"/*) printf '%s' "${r#"$HOME_REAL"/}"; return 0 ;; esac
  return 1
}

# home_form <path>: "$HOME/rel" literal when under HOME (portable in hook commands), else the path
home_form() {
  local rel
  if rel=$(home_rel "$1"); then printf '$HOME/%s' "$rel"; else printf '%s' "$1"; fi
}

in_list() { case "$NL$2$NL" in *"$NL$1$NL"*) return 0 ;; esac; return 1; }
add_line() { if [ -z "$1" ]; then printf '%s' "$2"; else printf '%s\n%s' "$1" "$2"; fi; }

ends_with_newline() { [ -s "$1" ] && [ "$(tail -c 1 "$1" | od -An -tx1 | tr -d ' \n')" = "0a" ]; }

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else openssl dgst -sha256 "$1" | awk '{print $NF}'; fi
}

# ---------------------------------------------------------------- terminal / questions
TTY_OK=0
setup_tty() {
  local t="${CLAUDE_KIT_TTY:-}"
  [ "$t" = none ] && return 0
  if [ -n "$t" ]; then
    if (exec 3<"$t") 2>/dev/null; then exec 3<"$t"; TTY_OK=1; fi
    return 0
  fi
  if (exec 3</dev/tty) 2>/dev/null; then exec 3</dev/tty; TTY_OK=1
  elif [ -t 0 ]; then exec 3<&0; TTY_OK=1; fi
}

# read_answer <prompt> -> ANSWER; returns 1 without a terminal / on EOF / when the question cannot be shown ($UNSEEN)
read_answer() {
  ANSWER=""
  [ "$TTY_OK" = 1 ] || return 1
  [ -z "$UNSEEN" ] && out "$1 " >&2 || { UNSEEN=1; return 1; }
  IFS= read -r ANSWER <&3 || { err ""; return 1; }
  ANSWER=$(printf '%s' "$ANSWER" | tr -d '\r')
  return 0
}

# ask <question> <default y|n>: --yes -> yes; no terminal -> no. A question that cannot be shown: no; but once the work has begun it goes on with the default
ask() {
  if [ "$YES" = 1 ]; then say "$1 yes (--yes)"; return 0; fi
  read_answer "$1 [$( [ "$2" = y ] && echo Y/n || echo y/N )]" || { [ -n "$UNSEEN" ] && [ -n "$STARTED" ] && [ "$2" = y ]; return; }
  case "$ANSWER" in
    "") [ "$2" = y ] ;;
    [Yy]|[Yy][Ee][Ss]) return 0 ;;
    *) return 1 ;;
  esac
}

# act <description>: prints the change; returns 0 when it should really be done (not --dry-run)
act() {
  if [ "$DRY" = 1 ]; then say "  [dry-run] would $1"; return 1; fi
  say "  $1"; return 0
}

# ---------------------------------------------------------------- symlink capability
can_symlink() {
  [ "${CLAUDE_KIT_FORCE_NO_SYMLINK:-}" = 1 ] && return 1
  if [ -z "$SYMLINK_OK" ]; then
    SYMLINK_OK=no
    if real_windows; then
      local d; d=$(mktemp -d "${TMPDIR:-/tmp}/ck-ln.XXXXXX") || no_temp
      mkdir "$d/t" && ln -s "$d/t" "$d/l" 2>/dev/null && [ -L "$d/l" ] && SYMLINK_OK=yes
      rm -rf "$d"
    else
      SYMLINK_OK=yes
    fi
  fi
  [ "$SYMLINK_OK" = yes ]
}

# make_junction <target-dir> <link>: Windows directory junction (no admin needed).
# Off Windows (tests with CLAUDE_KIT_FORCE_NO_SYMLINK=1) it is emulated with a symlink.
make_junction() {
  if real_windows; then
    cmd //c mklink //J "$(cygpath -w "$2")" "$(cygpath -w "$1")" >/dev/null 2>&1   # "//" keeps MSYS from rewriting the flag into a path
  else
    ln -s "$1" "$2"
  fi
}
# remove_junction <link>: removes the junction itself. `rmdir` without /s never touches the target's
# contents, and it refuses a real non-empty directory, so a replaced junction is left alone.
remove_junction() {
  if real_windows; then cmd //c rmdir "$(cygpath -w "$1")" >/dev/null 2>&1
  else rm -f "$1"; fi
}

claude_running() {
  case "${CLAUDE_KIT_ASSUME_RUNNING:-}" in 1) return 0 ;; 0) return 1 ;; esac
  if real_windows; then
    tasklist //FI "IMAGENAME eq claude.exe" //NH 2>/dev/null | grep -qi 'claude.exe'
    return $?
  fi
  pgrep -x claude >/dev/null 2>&1 && return 0
  pgrep -f '(^|/)claude( |$)' >/dev/null 2>&1
}

# ---------------------------------------------------------------- jq programs
JQ_LIB='
def iskit($m): if type == "object" then ((.command // "") | tostring) as $c | any($m[]; . as $x | $c | contains($x)) else false end;
def strip_if(f; $prune):
  if type == "object" and (.hooks | type) == "object" then
    (.hooks | length) as $n0
    | .hooks |= (reduce keys[] as $k (.;
        if (.[$k] | type) == "array" then
          (.[$k] | map(
              if type == "object" and (.hooks | type) == "array" and any(.hooks[]; f)
              then (.hooks |= map(select(f | not))) | select((.hooks | length) > 0)
              else . end)) as $new
          | if $prune and ($new | length) == 0 and (.[$k] | length) > 0 then del(.[$k]) else .[$k] = $new end
        else . end))
    | if $prune and $n0 > 0 and (.hooks | length) == 0 then del(.hooks) else . end
  else . end;
def strip_groups($m; $prune): strip_if(iskit($m); $prune);
def subst($kh): (.. | strings) |= (split("__KIT_HOME__") | join($kh));
def add_hooks($frag): .hooks = (reduce ($frag | keys_unsorted[]) as $e ((.hooks // {}); .[$e] = ((.[$e] // []) + $frag[$e])));
def has_kit_groups($m): [.hooks? // {} | .[]? | arrays | .[] | objects | .hooks? | arrays | .[] | select(iskit($m))] | length > 0;
def hook_name: capture("\\Abash \"[^\"]*/hooks/(?<s>[^\"/]+)\\.sh\"(?<a>( +[A-Za-z0-9_-]+)*)\\z") | .s + ((.a // "") | gsub(" +"; ":"));
def shipped_hooks: reduce (.. | objects | .command? | strings | hook_name) as $n ([]; if any(.[]; . == $n) then . else . + [$n] end);
def kit_cmds($m): [.hooks? // {} | .[]? | arrays | .[] | objects | .hooks? | arrays | .[] | select(iskit($m)) | .command | tostring];
def as_shipped($N): [hook_name] | length > 0 and (.[0] as $x | any($N[]; . == $x));
def calls_hook($n): ($n | split(":")) as $w
  | test("/hooks/" + $w[0] + "\\.sh[\"\u0027]?" + ($w[1:] | map("\\s+[\"\u0027]?" + .) | join("")) + "(?![A-Za-z0-9_-])");
def hook_states($m; $f): ($f | shipped_hooks) as $N | kit_cmds($m) as $C | [$C[] | hook_name] as $P
  | $N[] | . as $n | {name: $n, state: (if any($P[]; . == $n) then "shipped"
      elif any($C[]; (as_shipped($N) | not) and calls_hook($n)) then "changed" else "missing" end)};
def customised($m; $f; $rec): ($rec | split("\n")) as $R
  | [hook_states($m; $f) | select(.state != "shipped") | .name | select(. as $n | any($R[]; . == "hooks/" + $n))];
def own_cmds($m; $f; $skip): ($f | shipped_hooks) as $N | [kit_cmds($m)[] | select((as_shipped($N) | not) and (. as $c | any($skip[]; . as $n | $c | calls_hook($n))))];
def also_called($m; $f; $skip): own_cmds($m; $f; $skip) as $own
  | [hook_states($m; $f) | select(.state == "changed") | .name | select(. as $n | (any($skip[]; . == $n) | not) and any($own[]; calls_hook($n)))];
def without_hooks($skip): with_entries(.value |= (map(.hooks |= map(select((.command | [hook_name] | .[0]) as $x | any($skip[]; . == $x) | not))) | map(select((.hooks | length) > 0))))
  | with_entries(select((.value | length) > 0));
def merge_kit($m; $f; $rec): customised($m; $f; $rec) as $skip | own_cmds($m; $f; $skip) as $own | also_called($m; $f; $skip) as $also
  | strip_if(iskit($m) and ((.command | tostring) as $c | any($own[]; . == $c) | not); false) | add_hooks($f | without_hooks($skip + $also));
def script_paths($m): . as $c | ([hook_name] | length) as $plain
  | if $plain > 0 then ["=" + capture("\\Abash \"(?<p>[^\"]*)\"").p] else
      [scan("(?:\"[^\"]*\"|\u0027[^\u0027]*\u0027|[^\\s\"\u0027;|&()<>])+") | gsub("[\"\u0027]"; "") | sub("\\A[A-Za-z_][A-Za-z_0-9]*="; "")
        | select(test("/hooks/[^/]+\\.sh\\z")) | . as $w | select(any($m[]; . as $x | $w | contains($x)))]
      | if length > 0 then . else [$c | scan("/hooks/[A-Za-z0-9._-]+\\.sh") | "@" + ltrimstr("/hooks/")] end
    end;
def prune_added($o):
  (($o | type) == "object" and ($o | has("hooks"))) as $ohas
  | (if $ohas and ($o.hooks | type) == "object" then $o.hooks else {} end) as $oh
  | (if type == "object" and (.hooks | type) == "object" then
       .hooks |= with_entries(select(.key as $k | (((.value | type) == "array") and ((.value | length) == 0) and (($oh | has($k)) | not)) | not))
     else . end)
  | (if type == "object" and .hooks == {} and ($ohas | not) then del(.hooks) else . end);
'

# About the hooks in JQ_LIB: a kit hook is named after its script and arguments ("session-start:code"). In a
# settings file it is "shipped" (the kit's own command), "changed" (another command that calls the kit's script)
# or "missing". merge_kit leaves out what is recorded as customised ($rec) and not there as shipped, and keeps the
# user's own command for it (own_cmds). A hook that such a command calls too is not added either (also_called): it would
# run twice. script_paths: the kit scripts that a command runs, "=path" (the kit's own form), "path" or "@script name".
settings_marks() { # JSON array of substrings that identify kit hook commands
  local k=""   # the kit home as the install spelled it, when that is another name of the same directory
  [ ! -f "$MANIFEST" ] || k=$(jq -r '.kit_home | strings' "$MANIFEST" 2>/dev/null)
  [ -n "$k" ] && [ "$k" -ef "$KH" ] || k="$KH"
  jq -cn --arg a "/.claude-kit/hooks/" --arg b "$KH_CMD/hooks/" --arg c "$KH/hooks/" --arg d "$k/hooks/" '[$a, $b, $c, $d] | unique'
}
json_object() { jq -es 'length == 1 and (.[0] | type == "object")' "$1" >/dev/null 2>&1; }   # (jq 1.6 -e accepts an empty file)
blank() { ! grep -q '[^[:space:]]' "$1" 2>/dev/null; }   # missing, empty or only white space

# ---------------------------------------------------------------- arguments
YES=0; DRY=0; ALL=0; MODE=""; PRIMARY_ARG=""; SHARE=""; ACTION=install; PROFILE_ARGS=""; KH_ARG=""
CUSTOM_OP=""; CUSTOM_ITEMS=""
# Isolation (e.g. a test run that must use the real HOME). --no-cli always wins over a --bin-dir
# given in any order or through the environment.
NO_CLI="${CLAUDE_KIT_NO_CLI:-}"; BIN_DIR_ARG="${CLAUDE_KIT_BIN_DIR:-}"
dir_value() { # option argument...: dies when the argument is missing or empty
  [ $# -ge 2 ] && [ -n "$2" ] || die "$1 needs a directory (it is missing or empty). Nothing was changed." 2
}
parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --profile) dir_value "$@"; PROFILE_ARGS=$(add_line "$PROFILE_ARGS" "$2"); shift ;;
      --profile=*) dir_value --profile "${1#*=}"; PROFILE_ARGS=$(add_line "$PROFILE_ARGS" "${1#*=}") ;;
      --all) ALL=1 ;;
      --mode) [ $# -ge 2 ] || die "--mode needs a value" 2; MODE="$2"; shift ;;
      --mode=*) MODE="${1#*=}" ;;
      --primary) dir_value "$@"; PRIMARY_ARG="$2"; shift ;;
      --primary=*) dir_value --primary "${1#*=}"; PRIMARY_ARG="${1#*=}" ;;
      --share) [ $# -ge 2 ] || die "--share needs a value" 2; SHARE="$2"; shift ;;
      --share=*) SHARE="${1#*=}" ;;
      --kit-home) dir_value "$@"; KH_ARG="$2"; shift ;;
      --kit-home=*) dir_value --kit-home "${1#*=}"; KH_ARG="${1#*=}" ;;
      # Cursor support was removed. The `claude-kit update` of an older kit replays these recorded
      # flags into the new installer, so they are accepted and ignored instead of failing the update.
      --no-cursor|--cursor-dir=*) ;;
      --cursor-dir) [ $# -ge 2 ] && shift ;;
      --no-cli) NO_CLI=1 ;;
      --bin-dir) dir_value "$@"; BIN_DIR_ARG="$2"; shift ;;
      --bin-dir=*) dir_value --bin-dir "${1#*=}"; BIN_DIR_ARG="${1#*=}" ;;
      --yes|-y) YES=1 ;;
      --dry-run|-n) DRY=1 ;;
      --uninstall) ACTION=uninstall ;;
      --list-profiles) ACTION=list ;;
      --status) ACTION=status ;;
      --doctor) ACTION=doctor ;;
      --custom) shift; parse_custom_args "$@"; return 0 ;;
      -h|--help) usage; exit 0 ;;
      *) usage >&2; die "unknown option: $1" 2 ;;
    esac
    shift
  done
  case "$MODE" in ""|independent|shared) ;; *) die "--mode must be independent or shared" 2 ;; esac
  case "$SHARE" in ""|config|config+history) ;; *) die "--share must be config or config+history" 2 ;; esac
}

custom_usage() {
  cat <<'EOF'
Usage: claude-kit custom [list]
       claude-kit custom add <item>... [--profile <dir>] [--dry-run]
       claude-kit custom add --all     [--profile <dir>] [--dry-run]
       claude-kit custom undo <item>... [--profile <dir>] [--dry-run]

Records what you removed or replaced on purpose. doctor then reports it as intentional, and an update or
a re-install leaves it as it is. Recording changes none of your files: make the change first, then record it.

Items:  CLAUDE.md                     the claude-kit block in CLAUDE.md
        hooks/<name>[:<argument>]     a kit hook in settings.json, e.g. hooks/lessons-index, hooks/session-start:code
        skills/<name>  commands/<name>  agents/<name>

add records an item in every profile where it is not as the kit installed it; --all records everything that
doctor reports and that the kit had certainly installed there, and prints each. What this version adds is not
part of --all, and neither is what 0.2.0 or older may not have installed when it was stopped: --all prints the
command that records it by name. After undo, the next update puts the item back.
EOF
}
parse_custom_args() {
  ACTION=custom; CUSTOM_OP=list
  case "${1:-}" in list|add|undo) CUSTOM_OP="$1"; shift ;; ""|-*) ;; *) custom_usage >&2; die "unknown subcommand: $1" 2 ;; esac
  while [ $# -gt 0 ]; do
    case "$1" in
      --all) ALL=1 ;;
      --profile) dir_value "$@"; PROFILE_ARGS=$(add_line "$PROFILE_ARGS" "$2"); shift ;;
      --profile=*) dir_value --profile "${1#*=}"; PROFILE_ARGS=$(add_line "$PROFILE_ARGS" "${1#*=}") ;;
      --dry-run|-n) DRY=1 ;;
      --yes|-y) YES=1 ;;
      -h|--help) custom_usage; exit 0 ;;
      -*) custom_usage >&2; die "unknown option: $1" 2 ;;
      *[!A-Za-z0-9._:/-]*|"") die "$1 is not a kit item (claude-kit custom --help). Nothing was recorded." 2 ;;
      *) CUSTOM_ITEMS=$(add_line "$CUSTOM_ITEMS" "$1") ;;
    esac
    shift
  done
  case "$CUSTOM_OP,$ALL,$CUSTOM_ITEMS" in
    list,0,|add,1,|add,0,?*|undo,0,?*) ;;
    *) custom_usage >&2; die "custom $CUSTOM_OP: name $( [ "$CUSTOM_OP" = add ] && echo 'one or more items, or --all' || { [ "$CUSTOM_OP" = undo ] && echo 'one or more items' || echo 'nothing'; })" 2 ;;
  esac
}

setup_paths() {
  local rel
  case "${HOME:-}" in
    /*|[A-Za-z]:/*|[A-Za-z]:\\*) ;;
    *) die "HOME must be an absolute path (got: ${HOME:-<unset>}). Nothing was changed." ;;
  esac
  HOME=$(norm_path "$HOME")
  [ -n "$HOME" ] && [ -d "$HOME" ] || die "HOME is not set to a directory"
  HOME_REAL=$(realpath_of "$HOME")
  local kh="${KH_ARG:-${CLAUDE_KIT_HOME:-$HOME/.claude-kit}}"
  KH=$(expand_path "$kh") || die "cannot resolve kit home: $kh"
  case "$KH" in *'"'*|*"$NL"*) die "kit home path must not contain quotes or newlines: $KH" ;; esac
  KH_CMD=$(home_form "$KH")            # used in Claude Code hook commands ($HOME stays literal)
  # KH_CMD lands inside double quotes in every hook command, where a backtick or backslash is live
  case "$KH_CMD" in *'`'*|*'\'*) die "kit home path must not contain backticks or backslashes (it is part of the hook commands): $KH" ;; esac
  if rel=$(home_rel "$KH"); then KH_IMPORT="~/$rel"; else KH_IMPORT="$KH"; fi
  MANIFEST="$KH/state/install.json"
  UNFINISHED="$KH/.claude-kit-unfinished"   # there while an install, update or uninstall runs, and after one that stopped
  TS="$(date +%Y%m%d-%H%M%S)-$$"
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/claude-kit-work.XXXXXX" 2>&1) || no_temp "${WORK##*: }"
  : > "$WORK/going" || no_temp
  MAIN_PID=$$
  trap 'trap "" USR1; TOLD=1; exit 1' USR1     # (no_temp)
  trap on_exit EXIT
  # (not with warn: bash 3.2 runs a trap again for each command in it when that sends a signal, as go_on can)
  trap 'err "claude-kit: warning: interrupted"; exit 130' INT
  trap 'TOLD=1; err "claude-kit: warning: terminated"; exit 143' TERM
  trap : PIPE     # (a message of bash itself that nobody reads must not end the run half-way. Programs that it starts are not affected)
  if real_windows; then export MSYS="${MSYS:+$MSYS }winsymlinks:nativestrict"; fi
  KIT_VERSION="${CLAUDE_KIT_VERSION:-$(cat "$PAYLOAD/VERSION" 2>/dev/null || echo unknown)}"
  [ "$NO_CLI" = 1 ] || NO_CLI=""
  BIN_DIR=""; if [ -n "$BIN_DIR_ARG" ]; then BIN_DIR=$(expand_path "$BIN_DIR_ARG") || die "cannot resolve --bin-dir"; fi
}

# ---------------------------------------------------------------- prerequisites
jq_install_cmd() {
  local sudo=""
  [ "$(id -u 2>/dev/null)" = 0 ] || sudo="sudo "
  if command -v brew >/dev/null 2>&1; then echo "brew install jq"
  elif command -v apt-get >/dev/null 2>&1; then echo "${sudo}apt-get install -y jq"
  elif command -v dnf >/dev/null 2>&1; then echo "${sudo}dnf install -y jq"
  elif command -v pacman >/dev/null 2>&1; then echo "${sudo}pacman -S --noconfirm jq"
  elif command -v winget >/dev/null 2>&1 || command -v winget.exe >/dev/null 2>&1; then
    echo "winget install --id jqlang.jq -e --accept-source-agreements --accept-package-agreements"
  fi
}

ensure_jq() {
  command -v jq >/dev/null 2>&1 && return 0
  local cmd; cmd=$(jq_install_cmd)
  if [ -z "$cmd" ]; then
    die "jq is required but not installed, and no supported package manager was found.
  Install jq (https://jqlang.org/download/), e.g. one of:
    brew install jq | sudo apt-get install -y jq | sudo dnf install -y jq | winget install jqlang.jq
  then run the installer again. Nothing was changed." 3
  fi
  if [ "$DRY" != 1 ] && ask "jq is required. Install it now with: $cmd ?" n; then
    sh -c "$cmd" || true
    if ! command -v jq >/dev/null 2>&1 && [ -n "${LOCALAPPDATA:-}" ]; then
      PATH="$PATH:$(norm_path "$LOCALAPPDATA")/Microsoft/WinGet/Links"
    fi
    command -v jq >/dev/null 2>&1 && { jq_binary_mode; return 0; }
    die "jq is still not available after: $cmd
  Install it manually, open a new terminal and run the installer again. Nothing was changed." 3
  fi
  die "jq is required. Install it with:
    $cmd
  then run the installer again. Nothing was changed." 3
}

# ---------------------------------------------------------------- profile detection
is_profile() {
  local d="$1" m
  [ -d "$d" ] || return 1
  for m in $PROFILE_MARKERS; do [ -e "$d/$m" ] && return 0; done
  return 1
}

rc_files() {
  local f
  for f in .zshrc .zprofile .zshenv .bashrc .bash_profile .profile .config/fish/config.fish \
           Documents/PowerShell/Microsoft.PowerShell_profile.ps1 \
           Documents/WindowsPowerShell/Microsoft.PowerShell_profile.ps1 \
           OneDrive/Documents/PowerShell/Microsoft.PowerShell_profile.ps1 \
           OneDrive/Documents/WindowsPowerShell/Microsoft.PowerShell_profile.ps1 \
           .config/powershell/Microsoft.PowerShell_profile.ps1; do
    [ -f "$HOME/$f" ] && printf '%s\n' "$HOME/$f"
  done
}

# rc_values <file>: raw values assigned to CLAUDE_CONFIG_DIR (sh/zsh/bash/PowerShell "=" form, fish "set" form)
rc_values() {
  local q="'" body
  body=$(grep -v '^[[:space:]]*#' "$1" 2>/dev/null)
  printf '%s\n' "$body" | grep -oE "CLAUDE_CONFIG_DIR[[:space:]]*=[[:space:]]*(\"[^\"]*\"|$q[^$q]*$q|[^[:space:];$q\"\`)|&]+)" \
    | sed -E 's/^CLAUDE_CONFIG_DIR[[:space:]]*=[[:space:]]*//'
  printf '%s\n' "$body" | grep -oE "set[[:space:]]+(-[A-Za-z]+[[:space:]]+)*CLAUDE_CONFIG_DIR[[:space:]]+(\"[^\"]*\"|$q[^$q]*$q|[^[:space:];$q\"]+)" \
    | sed -E 's/.*CLAUDE_CONFIG_DIR[[:space:]]+//'
}

candidates() {
  local d f v
  if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then expand_path "$CLAUDE_CONFIG_DIR" && echo; fi
  printf '%s\n' "$HOME/.claude"
  for d in "$HOME"/.claude-* "$HOME"/.config/claude*; do [ -d "$d" ] && printf '%s\n' "$d"; done
  rc_files | while IFS= read -r f; do
    rc_values "$f" | while IFS= read -r v; do
      [ -n "$v" ] || continue
      expand_path "$v" && echo
    done
  done
}

# detect_profiles -> PROFILES (newline list, display order, deduped by real path)
detect_profiles() {
  local c r seen="" khr
  PROFILES=""
  khr=$(realpath_of "$KH")
  { while IFS= read -r c; do
    [ -n "$c" ] || continue
    is_profile "$c" || continue
    r=$(realpath_of "$c")
    [ "$r" = "$khr" ] && continue
    in_list "$r" "$seen" && continue
    seen=$(add_line "$seen" "$r")
    PROFILES=$(add_line "$PROFILES" "$c")
  done; :; } <<EOF || no_temp
$(candidates)
EOF
}

# share_info <profile>: "owner<TAB>item item ..." lines for items that resolve into another profile
share_info() {
  local p="$1" pr item r q qr owners="" o items
  pr=$(realpath_of "$p")
  for item in $CONFIG_ITEMS $HISTORY_ITEMS; do
    [ -e "$p/$item" ] || continue
    r=$(realpath_of "$p/$item")
    [ "$r" = "$pr/$item" ] && continue
    { while IFS= read -r q; do
      [ -n "$q" ] && [ "$q" != "$p" ] || continue
      qr=$(realpath_of "$q")
      if [ "$r" = "$qr/$item" ]; then
        eval "items=\${SI_$(printf '%s' "$q" | cksum | cut -d' ' -f1):-}"
        eval "SI_$(printf '%s' "$q" | cksum | cut -d' ' -f1)=\"\$items \$item\""
        in_list "$q" "$owners" || owners=$(add_line "$owners" "$q")
        break
      fi
    done; :; } <<EOF || no_temp
$PROFILES
EOF
  done
  { while IFS= read -r o; do
    [ -n "$o" ] || continue
    eval "items=\${SI_$(printf '%s' "$o" | cksum | cut -d' ' -f1):-}"
    eval "unset SI_$(printf '%s' "$o" | cksum | cut -d' ' -f1)"
    printf '%s\t%s\n' "$o" "${items# }"
  done; :; } <<EOF || no_temp
$owners
EOF
}

share_text() { # profile -> " (shares a, b with ~/.x)" or ""
  local out="" o items
  { while IFS="$TAB" read -r o items; do
    [ -n "$o" ] || continue
    items=$(printf '%s' "$items" | sed 's/ /, /g')
    out="${out:+$out; }shares $items with $(disp "$o")"
  done; :; } <<EOF || no_temp
$(share_info "$1")
EOF
  [ -n "$out" ] && printf ' (%s)' "$out"
}

print_profiles() {
  local p i=0
  { while IFS= read -r p; do
    [ -n "$p" ] || continue
    i=$((i + 1))
    say "  $i) $(disp "$p")$(share_text "$p")"
  done; :; } <<EOF || no_temp
$PROFILES
EOF
}

nth_profile() { printf '%s\n' "$PROFILES" | sed -n "${1}p"; }
count_lines() { if [ -z "$1" ]; then echo 0; else printf '%s\n' "$1" | wc -l | tr -d ' '; fi; }

# ---------------------------------------------------------------- selection
select_profiles() {
  local p n tok
  SELECTED=""
  if [ -n "$PROFILE_ARGS" ]; then
    { while IFS= read -r p; do
      [ -n "$p" ] || continue
      p=$(expand_path "$p") || die "cannot resolve profile path"
      in_list "$p" "$SELECTED" || SELECTED=$(add_line "$SELECTED" "$p")
    done; :; } <<EOF || no_temp
$PROFILE_ARGS
EOF
  fi
  if [ "$ALL" = 1 ]; then
    { while IFS= read -r p; do
      [ -n "$p" ] || continue
      in_list "$p" "$SELECTED" || SELECTED=$(add_line "$SELECTED" "$p")
    done; :; } <<EOF || no_temp
$PROFILES
EOF
  fi
  if [ -z "$PROFILE_ARGS" ] && [ "$ALL" != 1 ]; then
    # interactive menu
    if [ -z "$PROFILES" ]; then
      say "No Claude Code profile found."
      if ask "Create ~/.claude and install there?" y; then SELECTED="$HOME/.claude"; else die "nothing selected; nothing changed"; fi
    else
      read_answer "Select profiles: numbers separated by spaces, a = all, p = type a path, q = quit [1]:" || die "no answer; nothing changed"
      [ -n "$ANSWER" ] || ANSWER=1
      n=$(count_lines "$PROFILES")
      for tok in $ANSWER; do
        case "$tok" in
          q|Q) die "cancelled; nothing changed" ;;
          a|A) SELECTED="$PROFILES" ;;
          p|P)
            read_answer "Profile path:" || die "no answer; nothing changed"
            p=$(expand_path "$ANSWER") || die "cannot resolve: $ANSWER"
            in_list "$p" "$SELECTED" || SELECTED=$(add_line "$SELECTED" "$p") ;;
          *[!0-9]*|"") die "invalid choice: $tok" 2 ;;
          *)
            [ "$tok" -ge 1 ] && [ "$tok" -le "$n" ] || die "invalid choice: $tok" 2
            p=$(nth_profile "$tok")
            in_list "$p" "$SELECTED" || SELECTED=$(add_line "$SELECTED" "$p") ;;
        esac
      done
    fi
  fi
  if [ -z "$SELECTED" ]; then
    # --all with nothing detected
    say "No Claude Code profile found."
    if ask "Create ~/.claude and install there?" n; then SELECTED="$HOME/.claude"
    else die "no profile found. Pass --profile ~/.claude (or --yes to create it). Nothing changed." 2; fi
  fi
}

select_mode() {
  local n; n=$(count_lines "$SELECTED")
  if [ -z "$MODE" ]; then
    if [ "$n" -gt 1 ] && [ -z "$PROFILE_ARGS" ] && [ "$ALL" != 1 ]; then
      say "Mode:"
      say "  1) Independent - each profile gets its own settings merge (default)"
      say "  2) Shared - the other profiles link their config to one primary profile"
      read_answer "Choose mode [1]:" || ANSWER=1
      case "$ANSWER" in 2|s|shared) MODE=shared ;; *) MODE=independent ;; esac
    else
      MODE=independent
    fi
  fi
  [ "$MODE" = shared ] || return 0
  local p i
  if [ -n "$PRIMARY_ARG" ]; then
    PRIMARY=$(expand_path "$PRIMARY_ARG") || die "cannot resolve --primary"
  elif [ "$TTY_OK" = 1 ] && [ "$YES" != 1 ] && [ "$n" -gt 1 ]; then
    say "Primary profile (the others will link to it):"
    i=0
    { while IFS= read -r p; do i=$((i + 1)); say "  $i) $(disp "$p")"; done; :; } <<EOF || no_temp
$SELECTED
EOF
    read_answer "Choose primary [1]:" || ANSWER=1
    [ -n "$ANSWER" ] || ANSWER=1
    PRIMARY=$(printf '%s\n' "$SELECTED" | sed -n "${ANSWER}p")
    [ -n "$PRIMARY" ] || die "invalid primary choice" 2
  else
    if in_list "$HOME/.claude" "$SELECTED"; then PRIMARY="$HOME/.claude"; else PRIMARY=$(printf '%s\n' "$SELECTED" | sed -n 1p); fi
  fi
  in_list "$PRIMARY" "$SELECTED" || SELECTED=$(printf '%s\n%s' "$PRIMARY" "$SELECTED")
  if [ -z "$SHARE" ]; then
    if [ "$TTY_OK" = 1 ] && [ "$YES" != 1 ] && [ -z "$PROFILE_ARGS" ] && [ "$ALL" != 1 ]; then
      say "Share level:"
      say "  1) config - CLAUDE.md, settings.json, skills, commands, agents, output-styles, hooks, lessons (default)"
      say "  2) config+history - also projects (memory), history, plans, todos, sessions, plugins and caches"
      read_answer "Choose share level [1]:" || ANSWER=1
      case "$ANSWER" in 2) SHARE=config+history ;; *) SHARE=config ;; esac
    else
      SHARE=config
    fi
  fi
}

share_items() { if [ "$SHARE" = config+history ]; then echo "$CONFIG_ITEMS $HISTORY_ITEMS"; else echo "$CONFIG_ITEMS"; fi; }

# ---------------------------------------------------------------- journal and manifest records
# Every change is journaled to $KH/state/journal.jsonl BEFORE it is made. The journal is folded into
# the manifest at the end of the run and by the EXIT/INT/TERM trap, so an interrupted run can still be
# uninstalled; uninstall also folds a journal that was never folded.
JOURNAL=""
LEFTOVERS=""   # manifests of kit homes an interrupted run left behind, oldest first (see recover_records)
on_disk() { [ -e "$1" ] || [ -L "$1" ]; }
# merge_leftovers <journal>: adds the records of the leftover manifests to a journal. They are older than
# this install's own: a newer record of the same path wins, while their original backups (the true pre-kit
# originals) win for originals. When this install has a manifest of its own, only the records that lead to
# a user's original still on disk are added, so entries it dropped since do not come back.
merge_leftovers() {
  local m b line
  { : > "$WORK/leftover.jsonl"; } && { : > "$WORK/leftover.custom"; } || no_temp
  { while IFS= read -r m; do
    [ -n "$m" ] && jq -e . "$m" >/dev/null 2>&1 || continue
    jq -c '{rec: "leftover-run", profiles: (.profiles // []), bin_dirs: (.bin_dirs // [])},
           ((.originals // [])[] | {rec: "leftover-original"} + .),
           ((.backups // [])[] | {rec: "backup", path: .})' "$m" >> "$WORK/leftover.jsonl" || die "cannot merge $m"
    jq -c '(.created // [])[] | {rec: "leftover-created"} + .' "$m" > "$WORK/leftover.created" || die "cannot merge $m"
    if [ -f "$MANIFEST" ]; then
      while IFS= read -r line; do
        b=$(printf '%s' "$line" | jq -r '.backup // ""')
        if [ -n "$b" ] && on_disk "$b"; then put_more "$WORK/leftover.jsonl" "$line" || no_temp; fi
      done < "$WORK/leftover.created"
    else
      cat "$WORK/leftover.created" >> "$WORK/leftover.jsonl" || no_temp
      jq -c '(.customs // [])[] | objects | {rec: "leftover-custom"} + .' "$m" > "$WORK/leftover.custom" || die "cannot merge $m"   # (of the newest one only)
    fi
  done; :; } <<EOF || no_temp
$LEFTOVERS
EOF
  cat "$WORK/leftover.custom" >> "$WORK/leftover.jsonl" || no_temp
  [ ! -s "$WORK/leftover.jsonl" ] || cat "$WORK/leftover.jsonl" >> "$1" || die "cannot write $1"
}
run_record() {
  jq -cn --arg v "$KIT_VERSION" --arg kh "$KH" --arg mode "$MODE" --arg primary "${PRIMARY:-}" --arg share "${SHARE:-}" \
    --arg ncli "$NO_CLI" --arg bdir "$( [ "$NO_CLI" = 1 ] || printf '%s' "$BIN_DIR")" \
    --arg profiles "$SELECTED" '{rec: "run", version: $v, kit_home: $kh, mode: $mode, primary: $primary, share: $share,
      no_cli: ($ncli == "1"), bin_dir: $bdir,
      profiles: ($profiles | split("\n") | map(select(length > 0)))}'
}
# mark_unfinished <install|uninstall> [kit home]: writes $UNFINISHED as a whole or not at all. (On a full disk ">" leaves an empty file, or empties the
# one that was there.) 1 when it cannot; $WHY then says why.
WHY=""
mark_unfinished() {
  local f="${2:-$KH}/${UNFINISHED##*/}" t; go_on
  t="${f%/*}/.claude-kit.tmp.$$"; TMPF="$t"
  WHY=$( { (echo "$1") > "$t" && mv -f "$t" "$f"; } 2>&1 ) && return 0     # (a subshell: when its echo fails, bash 3.2 prints the text with the next message)
  rm -f "$t" 2>/dev/null
  WHY="cannot write $(disp "$f") (${WHY##*: }). Make room on the disk or fix the permissions of the kit home"; return 1
}
journal_start() {
  local b
  [ "$DRY" = 1 ] && return 0
  mkdir -p "$KH/state" || die "cannot create $KH/state"
  chmod go-rwx "$KH/state" 2>/dev/null     # the hooks keep edit logs and transcript extracts in it
  JOURNAL="$KH/state/journal.jsonl"
  mark_unfinished install || die "$WHY, and run the installer again."
  STARTED="It did not finish. What was done is recorded."      # (in place: the kit home was not replaced)
  merge_leftovers "$JOURNAL"
  run_record >> "$JOURNAL" || die "cannot write $JOURNAL"
  { while IFS= read -r b; do [ -z "$b" ] || rec_backup "$b"; done; :; } <<EOF || no_temp
$SAVED
EOF
}
jrec() { # one JSON object line
  [ -n "$JOURNAL" ] && [ "$DRY" != 1 ] || return 0
  go_on; put_more "$JOURNAL" "$1" || die "cannot write the journal $JOURNAL${STARTED:+. $STARTED}"
}
rec_created() { # type path target backup [hash]
  jrec "$(jq -cn --arg t "$1" --arg p "$2" --arg g "$3" --arg b "$4" --arg h "${5:-}" \
    '{rec: "created", type: $t, path: $p} + (if $g != "" then {target: $g} else {} end) + (if $b != "" then {backup: $b} else {} end) + (if $h != "" then {hash: $h} else {} end)')"
}
rec_original() { # path backup-or-empty kind
  jrec "$(jq -cn --arg p "$1" --arg b "$2" --arg k "$3" '{rec: "original", path: $p, backup: (if $b == "" then null else $b end), kind: $k}')"
}
rec_custom() { jrec "$(jq -cn --arg r "$1" --arg i "$2" --arg f "$3" '{rec: $r, item: $i, file: $f}')"; }   # custom|custom-undo item file
rec_hooks() { jrec "$(jq -cn --arg f "$1" --argjson n "$(fragment_json | jq -c "$JQ_LIB shipped_hooks")" '{rec: "hooks", file: $f, names: $n}')"; }   # settings file: the hooks of this version were merged into it
rec_backup() { jrec "$(jq -cn --arg p "$1" '{rec: "backup", path: $p}')"; }
rec_removed() { jrec "$(jq -cn --arg p "$1" '{rec: "removed", path: $p}')"; }   # drop the created entry for a path
known_manifests() { [ -f "$MANIFEST" ] && printf '%s\n' "$MANIFEST"; [ -n "$LEFTOVERS" ] && printf '%s\n' "$LEFTOVERS"; return 0; }
old_has_original() {
  local m
  { while IFS= read -r m; do
    [ -n "$m" ] && jq -e --arg p "$1" '(.originals // []) | any(.path == $p)' "$m" >/dev/null 2>&1 && return 0
  done; :; } <<EOF || no_temp
$(known_manifests)
EOF
  return 1
}
# oldest_clean_backup <real-file> <kind>: the oldest kit-made backup of that file without kit content
# (the pre-kit original), for kit content found in place without any record
oldest_clean_backup() {
  local f="$1" kind="$2" d c
  { while IFS= read -r d; do
    [ -n "$d" ] || continue
    c="$d/$(basename "$f")"
    [ -f "$c" ] || continue
    case "$kind" in
      claude-md) [ "$(block_state "$c")" = none ] || continue ;;
      settings) ! blank "$c" && jq -e --argjson m "$(settings_marks)" "$JQ_LIB has_kit_groups(\$m)" "$c" >/dev/null 2>&1 && continue ;;
    esac
    printf '%s' "$c"; return 0
  done; :; } <<EOF || no_temp
$(ls -1d "$(dirname "$f")"/.claude-kit-backups/*/ 2>/dev/null | sed 's#/$##' | LC_ALL=C sort)
EOF
  return 1
}
has_kit_content() { # real-file kind
  [ -f "$1" ] || return 1
  case "$2" in
    claude-md) [ "$(block_state "$1")" = ok ] ;;
    settings) ! blank "$1" && jq -e --argjson m "$(settings_marks)" "$JQ_LIB has_kit_groups(\$m)" "$1" >/dev/null 2>&1 ;;
  esac
}
# record_original <real-file> <fresh-backup-or-empty> <kind>: once per file; kit content found in place
# without a record points at the oldest clean kit-made backup instead
record_original() {
  local o="$2"
  old_has_original "$1" && return 0
  if has_kit_content "$1" "$3"; then o=$(oldest_clean_backup "$1" "$3") || o=""; fi
  rec_original "$1" "$o" "$3"
}
# old_copy_hash <path>: prints the recorded content hash when the newest manifest record says "copy"
old_copy_hash() {
  local m
  { while IFS= read -r m; do
    [ -n "$m" ] || continue
    jq -e -r --arg p "$1" '[(.created // [])[] | select(.path == $p)] | last | select(.type == "copy") | (.hash // "")' "$m" 2>/dev/null && return 0
  done; :; } <<EOF || no_temp
$(known_manifests)
EOF
  return 1
}

# copy_hash <path>: content hash of a file or a directory tree (.DS_Store, which macOS adds by itself, does not count)
copy_hash() {
  if [ -d "$1" ]; then
    (cd "$1" && find . \( -type f -o -type l \) ! -name .DS_Store | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(if [ -L "$f" ]; then readlink "$f"; else cksum < "$f"; fi)"; done) | cksum | awk '{print $1 "-" $2}'
  elif [ -f "$1" ]; then cksum < "$1" | awk '{print $1 "-" $2}'; fi
}

# fold_state <state dir>: merge its journal.jsonl into its install.json, then remove the journal. The
# records are applied in the order they were written, so the newest one per path wins ("created" or
# "removed"); the oldest original backup wins. A share record that replaces one with a backup keeps that
# backup, so the user's original is never forgotten. Folding the same journal twice changes nothing.
fold_state() {
  local j="$1/journal.jsonl" m="$1/install.json"
  go_on; [ -f "$j" ] || return 0
  # A run that finishes has $UNFINISHED until its journal is folded. 0.2.0 and older had only the journal: what it shows must not end with it.
  if [ ! -f "${1%/*}/${UNFINISHED##*/}" ] && grep -q '"rec":"run"' "$j"; then mark_unfinished install "${1%/*}" || { warn "$WHY; $j is kept for the next run"; return 1; }; fi
  { if [ -f "$m" ] && jq -e . "$m" >/dev/null 2>&1; then cp "$m" "$WORK/old.json"; else put "$WORK/old.json" '{}'; fi; } || { warn "cannot copy $m to $WORK; $j is kept for the next run"; return 1; }
  jq -nR --slurpfile old "$WORK/old.json" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
    def uniq: reduce .[] as $x ([]; if index([$x]) then . else . + [$x] end);
    def first_per_path: reduce .[] as $x ([]; if any(.[]; .path == $x.path) then . else . + [$x] end);
    def shared: .type == "share-link" or .type == "junction" or .type == "import-file";
    def newest_per_path: reduce .[] as $x ([];
      ([.[] | select(.path == $x.path)] | last // {}) as $p
      | map(select(.path != $x.path))
      + (if $x.rec == "removed" then []
         elif ($x | shared) and ($p | shared) and ($x.backup // "") == "" and ($p.backup // "") != "" then [$x + {backup: $p.backup}]
         else [$x] end));
    [inputs | (try fromjson catch empty) | objects] as $J
    | ($old[0] // {}) as $o
    | ([$J[] | select(.rec == "run")] | last // {}) as $r
    | [$J[] | select(.rec == "leftover-run")] as $L
    | { version: ($r.version // $o.version), kit_home: ($r.kit_home // $o.kit_home), mode: ($r.mode // $o.mode),
        primary: ($r.primary // $o.primary), share: ($r.share // $o.share),
        profiles: (($L + [$o] + [$J[] | select(.rec == "run")] | map((.profiles // [])[])) | uniq),
        bin_dirs: (($L + [$o] + [$J[] | select(.rec == "run")] | map(((.bin_dirs // [])[]), (if .rec == "run" then (.bin_dir // empty) else empty end)) | map(select(. != ""))) | uniq),
        no_cli: (if ($r | has("no_cli")) then $r.no_cli else ($o.no_cli // false) end),
        bin_dir: (if ($r | has("bin_dir")) then $r.bin_dir else ($o.bin_dir // "") end),
        created: (([$J[] | select(.rec == "leftover-created")] + [($o.created // [])[] | objects]
                   + [$J[] | select(.rec == "created" or .rec == "removed")]) | newest_per_path | map(del(.rec))),
        originals: (([$J[] | select(.rec == "leftover-original")] + ($o.originals // []) + [$J[] | select(.rec == "original")])
                    | map(if type == "object" then del(.rec) else . end) | first_per_path),
        backups: ((($o.backups // []) + [$J[] | select(.rec == "backup") | .path]) | uniq),
        customs: (reduce ([$J[] | select(.rec == "leftover-custom")] + [($o.customs // [])[] | objects] + [$J[] | select(.rec == "custom" or .rec == "custom-undo")])[] as $x ([];
          map(select(.item != $x.item or .file != $x.file)) + (if $x.rec == "custom-undo" then [] else [{item: $x.item, file: $x.file}] end))),
        installed_hooks: (reduce (($o.installed_hooks // []) + [$J[] | select(.rec == "hooks")])[] as $x ([]; map(select(.file != $x.file)) + [{file: $x.file, names: $x.names}])),
        updated_at: $now }' "$j" > "$WORK/manifest.json" || { warn "cannot fold $j into the manifest; it is kept for the next run"; return 1; }
  write_atomic "$m" "$WORK/manifest.json" && rm -f "$j"
}

# ---------------------------------------------------------------- recorded customisations
# What the user removed or replaced on purpose, in the manifest as {item, file}. The file is the real one that the
# item is in (settings.json, CLAUDE.md) or the real path of the skill, command or agent, so profiles that share it
# share the record. A record counts only while the item is not there as the kit installs it: then doctor reports it
# as intentional, and an install leaves it alone.
CUSTOMS=""   # "item<US>file" lines
# require_customs: a list of records that cannot be read must stop a run before it changes anything; taken for "no
# records", an update would undo what the user recorded.
customs_ok() { # manifest
  jq -es 'length == 0 or (.[0] | type) != "object" or (.[0].customs | . == null or (type == "array" and all(.[]; type == "object"
    and (.item | type == "string" and test("\\A[A-Za-z0-9._:/-]+\\z")) and (.file | type == "string" and (test("[\n\u001f]") | not)))))' "$1" >/dev/null 2>&1 \
    || ! jq -e . "$1" >/dev/null 2>&1      # (not JSON at all is reported elsewhere)
}
customs_help() { # manifest
  printf '%s' "the recorded customisations in $(disp "$1") are damaged (\"customs\" must be a list of {\"item\", \"file\"} objects). Repair that field; or forget all records with
    jq 'del(.customs)' \"$(vis "$1")\" > \"$(vis "$1").new\" && mv \"$(vis "$1").new\" \"$(vis "$1")\"
  and record your changes again (claude-kit custom add) before the next update"
}
require_customs() {
  local m
  { while IFS= read -r m; do
    [ -f "$m" ] || continue
    customs_ok "$m" || die "$(customs_help "$m"). Nothing was changed."
  done; :; } <<EOF || no_temp
$(printf '%s\n' "$MANIFEST"; leftover_dirs | sed 's#$#/state/install.json#')
EOF
}
load_customs() {
  local m="$MANIFEST"
  [ -f "$m" ] || m=$(printf '%s\n' "$LEFTOVERS" | tail -n 1)   # the newest one
  CUSTOMS=""
  [ -z "$m" ] || CUSTOMS=$(jq -r '(.customs // [])[] | objects | [.item, .file] | select(all(.[]; type == "string")) | join("\u001f")' "$m" 2>/dev/null)
}
is_custom() { [ -n "$CUSTOMS" ] && in_list "$1$US$2" "$CUSTOMS"; }   # item file
customs_in() { # file -> the items recorded for it
  local i f
  { while IFS="$US" read -r i f; do [ "$f" != "$1" ] || printf '%s\n' "$i"; done; :; } <<EOF || no_temp
$CUSTOMS
EOF
}
kit_files() { # payload or kit home -> its skills, commands and agents
  local k f
  for k in $KIT_KINDS; do
    for f in "$1/$k"/*; do
      if [ "$k" = skills ]; then [ -d "$f" ] || continue; else case "$f" in *.md) [ -f "$f" ] || continue ;; *) continue ;; esac; fi
      say "$k/${f##*/}"
    done
  done
}
kit_items() { # -> every item of the payload that can be recorded
  say CLAUDE.md
  jq -r "$JQ_LIB shipped_hooks[] | \"hooks/\" + ." "$PAYLOAD/hooks/settings.fragment.json" 2>/dev/null
  kit_files "$PAYLOAD"
}
item_file() { # profile item -> the file its record is about
  case "$2" in
    CLAUDE.md) realpath_of "$1/CLAUDE.md" ;;
    hooks/*) realpath_of "$1/settings.json" ;;
    *) printf '%s/%s' "$(realpath_of "$1/${2%%/*}")" "${2#*/}" ;;
  esac
}
# kit_content <item> <hash>: 0 when that is the content the kit has for it. Not an edit made through a link: that is in the kit home too.
kit_content() {
  [ ! "$PAYLOAD" -ef "$KH" ] && [ "$2" = "$(copy_hash "$PAYLOAD/$1")" ] && return 0
  [ "$2" = "$(copy_hash "$KH/$1")" ] && ! edited_items "$KH" | grep -qxF -e "$1"
}
# item_state <item> <file>: shipped (as the kit installs it) | changed | missing | unreadable
item_state() {
  local h
  case "$1" in
    CLAUDE.md)
      case "$(block_state "$2")" in
        none) echo missing ;;
        ok) if [ -z "$(block_own "$2")" ] && block_inner "$2" | grep -q '[^[:space:]]'; then echo shipped; else echo changed; fi ;;
        *) echo unreadable ;;
      esac ;;
    hooks/*) hook_states "$2" | sed -n "s#^${1#hooks/} ##p" | grep . || echo unreadable ;;
    *)
      if ! on_disk "$2"; then echo missing
      elif [ -L "$2" ]; then if kit_item_owned "$2"; then echo shipped; else echo changed; fi
      else
        h=$(copy_hash "$2")
        if kit_content "$1" "$h" || known_manifests | while IFS= read -r m; do jq -e --arg i "/$1" --arg h "$h" \
            '(.created // []) | any(.type == "copy" and .hash == $h and (.path | endswith($i)))' "$m" >/dev/null 2>&1 && echo; done | grep -q ''; then echo shipped
        else echo changed; fi
      fi ;;
  esac
}
hooks_src() { if blank "$1"; then echo '{}'; else cat "$1"; fi; }   # settings file (merged as {} when missing or empty)
hook_states() { # settings file -> "name state" per kit hook; nothing when it or the kit's list of hooks cannot be read
  hooks_src "$1" | jq -r --argjson m "$(settings_marks)" --argjson f "$(fragment_json)" "$JQ_LIB hook_states(\$m; \$f) | .name + \" \" + .state" 2>/dev/null
}
has_original() { # real file, kind: 0 when the kit has merged into it
  local x
  { while IFS= read -r x; do [ -n "$x" ] && { [ "$x" = "$1" ] || [ "$(realpath_of "$x")" = "$1" ]; } && return 0; done; :; } <<EOF || no_temp
$(jq -r --arg k "$2" '(.originals // [])[] | objects | select(.kind == $k) | .path | strings' "$MANIFEST" 2>/dev/null)
EOF
  return 1
}
# What an install has put where. This version notes the hooks that it merges, and a run that does not finish leaves $UNFINISHED. 0.2.0 and older
# did neither: told to stop (Ctrl-C, TERM), they left a manifest like that of a finished run. Whatever is missing then is what the user removed, or
# what was not installed yet. "custom add --all" must not take the one for the other, so from such a manifest it records only what is certain:
#  - Hooks: a merge writes all hooks of its version at once. So the hooks of 0.1 were there if any kit hook is, and the two that 0.2.0 added if one
#    of them is.
#  - The block, a link or a copy: those versions noted each one right before they made it, one after the other. So it was there, unless it is the
#    last one noted. (They took away an old copy before they noted the new one: a copy that is missing is never certain.)
# Everything else is printed, with the command that records it by name.
OLD_HOOKS="session-start:discipline session-start:code session-start:platform lessons-index task-status code-detect:pretool code-detect:posttool code-detect:prompt stop-gate"
OLD_GUARDS="heavy-guard kill-guard"
old_install() { jq -e '(.installed_hooks // []) | length == 0' "$MANIFEST" >/dev/null 2>&1; }   # 0 when no later version than 0.2.0 has installed here
last_noted() { jq -e --arg l "$1" --arg p "$2" '(.[$l] // []) | last | objects | .path == $p' "$MANIFEST" >/dev/null 2>&1; }   # originals|created path
installed_hooks() { # settings file -> the kit hooks that were certainly merged into it
  local there h
  jq -r --arg f "$1" '(.installed_hooks // [])[] | objects | select(.file == $f) | .names[]' "$MANIFEST" 2>/dev/null | grep . && return 0
  has_original "$1" settings || return 1
  there=$(hook_states "$1" | sed -n '/ missing$/!s/ .*//p')
  [ -n "$there" ] || return 1
  printf '%s\n' $OLD_HOOKS
  for h in $OLD_GUARDS; do in_list "$h" "$there" && { printf '%s\n' $OLD_GUARDS; return 0; }; done
}
# stopped_early: 0 when an install of 0.2.0 or older seems to have stopped on the way: the kit home has an item that a profile does not have
# ($LACKS), and nothing explains why. What does: a note of the item (then the user removed it), a recorded customisation, an agent of the user's own
# by that name, a directory that the kit cannot use, or one that was shared. The installer goes by the same, so an update always ends this.
# Or there is nothing of the kit in any profile: then an uninstall was stopped before it removed the kit home.
LACKS=""
stopped_early() {
  local p d i items notes
  LACKS=""
  old_install || return 1
  kit_left || { LACKS="nothing of the kit is in your profiles"; return 0; }
  notes=$(jq -r '(.created // [])[] | objects | .path | strings' "$MANIFEST" 2>/dev/null); items=$(kit_files "$KH")
  { while IFS= read -r p; do
    [ -n "$p" ] && [ -d "$p" ] || continue
    { while IFS= read -r i; do
      d="$p/${i%%/*}"
      if [ -z "$i" ] || on_disk "$p/$i" || noted "$p" "$i" "$notes" || is_custom "$i" "$(item_file "$p" "$i")"; then continue; fi
      if on_disk "$d" && [ ! -d "$d" ]; then continue; fi
      jq -e --arg d "$d" '(.created // []) | any(.[]; type == "object" and .path == $d and (.type == "share-link" or .type == "junction"))' "$MANIFEST" >/dev/null 2>&1 && continue
      case "$i" in agents/*) agent_named_in "$d" "$KH/$i" >/dev/null && continue ;; esac
      LACKS="$i is not in $(disp "$p")"; return 0
    done; :; } <<EOF || no_temp
$items
EOF
  done; :; } <<EOF || no_temp
$(jq -r '.profiles[]?' "$MANIFEST" 2>/dev/null)
EOF
  return 1
}
LEFT=""
kit_left() { # 0 when a link, a copy, a block or a hook of the kit is still there; $LEFT says which
  local t p h
  { while IFS="$US" read -r t p h; do LEFT="the kit's $t $(disp "$p")"; case "$t" in link) kit_item_owned "$p" && return 0 ;; copy) [ -e "$p" ] && [ "$(copy_hash "$p")" = "$h" ] && return 0 ;; esac; done; :; } <<EOF || no_temp
$(jq -r '(.created // [])[] | objects | select(.path | type == "string") | [.type, .path, (.hash // "")] | join("\u001f")' "$MANIFEST" 2>/dev/null)
EOF
  { while IFS= read -r p; do
    [ -n "$p" ] || continue
    LEFT="the claude-kit block in $(disp "$p/CLAUDE.md")"; [ "$(block_state "$p/CLAUDE.md")" = none ] || return 0
    LEFT="a claude-kit hook in $(disp "$p/settings.json")"; hook_states "$p/settings.json" | grep -qv ' missing$' && return 0
  done; :; } <<EOF || no_temp
$(jq -r '.profiles[]?' "$MANIFEST" 2>/dev/null)
EOF
  return 1
}
noted() { # profile item notes: 0 when one is of this item, also under another name of its directory
  local x
  in_list "$1/$2" "$3" && return 0
  { while IFS= read -r x; do case "$x" in */"$2") [ "${x%/*}" -ef "$1/${2%%/*}" ] && return 0 ;; esac; done; :; } <<EOF || no_temp
$3
EOF
  return 1
}
# unfinished: 0 when the last install, update or uninstall stopped on the way (also one of an older version)
run_in_journal() { grep -q '"rec":"run"' "$KH/state/journal.jsonl" 2>/dev/null; }
half_there() { [ -f "$UNFINISHED" ] || run_in_journal || kit_home_emptied || [ -n "$(leftover_dirs)" ]; }   # the same question when there is no manifest
unfinished() { # (after load_customs)
  local a b
  LACKS=""
  [ -f "$UNFINISHED" ] && return 0
  run_in_journal && return 0
  a=$(jq -r '.version // ""' "$MANIFEST" 2>/dev/null); b=$(cat "$KH/VERSION" 2>/dev/null)
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" != "$b" ] && return 0
  for a in VERSION bin/claude-kit installer/setup-core.sh hooks rules skills; do   # an uninstall removes them before the record
    [ -e "$KH/$a" ] || { LACKS="$a is not in the kit home"; return 0; }
  done
  stopped_early
}
finish_command() { # (the CLI needs these three)
  if [ -f "$MANIFEST" ] && [ -f "$KH/bin/claude-kit" ] && [ -f "$KH/installer/setup-core.sh" ]; then
    if grep -q uninstall "$UNFINISHED" 2>/dev/null; then echo "claude-kit uninstall (or claude-kit update, to keep the kit)"; else echo "claude-kit update"; fi
  elif grep -q uninstall "$UNFINISHED" 2>/dev/null || kit_home_emptied; then echo "run the installer with the same options and --uninstall (or without --uninstall, to keep the kit)"
  else echo "run the installer again with the same options"; fi
}
# replaced_by_link <profile> <item>: 0 when the file or directory that the item is in is the profile's own and the
# next update in Shared mode replaces it (share_profile), so that a record about it would come to nothing
replaced_by_link() {
  local c="${2%%/*}" pr
  [ "$c" != hooks ] || c=settings.json
  [ "$(jq -r '.mode // ""' "$MANIFEST")" = shared ] || return 1
  pr=$(jq -r '.primary // ""' "$MANIFEST")
  [ -n "$pr" ] && [ -d "$pr" ] && [ ! "$1" -ef "$pr" ] || return 1
  [ "$(realpath_of "$1/$c")" != "$(realpath_of "$pr/$c")" ] || return 1
  if [ "$c" = CLAUDE.md ] && imports_primary "$1"; then return 1; fi
  if [ "$c" = settings.json ] && ! can_symlink; then return 1; fi
  ! identity_conflict "$(realpath_of "$pr/settings.json")" "$(realpath_of "$1/settings.json")" >/dev/null
}
on_primary() { printf '%s' "in Shared mode the next update replaces it by a link to the primary's; make the change in the primary $(disp "$(jq -r .primary "$MANIFEST")") and record it there"; }
# left_alone <item> <file>: 0 when it is recorded and really not as the kit installs it
left_alone() { is_custom "$1" "$2" && case "$(item_state "$1" "$2")" in missing|changed) return 0 ;; *) return 1 ;; esac; }

TMPF=""      # the temporary file next to the file that is being written
on_exit() {
  local rc=$?
  trap '' INT TERM HUP USR1     # (a second signal must not cut this short)
  [ -z "$TMPF" ] || rm -f "$TMPF"
  if [ -n "$MAIN_PID" ] && [ ! -e "$WORK/going" ]; then
    tell; [ "$rc" != 0 ] || rc=1
    [ -z "$HALF" ] || rm -rf "$HALF"
    [ "$ACTION" != custom ] || JOURNAL=""     # (it stays for the same command, which then does all of it again)
  fi
  MAIN_PID=""      # (nothing may cut this short)
  if [ -n "$JOURNAL" ] && [ -f "$JOURNAL" ]; then fold_state "$KH/state"; fi
  rm -rf "$WORK"
  exit "$rc"
}

# backup_file <real-file> -> prints backup path (timestamped dir next to the file)
backup_file() {
  local f="$1" dir bdir
  dir=$(dirname "$f")
  bdir="$dir/.claude-kit-backups/$TS"
  if [ "$DRY" = 1 ]; then printf '%s' "$bdir/$(basename "$f")"; return 0; fi
  rec_backup "$bdir/$(basename "$f")"
  mkdir -p "$bdir" && cp -p "$f" "$bdir/$(basename "$f")" || die "cannot back up $f"
  printf '%s' "$bdir/$(basename "$f")"
}

# stale_pid <name.PID>: 0 when the process that made this temporary name is gone
stale_pid() { case "${1##*.}" in ''|*[!0-9]*) return 1 ;; esac; ! kill -0 "${1##*.}" 2>/dev/null; }

# clean_tmp <dir>: removes the temporary files of a write_atomic that was killed in that directory
clean_tmp() {
  local t
  [ "$DRY" != 1 ] || return 0
  for t in "$1"/.claude-kit.tmp.*; do [ -f "$t" ] && [ ! -L "$t" ] && stale_pid "$t" && rm -f "$t"; done
  return 0
}

# write_atomic <dst> <src>: temp file in the same dir, then rename (keeps the dst's mode)
write_atomic() {
  local dst="$1" src="$2" tmp ro=0
  go_on
  tmp="$(dirname "$dst")/.claude-kit.tmp.$$"; TMPF="$tmp"
  if [ -f "$dst" ]; then
    cp -p "$dst" "$tmp" || { rm -f "$tmp"; return 1; }
    [ -w "$dst" ] || { ro=1; chmod u+w "$tmp"; }
  fi
  cat "$src" > "$tmp" || { rm -f "$tmp"; return 1; }
  [ "$ro" = 1 ] && chmod u-w "$tmp"
  mv -f "$tmp" "$dst" || { rm -f "$tmp"; return 1; }
}

# DONE keys prevent merging the same physical file twice (profiles that share via symlinks)
DONE=""
claim() { # key -> 0 when first claim
  in_list "$1" "$DONE" && return 1
  DONE=$(add_line "$DONE" "$1"); return 0
}

# ---------------------------------------------------------------- CLAUDE.md block
CR=$(printf '\r')
has_crlf() { [ -f "$1" ] && grep -q "$CR\$" "$1" 2>/dev/null; }

block_text() { # [crlf]
  local e=""; [ "${1:-}" = crlf ] && e="$CR"
  printf '%s%s\n@%s/rules/core.md%s\n%s%s\n' "$BEGIN_MARK" "$e" "$KH_IMPORT" "$e" "$END_MARK" "$e"
}

block_state() { # file -> none | ok | broken   (CRLF-insensitive)
  [ -f "$1" ] || { echo none; return; }
  local b e
  b=$(tr -d '\r' < "$1" | grep -n -F -x "$BEGIN_MARK" | head -n 1 | cut -d: -f1)
  e=$(tr -d '\r' < "$1" | grep -n -F -x "$END_MARK" | head -n 1 | cut -d: -f1)
  if [ -z "$b" ] && [ -z "$e" ]; then echo none
  elif [ -n "$b" ] && [ -n "$e" ] && [ "$b" -lt "$e" ]; then echo ok
  else echo broken; fi
}

block_inner() { # file -> the lines between the markers, without CR
  tr -d '\r' < "$1" | sed -n "/^$BEGIN_MARK\$/,/^$END_MARK\$/p" | grep -vxF -e "$BEGIN_MARK" -e "$END_MARK"
}
kit_import() { # line -> 0 when it is the block's import of the kit's rules, in any spelling of the kit home
  local x
  case "$1" in
    @*/.claude-kit/rules/core.md) return 0 ;;
    @*/rules/core.md) x=$(expand_path "${1#@}") && [ "${x%/rules/core.md}" -ef "$KH" ] ;;
    *) return 1 ;;
  esac
}
block_own() { # file -> what the user wrote between the markers; the kit's import lines go to $WORK/kit.imports
  local l
  : > "$WORK/kit.imports" || no_temp
  { while IFS= read -r l; do
    if kit_import "$l"; then put_more "$WORK/kit.imports" "$l" || no_temp; else case "$l" in *[![:space:]]*) printf '%s\n' "$l" ;; esac; fi
  done; :; } <<EOF || no_temp
$(block_inner "$1")
EOF
}

# BINMODE=3 (gawk; other awks ignore it): Git Bash's gawk reads files in text mode and would drop
# the CR of every CRLF line, so a CRLF CLAUDE.md would come back with LF endings.
claude_md_new() { # real-file name-in-$WORK   (keeps the file's line endings)
  local f="$1" out="$2" eol=""
  has_crlf "$f" && eol=crlf
  block_text $eol | save block
  case "$(block_state "$f")" in
    ok)
      (set -o pipefail; awk -v BINMODE=3 -v bf="$WORK/block" -v b="$BEGIN_MARK" -v e="$END_MARK" '
        BEGIN { while ((getline l < bf) > 0) blk = blk l "\n" }
        { l = $0; sub(/\r$/, "", l) }
        l == b && !done { printf "%s", blk; done = 1; skip = 1; next }
        skip { if (l == e) skip = 0; next }
        { print }' "$f" | save "$out") ;;
    none)
      if [ -s "$f" ]; then
        { cat "$f"; ends_with_newline "$f" || { [ -n "$eol" ] && printf '\r'; printf '\n'; }
          [ -n "$eol" ] && printf '\r'; printf '\n'; cat "$WORK/block"; } | save "$out"
      else
        save "$out" < "$WORK/block"
      fi ;;
    *) return 1 ;;
  esac
}

# claude_md_strip <file> <name in $WORK>: removes the block and the blank line before it (CRLF-insensitive). What the user wrote
# between the markers stays: then only the markers and the kit's import go.
claude_md_strip() {
  local own=0
  [ -z "$(block_own "$1")" ] || own=1
  (set -o pipefail; awk -v BINMODE=3 -v b="$BEGIN_MARK" -v e="$END_MARK" -v own="$own" -v kf="$WORK/kit.imports" '
    BEGIN { while ((getline l < kf) > 0) kit[l] = 1 }
    { l = $0; sub(/\r$/, "", l) }
    l == b { if (have && (own || pl != "")) print prev; have = 0; skip = 1; next }
    skip { if (l == e) skip = 0; else if (own && !(l in kit)) print; next }
    { if (have) print prev; prev = $0; pl = l; have = 1 }
    END { if (have) print prev }' "$1" | save "$2")
}

imports_primary() { # profile -> 0 when its CLAUDE.md is the kit's one-line import of the primary's (Windows without symlinks)
  local f="$1/CLAUDE.md" t d g b
  share_records "$1" | save import.tsv
  while IFS="$US" read -r t d g b; do
    [ "$t" = import-file ] && [ "$d" = "$f" ] && [ -f "$f" ] && [ "$(cat "$f")" = "$g" ] && return 0
  done < "$WORK/import.tsv"
  return 1
}
install_claude_md() { # profile
  local f="$1/CLAUDE.md" real bk=""
  if imports_primary "$1"; then say "  CLAUDE.md: $(disp "$f") imports the primary's, which has the kit block; nothing to add"; return 0; fi
  real=$(realpath_of "$f")
  if ! claim "file:$real"; then say "  CLAUDE.md: $(disp "$f") is the same file as an earlier profile's; already handled"; return 0; fi
  [ -d "$(dirname "$real")" ] || [ "$DRY" = 1 ] || { warn "skip $(disp "$f"): it points to a missing directory"; return 0; }
  if left_alone CLAUDE.md "$real"; then say "  left out CLAUDE.md: the claude-kit block in $(disp "$real") stays as you have it (your recorded customisation)"; return 0; fi
  claude_md_new "$real" claude.md.new || die "$(disp "$real") has a broken claude-kit block (begin/end markers); fix it and re-run"
  if [ -f "$real" ] && cmp -s "$WORK/claude.md.new" "$real"; then record_original "$real" "" claude-md; say "  CLAUDE.md: $(disp "$real") already up to date"; return 0; fi
  if [ -f "$real" ]; then bk=$(backup_file "$real") || die "cannot back up $(disp "$real"); stopped before editing it"; fi
  record_original "$real" "$bk" claude-md
  if act "add the claude-kit block to $(disp "$real")${bk:+ (backup: $(disp "$bk"))}"; then
    write_atomic "$real" "$WORK/claude.md.new" || die "cannot write $real"
  fi
}

# ---------------------------------------------------------------- settings.json merge
fragment_json() { jq -c --arg kh "$KH_CMD" "$JQ_LIB subst(\$kh)" "$PAYLOAD/hooks/settings.fragment.json"; }

validate_settings() { # real-file -> dies on invalid JSON
  ! blank "$1" || return 0        # (merged as {})
  jq -es 'length == 1 and (.[0] | type == "object" and ((.hooks // {}) | type) == "object")' "$1" >/dev/null 2>&1 \
    || die "$(disp "$1") is not a valid settings JSON object (or its \"hooks\" is not an object). Fix it and re-run. Nothing was changed."
}

# merge_settings_to <real-file> <name in $WORK>: the kit merge, without writing the file
merge_settings_to() {
  local new
  hooks_src "$1" | save settings.src
  new=$(jq --argjson m "$(settings_marks)" --argjson f "$(fragment_json)" --arg rec "$(customs_in "$1")" "$JQ_LIB merge_kit(\$m; \$f; \$rec)" "$WORK/settings.src" 2>/dev/null) && [ -n "$new" ] || return 1
  printf '%s\n' "$new" | save "$2"
}

install_settings() { # profile
  local f="$1/settings.json" real bk="" cnt n st own=""
  real=$(realpath_of "$f")
  if ! claim "file:$real"; then say "  settings.json: $(disp "$f") is the same file as an earlier profile's; merged once"; return 0; fi
  [ -d "$(dirname "$real")" ] || [ "$DRY" = 1 ] || { warn "skip $(disp "$f"): it points to a missing directory"; return 0; }
  merge_settings_to "$real" settings.new || die "cannot merge $(disp "$real")"
  cnt=$(jq --argjson m "$(settings_marks)" --argjson f "$(fragment_json)" "$JQ_LIB (\$f | shipped_hooks) as \$N | [kit_cmds(\$m)[] | select(as_shipped(\$N))] | length" "$WORK/settings.new")
  if [ -n "$(customs_in "$real")" ]; then
    { while read -r n st; do
      case "$n" in
        "") ;;
        rec) own="$own hooks/$st" ;;
        also) say "  settings.json: hooks/$st is not added to $(disp "$real"): a command of yours that you recorded for another hook calls it too" ;;
      esac
    done; :; } <<EOF || no_temp
$(jq -r --argjson m "$(settings_marks)" --argjson f "$(fragment_json)" --arg rec "$(customs_in "$real")" \
  "$JQ_LIB customised(\$m; \$f; \$rec) as \$s | (\$s[] | \"rec \" + .), (also_called(\$m; \$f; \$s)[] | \"also \" + .)" "$WORK/settings.src")
EOF
    [ -z "$own" ] || say "  settings.json: left out of $(disp "$real") (your recorded customisations):$own"
  fi
  rec_hooks "$real"
  if [ -f "$real" ] && cmp -s "$WORK/settings.new" "$real"; then record_original "$real" "" settings; say "  settings.json: $(disp "$real") already up to date"; return 0; fi
  if [ -f "$real" ]; then bk=$(backup_file "$real") || die "cannot back up $(disp "$real"); stopped before editing it"; fi
  record_original "$real" "$bk" settings
  if act "merge $cnt kit hook entries into $(disp "$real") (other keys and hooks kept${bk:+; backup: $(disp "$bk")})"; then
    write_atomic "$real" "$WORK/settings.new" || die "cannot write $real"
  fi
}

# Keys that carry a profile's provider, credentials or account; settings.json is linked across
# profiles only when these agree.
IDENTITY_KEYS='["env","apiKeyHelper","awsAuthRefresh","awsCredentialExport","forceLoginMethod","forceLoginOrgUUID","model","otelHeadersHelper"]'
identity_of() { # settings file -> canonical JSON of its identity keys ({} when none / missing)
  if json_object "$1" >/dev/null 2>&1; then
    jq -cS --argjson k "$IDENTITY_KEYS" '. as $o | reduce $k[] as $x ({}; if ($o | has($x)) then .[$x] = $o[$x] else . end)' "$1"
  else echo '{}'; fi
}
# identity_conflict <primary-settings> <secondary-settings>: 0 unless the identity-bearing keys are
# identical on both sides (both absent counts as identical). Prints the differing key names.
identity_conflict() {
  local si pi
  si=$(identity_of "$2"); pi=$(identity_of "$1")
  [ "$si" = "$pi" ] && return 1
  jq -rn --argjson a "$si" --argjson b "$pi" '[($a + $b) | keys[] | . as $k | select((($a | has($k)) != ($b | has($k))) or ($a[$k] != $b[$k]))] | join(", ")'
  return 0
}

# ---------------------------------------------------------------- skills / commands / agents
KIT_KINDS="skills commands agents"   # the payload dirs whose items are linked (or copied) into each profile
# kit_item_owned <link>: 0 when the symlink points into THIS install's kit home. The kit-home forms are
# computed once per run; the common case (a link the kit made, exact path) needs no tr/sed/realpath.
KIT_OWN_A=""; KIT_OWN_B=""; KIT_OWN_CA=""; KIT_OWN_CB=""
kit_own_init() {
  [ -n "$KIT_OWN_A" ] && return 0
  dot_norm_v "$KH"; slashes_v "$DN"; KIT_OWN_A="$SV"
  dot_norm_v "$(realpath_of "$KH")"; slashes_v "$DN"; KIT_OWN_B="$SV"
  KIT_OWN_CA=$(canon_cmp "$KIT_OWN_A"); KIT_OWN_CB=$(canon_cmp "$KIT_OWN_B")
}
kit_item_owned() {
  local t
  t=$(readlink "$1" 2>/dev/null)
  case "$t" in /*) ;; *) return 1 ;; esac          # the kit only makes absolute links; relative ones are never ours
  kit_own_init
  dot_norm_v "$t"; slashes_v "$DN"; t="$SV"       # $KH/../other must not look like $KH/...
  case "$t/" in "$KIT_OWN_A/"*|"$KIT_OWN_B/"*) return 0 ;; esac
  if case_insensitive; then                        # slow path only for case variants
    t=$(canon_cmp "$t")
    case "$t/" in "$KIT_OWN_CA/"*|"$KIT_OWN_CB/"*) return 0 ;; esac
    dot_norm_v "$(readlink "$1")"; slashes_v "$DN"; t="$SV"
  fi
  # the kit home under another name (e.g. a symlinked HOME): the kit's links are all <kit home>/<dir>/<name>
  case "$t" in /*/*/*) [ "${t%/*/*}" -ef "$KH" ] ;; *) return 1 ;; esac
}
# dot_norm_v / slashes_v: in-shell variants (no subshell) -> DN / SV
dot_norm_v() {
  local IFS=/ part out=""
  set -f
  for part in $1; do
    case "$part" in ""|.) ;; ..) out="${out%/*}" ;; *) out="$out/$part" ;; esac
  done
  set +f
  DN="${out:-/}"
}
slashes_v() { local two=// one=/; SV="$1"; while case "$SV" in *//*) true ;; *) false ;; esac; do SV="${SV//$two/$one}"; done; }

# case_insensitive: macOS and Windows file systems ignore letter case. Folding happens when EITHER
# CLAUDE_KIT_OS (a test fake) OR the real uname says so: a fake can only add refusals, never remove them.
KIT_FOLD=""
case_insensitive() {
  if [ -z "$KIT_FOLD" ]; then
    KIT_FOLD=no
    case "$(kit_os)" in macos|windows) KIT_FOLD=yes ;; esac
    case "$(uname -s 2>/dev/null)" in Darwin*|MINGW*|MSYS*|CYGWIN*) KIT_FOLD=yes ;; esac
  fi
  [ "$KIT_FOLD" = yes ]
}

# canon_cmp <path>: the form used for path COMPARISONS: backslashes to slashes, C:/x and C:\x to /c/x,
# repeated slashes collapsed (also a leading // that pwd -P may keep), no trailing slash, and lower-cased
# on case-insensitive systems (APFS keeps the typed case even through pwd -P).
canon_cmp() {
  local p="$1"
  if win_paths; then
    p=$(printf '%s' "$p" | tr '\\' '/')
    case "$p" in [A-Za-z]:|[A-Za-z]:/*) p="/$(printf '%s' "${p%%:*}" | tr '[:upper:]' '[:lower:]')${p#?:}" ;; esac
  fi
  p=$(printf '%s' "$p" | sed 's#//*#/#g')
  while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
  if case_insensitive; then p=$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]'); fi
  printf '%s' "$p"
}
# canon_real <path>: canon_cmp of the path resolved through the file system (where it exists)
canon_real() { canon_cmp "$(realpath_of "$(canon_cmp_slashes "$1")")"; }
canon_cmp_slashes() { if win_paths; then printf '%s' "$1" | tr '\\' '/' | sed 's#//*#/#g'; else printf '%s' "$1" | sed 's#//*#/#g'; fi; }

# kit_devino_lines: paths on stdin (one per line) -> one "device:inode" per line, "-" for a missing path;
# a single stat process for all existing paths
kit_devino_lines() {
  local p ids line out="" n=0
  kit_devino / >/dev/null || return 1
  set --
  while IFS= read -r p; do
    n=$((n + 1))
    if [ -e "$p" ]; then set -- "$@" "$p"; eval "KIT_DV_$n=1"; else eval "KIT_DV_$n=0"; fi
  done
  if [ $# -gt 0 ]; then
    case "$KIT_STAT" in
      bsd) ids=$(stat -L -f %d:%i "$@" 2>/dev/null) ;;
      gnu) ids=$(stat -L -c %d:%i "$@" 2>/dev/null) ;;
    esac
  fi
  local i=1
  while [ "$i" -le "$n" ]; do
    eval "line=\$KIT_DV_$i"
    if [ "$line" = 1 ]; then out="$out${ids%%
*}
"; case "$ids" in *"
"*) ids="${ids#*
}" ;; *) ids="" ;; esac
    else out="$out-
"; fi
    i=$((i + 1))
  done
  printf '%s' "$out"
}

# kit_devino <path>: "device:inode" of an existing path (symlinks followed); stat -f (BSD/macOS) or
# stat -c (GNU, MSYS, busybox), detected once
KIT_STAT=""
kit_devino() {
  [ -e "$1" ] || return 1
  if [ -z "$KIT_STAT" ]; then
    if stat -f %d:%i / >/dev/null 2>&1; then KIT_STAT=bsd
    elif stat -c %d:%i / >/dev/null 2>&1; then KIT_STAT=gnu
    else KIT_STAT=none; fi
  fi
  case "$KIT_STAT" in
    bsd) stat -L -f %d:%i "$1" 2>/dev/null ;;
    gnu) stat -L -c %d:%i "$1" 2>/dev/null ;;
    *) return 1 ;;
  esac
}

# is_system_dir <canonical path>: 0 for / or a system directory (the list is shared by both guards)
is_system_dir() {
  case "$1" in ""|/) return 0 ;; esac
  case "$1" in
    /etc|/etc/*|/private/etc|/private/etc/*|/system|/system/*|/library|/library/*|/bin|/bin/*|/sbin|/sbin/*| \
    /usr|/usr/bin|/usr/bin/*|/usr/sbin|/usr/sbin/*|/usr/lib|/usr/lib/*|/usr/libexec|/usr/libexec/*|/usr/share|/usr/share/*| \
    /dev|/dev/*|/proc|/proc/*|/sys|/sys/*|/boot|/boot/*|/var|/private|/private/var|/opt|/applications|/users|/home| \
    /System|/System/*|/Library|/Library/*|/Applications|/Users| \
    /[a-z]/windows|/[a-z]/windows/*|/[a-z]/programdata|/[a-z]/programdata/*|/[a-z]/users| \
    "/"[a-z]"/program files"|"/"[a-z]"/program files/"*|"/"[a-z]"/program files (x86)"|"/"[a-z]"/program files (x86)/"*)
      return 0 ;;
  esac
  return 1
}

# dir_guard <dir> <profiles (newline list)>: prints why the dir must never be used as the CLI link
# dir and returns 1 - /, a system directory, HOME, a profile (or inside one), or the kit home (or inside).
# Comparisons use canon_real on both sides, so letter case (macOS, Windows), drive-letter forms and
# repeated slashes cannot slip past it.
dir_guard() {
  local r p pr c d n k ex=0 list np
  # 1) an existing directory is compared by device:inode, which no spelling can fool (Unicode NFC/NFD,
  #    non-ASCII case, a backslash-named or other symlink alias, macOS firmlinks). One stat call covers
  #    /, HOME, the kit home, every profile and every ancestor of the candidate (walked in pure bash).
  c="$1"; if win_paths; then c=$(printf '%s' "$c" | tr '\\' '/'); fi
  if [ -d "$c" ] && d=$(cd -P "$c" 2>/dev/null && pwd -P) && [ -n "$d" ]; then
    ex=1
    list=$(printf '%s\n%s\n%s' / "$HOME" "$KH")       # roles: 1 = /, 2 = HOME, 3 = kit home
    { while IFS= read -r p; do [ -n "$p" ] && list=$(printf '%s\n%s' "$list" "$p"); done; :; } <<EOF || no_temp
$2
EOF
    np=$(printf '%s\n' "$list" | grep -c .)
    n=0; k=0
    while [ -n "$d" ] && [ "$n" -lt 64 ]; do list=$(printf '%s\n%s' "$list" "$d"); [ "$d" = / ] && { k=1; break; }; d="${d%/*}"; [ -n "$d" ] || d=/; n=$((n + 1)); done
    # deeper than the bound: its ancestors cannot all be checked, so refuse rather than guess
    [ "$k" = 1 ] || { echo "it is nested more than 64 directory levels deep, too deep to check safely"; return 1; }
    k=$(printf '%s\n' "$list" | kit_devino_lines) || k=""
    if [ -n "$k" ]; then
      r=$(printf '%s\n' "$k" | awk -v np="$np" '
        NR <= np { id[NR] = $0; next }
        { if ($0 == "-") next
          if (NR == np + 1) { if ($0 == id[1]) { print "it is / (the same directory under another name)"; exit }
                              if ($0 == id[2]) { print "it is your HOME directory (the same directory under another name)"; exit } }
          if (id[3] != "-" && $0 == id[3]) { print "it is the kit home or inside it"; exit }
          for (i = 4; i <= np; i++) if (id[i] != "-" && $0 == id[i]) { print "PROFILE " i; exit } }')
      case "$r" in
        "") ;;
        "PROFILE "*) p=$(printf '%s\n' "$list" | sed -n "${r#PROFILE }p"); echo "it is the profile $(disp "$p") or inside it"; return 1 ;;
        *) echo "$r"; return 1 ;;
      esac
    else
      ex=0   # no usable stat: fall back to the string comparisons below
    fi
  fi
  # 2) string comparisons: paths that do not exist yet, and the system-directory list
  r=$(canon_real "$1")
  case "$r" in ""|/) echo "it is /"; return 1 ;; esac
  is_system_dir "$r" && { echo "it is a system directory ($r)"; return 1; }
  [ "$ex" = 1 ] && return 0   # existing dir: HOME / kit home / profiles were already compared by identity
  [ "$r" = "$(canon_cmp "$HOME_REAL")" ] && { echo "it is your HOME directory"; return 1; }
  case "$r/" in "$(canon_real "$KH")/"*) echo "it is the kit home or inside it"; return 1 ;; esac
  { while IFS= read -r p; do
    [ -n "$p" ] || continue
    pr=$(canon_real "$p")
    case "$r/" in "$pr/"*) echo "it is the profile $(disp "$p") or inside it"; return 1 ;; esac
  done; :; } <<EOF || no_temp
$2
EOF
  return 0
}

# keep_edited <path> <profile> <label>: move a kit copy the user edited into the profile's backups
keep_edited() {
  local b="$2/.claude-kit-backups/$TS/$3"
  if act "keep your edited copy of $3 as $(disp "$b") (a kit copy you edited is never deleted)"; then
    rec_backup "$b"
    mkdir -p "$(dirname "$b")" && mv "$1" "$b" || die "cannot move $1 to $b"
  fi
}

only_kit_links() { # dir -> 0 when it is non-empty and every entry is a symlink into the kit home
  local e n=0
  for e in "$1"/* "$1"/.[!.]*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    [ -L "$e" ] && kit_item_owned "$e" || return 1
    n=$((n + 1))
  done
  [ "$n" -gt 0 ]
}
dir_recorded() {
  local m
  { while IFS= read -r m; do
    [ -n "$m" ] && jq -e --arg p "$1" '(.created // []) | any(.path == $p and .type == "dir")' "$m" >/dev/null 2>&1 && return 0
  done; :; } <<EOF || no_temp
$(known_manifests)
EOF
  return 1
}

# prune_kit_items <dir> <kind>: links/copies the kit made in <dir> for items that are no longer in the
# payload (a renamed or removed skill/command). A link into the kit home or an unmodified kit copy is
# removed, an edited copy is kept as a backup, anything else the user put there is left untouched; the
# manifest entry is dropped in every case (also when the path is already gone).
prune_kit_items() {
  local dir="$1" kind="$2" m t p h name
  { { while IFS= read -r m; do
    [ -n "$m" ] || continue
    jq -r --arg d "$dir" '(.created // [])[] | select((.type == "link" or .type == "copy") and (.path | type) == "string")
      | select(.path | startswith($d + "/")) | select((.path | ltrimstr($d + "/")) | (contains("/") or contains("\n")) | not)
      | [.type, .path, (.hash // "")] | join("\u001f")' "$m" 2>/dev/null
  done; :; } <<EOF || no_temp
$(known_manifests)
EOF
  } | save prune.tsv
  while IFS="$US" read -r t p h; do
    [ -n "$p" ] || continue
    name=${p#"$dir"/}
    [ -e "$PAYLOAD/$kind/$name" ] && continue   # still shipped: the install loop handles it
    if [ -L "$p" ]; then
      if kit_item_owned "$p"; then act "remove old kit $kind link $(disp "$p") (no longer in the kit)" && rm -f "$p"
      else say "  kept $(disp "$p"): not a link into the kit"; fi
    elif [ -e "$p" ]; then
      if [ "$t" = copy ] && [ -n "$h" ]; then
        if [ "$(copy_hash "$p")" = "$h" ]; then act "remove old kit $kind copy $(disp "$p") (no longer in the kit)" && rm -rf "$p"
        elif is_custom "$kind/$name" "$(realpath_of "$dir")/$name"; then say "  kept $(disp "$p"): yours (your recorded customisation)"
        else keep_edited "$p" "${dir%/*}" "$kind/$name"; fi
      else say "  kept $(disp "$p"): not made by the kit"; fi
    fi
    rec_removed "$p"
  done < "$WORK/prune.tsv"
}

# agent_files_named <dir> <name>: the agent files under <dir> (searched recursively, through symlinked files
# and directories too) whose frontmatter declares that name. Only readable files reach awk, and as bytes:
# awk stops at the first file it cannot open (a broken link) and at bytes that are not valid UTF-8, which
# would hide every file after it. The value is read like YAML: quotes, a "# comment", a BOM, CRLF.
AGENT_AWK='
  FNR == 1 { if (substr($0, 1, 3) == "\357\273\277") $0 = substr($0, 4); on = ($0 ~ /^---[ \t\r]*$/); next }
  on && /^---[ \t\r]*$/ { on = 0 }
  on && /^name[ \t]*:/ {
    v = $0; sub(/^name[ \t]*:[ \t]*/, "", v); sub(/[ \t\r]+$/, "", v); q = substr(v, 1, 1)
    if (q == "\"" || q == "\047") { v = substr(v, 2); i = index(v, q); if (i) v = substr(v, 1, i - 1) }
    else sub(/[ \t]+#.*$/, "", v)
    if (v == n) print FILENAME
  }'
agent_files_named() {
  find -L "$1/" -maxdepth 8 -name '*.md' -type f -exec sh -c '
    n="$1"; prog="$2"; shift 2
    for f do shift; [ -r "$f" ] && set -- "$@" "$f"; done
    [ $# -eq 0 ] || LC_ALL=C awk -v n="$n" "$prog" "$@"' sh "$2" "$AGENT_AWK" {} + 2>/dev/null | sed 's#//*#/#g'
}

# agent_named_in <dir> <kit agent file>: prints the user's own agent file in <dir> that declares the same
# name; 1 when there is none. Claude Code identifies agents by that name, so a kit agent next to it could
# take its place.
agent_named_in() {
  local f n
  n=$(sed -n 's/^name:[[:space:]]*//p' "$2" | head -1)
  [ -n "$n" ] || return 1
  kit_own_init
  { while IFS= read -r f; do
    [ -n "$f" ] || continue
    [ -L "$f" ] && kit_item_owned "$f" && continue
    case "$(realpath_of "$f")" in "$KIT_OWN_A"/*|"$KIT_OWN_B"/*) continue ;; esac   # the kit's own file, reached another way
    old_copy_hash "$f" >/dev/null && continue      # a kit copy (an old name of the same agent is pruned later)
    printf '%s' "$f"; return 0
  done; :; } <<EOF || no_temp
$(agent_files_named "$1" "$n")
EOF
  return 1
}
# own_agent_wins <kit agent path> <the user's own agent file>
own_agent_wins() {
  say "  SKIP agents/$(basename "$1"): your own $(disp "$2") already defines the agent \"$(basename "$1" .md)\" (left untouched)"
  rec_removed "$1"; SKIPPED=$((SKIPPED + 1))
}

link_all_kit_items() { local k; for k in $KIT_KINDS; do link_kit_items "$1" "$k"; done; }

link_kit_items() { # profile kind(one of KIT_KINDS)
  local p="$1" kind="$2" dir real src name dst target made=0 linked=0 h oldh own
  dir="$p/$kind"
  real=$(realpath_of "$dir")
  if ! claim "dir:$real"; then say "  $kind: $(disp "$dir") is shared with an earlier profile; already handled"; return 0; fi
  kit_own_init
  if [ -d "$dir" ] && [ ! -L "$dir" ] && ! dir_recorded "$dir" && only_kit_links "$dir"; then
    rec_created dir "$dir" "" ""   # a dir holding nothing but kit links was made by the kit (record lost)
  fi
  if [ ! -d "$dir" ]; then
    if [ -e "$dir" ] || [ -L "$dir" ]; then warn "skip $kind: $(disp "$dir") exists but is not a directory"; return 0; fi
    rec_created dir "$dir" "" ""
    act "create $(disp "$dir")/" && { mkdir -p "$dir" || die "cannot create $dir"; }
  fi
  for src in "$PAYLOAD/$kind"/*; do
    name=$(basename "$src")
    case "$kind" in
      skills) [ -d "$src" ] || continue ;;
      *) [ -f "$src" ] || continue; case "$name" in *.md) ;; *) continue ;; esac ;;
    esac
    dst="$dir/$name"; target="$KH/$kind/$name"
    if left_alone "$kind/$name" "$real/$name"; then say "  left out $kind/$name (your recorded customisation)"; continue; fi
    # an agent of the user's own with the same name wins, also over a kit agent installed before it was added
    if [ "$kind" = agents ] && own=$(agent_named_in "$dir" "$src"); then
      if [ -L "$dst" ] && kit_item_owned "$dst"; then
        act "remove the kit link $(disp "$dst")" && rm -f "$dst"; own_agent_wins "$dst" "$own"; continue
      elif [ -e "$dst" ] && [ ! -L "$dst" ] && oldh=$(old_copy_hash "$dst"); then
        if [ -n "$oldh" ] && [ "$(copy_hash "$dst")" = "$oldh" ]; then act "remove the kit copy $(disp "$dst")" && rm -f "$dst"
        else keep_edited "$dst" "$p" "$kind/$name"; fi
        own_agent_wins "$dst" "$own"; continue
      elif ! on_disk "$dst"; then own_agent_wins "$dst" "$own"; continue; fi
    fi
    if [ -L "$dst" ]; then
      if [ "$(readlink "$dst")" = "$target" ] && can_symlink; then
        rec_created link "$dst" "$target" ""   # (re)record: also covers kit links found without a record
        linked=$((linked + 1)); continue
      fi
      if kit_item_owned "$dst"; then act "replace old kit link $(disp "$dst")" && rm -f "$dst"
      else say "  SKIP $kind/$name: $(disp "$dst") already exists and is not from the kit (left untouched)"; SKIPPED=$((SKIPPED + 1)); continue; fi
    elif [ -e "$dst" ]; then
      if oldh=$(old_copy_hash "$dst"); then
        h=$(copy_hash "$dst")
        if [ "$(item_state "$kind/$name" "$dst")" = shipped ]; then
          if ! can_symlink && [ "$h" = "$(copy_hash "$src")" ]; then
            [ "$h" = "$oldh" ] || rec_created copy "$dst" "" "" "$h"
            linked=$((linked + 1)); continue
          fi
          act "refresh kit copy $(disp "$dst")" && rm -rf "$dst"
        else
          keep_edited "$dst" "$p" "$kind/$name"
        fi
      else
        say "  SKIP $kind/$name: $(disp "$dst") already exists and is not from the kit (left untouched)"; SKIPPED=$((SKIPPED + 1)); continue
      fi
    fi
    if can_symlink; then
      rec_created link "$dst" "$target" ""
      if [ "$DRY" != 1 ]; then ln -s "$target" "$dst" || die "cannot link $dst"; fi
    else
      rec_created copy "$dst" "" "" "$(copy_hash "$src")"
      if [ "$DRY" != 1 ]; then cp -R "$src" "$dst" || die "cannot copy $dst"; fi
    fi
    made=$((made + 1))
  done
  prune_kit_items "$dir" "$kind"
  if [ "$made" -gt 0 ]; then
    local verb=link done_verb=linked note=""
    can_symlink || { verb=copy; done_verb=copied; note=" (symlinks unavailable)"; }
    if [ "$DRY" = 1 ]; then say "  [dry-run] would $verb $made kit $kind into $(disp "$dir")/$note"
    else say "  $done_verb $made kit $kind into $(disp "$dir")/$note"; fi
  fi
  [ "$linked" -gt 0 ] && say "  $kind: $linked kit $kind already in place in $(disp "$dir")/"
  return 0
}

# ---------------------------------------------------------------- Shared mode
backup_name() { local b="$1.backup"; [ -e "$b" ] || [ -L "$b" ] && b="$1.backup.$TS"; printf '%s' "$b"; }

# share_records <dir>: "type<US>path<US>target<US>backup" of every recorded share item directly in <dir>.
# A backup counts only under the name the kit gives it (<path>.backup or <path>.backup.<time>).
share_records() {
  local m
  { while IFS= read -r m; do
    [ -n "$m" ] || continue
    jq -r --arg d "$1/" '(.created // [])[] | objects | select(.type == "share-link" or .type == "junction" or .type == "import-file")
      | select((.path | type) == "string") | [.type, .path, (.target // ""), (.backup // "")] | select(all(.[]; type == "string"))
      | select(join("") | contains("\n") | not) | select(.[1] | startswith($d)) | select(.[1] | ltrimstr($d) | contains("/") | not)
      | (.[1] + ".backup") as $b | if .[3] == $b or (.[3] | startswith($b + ".")) then . else .[3] = "" end | join("\u001f")' "$m" 2>/dev/null
  done; :; } <<EOF || no_temp
$(known_manifests)
EOF
}
# is_share_item <type> <path> <target>: 0 when the path still is what the kit put there
is_share_item() {
  case "$1" in
    share-link) [ -L "$2" ] && [ "$(readlink "$2")" = "$3" ] ;;
    # a junction can read back in another spelling; a link of the user's own leads somewhere else
    junction) [ -L "$2" ] && { [ "$(readlink "$2")" = "$3" ] || [ "$(realpath_of "$2")" = "$(realpath_of "$3")" ]; } ;;
    import-file)   # also when an install in Independent mode merged the kit block into it
      [ -f "$2" ] || return 1
      [ "$(cat "$2")" = "$3" ] && return 0
      [ "$(block_state "$2")" = ok ] && claude_md_strip "$2" import.strip && [ "$(cat "$WORK/import.strip")" = "$3" ] ;;
    *) return 1 ;;
  esac
}
# resume_share <profile>: a run that stopped after moving an item aside (install), or after removing its
# link (uninstall), left the path empty and the user's original under its backup name. Put it back first:
# the install then goes on from a complete profile, and the record of the original is made anew.
resume_share() {
  local t d g b
  share_records "$1" | save resume.tsv
  while IFS="$US" read -r t d g b; do
    [ -n "$b" ] && ! on_disk "$d" && on_disk "$b" || continue
    if act "put back $(disp "$d") from $(disp "$b") (an earlier run was interrupted here)"; then
      mv "$b" "$d" || die "cannot move $b back to $d"
      rec_removed "$d"
    fi
  done < "$WORK/resume.tsv"
}
# plan_aside <path>: sets BK, the backup name for an item about to be replaced (empty when there is no item),
# and KIT_SHARE to its record type when the item is the kit's own link or import file: that one is removed,
# not kept, and the original it stood for stays its backup. Any other earlier original still on disk stays
# recorded.
plan_aside() {
  local t d g b
  BK=""; KIT_SHARE=0
  on_disk "$1" || return 0
  share_records "$(dirname "$1")" | save aside.tsv
  while IFS="$US" read -r t d g b; do
    [ "$d" = "$1" ] || continue
    if [ "$KIT_SHARE" = 0 ] && is_share_item "$t" "$d" "$g"; then KIT_SHARE="$t"; { [ -n "$b" ] && on_disk "$b"; } && BK="$b"
    elif [ -n "$b" ] && [ "$b" != "$BK" ] && on_disk "$b"; then
      rec_backup "$b"; say "  note: $(disp "$b") is an earlier original of $(disp "$1"); it stays there"
    fi
  done < "$WORK/aside.tsv"
  [ "$KIT_SHARE" != 0 ] || BK=$(backup_name "$1")
}
move_aside() { # path (after plan_aside)
  if [ "$KIT_SHARE" = junction ]; then remove_junction "$1" || die "cannot remove $1"
  elif [ "$KIT_SHARE" != 0 ]; then rm -f "$1" || die "cannot remove $1"
  elif [ -n "$BK" ]; then mv "$1" "$BK" || die "cannot move $1"; fi
}

# primary_will_have <item>: the primary install creates these
primary_will_have() { case "$1" in CLAUDE.md|settings.json|skills|commands|agents) return 0 ;; esac; return 1; }

# plan_relinks -> RELINK_COUNT (items that would be replaced), used for the running-session check
plan_relinks() {
  local s item src dst
  RELINK_COUNT=0
  { while IFS= read -r s; do
    [ -n "$s" ] && [ "$s" != "$PRIMARY" ] || continue
    identity_conflict "$(realpath_of "$PRIMARY/settings.json")" "$(realpath_of "$s/settings.json")" >/dev/null && continue
    for item in $(share_items); do
      src="$PRIMARY/$item"; dst="$s/$item"
      [ -e "$src" ] || primary_will_have "$item" || continue
      if [ -e "$dst" ] && [ "$(realpath_of "$dst")" = "$(realpath_of "$src")" ]; then continue; fi
      if [ "$item" = CLAUDE.md ] && [ -f "$dst" ] && [ "$(cat "$dst")" = "@$(disp "$PRIMARY")/CLAUDE.md" ]; then continue; fi
      [ "$item" = settings.json ] && ! can_symlink && continue
      RELINK_COUNT=$((RELINK_COUNT + 1))
    done
  done; :; } <<EOF || no_temp
$SELECTED
EOF
}

share_profile() { # secondary
  local s="$1" item src dst bk n
  say "Profile $(disp "$s") -> shares with primary $(disp "$PRIMARY") ($SHARE):"
  for item in $(share_items); do
    for n in $NEVER_SHARE; do [ "$item" = "$n" ] && die "internal error: identity item $item in share list"; done
    case "$item" in security*) die "internal error: identity item $item in share list" ;; esac
    src="$PRIMARY/$item"; dst="$s/$item"
    if [ ! -e "$src" ] && ! { [ "$DRY" = 1 ] && primary_will_have "$item"; }; then
      [ -e "$dst" ] && say "  $item: not present in the primary; $(disp "$s") keeps its own"
      continue
    fi
    if [ -e "$dst" ] && [ "$(realpath_of "$dst")" = "$(realpath_of "$src")" ]; then
      say "  $item: already shared"; continue
    fi
    if [ "$item" = CLAUDE.md ] && [ -f "$dst" ] && [ ! -L "$dst" ] && [ "$(cat "$dst")" = "@$(disp "$PRIMARY")/CLAUDE.md" ]; then
      say "  $item: already shared (import of the primary)"; continue
    fi
    if can_symlink; then
      plan_aside "$dst"; bk="$BK"
      rec_created share-link "$dst" "$src" "$bk"
      if act "link $(disp "$dst") -> $(disp "$src")${bk:+ (original kept as $(disp "$bk"))}"; then
        move_aside "$dst"
        ln -s "$src" "$dst" || { [ -n "$bk" ] && mv "$bk" "$dst"; die "cannot link $dst"; }
      fi
      continue
    fi
    # ---- Windows fallback: no native symlinks
    if [ -d "$src" ] || { [ ! -e "$src" ] && in_list "$item" "$(printf '%s\n' $KIT_KINDS)"; }; then   # (dry run: not created yet)
      plan_aside "$dst"; bk="$BK"
      rec_created junction "$dst" "$src" "$bk"
      if act "junction $(disp "$dst") -> $(disp "$src")${bk:+ (original kept as $(disp "$bk"))}"; then
        move_aside "$dst"
        make_junction "$src" "$dst" || { [ -n "$bk" ] && mv "$bk" "$dst"; die "cannot create a junction at $dst"; }
      fi
    elif [ "$item" = CLAUDE.md ]; then
      plan_aside "$dst"; bk="$BK"
      printf '@%s/CLAUDE.md\n' "$(disp "$PRIMARY")" | save import.md
      rec_created import-file "$dst" "@$(disp "$PRIMARY")/CLAUDE.md" "$bk"
      if act "make $(disp "$dst") a one-line import of $(disp "$src")${bk:+ (original kept as $(disp "$bk"))}"; then
        move_aside "$dst"
        cp "$WORK/import.md" "$dst" || die "cannot write $dst"
      fi
    elif [ "$item" = settings.json ]; then
      say "  settings.json: symlinks are unavailable, so $(disp "$s") gets its own merge instead of a shared file."
      say "    For true sharing enable Windows Developer Mode (Settings > System > For developers) and re-run."
      install_settings "$s"
    else
      say "  $item: cannot share a file without symlinks; $(disp "$s") keeps its own (enable Developer Mode to share it)"
    fi
  done
}

# ---------------------------------------------------------------- kit home
SENTINEL=".claude-kit-home"
is_kit_home() { # dir -> 0 when the kit created it (sentinel, or a pre-sentinel install)
  [ -f "$1/$SENTINEL" ] && return 0
  [ -f "$1/installer/setup-core.sh" ] && [ -f "$1/state/install.json" ]
}

# kh_safety: refuse a kit home that could destroy data it does not own
kh_safety() {
  local khr p pr
  khr=$(canon_real "$KH")
  { [ "$KH" = / ] || [ "$khr" = / ]; } && die "refusing to use / as the kit home. Nothing was changed."
  case "$(canon_cmp "$HOME_REAL")/" in "$khr/"*) die "the kit home $(disp "$KH") is your HOME or contains it; use a dedicated directory such as ~/.claude-kit. Nothing was changed." ;; esac
  { while IFS= read -r p; do
    [ -n "$p" ] || continue
    pr=$(canon_real "$p")
    case "$pr/" in "$khr/"*) die "the kit home $(disp "$KH") is or contains the profile $(disp "$p"); use a dedicated directory such as ~/.claude-kit. Nothing was changed." ;; esac
    case "$khr/" in "$pr/"*) die "the kit home $(disp "$KH") is inside the profile $(disp "$p"); use a dedicated directory such as ~/.claude-kit. Nothing was changed." ;; esac
  done; :; } <<EOF || no_temp
$SELECTED
EOF
  if [ -e "$KH" ] || [ -L "$KH" ]; then
    [ -d "$KH" ] || die "$(disp "$KH") exists and is not a directory; refusing to use it as the kit home. Nothing was changed."
    is_kit_home "$KH" && return 0
    [ -z "$(ls -A "$KH" 2>/dev/null)" ] && return 0
    die "$(disp "$KH") exists, is not empty and was not created by claude-kit (no $SENTINEL marker); refusing to replace it. Choose another --kit-home or empty that directory. Nothing was changed."
  fi
}

# remove_kit_home <dir>: the record goes after the kit's files, $UNFINISHED after the record, and the sentinel last. So a removal that is cut short
# never looks like an install of which the user removed everything, and what it leaves is still known as the kit's: the next run finishes it.
remove_kit_home() {
  if [ -d "$1" ] && [ ! -L "$1" ]; then
    find "$1" -mindepth 1 -maxdepth 1 ! -name state ! -name "$SENTINEL" ! -name "${UNFINISHED##*/}" -exec rm -rf {} + \
      && rm -rf "$1/state" && rm -f "$1/${UNFINISHED##*/}" || return 1
  fi
  rm -rf "$1"
}

# leftover_dirs: the kit homes a stopped swap left next to $KH ($KH.old.PID: the previous one, $KH.new.PID:
# the next one), .new first
leftover_dirs() {
  local o
  for o in "$KH".new.* "$KH".old.*; do
    case "${o##*.}" in ''|*[!0-9]*) continue ;; esac
    [ -d "$o" ] && [ ! -L "$o" ] || continue
    if is_kit_home "$o" || [ -z "$(ls -A "$o")" ]; then printf '%s\n' "$o"; fi     # (empty: stopped right after mkdir)
  done
}
# drop_leftover <dir> <payload or empty>: removes a leftover that holds no record of its own
drop_leftover() {
  stale_pid "$1" || return 0            # another installer is still working on it
  case "$1" in "$KH".old.*) save_edited_items "$1" "$2" ;; esac   # no link ever pointed into a .new one
  act "remove the leftover kit home $(disp "$1") of an interrupted run" && STARTED="${STARTED:-$EARLY}" && remove_kit_home "$1"
}

# recover_records <payload or empty> [force]: an interrupted run can leave its record in a journal that was
# never folded, or in a leftover kit home. Bring all of it back before anything else changes, so that no
# original and no backup is forgotten. force: restore without asking (uninstall needs the record).
recover_records() {
  local o found=""
  LEFTOVERS=""
  if [ "$DRY" != 1 ]; then
    { while IFS= read -r o; do
      [ -n "$o" ] && [ -f "$o/state/journal.jsonl" ] || continue
      case "$o" in "$KH".new.*) continue ;; esac     # never got as far as changing a profile
      say "Folding the journal of an unfinished run into the manifest first."
      fold_state "$o/state" || die "cannot read $(disp "$o/state/journal.jsonl"). Nothing was changed."
    done; :; } <<EOF || no_temp
$(printf '%s\n' "$KH"; leftover_dirs)
EOF
  fi
  if [ ! -f "$MANIFEST" ]; then
    # the newest record wins; .old on a tie, because .new only holds a copy of it
    { while IFS= read -r o; do
      [ -n "$o" ] && [ -f "$o/state/install.json" ] || continue
      { [ -z "$found" ] || [ ! "$found/state/install.json" -nt "$o/state/install.json" ]; } && found="$o"
    done; :; } <<EOF || no_temp
$(leftover_dirs)
EOF
    [ -z "$found" ] || restore_leftover_kit_home "$found" "${2:-}"
  fi
  # the other leftovers: removed when this install's record says the same, merged when it does not
  { while IFS= read -r o; do
    [ -n "$o" ] || continue
    if [ ! -f "$o/state/install.json" ] || cmp -s "$o/state/install.json" "$MANIFEST"; then drop_leftover "$o" "$1"; continue; fi
    LEFTOVERS=$(add_line "$LEFTOVERS" "$o/state/install.json")
    [ -f "$MANIFEST" ] && say "Note: an interrupted update left another kit home at $(disp "$o"). Its install record is merged into this one; delete that directory when you no longer need it."
  done; :; } <<EOF || no_temp
$(leftover_dirs)
EOF
  if [ "$(count_lines "$LEFTOVERS")" -gt 1 ]; then   # oldest first (merge_leftovers)
    LEFTOVERS=$(printf '%s\n' "$LEFTOVERS" | tr '\n' '\0' | xargs -0 ls -1tr)
  fi
  return 0
}

# restore_leftover_kit_home <dir> [force]: put the kit home of an interrupted swap back, instead of
# starting a fresh manifest
restore_leftover_kit_home() {
  local found="$1"
  if [ -e "$KH" ] && ! { [ -d "$KH" ] && { [ -z "$(ls -A "$KH" 2>/dev/null)" ] || is_kit_home "$KH"; }; }; then
    die "an interrupted update left your previous kit home at $(disp "$found"), but $(disp "$KH") is now a different directory. Move $(disp "$KH") aside and re-run to restore it. Nothing was changed."
  fi
  if [ "${2:-}" != force ] && ! ask "An interrupted update left your previous kit home (with its install record) at $(disp "$found"). Restore it?" y; then
    say "  not restoring it; its install record is merged into the new one (the old directory stays at $(disp "$found"); delete it when you no longer need it)"
    return 0
  fi
  act "restore the previous kit home from $(disp "$found")" || return 0
  STARTED="${STARTED:-$EARLY}"
  if is_kit_home "$KH"; then
    # stopped before the renames: the kit home itself is whole, only its record was moved
    if [ -d "$KH/state" ]; then write_atomic "$MANIFEST" "$found/state/install.json"; else mv "$found/state" "$KH/state"; fi \
      || die "cannot restore the install record from $found"
    say "  restored the install record from $(disp "$found")"
  else
    [ ! -d "$KH" ] || rmdir "$KH" || die "cannot replace the empty $KH"
    mv "$found" "$KH" || die "cannot restore $found to $KH"
    say "  restored the previous kit home from $(disp "$found")"
  fi
}

# A link into the kit home means that editing the kit's skill, command or agent in a profile edits the kit
# home, which an update replaces. $SHIPPED lists the checksum of each of those files as installed.
SHIPPED=".claude-kit-shipped"
kit_item_sums() { # kit home -> "crc size path" per file of the linked items
  (cd "$1" 2>/dev/null && for k in $KIT_KINDS; do [ ! -d "$k" ] || find "$k" -type f ! -name .DS_Store -exec cksum {} +; done) | LC_ALL=C sort
}
edited_items() { # kit home -> the items (skills/x, agents/y.md) with a file the user changed, added or removed
  local ref="$1/$SENTINEL"
  if [ -f "$1/$SHIPPED" ]; then
    kit_item_sums "$1" | LC_ALL=C comm -3 "$1/$SHIPPED" - | sed -E 's/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+//'
  else   # installed by a version without that list: whatever was modified after the install finished copying
    [ -f "$ref" ] || ref="$1/VERSION"
    [ ! -f "$ref" ] || (cd "$1" && for k in $KIT_KINDS; do [ ! -d "$k" ] || find "$k" -type f ! -name .DS_Store -newer "$ref"; done)
  fi | awk -F/ 'NF > 1 { print $1 "/" $2 }' | LC_ALL=C sort -u
}
# edit_owner <item>: the profile that keeps the edited item: the first one that links to it, else the first
# that exists, else the directory the kit home is in
edit_owner() {
  local p first=""
  { while IFS= read -r p; do
    case "$p" in /*) ;; *) continue ;; esac
    [ -d "$p" ] && ! has_dot_segment "$p" && ! bad_root "$(realpath_of "$p")" || continue
    [ -n "$first" ] || first="$p"
    [ -L "$p/$1" ] && kit_item_owned "$p/$1" && { printf '%s' "$p"; return 0; }
  done; :; } <<EOF || no_temp
$(known_manifests | while IFS= read -r m; do jq -r '.profiles[]? | strings' "$m" 2>/dev/null; done; printf '%s\n' "${SELECTED:-}")
EOF
  printf '%s' "${first:-$(dirname "$KH")}"
}
# save_edited_items <kit home> <payload that replaces it, empty on uninstall>: copies every edited item to a
# profile's backups and says so, before the kit home is replaced or removed
SAVED=""
save_edited_items() {
  local it p b n old h
  edited_items "$1" | save edited.txt
  while IFS= read -r it; do
    [ -n "$it" ] && [ -e "$1/$it" ] || continue
    h=$(copy_hash "$1/$it")
    [ -n "$2" ] && [ "$(copy_hash "$2/$it")" = "$h" ] && continue      # the update brings the same content
    p=$(edit_owner "$it")/.claude-kit-backups
    for old in "$p"/*/"$it"; do                                       # kept by an earlier, interrupted run
      [ -e "$old" ] && [ "$(copy_hash "$old")" = "$h" ] && { say "  your edited $it is already kept as $(disp "$old")"; continue 2; }
    done
    b="$p/$TS/$it"; n=1
    while on_disk "$b"; do b="$p/$TS/$it.$n"; n=$((n + 1)); done
    if act "keep your edited $it as $(disp "$b") (you changed the kit's file through its link; to go on using yours, save it under a name of your own)"; then
      mkdir -p "$(dirname "$b")" && cp -Rp "$1/$it" "$b" || die "cannot keep your edited $it as $b. The kit home was not replaced."
      SAVED=$(add_line "$SAVED" "$b"); STARTED="${STARTED:-$EARLY}"
    fi
  done < "$WORK/edited.txt"
  [ "$DRY" = 1 ] || edits_kept "$1" "$2" || die "your edited $LEFT is not in any .claude-kit-backups, although it should have been copied there. The kit home was not replaced or removed. Run this again."
}
# edits_kept <kit home> <payload or empty>: 0 when each edited item is really in a profile's backups, whatever the lists of this run say; else $LEFT is one that is not
edits_kept() {
  local it h d f
  { while IFS= read -r it; do
    [ -n "$it" ] && [ -e "$1/$it" ] || continue
    h=$(copy_hash "$1/$it"); [ -n "$2" ] && [ "$(copy_hash "$2/$it")" = "$h" ] && continue
    { while IFS= read -r d; do
      for f in "$d/.claude-kit-backups"/*/"$it" "$d/.claude-kit-backups"/*/"$it".[0-9]*; do [ -e "$f" ] && [ "$(copy_hash "$f")" = "$h" ] && continue 3; done
    done; :; } <<EOF || no_temp
$(known_manifests | while IFS= read -r m; do jq -r '.profiles[]? | strings' "$m" 2>/dev/null; done; printf '%s\n' "${SELECTED:-}" "$(dirname "$KH")")
EOF
    LEFT="$it"; return 1
  done; :; } <<EOF || no_temp
$(edited_items "$1")
EOF
}

# carry_state <from> <to>: a copy, so that at every moment one kit home holds the whole record. Hooks of a
# running session may add or remove session files meanwhile; only the record itself must be complete.
carry_state() { # 1 when it cannot; $WHY then says why
  WHY=$(mkdir -p "$2" 2>&1) || { WHY="${WHY##*: }"; return 1; }
  WHY=$(cp -Rp "$1/." "$2/" 2>&1 | awk '/install\.json/ { w = $0 } { l = $0 } END { print (w != "" ? w : l) }'); WHY="${WHY##*: }"
  [ ! -f "$1/install.json" ] || cmp -s "$1/install.json" "$2/install.json"
}

install_kit_home() {
  local pr kr new old nested
  pr=$(realpath_of "$PAYLOAD"); kr=$(realpath_of "$KH")
  if [ "$pr" = "$kr" ]; then say "Kit home $(disp "$KH") (reconfiguring in place)"; return 0; fi
  if is_kit_home "$KH"; then save_edited_items "$KH" "$PAYLOAD"; fi
  act "install kit files ($KIT_VERSION) into $(disp "$KH")" || return 0
  mkdir -p "$(dirname "$KH")" || die "cannot create $(dirname "$KH")"
  new="$KH.new.$$"; old="$KH.old.$$"; HALF="$new"
  rm -rf "$new"; mkdir -p "$new" || die "cannot create $new"
  put "$new/$SENTINEL" "claude-kit home: incomplete copy" \
    && cp -R "$PAYLOAD/." "$new/" && rm -rf "$new/state" \
    && put "$new/VERSION" "$KIT_VERSION" \
    && put "$new/${UNFINISHED##*/}" install \
    && kit_item_sums "$new" > "$new/$SHIPPED" \
    && put "$new/$SENTINEL" "claude-kit home: managed by claude-kit and replaced on every update.${NL}run $TS" \
    || { rm -rf "$new"; die "cannot copy the kit into $new"; }     # (the sentinel first: a copy that stops half-way can be recognised)
  chmod +x "$new/bin/claude-kit" "$new/bin/heavy-lock" "$new/installer/setup-core.sh" "$new"/hooks/*.sh 2>/dev/null
  # Stopping anywhere below leaves the record in $KH or in $old, and recover_records finds it there.
  if [ -d "$KH/state" ]; then carry_state "$KH/state" "$new/state" || { rm -rf "$new"; die "cannot copy the install record $(disp "$KH/state") to the new kit home (${WHY:-the copy is not the same}). Make room on the disk or fix the permissions, then run this again. The kit home was not replaced."; }; fi
  if [ ! -f "$new/state/install.json" ]; then     # from the first moment the new kit home can be uninstalled
    mkdir -p "$new/state" && merge_leftovers "$new/state/journal.jsonl" && run_record >> "$new/state/journal.jsonl" || { rm -rf "$new"; die "cannot write $new/state"; }
  fi
  go_on; HALF=""; STARTED="It did not finish. What was done is recorded."
  if [ -e "$KH" ]; then mv "$KH" "$old" || { rm -rf "$new"; die "cannot replace $KH"; }; fi
  mv "$new" "$KH" || { [ -e "$old" ] && [ ! -e "$KH" ] && mv "$old" "$KH"; rm -rf "$new"; die "cannot move the new kit into $KH"; }
  # Another process may have re-created $KH between the two renames; then mv nested the new kit inside it.
  nested="$KH/$(basename "$new")"
  if [ -e "$nested" ] || [ ! -f "$KH/installer/setup-core.sh" ] || ! grep -q "^run $TS\$" "$KH/$SENTINEL" 2>/dev/null; then
    rm -rf "$nested"
    die "kit home swap failed: $(disp "$KH") was re-created by another process during the update. The previous kit (with your install record) is kept at $(disp "$old"); no profile was changed. To restore it: move the stray $(disp "$KH") aside and rename $(disp "$old") back to $(disp "$KH") - or simply remove the stray directory and re-run the installer, which offers to restore it."
  fi
  [ ! -e "$old" ] || remove_kit_home "$old"
}

link_cli() {
  local d dst t
  CLI_HINT="Run the CLI as: \"$(home_form "$KH")/bin/claude-kit\" (or add $(home_form "$KH")/bin to your PATH)"
  [ "$NO_CLI" = 1 ] && return 0
  for d in ${BIN_DIR:+"$BIN_DIR"} "$HOME/.local/bin" "$HOME/bin"; do
    if [ -n "$BIN_DIR" ]; then [ "$d" = "$BIN_DIR" ] || continue   # an explicit --bin-dir is the only candidate
    else case ":$PATH:" in *":$d:"*) ;; *) continue ;; esac; fi
    [ -d "$d" ] || continue
    dst="$d/claude-kit"; t="$KH/bin/claude-kit"
    if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$t" ]; then CLI_HINT=""; return 0; fi
    [ -w "$d" ] || { say "  SKIP $(disp "$dst"): $(disp "$d") is not writable"; continue; }
    if [ -e "$dst" ] || [ -L "$dst" ]; then
      kit_item_owned "$dst" || { say "  SKIP $(disp "$dst"): exists and is not from the kit"; continue; }
      act "replace old kit link $(disp "$dst")" && rm -f "$dst"
    fi
    rec_created link "$dst" "$t" ""
    if act "link $(disp "$dst") -> $(disp "$t")"; then
      ln -s "$t" "$dst" 2>/dev/null || { warn "could not link $(disp "$dst")"; continue; }
    fi
    CLI_HINT=""; return 0
  done
}

# ---------------------------------------------------------------- install
preflight() {
  local p real kh_parent kind d
  require_customs; load_customs
  jq -e "$JQ_LIB shipped_hooks | length > 0" "$PAYLOAD/hooks/settings.fragment.json" >/dev/null 2>&1 \
    || die "payload incomplete: hooks/settings.fragment.json is missing or damaged ($PAYLOAD). Nothing was changed."
  { while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$p" in *"$NL"*) die "profile paths must not contain newlines" ;; esac
    if [ -d "$p" ]; then [ -w "$p" ] || die "no write permission to $(disp "$p"). Nothing was changed."
    else
      [ -e "$p" ] && die "$(disp "$p") exists but is not a directory. Nothing was changed."
      kh_parent=$(dirname "$p"); while [ ! -d "$kh_parent" ]; do kh_parent=$(dirname "$kh_parent"); done
      [ -w "$kh_parent" ] || die "cannot create $(disp "$p") (no write permission). Nothing was changed."
    fi
    real=$(realpath_of "$p/settings.json"); validate_settings "$real"
    if [ -s "$real" ]; then
      merge_settings_to "$real" preflight.json \
        || die "the kit hooks cannot be merged into $(disp "$real"): its \"hooks\" layout is not the one Claude Code uses (each event must be a list). Fix it and re-run. Nothing was changed."
      [ -w "$(dirname "$real")" ] || die "no write permission to $(disp "$(dirname "$real")"). Nothing was changed."
    fi
    real=$(realpath_of "$p/CLAUDE.md")
    [ "$(block_state "$real")" = broken ] && die "$(disp "$real") has a broken claude-kit block (begin/end markers). Fix it and re-run. Nothing was changed."
    [ -f "$real" ] && { [ -w "$(dirname "$real")" ] || die "no write permission to $(disp "$(dirname "$real")"). Nothing was changed."; }
    for d in "$p" "$(dirname "$(realpath_of "$p/settings.json")")" "$(dirname "$(realpath_of "$p/CLAUDE.md")")"; do
      check_backup_dir "$d"
    done
    for kind in $KIT_KINDS; do
      d="$p/$kind"
      if [ -d "$d" ]; then [ -w "$(realpath_of "$d")" ] || die "no write permission to $(disp "$d"). Nothing was changed."
      fi
    done
  done; :; } <<EOF || no_temp
$SELECTED
EOF
  local why
  if [ -n "$BIN_DIR" ] && [ "$NO_CLI" != 1 ]; then
    why=$(dir_guard "$BIN_DIR" "$SELECTED") || die "refusing --bin-dir $(disp "$BIN_DIR"): $why. Nothing was changed."
  fi
  if [ -n "$BIN_DIR" ] && [ "$NO_CLI" != 1 ] && [ ! -d "$BIN_DIR" ]; then
    die "--bin-dir $(disp "$BIN_DIR") does not exist. Nothing was changed."
  fi
  kh_safety
  kh_parent=$(dirname "$KH"); while [ ! -d "$kh_parent" ]; do kh_parent=$(dirname "$kh_parent"); done
  [ -w "$kh_parent" ] || die "no write permission for the kit home $(disp "$KH"). Nothing was changed."
  if [ "$MODE" = shared ]; then
    local pr sr
    pr=$(realpath_of "$PRIMARY")
    { while IFS= read -r p; do
      [ -n "$p" ] && [ "$p" != "$PRIMARY" ] || continue
      sr=$(realpath_of "$p")
      [ "$sr" = "$pr" ] && die "$(disp "$p") is the primary itself (same directory via a symlink); refusing to link it to itself. Nothing was changed."
      case "$sr/" in "$pr/"*) die "$(disp "$p") is inside the primary $(disp "$PRIMARY"); refusing (symlink loop). Nothing was changed." ;; esac
      case "$pr/" in "$sr/"*) die "the primary $(disp "$PRIMARY") is inside $(disp "$p"); refusing (symlink loop). Nothing was changed." ;; esac
    done; :; } <<EOF || no_temp
$SELECTED
EOF
  fi
}

check_backup_dir() { # dir: its .claude-kit-backups must be creatable / writable
  local b="$1/.claude-kit-backups"
  if [ -e "$b" ] || [ -L "$b" ]; then
    [ -d "$b" ] || die "$(disp "$b") exists but is not a directory, so the kit cannot keep backups there. Move it aside and re-run. Nothing was changed."
    [ -w "$b" ] || die "$(disp "$b") is not writable, so the kit cannot keep backups there. Fix its permissions and re-run. Nothing was changed."
  fi
}

mk_profile_dir() { # dir
  [ -d "$1" ] && return 0
  rec_created dir "$1" "" ""
  act "create $(disp "$1")/" && { mkdir -p "$1" || die "cannot create $1"; }
}

do_install() {
  local p n keys
  [ -n "$PROFILE_ARGS" ] || [ "$ALL" = 1 ] || [ "$TTY_OK" = 1 ] || { usage >&2; die "no terminal for the menu: pass --profile <dir> or --all (see above). Nothing was changed." 2; }
  ensure_jq
  detect_profiles
  say "claude-kit $KIT_VERSION installer"
  if [ -n "$PROFILES" ]; then say "Claude Code profiles found:"; print_profiles; else say "No Claude Code profile found."; fi
  select_profiles
  select_mode
  preflight
  n=$(count_lines "$SELECTED")
  say ""
  say "Plan: mode=$MODE${PRIMARY:+, primary=$(disp "$PRIMARY")}${SHARE:+, share=$SHARE}, kit home=$(disp "$KH")$( [ "$DRY" = 1 ] && echo ', DRY RUN')"
  { while IFS= read -r p; do say "  - $(disp "$p")"; done; :; } <<EOF || no_temp
$SELECTED
EOF
  if [ "$MODE" = shared ]; then
    plan_relinks
    if [ "$RELINK_COUNT" -gt 0 ] && claude_running; then
      warn "Claude Code appears to be running. Replacing shared files under a running session can confuse it; close it first."
      if [ "$DRY" != 1 ]; then ask "Continue anyway?" n || die "stopped before relinking; nothing was changed. Close Claude Code and re-run (or pass --yes)."; fi
    fi
  fi
  if [ "$TTY_OK" = 1 ] && [ "$YES" != 1 ] && [ "$DRY" != 1 ]; then
    ask "Apply these changes?" y || die "cancelled; nothing changed"
  fi
  say ""
  SKIPPED=0
  recover_records "$PAYLOAD"
  load_customs
  install_kit_home
  journal_start
  { while IFS= read -r p; do [ -z "$p" ] || { clean_tmp "$(realpath_of "$p")"; resume_share "$p"; }; done; :; } <<EOF || no_temp
$SELECTED
EOF
  if [ "$MODE" = shared ]; then
    say "Primary $(disp "$PRIMARY"):"
    mk_profile_dir "$PRIMARY"
    install_claude_md "$PRIMARY"; install_settings "$PRIMARY"
    link_all_kit_items "$PRIMARY"
    { while IFS= read -r p; do
      [ -n "$p" ] && [ "$p" != "$PRIMARY" ] || continue
      mk_profile_dir "$p"
      if keys=$(identity_conflict "$(realpath_of "$PRIMARY/settings.json")" "$(realpath_of "$p/settings.json")"); then
        say "Profile $(disp "$p"): installed in Independent mode instead of sharing, because its settings.json identity/provider keys are not identical to the primary's ($keys); none of its items are linked to the primary."
        install_claude_md "$p"; install_settings "$p"
        link_all_kit_items "$p"
        continue
      fi
      share_profile "$p"
    done; :; } <<EOF || no_temp
$SELECTED
EOF
  else
    { while IFS= read -r p; do
      [ -n "$p" ] || continue
      say "Profile $(disp "$p"):"
      mk_profile_dir "$p"
      install_claude_md "$p"; install_settings "$p"
      link_all_kit_items "$p"
    done; :; } <<EOF || no_temp
$SELECTED
EOF
  fi
  link_cli
  if [ "$DRY" = 1 ]; then
    say ""; say "Dry run: nothing was changed."; return 0
  fi
  fold_state "$KH/state" || die "the install finished but the manifest could not be written; the journal $(disp "$JOURNAL") keeps the record"
  go_on; MAIN_PID=""      # (all is done: the rest does not need $WORK)
  JOURNAL=""; rm -f "$UNFINISHED"
  say ""
  say "Done. claude-kit $KIT_VERSION is installed ($MODE mode, $n profile(s)). Start a new Claude Code session to load it."
  [ "$SKIPPED" -gt 0 ] && say "$SKIPPED item(s) were skipped because your own files use the same name (see SKIP lines above)."
  [ -n "$CLI_HINT" ] && say "$CLI_HINT"
  return 0
}

# ---------------------------------------------------------------- uninstall
# Manifest entries are only acted on under a recorded profile, the kit home or the CLI link dirs.
bad_root() { # real path -> 0 when it must never be an allowed root (/, HOME, or above HOME)
  [ -z "$1" ] || [ "$1" = / ] && return 0
  case "$HOME_REAL/" in "$1/"*) return 0 ;; esac
  return 1
}
has_dot_segment() { case "$1/" in */../*|*/./*) return 0 ;; esac; return 1; }
build_allowed() { # -> ALLOWED (general real roots), BIN_REALS, $WORK/profiles.ok (filtered)
  local p r d
  ALLOWED=""; : > "$WORK/profiles.ok" || no_temp
  r=$(realpath_of "$KH"); bad_root "$r" || ALLOWED=$(add_line "$ALLOWED" "$r")
  # CLI dirs come from install.json (what the install really used), never from flags; the defaults
  # stay allowed for records written before these fields existed. Only one role applies there (a
  # claude-kit link pointing into the kit home).
  local bdirs
  bdirs=$(jq -r '(.bin_dirs // [])[] | select(type == "string" and (test("\n") | not))' "$MANIFEST" 2>/dev/null)
  BIN_REALS=""
  { while IFS= read -r d; do [ -n "$d" ] && BIN_REALS=$(add_line "$BIN_REALS" "$(realpath_of "$d")"); done; :; } <<EOF || no_temp
$(printf '%s\n%s\n%s' "$bdirs" "$HOME/.local/bin" "$HOME/bin")
EOF
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$p" in /*) ;; *) say "  SKIP recorded profile $(vis "$p"): not an absolute path"; continue ;; esac
    has_dot_segment "$p" && { say "  SKIP recorded profile $(vis "$p"): contains . or .. segments"; continue; }
    r=$(realpath_of "$p")
    bad_root "$r" && { say "  SKIP recorded profile $(disp "$p"): it is /, HOME or contains HOME, so it is never treated as a profile"; continue; }
    put_more "$WORK/profiles.ok" "$p" || no_temp
    ALLOWED=$(add_line "$ALLOWED" "$r")
    for d in "$(dirname "$(realpath_of "$p/CLAUDE.md")")" "$(dirname "$(realpath_of "$p/settings.json")")"; do
      bad_root "$d" || ALLOWED=$(add_line "$ALLOWED" "$d")
    done
  done < "$WORK/profiles.txt"
}
real_of_entry() { # path -> real parent + name (the entry itself is not followed); 1 when unusable
  local x="$1" dr
  case "$x" in /*) ;; *) return 1 ;; esac
  has_dot_segment "$x" && return 1
  dr=$(realpath_of "$(dirname "$x")") || return 1
  printf '%s/%s' "${dr%/}" "$(basename "$x")"
}
# path_ok <path> [role]: general = under the kit home or a filtered recorded profile (real paths only);
#   cli-link = the claude-kit link in ~/.local/bin or ~/bin
path_ok() {
  local r a
  r=$(real_of_entry "$1") || return 1
  case "${2:-general}" in
    cli-link)
      [ "$(basename "$r")" = claude-kit ] || return 1
      { while IFS= read -r a; do [ -n "$a" ] && [ "$(dirname "$r")" = "$a" ] && return 0; done; :; } <<EOF || no_temp
$BIN_REALS
EOF
      return 1 ;;
  esac
  { while IFS= read -r a; do
    [ -n "$a" ] && [ "$a" != / ] || continue
    case "$r/" in "$a/"*) return 0 ;; esac
  done; :; } <<EOF || no_temp
$ALLOWED
EOF
  return 1
}
# kit_item_ok <type> <path> <hash>: a kit link or kit copy directly in <recorded profile>/{skills,commands,
# agents}. That directory may itself be a symlink to a place outside the profile (a dotfiles repository):
# the install wrote through it, so the uninstall must clean up through it.
kit_item_ok() {
  local p d k
  has_dot_segment "$2" && return 1
  case "$1" in link) [ -L "$2" ] && kit_item_owned "$2" || return 1 ;; copy) [ -n "$3" ] || return 1 ;; *) return 1 ;; esac
  d=$(dirname "$2"); k=$(basename "$d")
  in_list "$k" "$(printf '%s\n' $KIT_KINDS)" || return 1
  while IFS= read -r p; do [ -n "$p" ] && [ "$d" = "$p/$k" ] && return 0; done < "$WORK/profiles.ok"
  return 1
}
refuse_path() { say "  SKIP $(disp "$1"): outside every recorded profile and the kit home; manifest entry ignored"; }

# UNDONE=1: something could not be undone, so the kit home (which holds the record) must stay
UNDONE=0
undo_failed() { [ "$DRY" = 1 ] || { warn "$1"; UNDONE=1; }; }
restore_backup() { # path backup
  [ -n "$2" ] || return 0
  path_ok "$2" || { refuse_path "$2"; return 0; }   # a share-link / junction / import backup
  if ! on_disk "$2"; then say "  backup $(disp "$2") is gone; nothing to restore"; return 0; fi
  if [ "$DRY" = 1 ]; then act "restore $(disp "$1") from $(disp "$2")"; return 0; fi
  if on_disk "$1"; then say "  kept $(disp "$2"): $(disp "$1") exists again"; return 0; fi
  if ask "Restore $(disp "$2") -> $(disp "$1")?" y; then
    act "restore $(disp "$1") from $(disp "$2")" && { mv "$2" "$1" || undo_failed "cannot restore $1 from $2"; }
  else
    say "  left $(disp "$2") in place"
  fi
}

# undo_share <type> <path> <target> <backup>: removes what the kit put there and restores the original. An
# earlier uninstall (or install) may have stopped in between: then the path is empty and only the backup
# is left, and that one is restored too.
undo_share() {
  local is=0
  if is_share_item "$1" "$2" "$3"; then is=1
  elif [ "$1" = junction ] && real_windows && [ -d "$2" ] && [ ! -L "$2" ]; then
    # Windows may show a junction as a plain directory. With its backup gone from disk, the directory is
    # the user's own: already restored, or never moved aside
    { [ -z "$4" ] || on_disk "$4"; } && is=1
  fi
  if [ "$is" = 1 ]; then
    case "$1" in
      share-link) act "remove shared link $(disp "$2")" && { rm -f "$2" || undo_failed "cannot remove $2"; } ;;
      junction) act "remove junction $(disp "$2")" && remove_junction "$2" ;;
      import-file) act "remove import file $(disp "$2")" && { rm -f "$2" || undo_failed "cannot remove $2"; } ;;
    esac
    restore_backup "$2" "$4"
  elif [ -n "$4" ] && on_disk "$4"; then restore_backup "$2" "$4"; fi
}

# unmerge_original <path> <backup> <kind> [strip-only]
#   Removes the kit content. When the result equals the pre-install original, the original BYTES are
#   restored; when the kit created the file and nothing else is left, the file is removed. Only hook
#   containers the kit added are pruned (empty containers the user had stay).
unmerge_original() {
  local f="$1" bk="$2" kind="$3" only="${4:-}" m cur orig prog chk ofile c
  [ -f "$f" ] || return 0
  case "$kind" in
    claude-md)
      [ "$(block_state "$f")" = ok ] || return 0
      claude_md_strip "$f" u.out || return 1
      [ -z "$(block_own "$f")" ] || say "  kept in $(disp "$f"): your own text from between the claude-kit markers"
      if [ -n "$only" ]; then
        act "remove the claude-kit block from $(disp "$f")" && write_atomic "$f" "$WORK/u.out"
      elif [ -n "$bk" ] && [ -f "$bk" ] && [ "$(block_state "$bk")" = none ] && \
         { cmp -s "$WORK/u.out" "$bk" || { { cat "$bk"; ends_with_newline "$bk" || { has_crlf "$bk" && printf '\r'; printf '\n'; }; } | save u.bk; cmp -s "$WORK/u.out" "$WORK/u.bk"; }; }; then
        act "restore $(disp "$f") (original bytes)" && write_atomic "$f" "$bk"
      elif [ -z "$bk" ] && [ -z "$(tr -d '\r\n' < "$WORK/u.out")" ]; then
        act "remove $(disp "$f") (the kit created it)" && rm -f "$f"
      else
        act "remove the claude-kit block from $(disp "$f")" && write_atomic "$f" "$WORK/u.out"
      fi ;;
    settings)
      ! blank "$f" || return 0
      m=$(settings_marks); prog="strip_groups(\$m; false)"; chk="has_kit_groups(\$m)"
      jq -e . "$f" >/dev/null 2>&1 || { warn "$(disp "$f") is not valid JSON; left as is (remove the claude-kit hook entries by hand)"; return 0; }
      jq -e --argjson m "$m" "$JQ_LIB $chk" "$f" >/dev/null 2>&1 || return 0
      # the original the kit started from: the backup, {} when the kit created the file, the file itself for strip-only
      ofile="$WORK/u.orig"
      if [ -n "$only" ]; then save u.orig < "$f"
      elif [ -n "$bk" ] && [ -f "$bk" ] && json_object "$bk"; then save u.orig < "$bk"
      else echo '{}' | save u.orig; fi
      cur=$(jq --argjson m "$m" --slurpfile o "$ofile" "$JQ_LIB $prog | prune_added(\$o[0])" "$f") || return 0
      printf '%s\n' "$cur" | save u.json
      { while IFS= read -r c; do [ -z "$c" ] || say "  note: this command of yours in $(disp "$f") runs a kit script, so it goes too: $(vis "$c")"; done; :; } <<EOF || no_temp
$(jq -r --argjson m "$m" "$JQ_LIB kit_cmds(\$m)[] | select([hook_name] | length == 0) | gsub(\"[\\n\\r]+\"; \" \")" "$f" 2>/dev/null)
EOF
      cur=$(jq -cS . "$WORK/u.json")
      orig=""
      if [ -n "$bk" ] && [ -f "$bk" ] && { blank "$bk" || ! jq -e --argjson m "$m" "$JQ_LIB $chk" "$bk" >/dev/null 2>&1; }; then
        if ! blank "$bk"; then orig=$(jq -cS . "$bk" 2>/dev/null); else orig='{}'; fi
      fi
      if [ -n "$only" ]; then
        act "remove the claude-kit hook entries from $(disp "$f")" && write_atomic "$f" "$WORK/u.json"
      elif [ -n "$orig" ] && [ "$cur" = "$orig" ]; then
        act "restore $(disp "$f") (original bytes)" && write_atomic "$f" "$bk"
      elif [ -z "$bk" ] && [ "$cur" = '{}' ]; then
        act "remove $(disp "$f") (the kit created it)" && rm -f "$f"
      else
        act "remove the claude-kit hook entries from $(disp "$f")" && write_atomic "$f" "$WORK/u.json"
      fi ;;
  esac
}

# owner_profile <path> -> the recorded profile that contains it (for backups of edited copies)
owner_profile() {
  local p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$1" in "$p"/*) printf '%s' "$p"; return 0 ;; esac
  done < "$WORK/profiles.ok"
  dirname "$(dirname "$1")"
}

kit_home_emptied() { # 0 when an uninstall removed everything but the marker (and maybe session state)
  [ -f "$KH/$SENTINEL" ] && [ ! -f "$MANIFEST" ] && [ ! -f "$KH/state/journal.jsonl" ] \
    && [ -z "$(ls -A "$KH" | grep -vxF -e "$SENTINEL" -e state -e "${UNFINISHED##*/}")" ]
}
# not_undone: 0 when something that must be gone or put back before the kit home goes is not; $LEFT says what. This looks at the disk and reads the record again,
# so that a list of this run that is wrong or short cannot hide it
not_undone() {
  local t p g b
  LEFT="the install record $(disp "$MANIFEST") cannot be read"; json_object "$MANIFEST" || return 0
  kit_left && { LEFT="$LEFT is still there"; return 0; }
  { while IFS= read -r p; do     # (kit_left cannot read such a file)
    [ -f "$p/settings.json" ] && ! jq -e . "$p/settings.json" >/dev/null 2>&1 || continue
    LEFT="$(disp "$p/settings.json") still names claude-kit hooks, and it is not valid JSON"
    jq -Rse --argjson m "$(settings_marks)" '. as $s | any($m[]; . as $x | $s | contains($x))' "$p/settings.json" >/dev/null 2>&1 && return 0
  done; :; } <<EOF || no_temp
$(jq -r '.profiles[]? | strings' "$MANIFEST")
EOF
  { while IFS="$US" read -r t p g b; do
    LEFT="the shared $(disp "$p") is still there"; is_share_item "$t" "$p" "$g" && return 0
    LEFT="your original $(disp "$p") is still at $(disp "$b")"; [ "$YES" = 1 ] && [ -n "$b" ] && on_disk "$b" && ! on_disk "$p" && return 0
  done; :; } <<EOF || no_temp
$(jq -r '(.created // [])[] | objects | select(.path | type == "string") | [.type, .path, (.target // ""), (.backup // "")] | join("\u001f")' "$MANIFEST")
EOF
  edits_kept "$KH" "" && return 1
  LEFT="your edited $LEFT is not in any .claude-kit-backups"
}
do_uninstall() {
  ensure_jq
  if kit_home_emptied; then   # an uninstall stopped at its very last step
    act "remove the emptied kit home $(disp "$KH")" && MAIN_PID="" && remove_kit_home "$KH"
    say "claude-kit was already uninstalled."; return 0
  fi
  require_customs
  recover_records "" force
  if [ -n "$LEFTOVERS" ]; then
    if [ "$DRY" != 1 ]; then
      merge_leftovers "$KH/state/journal.jsonl"
      fold_state "$KH/state" || die "cannot merge the install record of an interrupted run. Nothing was changed."
    elif [ ! -f "$MANIFEST" ]; then MANIFEST=$(printf '%s\n' "$LEFTOVERS" | tail -n 1); fi
  fi
  [ -f "$MANIFEST" ] || die "no claude-kit install found ($(disp "$MANIFEST") is missing). Nothing was changed."
  json_object "$MANIFEST" || die "$(disp "$MANIFEST") is not valid JSON. Nothing was changed."
  local n t p g b k h NOTNL NOTNLREC why rprofiles
  # recorded CLI dirs are checked before anything is touched: a tampered record must not aim the
  # uninstall at /, a system dir, HOME, a profile or the kit home
  rprofiles=$(jq -r '.profiles[]? | select(type == "string" and (test("\n") | not))' "$MANIFEST")
  { while IFS= read -r p; do
    [ -n "$p" ] || continue
    why=$(dir_guard "$p" "$rprofiles") || die "refusing to uninstall: $(disp "$MANIFEST") records the CLI directory $(disp "$p"), and $why. Fix or remove that entry. Nothing was changed."
  done; :; } <<EOF || no_temp
$(jq -r '[(.bin_dirs // [])[], (.bin_dir // "")] | .[] | select(type == "string" and . != "" and (test("\n") | not))' "$MANIFEST")
EOF
  # Entries whose paths contain a newline would be split into several paths: never use them.
  NOTNL='select(type == "string" and (test("\n") | not))'
  to_list profiles.txt jq -r ".profiles[]? | $NOTNL" "$MANIFEST"
  k=$(jq '[(.profiles[]?), ((.created // [])[] | .path, .target, .backup), ((.originals // [])[] | .path, .backup)] | map(select(type == "string" and test("\n"))) | length' "$MANIFEST")
  [ "${k:-0}" -gt 0 ] && say "  SKIP $k manifest path(s) containing a newline (ignored)"
  n=$(wc -l < "$WORK/profiles.txt" | tr -d ' ')
  say "claude-kit uninstall: $n profile(s), kit home $(disp "$KH")$( [ "$DRY" = 1 ] && echo ' (DRY RUN)')"
  while IFS= read -r p; do say "  - $(disp "$p")"; done < "$WORK/profiles.txt"
  if [ "$DRY" != 1 ] && [ "$YES" != 1 ]; then
    [ "$TTY_OK" = 1 ] || die "no terminal to confirm: pass --yes to uninstall. Nothing was changed." 2
    ask "Remove claude-kit (managed blocks, kit hooks, kit links) from these profiles?" n || die "cancelled; nothing changed"
  fi
  build_allowed
  load_customs
  # All that there is to undo, listed before the first change. NOTNLREC: links, copies, share links, import files (newest first; one record per
  # path); the files that the kit merged into; the directories that it created, deepest first; originals set aside (see plan_aside)
  NOTNLREC='select(([.path, .target, .backup, .hash] | map(select(type == "string" and test("\n"))) | length) == 0) | select((.path | type) == "string")'
  to_list created.tsv jq -r "(.created // []) | reverse | .[] | $NOTNLREC | select(.type != \"dir\") | [.type, .path, (.target // \"\"), (.backup // \"\"), (.hash // \"\")] | join(\"\\u001f\")" "$MANIFEST"
  to_list orig.tsv jq -r "(.originals // []) | .[] | $NOTNLREC | [.path, (.backup // \"\"), (.kind // \"\")] | join(\"\\u001f\")" "$MANIFEST"
  to_list dirs.txt jq -r "(.created // []) | map($NOTNLREC | select(.type == \"dir\")) | sort_by(.path | length) | reverse | .[].path" "$MANIFEST"
  to_list kept.txt jq -r "(.backups // [])[] | $NOTNL | select(contains(\"/.claude-kit-backups/\") | not)" "$MANIFEST"
  if [ "$DRY" != 1 ]; then
    mark_unfinished uninstall || die "$WHY, and run the uninstall again. Nothing was changed."
    STARTED="The uninstall did not finish; the record of what is left is still there."
  fi
  # 0. the user's edits to linked kit items live in the kit home, which is removed at the end
  if is_kit_home "$KH"; then save_edited_items "$KH" ""; fi
  # 1. links / copies / share links / import files
  while IFS="$US" read -r t p g b h; do
    [ -n "$p" ] || continue
    if ! path_ok "$p" && ! kit_item_ok "$t" "$p" "$h"; then
      if [ "$t" = link ] && path_ok "$p" cli-link; then :; else refuse_path "$p"; continue; fi
    fi
    case "$t" in
      link|copy)
        if [ -L "$p" ]; then
          if [ "$(readlink "$p")" = "$g" ] || kit_item_owned "$p"; then act "remove kit link $(disp "$p")" && { rm -f "$p" || undo_failed "cannot remove $p"; }; fi
        elif [ "$t" = copy ] && [ -e "$p" ]; then
          if [ -n "$h" ] && [ "$(copy_hash "$p")" = "$h" ]; then act "remove kit copy $(disp "$p")" && { rm -rf "$p" || undo_failed "cannot remove $p"; }
          elif is_custom "$(basename "$(dirname "$p")")/$(basename "$p")" "$(real_of_entry "$p")"; then say "  kept $(disp "$p"): yours (your recorded customisation)"
          else keep_edited "$p" "$(owner_profile "$p")" "$(basename "$(dirname "$p")")/$(basename "$p")"; fi
        fi ;;
      share-link|junction|import-file) undo_share "$t" "$p" "$g" "$b" ;;
    esac
  done < "$WORK/created.tsv"
  # 2. files the kit merged into
  while IFS="$US" read -r p b k; do
    [ -n "$p" ] || continue
    # a kind this version does not handle (e.g. "cursor", written before Cursor support was removed)
    # is reported and left alone
    case "$k" in claude-md|settings) ;; *) say "  SKIP $(disp "$p"): recorded by an older claude-kit (kind \"$k\"), not handled by this version; left untouched"; continue ;; esac
    path_ok "$p" || { refuse_path "$p"; continue; }
    [ -z "$b" ] || path_ok "$b" || b=""
    unmerge_original "$p" "$b" "$k" || undo_failed "cannot take the kit content out of $p"
  done < "$WORK/orig.tsv"
  # 3. kit content left in profile files the manifest did not record (e.g. restored backups)
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    clean_tmp "$p"
    [ -L "$p/CLAUDE.md" ] || unmerge_original "$p/CLAUDE.md" "" claude-md only || undo_failed "cannot take the kit content out of $p/CLAUDE.md"
    [ -L "$p/settings.json" ] || unmerge_original "$p/settings.json" "" settings only || undo_failed "cannot take the kit content out of $p/settings.json"
  done < "$WORK/profiles.ok"
  # 4. directories the kit created (only when empty)
  while IFS= read -r p; do
    [ -n "$p" ] && [ -d "$p" ] && [ ! -L "$p" ] || continue
    path_ok "$p" || { refuse_path "$p"; continue; }
    if [ -z "$(ls -A "$p" 2>/dev/null)" ]; then act "remove empty $(disp "$p")/" && rmdir "$p"; else say "  kept $(disp "$p")/ (not empty)"; fi
  done < "$WORK/dirs.txt"
  # originals set aside by an earlier run that were not the ones to restore
  while IFS= read -r p; do on_disk "$p" && say "  kept $(disp "$p"): an earlier original of yours"; done < "$WORK/kept.txt"
  if [ "$DRY" != 1 ] && [ "$UNDONE" = 0 ] && not_undone; then undo_failed "$LEFT"; fi
  if [ "$UNDONE" = 1 ]; then
    die "not everything could be undone (see the warnings above). The kit home $(disp "$KH") and its install record stay: fix the cause and run the uninstall again."
  fi
  # 5. the kit home itself, last - only a directory the kit created, never HOME or above it
  case "$HOME_REAL/" in "$(realpath_of "$KH")/"*) die "refusing to remove $(disp "$KH"): it is HOME or contains it" ;; esac
  if is_kit_home "$KH"; then
    if act "remove the kit home $(disp "$KH")"; then MAIN_PID=""; remove_kit_home "$KH" || die "cannot remove $(disp "$KH") completely. Fix its permissions and finish it: $(finish_command)."; fi
  else
    say "  kept $(disp "$KH"): no $SENTINEL marker, so it was not created by claude-kit"
  fi
  [ "$DRY" = 1 ] && { say "Dry run: nothing was changed."; return 0; }
  say "claude-kit was removed. Backups made by the kit stay in each profile's .claude-kit-backups/ (safe to delete, except items you edited: they are only there)."
}

# ---------------------------------------------------------------- status / doctor
do_status() {
  if [ ! -f "$MANIFEST" ]; then
    if half_there; then say "claude-kit: the last install, update or uninstall did not finish: $(finish_command)"; else say "claude-kit: not installed (no $(disp "$MANIFEST"))"; fi
    return 1
  fi
  command -v jq >/dev/null 2>&1 || die "jq is required"
  say "claude-kit $(vis "$(cat "$KH/VERSION" 2>/dev/null || jq -r .version "$MANIFEST")")"
  say "kit home: $(disp "$KH")"
  if [ "$(jq -r .mode "$MANIFEST")" = shared ]; then
    say "mode: shared (primary $(disp "$(jq -r .primary "$MANIFEST")"), share $(vis "$(jq -r .share "$MANIFEST")"))"
  else
    say "mode: $(vis "$(jq -r .mode "$MANIFEST")")"
  fi
  customs_ok "$MANIFEST" || warn "$(customs_help "$MANIFEST")"
  load_customs
  if unfinished; then say "the last install, update or uninstall did not finish${LACKS:+ ($LACKS)}: $(finish_command)"; fi
  [ -z "$CUSTOMS" ] || say "customisations: $(count_lines "$CUSTOMS") recorded (claude-kit custom)"
  say "profiles:"
  jq -r '.profiles[]' "$MANIFEST" | while IFS= read -r p; do
    local st="installed"
    if [ -L "$p/CLAUDE.md" ]; then st="shared (CLAUDE.md -> $(disp "$(readlink "$p/CLAUDE.md")"))"
    elif [ "$(block_state "$p/CLAUDE.md")" != ok ]; then
      if [ -f "$p/CLAUDE.md" ] && grep -q '^@.*CLAUDE.md$' "$p/CLAUDE.md"; then st="shared (CLAUDE.md import)"; elif left_alone CLAUDE.md "$(realpath_of "$p/CLAUDE.md")"; then st="installed (without the CLAUDE.md block, on purpose)"; else st="CLAUDE.md block missing"; fi
    fi
    say "  $(disp "$p"): $st"
  done
  say "updated: $(vis "$(jq -r .updated_at "$MANIFEST")")"
}

char_count() {
  local n; n=$(wc -c < "$1" | tr -d ' ')
  if [ "$n" -gt "$RULE_CAP" ]; then
    local c; c=$(LC_ALL=en_US.UTF-8 wc -m < "$1" 2>/dev/null | tr -d ' ')
    [ -n "$c" ] && [ "$c" -lt "$n" ] && n="$c"
  fi
  printf '%s' "$n"
}

# used_files <profiles>: the real files and directories that records of these profiles can be about
used_files() {
  local p k
  { while IFS= read -r p; do
    [ -n "$p" ] && [ -d "$p" ] || continue
    for k in CLAUDE.md settings.json $KIT_KINDS; do realpath_of "$p/$k"; echo; done
  done; :; } <<EOF || no_temp
$1
EOF
}
file_used() { case "$1" in CLAUDE.md|hooks/*) in_list "$2" "$3" ;; *) in_list "$(dirname "$2")" "$3" ;; esac; }   # item file used
print_customs() { # one line per record, for doctor and custom list
  local i f used items st away="" n
  [ -n "$CUSTOMS" ] || return 0
  used=$(used_files "$(jq -r '.profiles[]' "$MANIFEST")"); items=$(kit_items)
  { while IFS= read -r i; do [ -z "$i" ] || [ -d "$i" ] || { away="$i"; break; }; done; :; } <<EOF || no_temp
$(jq -r '.profiles[]' "$MANIFEST")
EOF
  { while IFS="$US" read -r i f; do
    n="$i ($(disp "$f"))"
    if ! in_list "$i" "$items"; then
      case "$i,$items" in hooks/*,*hooks/*|[!h]*) say "  note $n: stale record, the kit no longer has it (claude-kit custom undo $i)" ;; *) say "  note $n: recorded, but the kit's list of hooks cannot be read" ;; esac
      continue
    fi
    if ! file_used "$i" "$f" "$used"; then
      if [ -n "$away" ]; then say "  note $n: recorded, cannot be checked while the profile $(disp "$away") is not there"
      else say "  note $n: stale record, no installed profile uses that file now (claude-kit custom undo $i)"; fi
      continue
    fi
    st=$(item_state "$i" "$f")
    case "$st" in
      missing) say "  ok   $n: left out on purpose" ;;
      changed) say "  ok   $n: changed on purpose" ;;
      shipped) say "  note $n: stale record, it is there as the kit installs it (claude-kit custom undo $i)" ;;
      *) say "  note $n: recorded, but the file cannot be read" ;;
    esac
  done; :; } <<EOF || no_temp
$CUSTOMS
EOF
}

# What doctor found: what --all can record ("item<US>file" lines), what it leaves out and why, the number of other problems
DEVIATIONS=""; NOT_RECORDED=""; OTHER_PROBLEMS=0
script_there() { # what script_paths gives -> 0 when the script is there
  local x="${1#=}"
  x=$(expand_path "$x") && [ -f "$x" ] && return 0
  case "$1" in =*) return 1 ;; @*|*[[:space:]\$%]*) x="${1#@}"; [ -f "$KH/hooks/${x##*/}" ] ;; *) return 1 ;; esac   # (a text or variable that is not read here)
}
do_doctor() {
  local problems=0 recordable=0 p f real c path ok n t g want st i miss chg items inst rec new
  prob() { problems=$((problems + 1)); say "  FAIL $1"; [ -n "${2:-}" ] && say "       fix: $2"; }
  okk() { say "  ok   $1"; }
  say "claude-kit doctor ($(disp "$KH"))"
  okk "bash $BASH_VERSION"
  if command -v jq >/dev/null 2>&1; then okk "jq $(jq --version 2>/dev/null)"; else prob "jq missing" "$(jq_install_cmd || true)"; say "  (stopping: the remaining checks need jq)"; return 1; fi
  if [ ! -f "$MANIFEST" ]; then
    if half_there; then prob "the last install, update or uninstall did not finish" "$(finish_command)"; else prob "no install manifest at $(disp "$MANIFEST")" "run the installer"; fi
    return 1
  fi
  for f in "$KH"/hooks/*.sh; do [ -f "$f" ] || { prob "kit hooks missing in $(disp "$KH")/hooks" "re-run the installer"; break; }; done
  if [ ! -f "$KH/bin/heavy-lock" ] || [ ! -x "$KH/bin/heavy-lock" ]; then prob "bin/heavy-lock (the job queue) is missing or not executable" "re-run the installer (claude-kit update)"
  elif [ "$(kit_os)" = windows ]; then say "  note bin/heavy-lock: no job queue on Windows; heavy-lock runs commands directly, and heavy-guard and kill-guard allow everything"
  elif ! command -v perl >/dev/null 2>&1; then say "  note perl not found: heavy-lock runs commands without a queue, and heavy-guard and kill-guard allow everything; install perl to use them"
  else okk "bin/heavy-lock"; fi
  for f in "$KH"/rules/*.md; do
    [ -f "$f" ] || continue
    n=$(char_count "$f")
    if [ "$n" -le "$RULE_CAP" ]; then okk "rules/$(basename "$f") $n chars (cap $RULE_CAP)"; else prob "rules/$(basename "$f") is $n chars, over the $RULE_CAP cap (hook output is truncated past 10000)" "the kit home is managed and replaced on every update, so do not edit it: run claude-kit update to restore the shipped rules, and put your own additions in your own CLAUDE.md (outside the claude-kit block)"; fi
  done
  dev() { DEVIATIONS=$(add_line "$DEVIATIONS" "$1$US$2"); }
  local old=0 uncertain="nothing shows that the kit had installed this there; the next update does"
  ! old_install || { old=1; uncertain="it is not certain that the kit had installed this there (0.2.0 and older leave no trace of being stopped); the next update does"; }
  notrec() { NOT_RECORDED=$(add_line "$NOT_RECORDED" "  not recorded: $1"); }
  if customs_ok "$MANIFEST"; then load_customs; else prob "$(customs_help "$MANIFEST")"; fi
  if unfinished; then prob "the last install, update or uninstall did not finish${LACKS:+ ($LACKS)}" "$(finish_command)"; fi
  items=$(kit_items)
  case "$items" in *hooks/*) ;; *) prob "the kit's list of hooks ($(disp "$PAYLOAD/hooks/settings.fragment.json")) is missing or damaged, so the hooks cannot be checked" "re-run the installer (claude-kit update)" ;; esac
  to_list dp.txt jq -r '.profiles[]' "$MANIFEST"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    say " profile $(disp "$p")"
    [ -d "$p" ] || { prob "profile dir missing" "re-run the installer or claude-kit uninstall"; continue; }
    real=$(realpath_of "$p/settings.json")
    if ! claim "file:$real"; then okk "settings.json is the same file as an earlier profile's"
    elif [ ! -f "$real" ]; then prob "settings.json missing" "re-run the installer"
    elif blank "$real"; then prob "settings.json is empty ($(disp "$real")), so no hook is registered" "re-run the installer (claude-kit update)"
    elif ! json_object "$real"; then prob "settings.json is not valid JSON ($(disp "$real"))" "fix the JSON syntax"
    else
      okk "settings.json valid JSON"
      ok=1
      { while IFS="$US" read -r c path; do
        [ -n "$c" ] || continue
        script_there "$path" || { ok=0; prob "hook path does not resolve: $(vis "$c")" "re-run the installer (claude-kit update)"; }
      done; :; } <<EOF || no_temp
$(jq -r --argjson m "$(settings_marks)" "$JQ_LIB kit_cmds(\$m)[] | . as \$c | script_paths(\$m)[] | [\$c, .] | map(gsub(\"[\\n\\r\\u001f]+\"; \" \")) | join(\"\\u001f\")" "$real" 2>/dev/null)
EOF
      n=0; want=0; miss=""; chg=""; rec=""; new=""; inst=$(installed_hooks "$real")
      { while read -r i st; do
        [ -n "$i" ] || continue
        case "$st" in
          shipped) n=$((n + 1)); want=$((want + 1)); continue ;;
          *) is_custom "hooks/$i" "$real" && continue ;;
        esac
        want=$((want + 1))
        if [ "$st" = changed ]; then chg="$chg hooks/$i"; else miss="$miss hooks/$i"; fi
        if in_list "$i" "$inst"; then rec="$rec hooks/$i"; else new="$new hooks/$i"; fi
      done; :; } <<EOF || no_temp
$(hook_states "$real")
EOF
      [ "$n" = "$want" ] && [ "$ok" = 1 ] && case "$items" in *hooks/*) okk "$n kit hooks registered and resolving" ;; esac
      if [ "$n" -lt "$want" ]; then
        c="re-run the installer (claude-kit update)"
        if replaced_by_link "$p" settings.json; then c="$(on_primary)"; notrec "$(printf '%s' "$rec$new" | sed 's/^ //') ($(disp "$real")): $(on_primary)"
        else
          for i in $rec; do dev "$i" "$real"; done
          [ -z "$rec" ] || c="$c, or if you did this on purpose: claude-kit custom add$rec"
          [ -z "$new" ] || c="$c, or to go without: claude-kit custom add$new"
          [ -z "$new" ] || notrec "${new# } ($(disp "$real")): $uncertain. To go without: claude-kit custom add$new"
          [ -z "$rec" ] || [ -n "$new" ] || recordable=$((recordable + 1))
        fi
        prob "only $n of $want kit hooks registered as installed (${miss:+missing:$miss}${miss:+${chg:+; }}${chg:+changed:$chg})" "$c"
      fi
    fi
    f="$p/CLAUDE.md"; real=$(realpath_of "$f")
    if ! claim "file:$real"; then okk "CLAUDE.md is the same file as an earlier profile's"
    else
      st=$(item_state CLAUDE.md "$real")
      if [ "$st" = shipped ]; then okk "CLAUDE.md block present"
      elif [ -f "$f" ] && grep -q '^@.*CLAUDE.md$' "$f"; then okk "CLAUDE.md imports $(grep -m1 '^@' "$f")"
      elif [ "$st" = unreadable ]; then prob "the claude-kit markers in $(disp "$f") are broken (begin and end do not match)" "restore or remove both marker lines, then re-run the installer"
      elif ! is_custom CLAUDE.md "$real"; then
        c="re-run the installer"
        if replaced_by_link "$p" CLAUDE.md; then c="$(on_primary)"; notrec "CLAUDE.md ($(disp "$real")): $(on_primary)"
        elif has_original "$real" claude-md && ! { [ "$old" = 1 ] && last_noted originals "$real"; }; then dev CLAUDE.md "$real"; recordable=$((recordable + 1)); c="$c, or if you did this on purpose: claude-kit custom add CLAUDE.md"
        else notrec "CLAUDE.md ($(disp "$real")): $uncertain. To go without: claude-kit custom add CLAUDE.md"; fi
        prob "CLAUDE.md claude-kit block $st ($(disp "$f"))" "$c"
      fi
    fi
  done < "$WORK/dp.txt"
  to_list dc.tsv jq -r '(.created // [])[] | [.type, .path, (.target // "")] | join("\u001f")' "$MANIFEST"
  while IFS="$US" read -r t p g; do
    case "$t" in
      link|copy)   # a kit item in a profile, or the CLI link
        real=$(real_of_entry "$p") || real="$p"
        claim "item:$real" || continue       # profiles that share the directory
        i="$(basename "$(dirname "$p")")/$(basename "$p")"; in_list "$i" "$items" || i=""
        if [ -n "$i" ] && left_alone "$i" "$real"; then continue; fi
        if [ "$t" = copy ]; then
          if ! on_disk "$p"; then c="kit copy $(disp "$p") missing"
          elif [ -z "$i" ] || [ "$(item_state "$i" "$real")" = shipped ]; then continue
          else c="$(disp "$p") is not as the kit installed it"; fi
        elif [ -L "$p" ] && [ ! -e "$p" ] && { [ -z "$i" ] || kit_item_owned "$p"; }; then prob "$(disp "$p") is a broken link (target $(disp "$g") missing)" "re-run the installer"; continue
        elif [ ! -L "$p" ] && [ -n "$i" ] && [ "$(item_state "$i" "$real")" = shipped ]; then continue   # a real copy, but the kit's content
        elif [ ! -L "$p" ]; then c="$(disp "$p") is no longer a link"
        elif [ -n "$i" ] && ! kit_item_owned "$p"; then c="$(disp "$p") is no longer the kit's link"
        else continue; fi
        if [ -n "$i" ] && replaced_by_link "$(dirname "$(dirname "$p")")" "$i"; then
          prob "$c" "$(on_primary)"
          claim "notrec:$(dirname "$real")" && notrec "${i%%/*} ($(disp "$(dirname "$real")")): $(on_primary)"
        elif [ -n "$i" ]; then
          if [ "$old" = 1 ] && { last_noted created "$p" || { [ "$t" = copy ] && ! on_disk "$p"; }; }; then notrec "$i ($(disp "$real")): $uncertain. To go without: claude-kit custom add $i"
          else dev "$i" "$real"; recordable=$((recordable + 1)); fi
          prob "$c" "re-run the installer (move your own aside first), or if you did this on purpose: claude-kit custom add $i"
        else prob "$c" "move it aside and re-run the installer"; fi ;;
      share-link)
        if [ ! -L "$p" ]; then prob "$(disp "$p") is no longer a link" "move it aside and re-run the installer"
        elif [ ! -e "$p" ]; then prob "$(disp "$p") is a broken link (target $(disp "$g") missing)" "re-run the installer"
        else okk "shared link $(disp "$p")"; fi ;;
      junction) { [ -L "$p" ] || [ -d "$p" ]; } && okk "junction $(disp "$p")" || prob "junction $(disp "$p") missing" "re-run the installer" ;;
    esac
  done < "$WORK/dc.tsv"
  [ -z "$CUSTOMS" ] || { say " your recorded customisations"; print_customs; }
  OTHER_PROBLEMS=$((problems - recordable))
  if [ "$problems" -eq 0 ]; then say "doctor: all checks passed"; return 0; fi
  say "doctor: $problems problem(s) found"; return 1
}

# ---------------------------------------------------------------- claude-kit custom
custom_name() { # what the user typed -> the item's name in CI_NAMES; 1 when there is none
  local i
  for i in "$1" "$1.md" "${1%.sh}"; do
    case "$i" in hooks/*|CLAUDE.md|skills/*|commands/*|agents/*) in_list "$i" "$CI_NAMES" && { printf '%s' "$i"; return 0; } ;; esac
  done
  return 1
}
dir_in() { # dir list -> 0 when the list has that directory, in any spelling
  local d
  { while IFS= read -r d; do [ -n "$d" ] && { [ "$d" = "$1" ] || [ "$d" -ef "$1" ]; } && return 0; done; :; } <<EOF || no_temp
$2
EOF
  return 1
}
do_custom() {
  local p f i raw st plan="" used profiles="" want="" there seen known shared recorded n=0 did=""
  ensure_jq
  if [ ! -f "$MANIFEST" ]; then
    if half_there; then die "the last install, update or uninstall did not finish. Finish it first: $(finish_command). Nothing was changed."; fi
    die "claude-kit is not installed (no $(disp "$MANIFEST")). Nothing was changed."
  fi
  require_customs
  json_object "$MANIFEST" || die "$(disp "$MANIFEST") is not valid JSON. Nothing was changed."
  recorded=$(jq -r '.profiles[]?' "$MANIFEST")
  { while IFS= read -r p; do
    [ -n "$p" ] || continue
    p=$(expand_path "$p") || die "cannot resolve profile path" 2
    want=$(add_line "$want" "$p")
    dir_in "$p" "$recorded" || die "claude-kit is not installed in $(disp "$p"). Nothing was changed." 2
  done; :; } <<EOF || no_temp
$PROFILE_ARGS
EOF
  { while IFS= read -r p; do
    [ -z "$want" ] || dir_in "$p" "$want" || continue
    profiles=$(add_line "$profiles" "$p")
  done; :; } <<EOF || no_temp
$recorded
EOF
  load_customs; used=$(used_files "$profiles")

  if [ "$CUSTOM_OP" = list ]; then
    if [ -n "$CUSTOMS" ]; then print_customs; else say "No customisations are recorded. See: claude-kit custom --help"; fi
    return 0
  fi

  if [ "$CUSTOM_OP" = undo ]; then
    # by the records, not the payload: the kit may no longer have the item
    CI_NAMES=$(printf '%s\n' "$CUSTOMS" | cut -d"$US" -f1)
    { while IFS= read -r raw; do
      i=$(custom_name "$raw") || die "$raw is not recorded (claude-kit custom lists the records). Nothing was changed." 2
      there=0
      { while IFS="$US" read -r known f; do
        [ "$known" = "$i" ] || continue
        [ -z "$want" ] || file_used "$i" "$f" "$used" || continue
        there=1; in_list "$i$US$f" "$plan" || plan=$(add_line "$plan" "$i$US$f")
      done; :; } <<EOF || no_temp
$CUSTOMS
EOF
      [ "$there" = 1 ] || die "$i is not recorded for that profile. Nothing was changed." 2
    done; :; } <<EOF || no_temp
$CUSTOM_ITEMS
EOF
  elif [ "$ALL" = 1 ]; then
    ! unfinished || die "the last install, update or uninstall did not finish${LACKS:+ ($LACKS)}, so what you removed cannot be told from what is not installed yet. Finish it first: $(finish_command). Nothing was recorded. (Finishing puts back what you removed. To keep that, record it by its name first: claude-kit custom add <item>.)" 1
    do_doctor > /dev/null || true
    { while IFS="$US" read -r i f; do
      [ -n "$i" ] && file_used "$i" "$f" "$used" && plan=$(add_line "$plan" "$i$US$f")
    done; :; } <<EOF || no_temp
$DEVIATIONS
EOF
  else
    CI_NAMES=$(kit_items)
    { while IFS= read -r raw; do
      if ! i=$(custom_name "$raw"); then
        i=$(printf '%s\n' "$CI_NAMES" | grep -F -- "$raw:" || printf '%s\n' "$CI_NAMES" | grep "^${raw%%/*}/" || printf '%s\n' "$CI_NAMES")
        die "$raw is not a kit item. Did you mean one of these? $(printf '%s' "$i" | tr '\n' ' '). Nothing was recorded." 2
      fi
      there=""; known=0; seen=""; shared=0
      { while IFS= read -r p; do
        [ -n "$p" ] || continue
        [ -d "$p" ] || { warn "$(disp "$p") does not exist right now; skipped"; continue; }
        f=$(item_file "$p" "$i")
        in_list "$f" "$seen" && continue
        seen=$(add_line "$seen" "$f")
        [ "$i" = CLAUDE.md ] && imports_primary "$p" && continue
        if replaced_by_link "$p" "$i"; then there=$(add_line "$there" "  $i ($(disp "$f")) is not recorded: $(on_primary)"); shared=1; continue; fi
        if is_custom "$i" "$f"; then say "  $i ($(disp "$f")) is already recorded"; known=1; continue; fi
        st=$(item_state "$i" "$f")
        case "$i" in hooks/*) json_object "$f" || st=unreadable ;; esac
        case "$st" in
          shipped) there=$(add_line "$there" "  $i ($(disp "$f")) is there as the kit installed it; not recorded") ;;
          unreadable) die "cannot record $i: $(disp "$f") is missing, not valid JSON, or has broken claude-kit markers; fix it first (claude-kit doctor). Nothing was recorded." ;;
          *) in_list "$i$US$f" "$plan" || plan=$(add_line "$plan" "$i$US$f"); known=1 ;;
        esac
      done; :; } <<EOF || no_temp
$profiles
EOF
      [ "$known" = 1 ] || [ "$shared" = 0 ] || die "nothing was recorded.
$there" 2
      [ "$known" = 1 ] || die "$i is there as the kit installed it. Remove or change it first, then record it. Nothing was recorded." 2
      [ -z "$there" ] || say "$there"
    done; :; } <<EOF || no_temp
$CUSTOM_ITEMS
EOF
  fi

  if [ "$DRY" != 1 ]; then
    JOURNAL="$KH/state/journal.jsonl"
    # on a full disk an earlier run can have left half a line: the next record must not become a part of it
    if [ -s "$JOURNAL" ] && ! ends_with_newline "$JOURNAL"; then put_more "$JOURNAL" "" || die "cannot write the journal $JOURNAL"; fi
  fi
  { while IFS="$US" read -r i f; do
    [ -n "$i" ] || continue
    if [ "$CUSTOM_OP" = undo ]; then
      act "forget $i ($(disp "$f")); from now on doctor and claude-kit update treat it like any other item" && rec_custom custom-undo "$i" "$f"
    else
      st=$(item_state "$i" "$f")
      act "record $i ($(disp "$f")): $( [ "$st" = missing ] && echo 'left out' || echo changed) on purpose" && rec_custom custom "$i" "$f"
    fi
    n=$((n + 1)); did="${did:+$did, }$i ($(disp "$f"))"
    [ "$DRY" = 1 ] || STARTED="It did not finish. Recorded: $did. Any others are left to do."
  done; :; } <<EOF || no_temp
$plan
EOF
  if [ "$DRY" != 1 ] && [ "$n" -gt 0 ] && ! fold_state "$KH/state"; then
    if fold_state "$KH/state"; then say "  $(disp "$MANIFEST") could be written now. Nothing is left to do."
    else
      JOURNAL=""     # (on_exit does not try again: what is said here stays true)
      die "recorded, but only in $(disp "$KH/state/journal.jsonl"): $did. $(disp "$MANIFEST") cannot be written (the reason is above), so claude-kit custom and doctor do not know it yet. Left to do: make room on the disk or fix the permissions, then run the same command again."
    fi
  fi
  [ "$n" -gt 0 ] || go_on
  JOURNAL=""; MAIN_PID=""
  if [ "$ALL" = 1 ]; then
    [ "$n" -gt 0 ] || say "doctor finds nothing that can be recorded."
    [ -z "$NOT_RECORDED" ] || say "$NOT_RECORDED"
    [ "$OTHER_PROBLEMS" -eq 0 ] || say "doctor also finds $OTHER_PROBLEMS problem(s) that cannot be recorded: run claude-kit doctor."
  fi
  return 0
}

do_list() {
  local p
  detect_profiles
  { while IFS= read -r p; do
    [ -n "$p" ] || continue
    say "$p$TAB$(disp "$p")$(share_text "$p")"
  done; :; } <<EOF || no_temp
$PROFILES
EOF
}

# ---------------------------------------------------------------- main
[ -n "${CLAUDE_KIT_LIB_ONLY:-}" ] && return 0 2>/dev/null

main() {
  parse_args "$@"
  setup_tty
  setup_paths
  case "$ACTION" in
    install) do_install ;;
    uninstall) do_uninstall ;;
    list) do_list ;;
    status) do_status ;;
    doctor) do_doctor ;;
    custom) do_custom ;;
  esac
  local rc=$?
  [ -n "$UNSAID" ] || return $rc
  case "$ACTION/$DRY/${CUSTOM_OP:-}" in
    list/*|status/*|doctor/*|*/1/*|custom/*/list) err "claude-kit: error: a part of the output could not be written."; [ $rc != 0 ] || rc=1 ;;     # (there is nothing but the output)
    *) [ $rc != 0 ] || err "claude-kit: warning: a part of the output could not be written. The work was done all the same." ;;
  esac
  return $rc
}
main "$@"

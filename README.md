# claude-kit

A portable, public starter kit for [Claude Code](https://docs.anthropic.com/en/docs/claude-code).
It installs a small set of working-discipline rules, hooks and skills into your Claude Code
profile, in one step, on macOS, Linux and Windows.

What you get:

- **Rules** that are loaded through a managed block in your `CLAUDE.md`: always-on core rules,
  verification and reporting discipline, and extra coding rules that are injected only when the
  session actually looks like a code task.
- **Hooks** that inject those rules at session start, detect code work automatically, and gate
  "done" claims (a stop gate that passes instantly when no source file changed).
- **A job queue and two guards** for machines where several sessions work at once: heavy builds and
  test suites wait for each other instead of starting together, and no session stops processes by a
  name search. Both guards are on by default; see
  [Job queue and process guards](#job-queue-and-process-guards) for how to turn them off.
- **Skills and commands** for verification, test auditing, safe command review, and more. See
  [`skills/MANIFEST.md`](skills/MANIFEST.md) for the full list with sources and licences.
- **Agents** the rules delegate to: `verifier` (runs the tests and the app and returns PASS or FAIL
  with evidence), `bug-hunter` and `security-auditor` (read-only code review of risky changes).

The kit never overwrites your own content: it only edits the block between the
`<!-- claude-kit:begin -->` and `<!-- claude-kit:end -->` markers in `CLAUDE.md`, and only adds
or removes hook entries whose command path contains `/.claude-kit/`.

## Install

You download ONE file. Nothing needs to be cloned and git is not required.

macOS, Linux, or Git Bash on Windows:

```sh
# Option A: download, verify, run
curl -fsSLO https://github.com/comdevx/claude-kit/releases/latest/download/install.sh
curl -fsSLO https://github.com/comdevx/claude-kit/releases/latest/download/SHA256SUMS
sha256sum -c SHA256SUMS --ignore-missing      # macOS: shasum -a 256 -c SHA256SUMS --ignore-missing
bash install.sh

# Option B: one line
curl -fsSL https://github.com/comdevx/claude-kit/releases/latest/download/install.sh | bash
```

Windows PowerShell:

```powershell
# Option A: download, verify, run
Invoke-WebRequest https://github.com/comdevx/claude-kit/releases/latest/download/install.ps1 -OutFile install.ps1
Invoke-WebRequest https://github.com/comdevx/claude-kit/releases/latest/download/SHA256SUMS -OutFile SHA256SUMS
Get-FileHash install.ps1 -Algorithm SHA256     # compare with the matching line in SHA256SUMS
powershell -ExecutionPolicy Bypass -File .\install.ps1

# Option B: one line
irm https://github.com/comdevx/claude-kit/releases/latest/download/install.ps1 | iex
```

Each installer embeds the whole kit, so there is nothing else to download. The embedded payload's
SHA-256 is recorded at build time and checked before anything is extracted, so a corrupted or
truncated download is refused. That check (and `SHA256SUMS`, which `claude-kit update` also checks)
detects damage in transit; it cannot prove who published the release, and the installers are not
signed. For that, download `SHA256SUMS` yourself from the release page over HTTPS and compare it
with the installer before running it (Option A above). Pipe into `bash`, not `sh`: shells such as
dash read piped scripts ahead and the installer then stops (without changing anything).

The kit home must be a directory the kit owns: an existing, non-empty directory without the kit's
`.claude-kit-home` marker is never replaced, and HOME, a profile directory (or anything inside or
around one) and `/` are refused as `--kit-home`, as is a path with quotes or backticks. The kit home is
replaced on every update, so do not edit files in it: customise in your own `CLAUDE.md`, outside the
claude-kit block. A kit skill, command or agent in a profile is a link into the kit home, so editing it
edits the kit's file. If you did, update and uninstall first save your version in the profile's
`.claude-kit-backups/` and print where; to go on using it, copy it back under a name of your own.

Each change is journaled to `~/.claude-kit/state/journal.jsonl` before it is made, so a run that is
interrupted (Ctrl-C, a crash, a full disk) can still be undone with `claude-kit uninstall`, or finished by
running the installer again. That includes an interrupted uninstall. Every check that can fail (JSON that
cannot be merged, directories that are not writable) runs before the first write.

The kit files go to `~/.claude-kit` (`%USERPROFILE%\.claude-kit` on Windows), outside every profile.
Each profile only gets a small managed block in `CLAUDE.md`, the kit hook entries in `settings.json`
and links to the kit skills, commands and agents. Every file the installer changes is backed up first
(`<profile>/.claude-kit-backups/<timestamp>/`), written to a temp file and then renamed into place.
Running the installer again is safe: the result is byte-identical and nothing is duplicated.

### Options

Without options the installer shows a menu on your terminal (this also works with `curl | bash`).
Without a terminal you must pass `--profile` or `--all`, otherwise it prints the usage and stops.

| Option | Meaning |
|---|---|
| `--profile <dir>` | Install into this Claude Code config dir. Repeatable. |
| `--all` | Install into every detected profile. |
| `--mode independent\|shared` | See "Profiles and modes". Default `independent`. |
| `--primary <dir>` | Shared mode: the profile the others link to. Default `~/.claude` (or the first selected). |
| `--share config\|config+history` | Shared mode: what is shared. Default `config`. |
| `--kit-home <dir>` | Where the kit files live. Default `~/.claude-kit` (or `$CLAUDE_KIT_HOME`). |
| `--no-cli` | Do not link the `claude-kit` CLI anywhere (env `CLAUDE_KIT_NO_CLI=1`). |
| `--bin-dir <dir>` | Link the `claude-kit` CLI into this dir (env `CLAUDE_KIT_BIN_DIR`); default `~/.local/bin` or `~/bin` when on `PATH`. |
| `--yes` | Answer yes to every question (installing `jq`, continuing while Claude Code runs, restoring backups on uninstall). Needed when stderr is closed or goes to `/dev/null`: a question that nobody can see counts as "no". It does not choose the profiles: add `--profile` or `--all`. |
| `--dry-run` | Print every planned change and touch nothing. |
| `--list-profiles` | Print the detected profiles and exit. |
| `--uninstall` | Same as `claude-kit uninstall`. |
| `--custom ...` | Same as `claude-kit custom ...`; must be the last option. |

### Testing / isolated install

To try the kit without touching your real setup, give it its own profile and kit home, and switch off
the one thing that lives outside a profile and the kit home, the CLI link:

```sh
bash install.sh --profile /tmp/kit-try/.claude --kit-home /tmp/kit-try/kit --no-cli --yes
```

`--no-cli` creates no `claude-kit` link (or point it elsewhere with `--bin-dir`). `--dry-run` prints
every planned change with its absolute path next to the `~` form. Uninstall and `claude-kit update` use what the install recorded in
`<kit home>/state/install.json`, not the flags of the later command, so an isolated install stays
isolated.

`jq` is required. If it is missing the installer offers to install it (brew, apt-get, dnf, pacman or
winget, asking first); otherwise it prints the exact command and stops before changing anything.

### Windows requirements

The hooks are bash scripts, so Windows needs **Git for Windows** (provides Git Bash) and **jq**.
If either is missing, the installer offers to install it for you with `winget`
(`winget install Git.Git`, `winget install jqlang.jq`). You can decline and install them yourself.

## Profiles and modes

The installer looks for Claude Code profiles in `$CLAUDE_CONFIG_DIR`, `~/.claude`, every
`~/.claude-*` and `~/.config/claude*` directory, and every directory assigned to
`CLAUDE_CONFIG_DIR` in your shell startup files (`.zshrc`, `.zprofile`, `.bashrc`, `.bash_profile`,
`.profile`, fish `config.fish`, and the PowerShell profile). A directory counts as a profile only if
it holds `settings.json`, `.claude.json`, `projects/`, `history.jsonl` or `sessions/`, so router,
provider and script folders that merely start with `.claude-` are ignored. Profiles that already
share files through symlinks are shown together, for example
`~/.claude-work (shares settings.json, CLAUDE.md, skills with ~/.claude)`, and a shared file is
merged only once.

Two modes:

- **Independent** (default): each selected profile gets its own `CLAUDE.md` block, its own
  `settings.json` merge and its own links to the kit skills, commands and agents. If you already
  have a skill, command or agent with the same name as a kit one, yours is kept and the kit one is
  skipped (reported in the output). For agents the `name:` in the file counts too, whatever the file
  is called; if you add such an agent later, the next update removes the kit one.
- **Shared**: you pick a primary profile, which gets the Independent install. In every other
  selected profile the shared items are replaced by symlinks to the primary's; the replaced
  originals are kept as `<name>.backup` (or `<name>.backup.<timestamp>`). Share levels:
  - `config`: `CLAUDE.md`, `settings.json`, `skills`, `commands`, `agents`, `output-styles`,
    `hooks`, `lessons`.
  - `config+history`: also `projects` (memory), `history.jsonl`, `plans`, `todos`,
    `file-history`, `sessions`, `plugins`, `shell-snapshots`, `paste-cache`, `image-cache`.

  Identity files are **never** shared: `.claude.json`, `.credentials.json`,
  `settings.local.json`, `mcp.json`, `statsig`, telemetry and security state. Every profile stays
  signed in to its own account. `settings.json` can also carry a profile's provider or credentials,
  so it is linked only when the identity-bearing keys (`env`, `apiKeyHelper`, `awsAuthRefresh`,
  `awsCredentialExport`, `forceLoginMethod`, `forceLoginOrgUUID`, `model`, `otelHeadersHelper`) are
  identical on both sides (also when both have none). If they differ in any way, including keys
  only the primary has, that profile is installed in Independent mode instead: none of its items
  are linked to the primary, so its own hooks, skills and provider settings keep working, and the
  installer prints one line saying why. Items that already link to the primary are left as they are; a
  profile that is the primary itself (through a symlink) or sits inside it is refused, so no link
  loops are possible. If Claude Code appears to be running, the installer warns and asks before
  relinking.

On Windows, symlinks need **Developer Mode** (Settings > System > For developers) or an admin
shell. Without them the installer falls back to directory junctions for folders, makes the
secondary `CLAUDE.md` a one-line `@<primary>/CLAUDE.md` import, gives the secondary its own
`settings.json` merge (with a note on enabling Developer Mode for true sharing) and copies the kit
skills, commands and agents instead of linking them. Hard links are never used. A kit copy you edited is never deleted:
update and uninstall move it to the profile's `.claude-kit-backups/` and say so.

## Commands

The CLI is installed at `~/.claude-kit/bin/claude-kit`. If `~/.local/bin` or `~/bin` is on your
`PATH`, the installer links it there so you can just type `claude-kit`; otherwise it prints the full
path to use.

| Command | What it does |
|---|---|
| `claude-kit status` | Show installed version, kit home, profiles and mode. |
| `claude-kit profiles` | Detect profiles again and (re)configure them (menu, or the installer options). `--list` only prints them. |
| `claude-kit update` | Download the latest `install.sh` and `SHA256SUMS`, verify the checksum, and re-run it with your recorded profiles and mode. A mismatch is refused. |
| `claude-kit doctor` | Check `jq` and `bash`, that every kit hook path resolves, that `heavy-lock` can run, that shared links are still links, that rule files are within the size cap, that each `CLAUDE.md` has its block, and that `settings.json` is valid JSON. A file that several profiles share is checked once. Prints a fix for every problem. |
| `claude-kit custom` | Record what you removed or changed on purpose, so that `doctor` accepts it and updates keep it. See [Keeping your own changes](#keeping-your-own-changes). |
| `claude-kit uninstall` | Remove the managed `CLAUDE.md` blocks, the kit hook entries, and the links and copies the kit created (from its manifest only), then the kit home. Offers to restore each `.backup` the kit made (`--yes` restores them all); backups the kit did not make are never touched. A fresh install followed by an uninstall leaves your profile byte-identical. |

### Keeping your own changes

If you remove a kit hook, replace it by your own, take the claude-kit block out of `CLAUDE.md`, or remove or
replace a kit skill, command or agent, `doctor` reports a problem. The next update puts back a hook, the block, and
a skill, command or agent that is missing. What it does with one that you replaced depends on how the kit installed it:

- As a link (the normal case): the update leaves yours in place and prints `SKIP`, and `doctor` goes on reporting it.
- As a copy (where symlinks are unavailable, such as Git Bash): a copy that you edited, added a file to or replaced is
  moved to `.claude-kit-backups` in the profile, and the kit's own is installed again.

A recorded change is kept in both cases, and `doctor` accepts it. Make the change first, then record it:

```sh
claude-kit custom add hooks/lessons-index CLAUDE.md skills/recheck   # these items
claude-kit custom add --all        # everything doctor reports that the kit had installed; prints each
claude-kit custom                  # list the records
claude-kit custom undo hooks/lessons-index    # the next update puts it back
```

Items are `CLAUDE.md` (the block), `hooks/<name>`, `skills/<name>`, `commands/<name>` and `agents/<name>`.
A hook script that is registered more than once also needs its argument, as in `hooks/session-start:code`;
`doctor` prints the exact names. `add` and `undo` take `--dry-run`, and `--profile <dir>` for one profile only.

- Nothing is recorded unless you ask for it, and everything that is not recorded still fails in `doctor`.
- A record belongs to one real file, so profiles that share a file share the record.
- A record counts only while the item is missing or changed. If the item is there again as the kit installs it,
  `doctor` calls the record stale, which is not a failure, and updates treat the item like any other. A
  skill, command or agent with the kit's content counts as installed, as a copy or as a link.
- An edit made through a link changes the kit home, not your profile. `doctor` does not report it, and the next update
  saves your version in `.claude-kit-backups` and installs its own. To keep your version, replace the link by a copy of
  it before that update (later, take it from `.claude-kit-backups`), and record that. For a skill:

  ```sh
  cd ~/.claude/skills && cp -RL recheck ../my-recheck && rm recheck && mv ../my-recheck recheck
  claude-kit custom add skills/recheck
  ```

- Every update lists the recorded items that it left out. Hooks, skills, commands and agents that are new in a
  release are still installed. `--all` never records them; to decline a new one, name it.
- After an install, update or uninstall that did not finish, `doctor` says so and `--all` is refused until you
  have finished it: what is not installed yet would look like something you removed. `doctor` prints the command that
  finishes it, in most cases `claude-kit update`. That puts back what you removed, so record by name first what you
  want to keep. For a run of 0.2.0 or older this does not always hold; the next points say what to do.
- An install by 0.2.0 or older that was stopped (Ctrl-C) leaves no trace of that. `doctor` then goes by what is missing:
  it says "did not finish" when a profile lacks an item of the kit home and nothing explains why. And `--all` records
  only what those versions had certainly installed. It prints the rest as `not recorded`, with the command that records
  it by name; what you do not record, the next update installs. Mostly this is about `hooks/heavy-guard` and
  `hooks/kill-guard`, which 0.2.0 added: if both are missing, you may have removed them, or the update to 0.2.0 was
  stopped before it added them.
- An uninstall by the installer of 0.2.0 or older that was stopped looks, in most cases, as if you had removed the
  things yourself. `doctor` then lists what is missing but does not say "did not finish", and `--all` records it:
  links, the `CLAUDE.md` block and, if a newer version than 0.2.0 had installed the kit, also the hooks, with
  `hooks/heavy-guard` and `hooks/kill-guard`. So after such a stop, first finish the uninstall
  (`claude-kit uninstall`), or install again to keep the kit. `--all` prints every record that it makes. If they are
  made already, take them back by name (`claude-kit custom` lists them, `claude-kit custom undo <item>...`), then run
  `claude-kit update`.
- Where the kit installs copies, 0.2.0 or older may have left one half-written when it was stopped, and `--all` can take
  that for your change. `claude-kit custom undo skills/<name>` and an update bring the whole one back.
- In Shared mode, change and record the primary's files. If a secondary profile has a file of its own where the
  link to the primary belongs, the next update replaces it, so it cannot be recorded.
- `doctor` still checks that a kit script which your own hook command runs is there.
- The records are the `customs` list in `<kit home>/state/install.json`; uninstall removes them with the kit
  home. If the list is damaged, every command that would change something stops and prints how to repair it.

Uninstall keeps what you wrote between the claude-kit markers in `CLAUDE.md` and removes only the markers and the
kit's import. It removes your own hook commands that run a script in the kit home, as that script is then gone,
and prints them.

Version 0.2.0 and older do not have this command, and an update from them puts everything back. Record first,
with the new installer, and then update: `bash install.sh --custom add --all`, or name the items (with
`--kit-home <dir>` before `--custom` if yours is not the default).

## Automatic code vs non-code detection

The always-on rules cover how the main session coordinates subagents, reviews and verifies their
work, and keeps the context small. The coding rules (tests, e2e, mockup gate, product review
checkpoints, native app verification, stop-gate contract) are injected only once per session, and
only when the session shows a code signal: the first edit of a source file (or a shell command that writes one, such as `> file.ts`, `tee`,
`sed -i`, `cp`/`mv` onto a source path), in the main session or in a subagent. A chat about writing,
planning or research never pays for the coding rules, and a coding session picks them up
automatically without you asking.

The same hook logs every source edit to the kit's per-session state. The stop gate runs its
verifier only when that log has entries newer than its last "allow" decision, so research-only
subagents and chat never trigger it, while edits made by background agents are never missed. When
only background agents that are still running made the edits, it lets a turn end if the message says
that verification is pending: a message that says nothing else passes at once, any other wording is
judged by a short model call. Those edits stay open and are checked once the agents have reported,
also when the gate gave up after three denies in a row.

## Job queue and process guards

macOS and Linux only. On Windows both guards allow everything and `heavy-lock run` runs the command
directly, with one line that says so. The same holds when `perl` is missing (macOS and nearly every
Linux have it). `heavy-lock run` also runs the command directly when its queue directory cannot be
created or written, for example in a sandbox or with a read-only home.

**`heavy-lock`** (`~/.claude-kit/bin/heavy-lock`, or `bin/heavy-lock` in the directory you gave as
`--kit-home`) is one queue per user account, shared by all your sessions, projects and terminals:

```sh
~/.claude-kit/bin/heavy-lock run -n build -w 6 -- cargo build --release
~/.claude-kit/bin/heavy-lock run -n test-shop -- npm test        # -w 4 when not given
~/.claude-kit/bin/heavy-lock run -n search --bg -- ./long-search.sh
~/.claude-kit/bin/heavy-lock status --all                        # who runs, who waits, for what
```

One job at a time runs per name (`-n`), and the jobs of all names together share a budget of units
(`-w`, about one per core kept busy) that follows from the machine's cores and memory. A job also
waits while other programs keep the CPU busy or memory is short, but not forever. `--bg` is for long
work that nobody waits for: it leaves room for other jobs. The command's output, exit code and signals
pass through, and what a crashed job held is free again at once. A command that waits too long for its
turn is not run (exit code 75). `heavy-lock --help` lists the options, limits and environment
variables. The queue is the directory `~/.cache/heavy-lock` (`HEAVY_LOCK_DIR`); uninstall leaves it,
since other copies of `heavy-lock` may be using it, and it can be deleted when no job runs.

Two hooks look at every shell command Claude is about to run. They only read its text, take well under
a tenth of a second, and allow whatever they cannot read:

| Hook | Denies | Tells Claude instead |
|---|---|---|
| `heavy-guard` | Compiles, image builds, full test or e2e suites and video encodes that do not go through `heavy-lock` (any copy of it, at any path). Not single test files, dev servers or watchers. | The same command with `heavy-lock run` in the right place. |
| `kill-guard` | Stopping processes found by a search: `pkill`, `killall`, `kill $(pgrep ...)`, `pgrep ... \| xargs kill`, `kill -1`. Such a search also matches other sessions, editors and servers. | To look first, then `kill <pid>` of the process it started. |

They catch mistakes, not intent: what a script does inside is mostly not visible to them.

### Permission rules for wrapped commands

A permission rule matches the text of the command, and `heavy-guard` changes that text: an allow rule
such as `Bash(npm test *)` does not cover the wrapped command. Claude Code then asks, and where nobody
can answer (`claude -p`, a background agent) neither form runs: the guard denies `npm test`, and the
permissions deny its replacement. So give each command you allow a second rule for its wrapped form,
in the `permissions` of `settings.json`:

```json
{ "permissions": { "allow": [
  "Bash($HOME/.claude-kit/bin/heavy-lock run -n test-shop -- npm test *)",
  "Bash($HOME/.claude-kit/bin/heavy-lock run -n build -w 6 -- cargo build *)"
] } }
```

Copy the start from the guard's message, up to and including your command: it is matched as text, so
`$HOME` stays as it is, `~` would not match, and quotes around a path with spaces belong to it.
`test-shop` stands for a project whose directory is `shop`. The space and `*` at the end allow further
arguments, or none.

**Do not allow `heavy-lock run` as a whole** (`Bash($HOME/.claude-kit/bin/heavy-lock run *)`), and put
no `*` in front of the `--`: `heavy-lock run` starts whatever follows, so such a rule allows every
command.

For runs without a user, such as `claude -p` in CI, it is simpler to turn the guard off:
`HEAVY_GUARD_OFF=1 claude -p "..."`. Your existing rules then apply as before, and nothing is queued.

### Turning a guard off

- **For one command**: put `HEAVY_GUARD_OFF=1` or `KILL_GUARD_OFF=1` directly in front of it, for
  example `HEAVY_GUARD_OFF=1 make`. Tell Claude when it may do that. (An allow rule for `make` does not
  cover this text either.)
- **For one session**: start it with the variable, as in `HEAVY_GUARD_OFF=1 claude`.
- **For good**: set the variable in the `env` part of a profile's `settings.json`, and start a new
  session. (If you delete the hook entry instead, record that with `claude-kit custom add hooks/heavy-guard`, or the
  next update adds it again.)

```json
{ "env": { "HEAVY_GUARD_OFF": "1", "KILL_GUARD_OFF": "1" } }
```

## Recommended skills (not bundled)

These are good companions, but they are third-party work. They are not copied into this repo,
so they stay up to date and keep their own licences. Install them from the upstream source:

| Skill | Upstream | Licence |
|---|---|---|
| playwright-cli | https://github.com/microsoft/playwright-cli | Apache-2.0 |
| find-skills | https://github.com/vercel-labs/skills | MIT |
| vercel-react-best-practices, web-design-guidelines | https://github.com/vercel-labs/agent-skills | see the repository |
| stripe-best-practices | https://github.com/stripe/ai | MIT |
| Svelte / SvelteKit | https://github.com/sveltejs/ai-tools | MIT |
| reverse-engineer-anything (needs the REA MCP server) | https://github.com/morluto/rea | MIT |
| skill-creator | Anthropic's official skills | see upstream |

Bundled third-party work: the four `fable-*` skills are unmodified copies of
https://github.com/Sahir619/fable-method (MIT). Their licence is in each skill directory.

## Contributing

Run the tests with `bash tests/run.sh` (on macOS also `/bin/bash tests/run.sh`, which is bash
3.2). Build the installers with `bash build-release.sh` (committed tree of `HEAD`) or
`bash build-release.sh --worktree` (working tree, for local testing); the output is `dist/install.sh`,
`dist/install.ps1` and `dist/SHA256SUMS`. When publishing, pass `--repo <owner>/claude-kit` so
`claude-kit update` knows where the releases are. One test fails the build if any file in the repo
contains a personal path, an email address, or a private project name, so keep the kit generic.

After a change to `bin/heavy-lock` also run its stress test, which takes some minutes:
`KIT_TEST_STRESS=5 bash tests/heavy-lock-anytime.test.sh`.

## Licence

MIT, see [`LICENSE`](LICENSE). Bundled third-party skills keep their own licence, listed in
[`skills/MANIFEST.md`](skills/MANIFEST.md).

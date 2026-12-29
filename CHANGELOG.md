# Changelog

## 0.3.0 - 2026-12-30

### Added

- `claude-kit custom`: record what you removed or changed on purpose (a kit hook, the `CLAUDE.md` block, a kit
  skill, command or agent). `doctor` then reports it as intentional, and an update or re-install leaves it as it
  is. `custom add <item>...`, `custom add --all`, `custom` (list), `custom undo <item>...`. To keep changes made
  under 0.2.0 or older, record them with the new installer before updating: `bash install.sh --custom add --all`.
  Those versions leave no trace of an install that was stopped, so `--all` records only what they had certainly
  installed, and prints the command for the rest (such as `heavy-guard` and `kill-guard`, when both are missing).
  Known limit: an uninstall by the installer of 0.2.0 or older that was stopped mostly looks like your own changes.
  `doctor` may not mention it, and `--all` then records what it had removed: links, the `CLAUDE.md` block and, if a
  newer version had installed the kit, also the hooks with both guards. Finish that uninstall, or install again,
  before you use `--all`. To take such records back, use `custom undo` by name, then `claude-kit update`.

### Changed

- `doctor` checks a file that several profiles share only once, and names the hooks that are missing.
- `doctor` now also fails on a kit hook whose command was changed, on text of your own between the claude-kit
  markers (the next update replaces both), on a kit item whose link leads somewhere else, and after an install,
  update or uninstall that did not finish. Where the kit installs copies (no symlinks), it also fails on a skill,
  command or agent that you edited, added a file to or replaced. An unchanged real copy in place of a kit link is no longer a failure.
- An empty value for `--profile`, `--primary`, `--kit-home` or `--bin-dir` is an error. It used to mean the default.

### Fixed

- Uninstall no longer deletes what you wrote between the claude-kit markers in `CLAUDE.md`.
- An uninstall that is stopped while it removes the kit home can no longer be taken for an install, and one that cannot
  write to the kit home stops before it changes anything.
- On a full disk, an update no longer puts an incomplete kit home in place of the old one, and a failed copy of the
  install record no longer empties that record.
- When the temp directory is full or cannot be written, a run stops, says why, and the next run finishes it. Before,
  uninstall could remove the kit home but leave its links and hooks, and an install could empty `settings.json`.
- Output that cannot be written (closed, a log on a full disk, a pipe that nobody reads) no longer changes what a run
  does: it finishes the work, and the exit code says so. Before, with the bash 3.2 of macOS, an uninstall could then
  remove the kit home, leave the hooks and links, and lose a skill that you had edited. A question that goes to a
  closed stderr or to `/dev/null` counts as "no"; use `--yes` there and, to install, name the profile with
  `--profile` or `--all`.
- Uninstall looks at the disk before it removes the kit home. The kit home stays, with exit 1, while a link, a hook, an
  original of yours or an edited item is not taken care of, also when a `settings.json` with kit hooks is not valid JSON.
- Kit links and hooks are recognised when the kit home has a second path, for example under a symlinked HOME.
- `doctor` also fails on an empty `settings.json` with jq 1.6, and when the kit's own list of hooks is damaged.
- A `settings.json` with only white space is treated like an empty one: the installer no longer stops at it.
- An update also saves your version of a linked kit skill when all you did was to remove a file from it.
- After an update that was stopped twice, the record of the first install is no longer lost.
- Control characters in recorded paths are shown as `^X` instead of being sent to the terminal.

## 0.2.0 - 2026-12-28

### Added

- Agents: `verifier`, `bug-hunter` and `security-auditor` (`agents/`), installed like the kit
  commands: linked or copied, shared, checked by `doctor`, removed by `uninstall`. Your own agent
  with the same file name, or with the same `name:` in another file, is kept and the kit one is
  skipped.
- Skills `jobs-review` (product review at four checkpoints) and `ui-verification` (every control
  tested, layout checked in the real app, web and native).
- Core rules: the main session coordinates and sets model and effort per agent; a fresh verifier
  checks every behavior change; risky changes get a code review first; short briefs and reports;
  long-running processes are stopped before a task closes.
- Code rules: agents that run database tests at the same time each get their own database container,
  so they cannot use up one server's connections.
- An update removes the links and unmodified copies of kit items that a release dropped.
- `bin/heavy-lock` (macOS and Linux): one queue for the heavy jobs of all sessions on a machine. One
  job at a time per name, all names within a budget from the machine's cores and memory, and a job
  waits while the CPU or memory is taken. On Windows, without `perl`, or if its queue directory cannot
  be written, it runs the command directly.
- Hook `heavy-guard`: denies builds, full test suites and encodes that do not go through `heavy-lock`,
  and gives the command to run instead. On by default; `HEAVY_GUARD_OFF=1` turns it off, for one
  command or in the `env` of `settings.json`. An allow rule for a command does not cover its queued
  form; the README shows the rule to add, and what to do for runs without a user.
- Hook `kill-guard`: denies stopping processes by a name search (`pkill`, `killall`,
  `kill $(pgrep ...)`). On by default; `KILL_GUARD_OFF=1` turns it off in the same two ways.
- Platform rules for macOS and Linux: heavy jobs go through `heavy-lock`, and processes are stopped by
  PID only. `doctor` checks that `heavy-lock` is there and can run.

### Changed

- e2e specs are required for any user-facing flow change, whatever layer the code is in, and the
  stop gate checks it.
- The stop gate uses a lean verifier call and allows a turn to end while only background agents have
  unverified edits. The code reminder appears only after new source edits.
- `mockup-design` shows one local web page; a revision shows only what changed.
- `task-management` keeps task files small; the task list also reads markdown checklists.
- Shared mode: the primary now always has an `agents` directory, so a secondary profile's own
  `agents` directory is always replaced by a link, with the original kept as `agents.backup`.

### Fixed

- Installer: an install, update, kit home swap or uninstall that is stopped at any point, followed by a
  re-run or an uninstall, no longer strands or forgets your originals or their record. Uninstall keeps
  the kit home, and says so, when it could not restore something.
- Edits you made to a kit skill, command or agent through its link are saved to
  `.claude-kit-backups/` and reported before an update or uninstall replaces the file.
- Your own agent with the name of a kit agent is now also found in a symlinked directory, next to a
  broken link, with a comment after the name or a byte order mark, and when you add it after the kit.
- Uninstall cleans up a `skills`, `commands` or `agents` directory that is a link to a place outside the
  profile.
- A kit home path with a backtick is refused: it would run inside the hook commands.
- Stop gate: denies while background agents run no longer mark their edits as checked; only a message
  that says nothing but what is pending skips the model call; a `DENY` counts in an answer of several
  lines; message text is passed on stdin and never in process arguments; state files are private.
- Rules and skills agree on who runs the tests: the verifier, not the agent that wrote the code.

### Removed

- The `/review-team` command. Use `/code-review`, or the new review agents.
- Cursor support: the Cursor hooks (`cursor/`) and the Cursor CLI option of the `recheck` skill. The
  kit no longer touches `~/.cursor`, and `claude-kit update` from 0.1.x still works. If a 0.1.x
  install added hooks there, their scripts are gone: delete by hand, in `~/.cursor/hooks.json`
  (or the `hooks.json` in the directory you gave to `--cursor-dir`), the
  entries whose `command` contains `/.claude-kit/cursor/hooks/` (with your own kit home:
  `<kit home>/cursor/hooks/`), and keep your own entries.

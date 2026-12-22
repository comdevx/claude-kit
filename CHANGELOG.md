# Changelog

## Unreleased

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
- An update removes the links and unmodified copies of kit items that a release dropped.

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
- Cursor support. The kit no longer ships Cursor hooks (`cursor/`) and never writes to `~/.cursor`. It
  reads one file there, and only when a 0.1.x install recorded it: the hooks file it once merged into,
  to tell you about entries that are left. The installer options
  `--no-cursor` and `--cursor-dir` and the variables `CLAUDE_KIT_NO_CURSOR` and
  `CLAUDE_KIT_CURSOR_DIR` are gone from the documentation. The two options are still accepted and
  ignored, because `claude-kit update` from an older kit passes them to the new installer.
- The `recheck` skill is unchanged: it can still ask the Cursor CLI, as an external reviewer, for a
  second opinion.

### Upgrading from 0.1.x with Cursor hooks installed

- Update or uninstall no longer changes `~/.cursor/hooks.json` (or the file it links to). While it still
  has kit entries, update, uninstall and `doctor` name the file and say what to remove: the entries whose
  command contains `/.claude-kit/cursor/hooks/`. Your own Cursor hooks stay as they are. Kit backups of that file are in a `.claude-kit-backups/` directory next to
  it and can be deleted.
- An install manifest written by 0.1.x may still list that file as a Cursor original. Uninstall
  reports it as `kind "cursor"` and leaves the file untouched; the next install or update drops the
  old Cursor settings from the manifest.

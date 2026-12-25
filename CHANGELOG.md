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
- Code rules: agents that run database tests at the same time each get their own database container,
  so they cannot use up one server's connections.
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
- Cursor support: the Cursor hooks (`cursor/`) and the Cursor CLI option of the `recheck` skill. The
  kit no longer touches `~/.cursor`, and `claude-kit update` from 0.1.x still works. If a 0.1.x
  install added hooks there, their scripts are gone: delete by hand, in `~/.cursor/hooks.json`
  (or the `hooks.json` in the directory you gave to `--cursor-dir`), the
  entries whose `command` contains `/.claude-kit/cursor/hooks/` (with your own kit home:
  `<kit home>/cursor/hooks/`), and keep your own entries.

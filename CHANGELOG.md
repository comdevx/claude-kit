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

### Removed

- The `/review-team` command. Use `/code-review`, or the new review agents.
- Cursor support. The kit no longer ships Cursor hooks (`cursor/`), no longer merges anything into
  `~/.cursor/hooks.json`, and no longer reads or writes `~/.cursor` at all. The installer options
  `--no-cursor` and `--cursor-dir` and the variables `CLAUDE_KIT_NO_CURSOR` and
  `CLAUDE_KIT_CURSOR_DIR` are gone from the documentation. The two options are still accepted and
  ignored, because `claude-kit update` from an older kit passes them to the new installer.
- The `recheck` skill is unchanged: it can still ask the Cursor CLI, as an external reviewer, for a
  second opinion.

### Upgrading from 0.1.x with Cursor hooks installed

- Update or uninstall no longer touches `~/.cursor/hooks.json` (or the file it links to). Remove the
  entries whose command contains `/.claude-kit/cursor/hooks/` from that file by hand; your own Cursor
  hooks stay as they are. Kit backups of that file are in a `.claude-kit-backups/` directory next to
  it and can be deleted.
- An install manifest written by 0.1.x may still list that file as a Cursor original. Uninstall
  reports it as `kind "cursor"` and leaves the file untouched; the next install or update drops the
  old Cursor settings from the manifest.

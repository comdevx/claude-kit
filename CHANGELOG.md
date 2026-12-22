# Changelog

## Unreleased

### Removed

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

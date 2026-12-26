# macOS Notes

- Playwright: when Google Chrome is installed, launch it with `channel: 'chrome'`
  (`chromium.launch({ channel: 'chrome' })` / `launchPersistentContext(dir, { channel: 'chrome' })`)
  instead of the bundled "Google Chrome for Testing", which triggers a macOS Local Network
  permission prompt on every launch.
- A force-killed Chrome on macOS leaves a ~1.4 GB `com.google.Chrome.code_sign_clone` copy of
  the app under `$TMPDIR/../X/`, and these pile up; this is why browsers must always be
  closed cleanly.
- Heavy jobs (compiles, image builds, full test or e2e suites, encodes) go through the machine-wide
  queue: `heavy-lock run -n <name> -- <command>` (`-n build` for compiles and image builds,
  `test-<project>` for suites). `heavy-lock` is not on the PATH: run a heavy command as usual, and a
  hook stops it and prints the exact command to run instead, with the full path; use that path from
  then on. `-w` is the weight: 1 light, 2 one spec, 4 a suite (default), 6 a native compile; `--bg`
  for long background jobs. It may wait, so use `run_in_background`. Never put servers or watchers
  under it. `heavy-lock --help` has the rest.
- Stop processes only by a PID you know (`kill <pid>`, `$!`), never by name or search (`pkill`,
  `killall`, `kill $(pgrep ...)`): other sessions run on this machine too.

# Linux Notes

- Heavy jobs (compiles, image builds, full test or e2e suites, encodes) go through the machine-wide
  queue: `heavy-lock run -n <name> -- <command>` (`-n build` for compiles and image builds,
  `test-<project>` for suites). `heavy-lock` is not on the PATH: run a heavy command as usual, and a
  hook stops it and prints the exact command to run instead, with the full path; use that path from
  then on. `-w` is the weight: 1 light, 2 one spec, 4 a suite (default), 6 a native compile; `--bg`
  for long background jobs. It may wait, so use `run_in_background`. Never put servers or watchers
  under it. `heavy-lock --help` has the rest.
- Stop processes only by a PID you know (`kill <pid>`, `$!`), never by name or search (`pkill`,
  `killall`, `kill $(pgrep ...)`): other sessions run on this machine too.

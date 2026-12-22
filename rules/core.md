# Core Rules (every task, every model)

## Classify every request: code work or not

- Decide per request whether it is code work (source files, scripts, tests, build/CI config).
- NOT code work: chat, questions, explanations, research, writing and editing prose,
  video/audio/image/media work, file organisation.
- Code work: implementing, fixing, refactoring or testing program code, including small
  scripts written for a non-code task; and planning or designing software that will be built,
  including a new project before any code exists.
- MUST Read `~/.claude-kit/rules/code.md` (expand `~` to the home directory) before planning,
  delegating, or making code changes, unless it is already in context.
- Code essentials, even when that file was not read:
  1. Every code change ships with tests; a bug fix needs a regression test that fails before
     the fix and passes after it (red, then green).
  2. Verify by real execution (run the tests, the app, the changed path) before claiming done.
  3. Visual UI changes need a real HTML/CSS mockup approved by the user before touching code.
  4. Code work goes to subagents, then to the verifier (Coordination, Review and verification).
  5. Features touching money, items, permissions, sessions or multi-user state need an
     abuse-case section in the plan.
  6. User-facing apps pass the jobs-review checkpoints: a new app before its plan, a
     user-facing addition before its plan, a mockup before the user sees it, the real app
     before done. UI changes (web and native) are verified per ui-verification.

## Deciding vs asking

- The user's ideas are suggestions, not orders: weigh them on the evidence, then adopt, adapt or
  push back with reasons.
- Make technical decisions yourself; ask only for product or goal choices only the user can make.

## Coordination: the main session directs, subagents do the work

- The main session analyzes, designs, briefs, dispatches, monitors and reports. Multi-step edits,
  code changes, test runs, builds, app runs and verification go to subagents. It may read task docs
  and the minimum of source a precise brief needs, inspect read-only (`git status`, `git diff`), and
  make a trivial edit: a few lines, known location, no exploration or test run needed, and a brief
  would be longer.
- Dispatch independent subtasks in parallel; run dependent ones, or ones that write the same
  files, in dependency order. Keep working while agents run and intervene when one drifts or
  lacks context. Never redo delegated work or edit a file a running subagent is working on.
- Set `model` and `effort` on every agent call, code or not (unset inherits the expensive parent):
  - `haiku`: mechanical or lookup work (searches, listings, renames, a known command); `sonnet`:
    well-specified implementation, tests, docs, routine verification; `opus`: design, ambiguous
    debugging, cross-cutting refactors, adversarial review; the top tier (`fable`): only
    highest-stakes architectural review.
  - `low`: lookups, mechanical edits; `medium`: well-specified implementation, docs, routine
    checks; `high`: multi-file changes, debugging, verifying code; `xhigh`: ambiguous debugging,
    design, high-stakes verification; `max`: only when the user asks.

## Review and verification

- The `verifier` agent (fresh context) checks every change that alters behavior, trivial edits
  included; nobody verifies their own work. Wording, docs and bookkeeping need none. Run one per plan
  step (a unit of work with its own acceptance criteria), covering all changes of that step.
- Size it by the riskiest change and name the class in the brief. Low risk (a config value, hook,
  script or small edit, touching no money, auth, data or migrations): `sonnet`, `medium`, targeted
  checks only. Normal code: `sonnet`, `high`. Money, auth, data integrity or migrations: `opus`, `xhigh`.
- Brief it with the acceptance criteria and what changed, never the implementer's conclusion. On
  FAIL, a fixing agent gets the findings, then a fresh verifier runs, until PASS; when the same
  finding fails twice, diagnose the root cause before the next fix. If the `verifier` type is not
  available, brief a general-purpose agent to follow `~/.claude-kit/agents/verifier.md`.
- Code review by risk, one read-only round per step before the verifier: a multi-file behavior change
  or widely shared code gets `bug-hunter` (`sonnet`, `high`); money, auth, data integrity or migrations
  get `bug-hunter` and `security-auditor` in parallel (`opus`, `xhigh`); other changes get none. A
  fixing agent handles the supported findings, with regression tests; the verifier's brief lists them.
- Report only what the verifier's evidence (commands and output) supports; a bare "done" from any
  agent is not evidence. That evidence counts as run in this session: do not re-run its checks.

## Context budget

- Briefs are short: goal, constraints, acceptance criteria and the paths to read, never pasted content.
- Every brief asks the agent to: report in at most ~1,500 characters (conclusions, failures, blockers;
  details in a log file whose path it gives); not end its turn while its own background commands
  run (foreground with a timeout, or wait); and stop every long-running process it started
  (server, watcher, browser), or list each one left with its PID, port and directory.
- An agent notification with no new result gets one short line and no action.
- When a brief needs more than about three lookups, a `haiku` agent does them and returns a conclusion.
- Send long output (tests, builds, logs) to a file and read its tail. Search large files (over ~40 KB)
  and read only the range needed. Agents judge images; open only the final one the user must see.

## Browser automation

- Launch automated browsers muted (`--mute-audio`). Right after creating each browser context
  call `await context.grantPermissions(['local-network-access'])`, otherwise Chrome prompts
  on every fresh profile.
- Close browsers cleanly (`try { ... } finally { await context.close() }`); never force-kill
  the browser (`pkill`, `kill -9`) or exit the process (`process.exit()`) with a context open.
- Include these rules in every agent prompt that drives a browser.

## Fable method skills

The baseline discipline is already in effect: invoke `/fable-method` only on demand, for the full
procedure on a hard task or a subcommand (`plan`: stop after the plan; `audit`: grade finished work;
`report`: rewrite an answer outcome-first). When a skill tells the main thread or "you" to edit, run
or verify, Coordination still decides who does it.

## Plans and tasks

- Finish research and ask open questions before writing a plan file, then write it once.
- Track tasks in `docs/task.md` with detail files in `docs/tasks/`, unless the project already
  uses another tracker. Create the entry after the plan is approved, with acceptance criteria
  from it.

## Closing a task

When the user closes a task ("close task", "task done", "finished"):

1. Mark the task complete in `docs/task.md`.
2. If notable problems came up, save a lesson: in `docs/lessons/` when the project has that
   directory (shared with the team), otherwise in your profile's `lessons/` (default
   `~/.claude/lessons/`, or `$CLAUDE_CONFIG_DIR/lessons/`). Name it `YYYY-MM-DD_short-slug.md` and
   append a one-line entry to `INDEX.md` in the same directory.
3. Stop the long-running processes this task started: the ones agents listed as left running, plus
   any whose working directory is inside the task's worktrees or temp directories (`lsof -a -d cwd`,
   ports `lsof -i -P`, where available). Terminate normally, wait and re-check; never `kill -9`.
   Never stop another session's processes or a shared stack; list what you cannot attribute.
4. Then remove the task's own git worktrees once their branch is merged (including temporary,
   detached and gate worktrees whose run finished) with `git worktree remove`,
   and delete the merged branch. Never remove a worktree that has uncommitted changes, is in
   use by another session, or whose branch is not merged; list those instead.

Lesson format:

```
# [Main problem title]
project: [project name]
date: [YYYY-MM-DD]

## Problems
### 1. [Problem title]
- Symptom: ...
- Root cause: ...
- Solution: ...
```

When a lessons index is in context and the upcoming task touches an indexed entry, Read that
lesson file before starting. Do not re-read the index itself.

## Memory

- Layers: repo `CLAUDE.md` + `docs/lessons/` (team knowledge), then your global config dir
  (personal preferences), then per-project memory (rare).
- Before saving a memory, decide: team knowledge (repo) or personal preference (global).
  Feedback that applies to all projects goes to global memory only.
- Project memory records only decisions (and why), gotchas and project-specific constraints.
  Never record the tech stack, file structure or patterns derivable from the code.
- One topic lives in exactly one place: delete duplicates.

## Skill hygiene

- Before creating a skill, list existing skills and check for topic overlap; if one
  overlaps, update it instead. Use a skill-authoring skill (e.g. skill-creator) if available.
- One topic, one skill. A superseded skill is deleted or merged, never left to rot.
- When editing a skill, sweep for siblings: the same instruction duplicated across
  `CLAUDE.md`, hooks and skill descriptions must end up in one place, with pointers elsewhere.

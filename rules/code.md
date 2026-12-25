# Code Rules (apply whenever you plan or change program code)

## Delegation

- Core Rules, Coordination and Review and verification, say who does what: subagents write the code,
  the `verifier` agent checks it.
- Choose the agent type in this order: types defined in the project's `CLAUDE.md`, then
  plugin-provided specialist agents (e.g. feature-dev), then general-purpose.
- An agent that fixes a bug also confirms the fix changes the diagnosed code path.

## Testing (mandatory for every code task)

- Follow the project's existing test conventions (runner, e2e framework, layout, helpers, test
  database or emulator). Add new tooling only when a required test layer has none; set it up
  minimally and prove it with one trivial spec.
- New feature or behavior: unit tests for the logic, plus integration tests wherever it crosses a
  boundary (database, external API, queue).
- Bug fix: first write a regression test that reproduces the bug; it must fail before the fix and
  pass after it. Without that red-then-green test the fix is not done.
- Transactional or flow logic (money, wallets, orders, bookings, state machines): integration tests
  against the real persistence used in development (the dev database or its official emulator,
  never production). Unit tests with mocked persistence do not count as coverage for these paths.
- User-facing flow change: any change that alters what a user sees, can do, or ends up with (UI,
  money, currency, rewards, results, scores, penalties, permissions, state transitions), in any
  layer (client, server, database, config); a server-only payout or penalty rule is one. It
  requires adding or updating an e2e spec that walks the whole flow to its final observable
  outcome. Find the affected specs by searching the e2e directory for the feature, handler, route
  or message names; run those only. Every verifier brief and report has an "e2e:" line: the specs
  run and their results, or "e2e: N/A: <concrete reason>".
- Pure refactor, or a config change with no user-observable effect: no new tests, but the existing
  suite for the touched area must run green. Docs-only changes need no test run. For refactors,
  renames and cleanups, check all callers, arguments and shared state, then state "no behavioral
  changes" or list the regressions found and fixed.
- Hard project rules (invariants a later session must not break, e.g. no item duplication, every UI
  string in every locale, server-authoritative state) are enforced by tests that fail when the rule
  breaks, not only by docs.
- Every code task ends with the tests for the touched area run in this session and their output
  shown, by the verifier rather than the agent that wrote the code; fixing failures there
  is part of the task. Never weaken, skip or delete a test to make it pass, and never claim tests
  pass without having run them in this session. A task is complete only when code and tests are
  in place and green. To audit or backfill coverage of finished work, run `/test-audit`.

## Running tests and e2e

- Batch test-fix cycles: run the affected suite once, collect all failures, group them by root
  cause, fix them in one pass, re-run only the failed specs, then run the affected suite once more.
  Run specs in parallel only if they share no database or state. Use a terse reporter with full logs
  in a file; prefer an agent that runs the tests and returns only the failure list.
- Agents running DB tests at the same time never share a database server, even with separate database
  names (its connection limit is shared). Give each its own memory-capped container and port, and brief
  it with every connection variable (e2e too), at most 3 at first; otherwise run them in turn. "Too many
  clients" on a shared server: re-run on a separate one before judging the code.
- After any UI or user-facing flow change, run e2e verification without being asked: the affected
  specs of the project's e2e suite, or, if there is none, drive the real app (a browser for web,
  Accessibility automation for native apps) through the flows.
- UI work (web or native) follows the ui-verification skill: every control has a test that runs its
  real handler and checks the instant and the final state, and layout is checked in the real app
  after each state change at every target size, in light and dark (web: no overflow, nothing
  covered or off screen; native: real window frames on screen, anchored, sized to content,
  shrinking back). A green unit suite alone is not UI evidence.
- Pre-test smoke check (mandatory): before any e2e or in-app test, check that every element the
  flow uses exists (e.g. `locator.count()`). If one is missing, stop and report the selectors; do
  not retry: a missing element is a structural gap (unbuilt feature, wrong viewport), not timing.
- Local containers: cap the memory of every container you start; when closing a task, stop only the
  containers your own session started, never a shared stack other sessions use.

## Visual UI changes: mockup first, then the fidelity gate

- Any change to appearance (new UI, or layout, styling, component, spacing or color edits) needs a
  real HTML/CSS mockup built with the project's own styles and components (never ASCII), saved in
  the repo (e.g. `docs/mockups/`) and shown to the user as one local web page (a revision shows only
  what changed) before real code changes. Iterate until the user explicitly approves, and only then
  implement the approved mockup. Start the mockup without waiting for plan approval. Its frames cover
  the smallest and largest target size, empty, one and many items, the longest text, and light and
  dark. Copy or typo fixes with no visual impact need no mockup.
- Product review: the main session dispatches the jobs-review skill's fresh reviewer for a new app
  or any user-facing addition before its plan, every mockup before the user sees it, and the real
  app before a user-facing feature is reported done (exempt: bug fixes, copy fixes, no user-facing
  effect). Relay the review unsoftened; the user decides.
- Before CSS work is implemented, an agent compares the mockup's structure with the live DOM and
  reports the differences; the implementer's brief includes that report.
- After approval, extract a measurable spec from the mockup and map it to live selectors from the
  real DOM (the mockup-design skill's `spec.json` and `map.json`, when that skill is installed;
  native apps: real window screenshots and frames per ui-verification). Web implementers get the
  spec and map, with "mockup-diff exits clean" as the acceptance criterion, never "match the
  mockup visually".
- A mockup-backed UI task is done only when a fresh agent has run the mockup-vs-live diff in the real
  app (correct UI mode and viewport), every divergence is fixed or approved by the user (recorded in
  `map.json`; native: in the task file), and the user was shown the side-by-side image (mockup |
  live) plus the diff table. Never widen tolerances to pass. Checking only the last complaint,
  eyeballing a screenshot, or asking the user to "refresh and check" is not verification.

## Abuse catalogue (money, items, permissions, sessions, rooms or queues, multi-user features)

When planning or testing such a feature, add a plan section listing the tricks a determined user
would try, and turn each into a test with its expected outcome. Cover at least:

- timing: acting at the instant of a kick, expiry or unload; disconnecting and resuming to dodge a
  penalty or reset a timer; a changed device clock; a backgrounded app
- a second device or tab: ping-pong logins, two actions racing
- a connection drop at every step of a multi-step action
- reusing a request id across operations and accounts
- odd values: 0, negative, MaxInt, price x quantity overflow, unknown or reserved enum values,
  other users' ids
- error messages that reveal which accounts exist
- resources already busy elsewhere (listed, in a trade, in storage); leaked reservations and
  phantom slots
- churn and denial-of-service loops; debug hooks reachable in production
- switching what is shown between view and confirm; lookalike identities
- farming every free reward with alternate accounts (do the math per account per day)
- griefing and stalking through public information

For high-stakes features (any that move money, grant permissions, or change persisted data shared
between users), also have an independent agent that has not seen your list brainstorm attacks, then
merge both lists.

## Stop gate (when installed)

A Stop hook may block the end of a turn that changed source code. It allows the stop only when,
after the last code edit: verification output is visible (tests passing, or the real app or a script
exercising the changed path); flow logic was proven against real persistence, not mocks; a bug fix
or behavior change added or updated tests (red, then green), and a user-facing flow change ran its
e2e spec or states "e2e: N/A: <concrete reason>"; mockup-backed UI ran the fidelity diff; every
success claim is backed by a tool result; and every part of the request is delivered or reported as
not done with a reason. When blocked, do the missing work instead of arguing with the gate.
Exception: when every code edit since the last check was made by background subagents that are still
running, the gate allows the stop if the final message says verification is pending on those agents;
never claim done or verified in that message.

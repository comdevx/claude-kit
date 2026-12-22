---
name: mockup-design
description: >-
  Create web-based HTML/CSS mockups during UI feature planning AND prove the
  implementation matches the approved mockup with the project-agnostic fidelity
  gate (mockup-spec → mockup-diff → side-by-side images shown to the user). Use when
  planning UI features, designing interfaces, wireframing, prototyping visual
  layouts before implementation, and BEFORE declaring any mockup-backed UI task
  done. Triggers on: UI planning, mockup, wireframe, prototype, design preview,
  layout planning, visual design, interface design, before implementing a UI
  feature, match the mockup, mockup fidelity,
  verify against mockup.
---

# Mockup Design — author, then prove fidelity

`<skill-dir>` below means this skill's install directory (for example `~/.claude/skills/mockup-design`).

A mockup is a **measurable spec**, not a picture. Every mockup-backed UI task has
two halves: author the mockup (Steps 1–4) and prove the implementation matches it
(Step 5). A task is not done until Step 5's diff is clean and the user has the
side-by-side images.

The user reviews **one local web page** each time, never a set of image files; PNGs are for
the product reviewer and the gate.

## Step 1: Discover the project's code patterns

Before writing any mockup code, identify: framework, style system, existing UI
components, design tokens/theme, file naming conventions. For a re-skin of an
existing component, also read its REAL DOM (template + CSS) — the mockup must be
buildable on that DOM.

## Step 2: Build the mockup (the contract)

**First, product review:** when the jobs-review skill is installed, its intake
checkpoint (or define, for a new app) runs before anything is built; build only what
passed it or what the owner approved over it.

**Case A — modifying existing UI:** replicate the actual component using its real
CSS/tokens. **Case B — new feature:** write it in the project's framework, naming
and tokens, as if it were the real implementation living in `docs/mockups/`.

All frames live on one page, `docs/mockups/<name>.html`: a short label on each frame and links
at the top to jump between them.

Rules that make the mockup verifiable (all mandatory):

1. **Real viewport, real scale.** Each window/screen frame is sized at its real
   target viewport (e.g. 812×375 landscape phone), not a decorative
   620×320 "phone" bezel. Page chrome (dark page background, headings, Option A/B
   galleries, notes) is fine, but the frame itself must be one element that
   contains exactly the UI being specified.
2. **Real CSS, not invented tokens.** Use the project's own variables/classes
   (e.g. `MobileShell.css` house style) and, for sibling consistency, the same
   titlebar/close/tab metrics siblings use. No private `--pg-*` palettes.
3. **Every element that matters carries `data-m="<key>"`** (titlebar, title,
   close, tabs, active tab, list, one representative row and its parts, action bar
   and its buttons, modal parts…). Keys are stable identifiers reused by the map
   file in Step 5. Legacy mockups without `data-m` can use a `keys.json` instead.
4. **Header comment** at the top listing the real project files/patterns referenced
   and the frame selector to use for the spec (e.g. `<!-- frame: .phone:nth-of-type(5) .win -->`).
5. **State frames.** One frame per distinct state that must be verified (empty
   list, populated list, modal open, leader vs member…). List the frames that go
   through the diff gate (their selectors) in the header comment; each of those gets
   its own spec. Pick them so every component and state the change
   touches is covered once, not every combination.
6. **Size and content frames (responsive), review frames.** Frames for the smallest and largest
   target size (web: phone, tablet, desktop widths; desktop apps: a small laptop
   screen height and a large display; resizable windows: minimum and wide), for
   empty / one / many content, for the longest realistic text, and for light and
   dark when the platform has both. A feature that adds to an existing screen
   shows that screen's worst case (many items, longest text) with the addition in it.
   They need not be full combinations: one frame can carry several extremes (the
   smallest size with many items and the longest text). They are for the product
   review and the owner; add one to the diff gate only where layout differs by size.
7. **Addition budget.** When the change adds to an existing screen, the mockup page
   notes what was removed, merged or moved to make room, or why nothing had to go,
   with the screen's element count before and after.

## Step 3: Location, preview, approval

- **Location:** `docs/mockups/` only — never `/tmp`, project root, or scratchpad.
- **Product review before the owner sees it:** render a PNG of every frame
  (headless Chrome). When jobs-review is installed, the MAIN session runs its mockup
  checkpoint on those PNGs, every round (a subagent that built the mockup returns the
  PNGs and stops). Keep each round's PNGs in `docs/mockups/rounds/<n>/`.
- **First delivery:** open the page in the user's browser (`open <file>` on macOS, `xdg-open`
  on Linux, `start` on Windows; when it needs a server, start a local one and open its URL)
  and give its path or URL together with the review. Do NOT publish it to a hosted page or
  Artifact unless the user asks for it in that instance.
- **Revision:** update the full page (it stays the contract), but open and send only
  `docs/mockups/<name>-changes.html`, which shows what differs from the last version the USER
  saw (not from the last internal or product-review round):
  - each changed frame before and after, side by side, with the changed area marked outside the
    design itself (a caption, or an outline around the frame), one line on what changed and why,
    and a link to the full page;
  - a change shared by many frames (a color, a font) on one representative frame, naming the rest;
  - the message lists the same changes and nothing else.
- **Unchanged frames are your check, not the user's:** keep a copy of each version the user saw
  (HTML and PNGs in `docs/mockups/rounds/<n>/`; note in the task file which round that was) and, before sending a revision, compare every
  other frame's PNG with it. Fix an unintended difference or show it as a change, then state
  that the rest is unchanged.
- **Iterate** until the user explicitly approves. Record the approval and the frame
  selectors in the task file.

## Step 4: Extract the spec, then delegate with the spec

Immediately after approval, run the extractor for each approved frame:

```
NODE_PATH="$(npm root -g)" node <skill-dir>/scripts/mockup-spec.cjs \
  --mockup docs/mockups/<name>.html --frame "<frame selector>" [--keys keys.json] \
  --viewport 812x375 --scale 2 --out docs/mockups/spec/<name>-<state>/
```

Outputs `spec.json` (rect + computed style + text + child count per key) and
`mockup.png` (the frame only). Commit them next to the mockup.

Then write `map.json`: `{ root, keys: { key → live selector }, approved: {}, require: { bodyClass, viewport } }`
(see `scripts/README.md`). The map IS the mockup→DOM mapping table — build it by
reading the real DOM, never by copying mockup class names.

The implementer agent's prompt must contain: the `spec.json` values (or its path),
the `map.json`, and the acceptance criterion "mockup-diff exits 0". Never delegate
with "match the mockup visually" / "make it look like the mockup".

## Step 5: Fidelity gate (required before "done")

1. Write a project adapter (`adapter.cjs` exporting `open() → { page, close }`) that
   returns a Playwright page already showing the UI in the correct mode and
   viewport. Projects keep adapters next to their test harness (e.g. `e2e/mockup-adapter.cjs`).
   Native apps have no DOM: compare the mockup frames with real-window screenshots
   and Accessibility frames (ui-verification skill), through the project's
   own fidelity script, with the same rules (every divergence fixed or approved,
   side-by-side image shown).
2. Run the gate:
   ```
   NODE_PATH="$(npm root -g)" node <skill-dir>/scripts/mockup-diff.cjs \
     --spec docs/mockups/spec/<name>-<state>/spec.json --map map.json --adapter adapter.cjs \
     --out <scratchpad>/fidelity/<name>-<state>/
   ```
   It refuses to run when `require.bodyClass`/`viewport` do not hold (verifying in
   the wrong mode is the classic false pass), writes `diff.md`, `diff.json`,
   `live.png`, `side-by-side.png`, and exits 1 on any unapproved divergence.
3. **Every divergence is either fixed or approved by the user** — approved ones go
   into `map.json` → `approved` with the reason. Never mark something approved
   yourself; never widen `tolPx` to make it pass.
4. **Show the result.** Put every `side-by-side.png` with its diff table (`diff.md`) on one
   local page, `<scratchpad>/fidelity/index.html`, open it for the user and give the path; a
   single image may be opened directly. Do not ask the user to "refresh and check" — the
   gate output is the proof, and the user must see it.
5. Re-run the gate after every later visual fix in the same task; the last report
   before closing the task must be a clean run for every approved frame.

## Cleanup

After implementation is complete, the gate is clean and the jobs-review ship
checkpoint (when installed) has passed or been overridden, remove the mockup HTML,
the changes page and `rounds/`, but keep `spec/` + `map.json` if the project wants regression protection
(re-running Step 5 later catches drift); otherwise remove `docs/mockups/` entirely.

---

Scripts, contracts, exit codes: `scripts/README.md`. Unit tests: `NODE_PATH="$(npm root -g)" node --test <skill-dir>/scripts/*.test.cjs` (fidelity-lib 41 specs + mockup-diff.timeout: mockup-diff must not inherit an adapter's short page default timeout — it sets its own after `open()` and detects absent keys with `count()`, so adapters need no tiny default).

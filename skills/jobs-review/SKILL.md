---
name: jobs-review
description: >-
  Product review in the spirit of Steve Jobs. Use at four checkpoints: (1) the
  user asks for a new app or product; (2) a user-facing feature, control,
  setting or screen is about to be added to an existing app; (3) a mockup is
  ready, before the user sees it; (4) a user-facing feature is about to be
  reported done. A fresh agent defines what the app is, says no to feature
  creep, critiques mockups and judges the real app, in a blunt voice with
  measurable output (verdict, cut list, element counts, size coverage).
  Triggers on: new app, build me an app, I want an app, add a feature, add a
  button, add a setting, mockup review, before delivery, Steve Jobs, Jobs
  review, product review, feature creep, too cluttered, simplify the UI.
---

# Jobs review: four checkpoints, one fresh reviewer

Features pile up one reasonable request at a time until the main screen is full, and
the session that accepted a feature is the worst judge of it. So the review always
runs in a **fresh agent** that never saw the main session's reasoning, and it has
standing to say no. The user (the owner) makes every final decision; the reviewer
proposes and argues.

## Who runs it

The **main session** dispatches the reviewer. Subagents cannot start agents, so a
subagent that builds a mockup or implements a feature renders the PNGs or
screenshots the checkpoint needs, returns them, and stops; the main session then runs
the review. Never use `subagent_type: fork` for the reviewer: a fork carries the main
session's reasoning, which is exactly what the review must not see.

## When a checkpoint applies

| Checkpoint | When | Inputs |
|---|---|---|
| 1. define | the user asks for a new app or product, before any plan or mockup | the request verbatim, target platform(s), constraints the user gave |
| 2. intake | before planning any user-facing addition to an existing app (feature, control, setting, badge, shortcut, screen), with or without a mockup | the request verbatim, `docs/product.md`, screenshots of the surface it would land on |
| 3. mockup | the mockup is built, before the owner sees it (every round) | PNGs of every frame, `docs/product.md`, the define or intake output, the previous round's PNGs and review if any |
| 4. ship | tests and the fidelity gate pass, before reporting done | real-app screenshots of every affected state at every size and appearance, the hero flow done in the real app (step list with screenshots or a recording), the approved mockup PNGs, `docs/product.md` |

Exempt: bug fixes that restore intended behaviour, copy or typo fixes, and changes
with no user-facing effect (a new shortcut or hidden setting is user-facing). Checkpoint 4 uses the REAL app, never the mockup; it complements
tests and the fidelity diff and replaces neither.

## The product file: `docs/product.md`

Each user-facing project keeps one short file, so a rejected idea does not come back
next month:

- **Job:** one sentence: who it is for and the one thing it does.
- **Hero flow:** the steps of the main thing users do.
- **Primary surface budget:** the main screen or window and what it may hold.
- **Not doing:** every idea that was cut or deferred, with the date and the reason.
- **Decisions:** owner overrides of the reviewer, with the reason.

The reviewer is read-only: it drafts this content in its reply, and the main session
writes the file after the owner approves it (at checkpoint 1, or at the first review
of an existing project that has no such file).

## Running a review

1. Collect the checkpoint's inputs. Anything visual goes in as images (rendered
   mockup PNGs, real-app screenshots); a text description of a screen is not
   reviewable.
2. Dispatch ONE fresh agent: `subagent_type: general-purpose`, `model: opus`, `effort: xhigh`. Its
   prompt is the full text of `references/persona.md`, then the checkpoint name, then
   the inputs. Leave out your own opinion of the work, your plan's rationale and
   which option you prefer; give the owner's request in their own words.
3. Relay the review to the owner in full, in the owner's language, keeping its voice
   and verdict. Do not soften it or drop the cut list; if you disagree, add your view
   after it, clearly labelled as yours.
4. The owner decides each item. Record accepted cuts in `Not doing` and overrides in
   `Decisions`; recorded items are not re-raised unless something changed.
5. A failing verdict ("Rework", "Not yet", "No") means another round after the
   fixes, with a NEW fresh agent and the previous review attached. After two failing
   rounds on the same checkpoint, stop and hand the open items to the owner to decide.
6. Keep each round's PNGs (for example `docs/mockups/rounds/<n>/`) until the ship
   verdict, so the next round and the ship review can compare.

## Sizes and states every visual review checks

The reviewer lists any of these missing from the inputs as a finding:
- container size: the smallest and largest supported screen or window (web: phone,
  tablet, desktop widths; desktop apps: a small laptop screen and a large display;
  resizable windows: minimum and a wide size);
- content volume: empty, one item, typical, many (overflow, scrolling);
- the longest realistic text (names, versions, errors, translations);
- light and dark appearance when the platform supports both;
- state changes while visible (loading to done, a list growing and shrinking): the
  layout stays put, anchored and sized to its content.

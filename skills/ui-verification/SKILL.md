---
name: ui-verification
description: >-
  Use when building, changing or closing a task on any app UI, web or native
  (SwiftUI, AppKit, Electron or Tauri shell, menu bar extra, panel, popover),
  or when a UI bug is reported: button does nothing, dialog or menu behind
  something, element covered or off screen, horizontal scroll on mobile, window
  in the wrong place, window too big or clipped, popover drifted, dark mode
  unreadable. Covers an interaction inventory where every control has logic and
  wiring tests checking the instant and final result, layout checked in the
  real app after every state change at every target size, light and dark, QA
  states, and driving the real app (Playwright for web, Accessibility for
  native). Triggers on: UI test, button not tested, responsive check, mobile
  layout, overflow, modal behind, native app test, macOS app, menu bar app,
  window position, window size, popover, MenuBarExtra, XCUITest, Accessibility.
---

# UI verification (web and native)

Unit tests, render tests and an e2e spec of the main flow miss the bugs users hit
first: a secondary button whose real handler never updates the screen it was pressed
on, a dialog or menu rendered behind something, a control covered by an overlay or
pushed off a phone screen, a window the system sized once and never shrinks, a
popover left behind when its anchor moved, colours hard-coded for light mode.
Off-screen rendering and a single desktop viewport cannot show these. This skill
closes those gaps for web and native apps alike. It applies to every task that adds
or changes user-facing UI, and its checks are part of "done". Sections 1 to 3 are the
contract for every platform; section 4 has the recipes per platform.

## 1. Interaction inventory (the coverage contract)

Build it from the source, not from memory, and keep it in the task file (or
`docs/interactions.md` for the whole app):

1. Enumerate every page or route, window, dialog, panel, popover, sheet, alert and
   menu, and every control in each. Search the UI code for all forms, not only `Name(`:
   - web: `<button`, `role="button"` and other interactive roles, `<a href`, form
     fields, `onClick`/`@click`/`on:click`/`(click)` on non-button elements (each one
     is also an accessibility bug to fix), keyboard handlers, the project's component
     wrappers (`<Button`, `<IconButton`...);
   - SwiftUI: `Button(` and `Button {`, `Menu(` and `Menu {`, `Toggle(`, `Picker(`,
     `Stepper(`, `Slider(`, `TextField(`, `SecureField(`, `.onTapGesture`,
     `.onSubmit`, `.keyboardShortcut`, `.contextMenu`, `.onDrop`, `.swipeActions`;
   - AppKit: `NSButton`, `target`/`action`, `NSMenuItem`, `NSAlert` `addButton`;
   - in-house wrapper components (`PrimaryButton`, `LinkButton`, a styled toggle...), on
     any platform:
     find the wrappers first, then inventory their CALL SITES; the control inside the
     wrapper's definition is not a row;
   - entry points with no constructor: status item click, notification click, dock
     menu, URL scheme or deep link, global hotkey, launch arguments users rely on.
   Every hit is accounted for: a row, or a note saying why not (wrapper definition,
   dead code). A raw grep count alone is not the check.
2. One row per control call site, and one more per state where its behaviour differs
   (enabled vs disabled with a reason, idle vs running):
   `control | window/state | instant effect (within one frame) | final effect | test`.
   The instant effect is what the user sees right after pressing: a placeholder,
   spinner, disabled state, or a message saying why nothing can happen. "Nothing
   visible until the job finishes" and "silently ignored while busy" are bugs, not
   rows. For a control whose effect is outside the app (opens a browser, Finder,
   System Settings), the effect is the recorded call on the stubbed system port.
3. Every row needs two kinds of coverage:
   - **logic:** a test that calls the real handler (the model or action method the
     control is wired to), with only the outside world stubbed (processes, network,
     clock, disk). Assert the instant state while the stubbed work is still held,
     then release it and assert the final state;
   - **wiring:** proof the control is connected to that handler. Either a test of the
     binding layer (for example the actions struct the view calls: invoke its closure
     and assert the model method ran; on the web, a component test that clicks the
     rendered control), or a press in the real app (Playwright on the web,
     Accessibility on native, section 4) that observes the effect.
   Keep view closures thin: logic inside a view closure, view `@State`, or a system
   dialog's button mapping can only be covered by a real-app press, so move logic
   into the model where a test can reach it, and drive the rest in the real app.
4. When UI tests stub a port (checker, runner, store, system actions), add one core
   test proving the real implementation honours the contract the UI depends on
   (callbacks fired, in order; the right system call made). Stubs that do the wiring
   themselves hide deleted wiring.
   Details: a control repeated by a loop (`ForEach`) is one row, tested on at least
   the first and last instance. A two-way binding (a toggle's setter) counts as
   binding layer: build it through the same function the view uses and set it. A
   system API the app wraps (opening Finder or a browser) gets its contract test
   against a recording fake of the OS call, never by opening real windows in tests.
   A row neither kind of test can reach becomes a real-app check with its evidence
   (output or screenshot) recorded in the inventory; only the user can waive a row,
   and the waiver and its reason are written in the inventory.
5. A control that opens or changes a window, dialog, menu or route is also driven in
   the real app (section 4).
6. Mutation spot check per new control: break the handler (remove the state update,
   swap the action, delete the binding) and confirm a test fails; revert.

## 2. Layout and geometry invariants

Web, at each target viewport (at least phone, tablet and desktop widths, plus any
breakpoint the design defines) and after each state change (dialog or menu open,
list grows, error shown, content loaded):
- no horizontal overflow of the page (`scrollWidth` equals the viewport width);
- every visible control lies inside the page and is not covered: the element at its
  centre is the control itself or its child (overlays, sticky bars, cookie banners and
  wrongly stacked dialogs fail this);
- an open dialog or menu is on top and inside the viewport; long content scrolls
  inside it instead of pushing its buttons off screen;
- touch targets on phone widths are at least about 44 px.

Native: for EVERY window, panel, popover, sheet and alert (not only the main one; a
popover inside a window counts; a system-sized alert only needs the on-screen check),
after every
state change that can alter content size or the anchor (open, data loaded, list
grows, list shrinks, expand/collapse, filter, run starts and ends, status item width
changes, screen change), read the real window frame and check:

- on screen: inside the screen's visible frame (menu bar and Dock excluded);
- anchored: a popover or menu bar window stays under its status item / anchor (record
  the offset when it opens, re-apply it when the anchor moves, clamp to the screen);
- sized to content: no clipped content and no large empty slack; the window SHRINKS
  when content shrinks (many system windows grow but never shrink on their own);
- the size limit holds on a small screen (cap scroll areas to a fraction of the
  visible height) and the layout is not centred-and-clipped on a large one;
- position memory behaves as designed (restored, or deliberately not).

Put the geometry logic in pure functions (frame in, frame out) with unit tests, and
check the real frames in the running app. Sweep EVERY window and state, not only the
one that was reported.

## 3. Appearance and content extremes

- Every screen and window in light and dark appearance (when the app supports both).
  Route colours through theme tokens; search the views and styles for hard-coded
  colours and fix all. Look at the dark screenshots: the layout checks above do not
  judge contrast.
- Content extremes per screen: empty, one, typical, many (scrolling), longest text,
  error state. Each one is a QA state or fixture (section 4) and a screenshot in the
  review, at the smallest and largest target size.

## 4. QA states and driving the real app

- Make every state reachable with fixture data: native, a QA launch argument (for
  example `--qa-open <window|state>`, and a timed state switch for transitions); web,
  test fixtures or seeded test data plus a URL or a few steps per state. QA, demo and
  test runs never write real user data, never call privileged helpers or production
  services; one test pins that gate. Controls inside closed dialogs, menus and other
  states are only checked after opening that state.
- Drive and read the real app through Playwright (web) or Accessibility (native),
  never by coordinate clicks (a
  synthetic click aimed at a window that already closed lands on another app). Give
  controls stable accessibility identifiers. Wait (bounded) until the target window
  exists, then check that the element exists before pressing it; an element missing
  from a window that is there is a structural gap, not a timing issue: stop and
  report it.
- Time-dependent code uses relative intervals from an injected clock; a fixture date
  in the past must not make a timer fire at once (use a fixture year long gone in the
  regression test).

### Web recipe (Playwright)

`scripts/ui-check.cjs` runs the layout checks of section 2 at phone (375x667),
tablet (768x1024) and desktop (1440x900), in light and dark (`colorScheme`), and
lists every visible control; exit 1 on any problem. With `--click` it also presses
every visible button on a fresh load and reports controls that are not clickable
(covered) or change nothing visible (a dead button, or one whose feedback comes too
late). Use `--click` only against test data: it presses everything.

```sh
NODE_PATH="$(npm root -g)" node <skill-dir>/scripts/ui-check.cjs <url> [--click]
# self-check: the fixture must report overflow, covered buttons and the dead button
NODE_PATH="$(npm root -g)" node <skill-dir>/scripts/ui-check.cjs "file://<skill-dir>/scripts/ui-check.fixture.html" --click
```

It checks one URL in its initial state. Run it per route and per state the change
touches (open the dialog or menu first, in a project spec that reuses the same
checks), and keep the per-control tests of section 1 in the project's own e2e suite;
the script is the smoke check, not the coverage.

### macOS recipes

Needs Accessibility permission for the terminal app running the commands, and
Automation consent for controlling System Events (asked on the first run; without a
person to click Allow it fails with error -1743, so grant it once while the owner is
there).

```sh
# list every window of the app with its frame
osascript -e 'tell application "System Events" to tell process "MyApp" to get {name, position, size} of every window'
# open a menu bar extra (status item)
osascript -e 'tell application "System Events" to tell process "MyApp" to click menu bar item 1 of menu bar 2'
# `button "X" of window 1` only finds DIRECT children, and `every button of (entire
# contents ...)` fails with -1700; SwiftUI nests controls, so loop over the tree
# (scripts/press.applescript, shown below)
osascript <skill-dir>/scripts/press.applescript MyApp Retry
# screenshot exactly a window's frame (x,y,w,h from the frame query)
screencapture -x -R<x>,<y>,<w>,<h> /path/to/shot.png
# frame and visible frame of EVERY screen (multi-display setups)
osascript -l JavaScript -e 'ObjC.import("AppKit"); var a=$.NSScreen.screens, o=[]; for (var i=0;i<a.count;i++){var s=a.objectAtIndex(i), f=s.frame, v=s.visibleFrame; o.push([f.origin.x,f.origin.y,f.size.width,f.size.height,v.origin.x,v.origin.y,v.size.width,v.size.height].join(","))} o.join("\n")'
```

`scripts/press.applescript` presses a button found anywhere in window 1 by its name,
description or accessibility identifier, and fails when it is missing:

```applescript
on run argv
  set {procName, label} to argv
  tell application "System Events" to tell process procName
    repeat with e in (entire contents of window 1 as list)
      if class of e is button then
        set ident to ""
        try
          set ident to value of attribute "AXIdentifier" of e
        end try
        if (name of e is label) or (description of e is label) or (ident is label) then
          click e
          return "pressed " & label
        end if
      end if
    end repeat
  end tell
  error label & " button missing"
end run
```

Read a result the same way (loop, `class of e is static text`, `value of e`).

Accessibility positions use a top-left origin at the top of the PRIMARY screen
(the first entry of `NSScreen.screens`); `NSScreen` frames use a bottom-left origin.
Convert with the primary screen's height H0: `y_ax = H0 - (y_ns + height)`. A window
is on screen when its frame lies inside the visible frame of the screen it is on.
For dark mode, launch the app with `-AppleInterfaceStyle Dark` (or a QA flag) rather
than switching the owner's whole system appearance. `open --args` does not relaunch an
app that is already running: quit it first, wait for the window, then measure. Assert
effects by reading state back (a field's value, a label's text) before and after the
press, and show the screenshots you took. Projects with an Xcode project can use
XCUITest for the same driving; Swift packages without one use the commands above from
a script.

### Other platforms

The contract in sections 1 to 3 applies unchanged. The kit ships no verified recipes
for Windows (UI Automation, e.g. pywinauto or FlaUI) or Linux (AT-SPI); find and
prove the project's tool with one trivial script before relying on it.

## 5. Done means

- inventory complete (every search hit accounted for) and every row has logic and
  wiring coverage that passes, instant and final state;
- layout invariants checked in the real app for every affected screen, window and
  state at every target size (web: ui-check output or the project spec; native: real
  frames), with the output shown;
- light and dark screenshots of every affected screen, content extremes included;
- the jobs-review ship checkpoint fed with those real screenshots, when installed.

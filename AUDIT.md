# Conductor — Audit and Fix Plan

12 November 2026

Covers the strip on multiple displays, Dock-click glitches, and a wider pass over the input core,
keyboard, mouse, windows, shelf, convert, links, permissions and the build setup.

**How this was done.** By reading `SETUP.md`, `build.md` and the source. Nothing was built, run or
changed, so causes are inferred from the code, not reproduced. Items marked *(to confirm)* need a
check on a live build.

---

## Part 1 — Strip, multiple displays and the Dock

### 1.1 Why ⌃⌥⌘ doesn't move windows between displays

- **The binding is rewritten on every load.** `PreferencesStore.decode` (lines 84–90) changes any
  ⌃⌥⌘ display-move binding to ⌃⌥⇧. It is not version-gated, so a binding you set is undone at the
  next reload.
- **It is unbound by default.** The version 5 slim-down (`ConductorConfig.slimDownShortcuts`) removed
  Next / Previous Display from the defaults.
- **"Next" is not spatial.** `StripController.moveToAdjacentDisplay` and `ScreenHelper.nextScreen`
  follow `NSScreen.screens` order, so → can go to a display on the left.
- **A window can get stuck off the strip.** Moving to a display where the strip is off goes through
  `release(windowKey:)`, which marks the window as floating. Moving it back does not re-adopt it.
- **The non-strip move jumps.** `WindowModule.moveToScreen` sets the frame directly, with no glide.

### 1.2 Dock-click glitches

- **Two handlers fire for one activation.** The Accessibility focus notification
  (`watcher(_:windowFocused:)`, 80 ms delay) and `appActivated` (120 ms delay) each scroll and
  render. `appActivated` then calls `raise()`, which triggers a third focus event.
- **The fallback picks the wrong window.** If the app's focused window isn't on the strip (a new
  window not adopted yet, a dialog, a pinned or floating window), `appActivated` scrolls to another
  window of that app and raises it. Opening a new Finder window from the Dock jumps to an old one,
  then back.
- **Conductor reacts to its own raises.** After a swipe or focus shortcut activates another app,
  `appActivated` runs again and can scroll back if the app hasn't updated its focused window yet.
  It does not check `ignoreFocusRevealUntil`.
- **App-made moves count as user drags.** `touched` is set by any move or resize notification, then
  acted on in `userInteractionEnded` at the next mouse-up anywhere, including a Dock click. That can
  reorder or resize windows nobody dragged.
- **Possible full re-layout** *(to confirm)*. If the Dock moving between displays posts a
  screen-parameters change, `screensChanged` re-lays out every strip without animation, twice.

### 1.3 Other multi-display problems

- **Display ids are unstable for identical monitors.** `StripDisplays.id` appends `#index` based on
  screen order, and drops it when only one of the pair is connected, so strips swap and saved
  layouts miss.
- **Windows from other Spaces join the strip.** `WindowWatcher` has no Space check; the rescan after
  a Space change adopts that Space's windows and they stay. Focusing one causes a Space switch.
  `SETUP.md` says only current-Space windows are managed.
- **Gestures disagree on the display.** Sideways swipes and Option-scroll use the display under the
  pointer; swipe-up overview and keyboard actions use the last focused window, which can be stale
  when nothing is focused.
- **Parking can land badly** *(to confirm)*. With stacked or three-display layouts
  `StripLayout.parkingOrigin` falls back to below every display, where macOS may pull the window
  back into view.
- **Display changes aren't debounced.** Each notification runs a full layout plus a follow-up one
  second later.
- **A glide on one display hides drags on another.** `watcher(_:windowChanged:)` ignores everything
  while any animator runs.
- **The glide's display link uses the main screen**, not the strip's display (`DisplayTicker.start`).

### 1.4 Strip efficiency

- **Display lookups are repeated every frame.** `geometry`, `otherDisplayFrames` and `parkingOrigin`
  rebuild ids from CoreGraphics calls for every screen, 60 times a second per strip.
- **Move notifications flood back.** Every animated move returns a notification that exists only to
  detect drags.
- **A hung app stalls glides.** `AXManagedWindow.setPosition` discards its result, so each frame
  waits the full 0.5 s timeout.

---

## Part 2 — Wider audit

### 2.1 Fix first

- **Two and a half weeks of work is uncommitted.** The last commit is 25 October. Since then 41
  files changed and 21 are untracked, including all of Shelf, Convert, `Bindings.swift` and links.
- **Caps Lock remaps probably do nothing** *(to confirm)*. Caps Lock only sends a modifier-change
  event. `KeyRemapper` rewrites that event's key code, which doesn't produce an Escape press, and
  `ComplexModificationEngine.modifierFlag(for:)` has no entry for Caps Lock, so tap-hold skips it.
  The Shortcuts pane offers both as templates.
- **Held shortcuts repeat.** `WindowModule` and `StripModule` don't ignore key auto-repeat. Holding
  Pin, Overview, Float or Maximize toggles it about 30 times a second; holding a half cycles
  through its sizes.
- **`scripts/install.sh` kills Conductor with `pkill`.** That skips `applicationWillTerminate`, so
  parked strip windows are only recovered by `WindowRescue`, which cascades them onto the main
  display and loses their layout.
- **Scroll direction override only works with smooth scrolling on.** `ScrollTransformer.handle`
  returns early when smoothing is off, and treats a Magic Mouse as a trackpad, so the override is
  skipped there too.

### 2.2 Correctness

- **Links can change settings without asking.** Any web page can open
  `conductor://module/keyboard/off`, `pause` or `system/paste`. Only file links ask first
  (`LinkCommand.safety`). The full link, including `shelf/add?text=…` content, is logged as public.
- **Key sequences erase with Backspace.** The earlier keys already reached the app, so outside a
  text field (or with modifier keys in the sequence) the Backspace does something else.
- **Per-app remaps can leave a key down.** If the front app changes between key-down and key-up,
  the release isn't remapped the same way (`activeDownRemaps` is per remapper).
- **Side-button drag scrolling depends on the mouse's polling rate.** `ButtonMapper` sends a fixed
  scroll step for every drag event.
- **Button "hold" actions fire on release**, not when the hold time passes.
- **Window shortcuts swallow key-down but pass key-up**, unlike the strip and mouse modules.
- **The tap-hold timer uses wall-clock time** (`Date()`) to tell a stale timer from a current one;
  a monotonic clock or a generation counter is safer.

### 2.3 Efficiency

- **Every event takes about eight locks.** `EventBus.dispatch` takes four or five, then each module
  takes its own and copies its whole config. `KeyboardModule` does this before checking that the
  event is a key.
- **Key matching re-parses strings per keystroke.** `KeySpec.keyCode` and `cgFlags` look up names
  every time; remaps, tap-hold rules and sequences call them in a loop. Four modules each build the
  same key combo.
- **Drag monitors query the drag pasteboard on every drag event.** `ShelfController` and
  `ConvertController` each do this for any drag anywhere, including window moves and text selection.
- **The shelf's hover trigger wakes the main thread on every pointer movement.** A small tracking
  window over the notch would cost nothing.
- **Permission polling never stops.** Every 5 seconds `PermissionsManager.checkAll` republishes
  unchanged values, and if the system's check lags it creates a throwaway event tap each time.
- **Two Accessibility observers per app** when Quit on Close and the strip are both on.
- **Document conversions run on the main thread**, stalling strip glides for large files.
- **Smooth scrolling allocates an event source per frame** and uses a display-link call that is
  deprecated on recent macOS.

### 2.4 Structure and build

- **Shortcuts live in two shapes.** The file stores one `bindings` list, but it is converted back
  into per-module lists on load and regenerated on save. Five separate matchers then handle keys.
- **`StripController` is 1,600 lines** covering layout, focus, pinning, gestures, displays and
  persistence.
- **Untested areas:** `WindowModule`, `EventBus` ordering, `LinkRouter`, app activation, scroll
  threading, the shelf controller.
- **Stale docs and settings.** `project.yml` says Xcode 15 while `SETUP.md` requires 16; the
  `WindowRescue` comment describes the old parking spot; `SETUP.md` claims only current-Space
  windows are managed; several `build.md` addenda are marked "unverified" with no follow-up.

---

## Part 3 — Fix plan

### Step 1 — Commit the current tree

Commit everything as it stands before any fix, so each later step is a reviewable diff.

### Step 2 — Display-move shortcut

- Delete the ⌃⌥⌘ → ⌃⌥⇧ rewrite in `PreferencesStore.decode`.
- Add config version 7: bind ⌃⌥⌘ ← / → to Previous / Next Display when those keys are free.
- Make the direction spatial (reuse `SnapCycle.neighbourIndex`), on and off the strip.
- Re-adopt a window when it arrives on a display with a strip; don't mark display moves as floating.
- Glide the non-strip move through `WindowGlide`.

Assumption: ⌃⌥⌘ ← / → moves the focused window to the neighbouring display's strip. If it should
move focus between displays instead, this step changes.

### Step 3 — App activation (Dock, Cmd-Tab)

- Merge the two paths into one debounced handler.
- Ignore activations Conductor caused (record the pid and time of every internal `raise()`).
- Never fall back to another window when the app has a focused one; drop the extra `raise()`.

### Step 4 — Drag detection

- Remove the move and resize observers and `touched` / `suppressUntil`.
- At mouse-up, compare the focused strip window's real frame with where the strip put it.
- This also removes the notification flood during glides.

### Step 5 — One shortcut table

- Compile all key bindings into one table in `EventBus`: key → action, repeat policy, key-up
  handling. Build the key combo once per event.
- Replace per-module locks and config copies with one immutable snapshot swapped on change.
- Precompile key codes and flags for remaps, tap-hold rules and sequences.

### Step 6 — Input fixes

- Caps Lock: turn its modifier-change event into a key press, or map it at the HID level.
- Scroll direction: apply it with smoothing off and for continuous-scroll mice.
- `install.sh`: quit normally and wait; add a termination-signal handler that stops the strip.
- Fire button hold actions at the threshold; pace drag scrolling by time, not by event.

### Step 7 — Links

- Ask before links that change settings, pause, or send keys (or require a per-install token).
- Log the route only, not query values.

### Step 8 — Displays and background cost

- Cache display ids and frames in one snapshot, rebuilt only on a screen change.
- Switch to the system display UUID, with a migration for `strip-state.json` and
  `disabled_displays`.
- Debounce `screensChanged`; skip it when nothing changed; animate when only the visible area did.
- Filter by current Space; use the pointer's display for all gestures; pick the parking corner with
  least overlap; skip unresponsive windows mid-glide.
- Check the drag pasteboard once per drag and share it between Shelf and Convert.
- Replace the hover monitor with a tracking window; stop permission polling once the tap runs and
  publish only on change.

### Step 9 — Structure, tests, docs

- Split `StripController` (focus, pinning, display moves, gestures).
- Tests: activation, spatial display moves, round trips through a strip-off display, identical
  monitors, held shortcuts, `LinkRouter`, `WindowModule`.
- Bring `SETUP.md`, `build.md` and `project.yml` in line with the code.

Steps 2–4 address the reported problems. Steps 5–6 fix the remaining user-visible bugs. Steps 7–9
are hardening and speed.

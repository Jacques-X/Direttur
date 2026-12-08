# Direttur — README for LLMs and other agents

![Direttur](docs/banner.png)

Read this first. It is a map of the project and the rules for working in it, followed by the user guide, the design
notes and history, and the 12 Nov 2026 audit. This is the only documentation file: `SETUP.md`, `build.md` and
`AUDIT.md` were merged into it (the originals are in git history).

## XTools and the rename (16 Nov 2026)

Direttur (Maltese for “conductor”) was called **Conductor**. It is one of the XTools apps (Spazju, Direttur,
Folja, Librerija) and takes its look from the shared package XToolsKit, vendored in `Packages/XToolsKit` (accent, type, spacing, KeyCaps,
StatusPill, Callout, Hint, EmptyRow, RowMenu, hoverHighlight, SymbolTile). Edit those in the original `XTools/XToolsKit`, not here or in the copy.

- Bundle ID `com.conductor.Conductor` → `com.jacquesx.Direttur`; module, target and folder `Conductor` → `Direttur`.
- On first launch `DiretturApp.init` moves `~/.config/conductor` → `~/.config/direttur` and
  `~/Library/Application Support/Conductor` → `.../Direttur`, and copies the old UserDefaults across
  (`XToolsKit.LegacyMigration`).
- `direttur://` links are the new scheme; `conductor://` links still work.
- macOS ties Accessibility and Input Monitoring permission to the bundle ID, so the new app asks for both again,
  once. Remove the old Conductor entries from System Settings › Privacy & Security, and the old login item.
- Regenerate the project after pulling: `xcodegen generate`. The old `Conductor.xcodeproj` is no longer used.
- Icons, the menu bar icon and the DMG background come from the original XToolsKit
  (`XTools/XToolsKit/scripts/make_assets.py --install`), which is not vendored.
- `Packages/XToolsKit` is a copy (Package.swift, Sources, Tests, README) so Direttur builds from a plain clone.
  Edit the original `XTools/XToolsKit`, then run `./scripts/sync-xtoolskit.sh` here and commit the result;
  `Packages/XToolsKit/VENDORED.md` records which XToolsKit commit the copy came from.

## What it is

A native macOS menu-bar app (Swift, SwiftUI + AppKit, macOS 13+, `LSUIElement`, no Dock icon) that replaces
Karabiner-Elements, Rectangle and Mac Mouse Fix, and adds a scrolling window **strip**, a top-of-screen **shelf**
(files, clipboard, terminal), **Drag to Convert**, **Grab Text** (OCR) and `direttur://` links.
Userspace only: one `CGEventTap`, the Accessibility API, no drivers. Not sandboxed, not for the App Store.
Config is one JSON file, `~/.config/direttur/config.json` (watched; edits apply on save).

## Status and trust

**Direttur is built and in daily use (28 Nov 2026).** Everything up to and including the rename and the
16 Nov shelf work is committed. Design-note entries marked "(not yet built or run)" were written without a
compiler; they have been built since, but their behaviour was not checked one by one, so suspect them
first when something misbehaves. Whether `xcodebuild test` passes was not recorded: run it before relying
on a change. Known open problems are listed under *Audit › Status* at the end.

When you change code without being able to build, say so in the reply and add a dated, "(not yet built or run)"
entry under *Design notes and history* below. Do not claim something works that you have not run.

## Build, run, test

```bash
xcodegen generate                      # only when files are added/removed or project.yml changes
./scripts/install.sh                   # Release build -> /Applications, quits and relaunches the app
CONFIGURATION=Debug ./scripts/install.sh
xcodebuild test -project Direttur.xcodeproj -scheme Direttur -destination 'platform=macOS' -skipPackagePluginValidation
./scripts/make-dmg.sh                  # distribution packaging (see the user guide below)
```

- Xcode 16+ (SwiftTerm needs Swift 6 tools) with the Metal Toolchain; Xcode 26 for the Liquid Glass look.
- `project.yml` is the source of truth for the Xcode project (xcodegen). Keep `DEVELOPMENT_TEAM` set: ad-hoc
  signing makes macOS forget the Accessibility / Input Monitoring grants on every build.
- Swift language mode 5.9, `SWIFT_STRICT_CONCURRENCY = targeted`, deployment target macOS 13 (avoid newer-only
  APIs such as `MainActor.assumeIsolated` without an availability check).
- The app needs **Accessibility** and **Input Monitoring** (Screen Recording only for overview previews / Grab Text).
- Logs: unified log, subsystem `com.jacquesx.Direttur` (categories input, windows, strip, config, migration,
  links). Most messages are info level, so use `log show --info --last 5m --predicate 'subsystem == "com.jacquesx.Direttur"'`.

#### Continuous integration

`.github/workflows/build.yml` runs on every push and pull request (and by hand): it checks out Direttur
(XToolsKit comes with it, in `Packages/XToolsKit`), selects the newest Xcode 16 on `macos-15`, runs
`xcodegen generate` and `xcodebuild test` with code signing switched off, and uploads the `.xcresult` when
tests fail. No secrets are needed.

## Architecture

```
Direttur/
  App/        AppDelegate (wiring), LinkRouter (direttur:// links)
  Core/       EventBus, Bindings, ShortcutTable + ShortcutRouter (all plain key shortcuts), ConfigModel,
              PreferencesStore, KeyCodes, ActionRunner, SystemActions, PermissionsManager, LinkCommand, InputThread
  Modules/
    Keyboard/ KeyRemapper, ComplexModificationEngine (tap-hold, sequences), KeyboardModule, cleaning mode
    Mouse/    MouseModule, ButtonMapper (button gestures), ScrollTransformer (smooth scroll, direction)
    Windows/  WindowModule, WindowActions, WindowMover (AX), SnapCycle, QuitOnClose, snap zones
    Strip/    StripController.swift (core: stored properties, lifecycle, adopting, rendering, actions, focus,
              WindowWatcherDelegate) plus extensions in StripController+WindowActions (Rectangle-style shortcuts on
              strip windows), +Pinning, +Drags (user drags/resizes), +Overview, +Gestures (scroll modifier, swipe),
              +Displays (displays and Spaces), +Persistence; StripModule (modifier-scroll, mouse-up), StripLayout/StripModel (pure), WindowWatcher (AXObserver), StripAnimator,
              StripPersistence, StripDisplays, Swipe/ (private MultitouchSupport), Overview/ (zoomed-out strip view)
    Shelf/    ShelfController/View/Model/Store/Layout/Config, ShelfTerminal (SwiftTerm), ClipboardHistory
    Convert/  ConvertController/Ring/Formats, FileConverter, ImageEditor, MergeWindow, TextGrabber (OCR)
  Migration/  Karabiner / Rectangle / Mac Mouse Fix importers
  UI/         Settings (Shortcuts, Input options, Strip, Shelf, General), MenuBar, Onboarding, Components
DiretturTests/ one folder per module (Core, Keyboard, Mouse, Strip, Shelf, Windows, Convert)
scripts/        install.sh, make-dmg.sh, hid-listen.swift, event-listen.swift
```

### Event flow and threading (the rules that cause the most bugs)

- **One tap.** `EventBus` owns the only `CGEventTap` (`.cghidEventTap`, head insert, default tap). It runs on a
  dedicated `InputThread`, not the main thread. The mask is built from what the modules need
  (`EventBus.mask(for:)`; drags and scrolling are only requested when used).
- **Consumers** (`EventConsumer.handle`) run **on the input thread**, in order: keyboard, mouse,
  `ShortcutRouter`, windows (drag snapping only), strip (modifier-scroll and mouse-up only). Return `nil` to swallow the event. **Never touch AppKit or Accessibility there**: hand work to the main
  thread (`ActionRunner.run` does this for window/strip/pause/shelf/grab-text actions).
- Events Direttur injects carry `EventBus.syntheticMarkerField = 1` and are skipped.
- Pausing (manual, or auto for apps in `general.auto_pause_bundle_ids`) bypasses all modules; the pause shortcut
  (`ShortcutTable.pauseCombos`, checked by `EventBus` before any consumer, on the raw key) still works; while paused with no pause key the tap is disabled. Recording a shortcut sets
  `beginInputRecording()` so keys pass through.
- Accessibility calls are bounded by a 0.5 s messaging timeout (`AXUIElementSetMessagingTimeout`). Each AX
  call to the focused app is a round trip: do not stack them before starting an animation.
- The strip is driven by a `WindowSource` (`WindowWatcher`) and a `StripEnvironment`
  (`SystemStripEnvironment`) so `StripControllerTests` can use fakes.
- Trackpad swipes bypass the event tap (private MultitouchSupport, `SwipeReader`). Mouse-button swipes go
  `ButtonMapper` (input thread) -> main thread -> `StripController.mouseSwipe` -> `handleSwipe(_, fromMouse: true)`.

### Bindings and config (version 7)

- All shortcuts are one `InputBinding` list (`Core/Bindings.swift`): **trigger** (`key`, `sequence`, `gesture`)
  plus **action** (`remap`, `keystroke`, `tap_hold`, `window`, `strip`, `system`, `pause`, `toggle_shelf`,
  `grab_text`), with `enabled`, `apps`, `label`. In `config.json` they live in the top-level `bindings` array.
- The settings still keep **per-module fields** (`windows.shortcuts`, `strip.shortcuts`, `general.pause_shortcut`,
  `shelf.shortcut`, `mouse.gesture_mappings`, keyboard profile…) that the settings screens, importers and tests
  edit. `DiretturConfig.bindings` is a projection of those; assigning it calls `applyBindings`, which rebuilds the
  module fields. Bindings no module can run, or switched off, go to `disabledBindings`. If you add an action or
  trigger, update both directions in `Bindings.swift`.
- **One shortcut table.** At run time, key-combo triggers whose action does not rewrite the keyboard (`window`,
  `strip`, `system`, `keystroke`, `pause`, `toggle_shelf`, `grab_text`) do not read those fields. `ShortcutTable`
  (`Core/ShortcutTable.swift`) compiles the enabled bindings into `[ComboKey: Entry]` (action, `apps` filter,
  repeat policy), and `ShortcutRouter` (input thread, after the keyboard and mouse modules) looks each key-down up
  once, swallows it, its key-up and repeats (unless the entry repeats: step-wise window actions, strip focus/move),
  and calls `ActionRunner.run`. Pause combos are kept in `pauseCombos` for `EventBus`. A module's switch gates its
  entries (key-triggered `system`, `keystroke` and `grab_text` follow the mouse module's, as they always did). When two
  bindings share a combo, pause wins, then rank (system/keystroke/grab_text, window, strip, shelf), then list
  order; the loser is in `ShortcutTable.conflicts` and the log. `AppDelegate` recompiles on every config change and
  swaps the table into the router only when it differs. Remaps, tap-hold, key sequences and mouse-button
  gestures stay in `KeyboardModule` / `ComplexModificationEngine` / `ButtonMapper`. The `apps` filter is honoured
  by the table, but the per-module fields cannot store it for these actions, so today it is always empty for them.
- Mouse buttons use **CGEvent numbering**: 0 left, 1 right, 2 middle, 3 and 4 the side buttons (HID "Button 4/5").
  A button with any gesture swallows its plain click. One action per button+direction; extras are kept switched off.
- Example binding:
  ```json
  { "id": "strip-swipe-3", "enabled": true,
    "trigger": { "type": "gesture", "button": 3, "direction": "click", "drag_threshold_px": 24 },
    "action":  { "type": "strip", "action": "swipe" } }
  ```
- Config changes: add a `CodingKeys` entry and a `decodeIfPresent` default so old files still load; bump the
  version only when a migration is needed (`PreferencesStore.decode`, `ConfigMigrationTests`). Saves validate
  (`DiretturConfig.validate`) and keep `config.json.backup`.
- Other persisted state: `~/.config/direttur/strip-state.json` (layout per display setup),
  `strip-running` (crash rescue marker), `~/Library/Application Support/Direttur/Shelf/` (`shelf.json`, images).

### Feature notes worth knowing

- **Strip**: one horizontal strip of windows per display (off by default). Windows scrolled off are parked in a
  corner with 1 px showing. Pinning, floating, overview, per-display state, Dock/Cmd-Tab activation handling
  (`scheduleActivation`, `ownRaiseAt` to ignore its own raises).
- **Swipe the Strip**: `strip` action `swipe` on a mouse-button `click` gesture. 10 px lock to sideways (follow
  1:1, momentum on release) or vertical (up opens the overview, down closes it).
- **Shelf**: tray hanging from the notch; tabs Files, Clipboard, Terminal (SwiftTerm login shell that survives
  closing). Terminal bookmarks: `ShelfTerminal.changeDirectory(to:)` sends Control-U + `cd '<path>'`, refuses
  while a foreground program owns the tty (`proc_bsdinfo.e_tpgid != pbi_pgid`), and reads the shell's cwd with
  `proc_pidinfo`. Bookmarks are `shelf.terminal_bookmarks` (`name`, `path`).
- **Links**: `direttur://window|strip|system/<action>`, `pause`, `shelf/...`, `convert`, `merge`, `settings/...`,
  `module/<name>/on|off|toggle`. Links that change settings or send input ask first unless allowed in config.
- **Shortcut editor** (`UI/Settings/ShortcutsSettingsView.swift`): *Record a Key or Mouse Button* sets the trigger
  type from what is pressed; the key recorder alone hears keyboard keys only.

## Debugging input problems

The user's mouse (IWM 5000, Bluetooth) reports its side buttons as ordinary mouse buttons 3 and 4, plus a
constant tilt-wheel report. If a button "does nothing" check, in order:

1. Is Direttur running with input processing active (menu bar icon, no error/Retry)? Permissions granted and not stale?
2. Is the **Mouse** module on, and is there a gesture binding for that button in `config.json` (`bindings`)?
3. `swift scripts/event-listen.swift` shows what macOS delivers to apps (`otherMouseDown button number N`);
   `swift scripts/hid-listen.swift [name]` shows raw HID usages per device. Terminal needs Input Monitoring.
4. Logs with `--info` (above).

## Conventions for agents working here

- Prefer editing in place and keeping modules pure where they already are (`StripLayout`, `StripModel`,
  `SwipeTracker`, `OverviewLayout`, `ShelfLayout`, `SnapCycle` are unit-tested without UI).
- Add or update a test with every behaviour change (`DiretturTests/<Module>Tests`); say if you could not run it.
- Keep this file in line with the code: the *User guide* section describes current behaviour; *Design notes and
  history* is append-only (dated entries).
- No shell commands from links or bindings: Direttur deliberately cannot run commands from a button.
- Do not edit the generated `Direttur.xcodeproj` by hand; edit `project.yml` and regenerate.
- `build.log` is a local leftover ignored by git; `.build/` holds backups and DerivedData.
- Commit each finished change on its own; `git status` shows what is still in progress.

## Where to look

| Need | Section / file |
|---|---|
| How a feature behaves for the user | *User guide and behaviour reference* below |
| Why it is built this way, API notes, history | *Design notes and history* below |
| Known problems and the fix plan | *Audit › Status* (what is still open), then the 12 Nov findings |
| Config schema and bindings JSON | *User guide › Shortcuts*, `Core/Bindings.swift` (header comment), `Core/ConfigModel.swift` |
| Event pipeline | `Core/EventBus.swift`, `Core/ShortcutTable.swift`, `Core/ShortcutRouter.swift`, `Modules/Mouse/ButtonMapper.swift` |
| Strip | `Modules/Strip/StripController.swift` (+ `StripController+*.swift` extensions) and the pure files beside it |

---

# User guide and behaviour reference

### Prerequisites

- macOS 13.0 (Ventura) or later
- Xcode 16+ (the SwiftTerm package needs Swift 6 tools), with the **Metal Toolchain** component installed.
  Build with **Xcode 26** to get the Liquid Glass look on macOS 26 (see *Look* below); Xcode 16 builds
  keep the earlier look
  (Xcode → Settings → Components, or `xcodebuild -downloadComponent MetalToolchain`)
- Apple Developer account (free is fine for local builds; paid required for distribution)
- [xcodegen](https://github.com/yonaskolb/XcodeGen) — generates the `.xcodeproj` from `project.yml`

### First-time setup

```bash
# 1. Install xcodegen if you don't have it
brew install xcodegen

# 2. Clone / navigate to the project root
cd Direttur

# 3. Generate the Xcode project
xcodegen generate

# 4. Open in Xcode
open Direttur.xcodeproj
```

Everything the build needs is in the repository, XToolsKit included (`Packages/XToolsKit`), so this works
from a plain `git clone` on any Mac.

The first build downloads SwiftTerm. Xcode asks you to trust its build plugin once ("Trust & Enable").
From the command line, pass `-skipPackagePluginValidation` instead:

```bash
xcodebuild test -project Direttur.xcodeproj -scheme Direttur -destination 'platform=macOS' -skipPackagePluginValidation
```

### In Xcode

1. The signing team is set in `project.yml` (`DEVELOPMENT_TEAM`), so `xcodegen generate` keeps it.
   Change it there if you use a different Apple Developer account. Leave it set: an empty team means
   ad-hoc signing, and macOS then forgets the Accessibility and Input Monitoring grants on every build.
2. Change the **Bundle Identifier** if desired (default: `com.jacquesx.Direttur`)
3. Build & Run (⌘R). Run the tests with ⌘U.

### Install in Applications

Xcode keeps development builds in Derived Data. To build, sign, install, and launch
the local app from `/Applications`, run:

```bash
./scripts/install.sh
```

It builds the optimised Release configuration, since Direttur sits in the path of every
keystroke and scroll. Use `CONFIGURATION=Debug ./scripts/install.sh` for a debug build.

On first launch, Direttur will show the onboarding screen asking for two permissions:
- **Accessibility** — to move and resize windows
- **Input Monitoring** — to intercept keyboard and mouse events

Both must be granted in **System Settings → Privacy & Security**.
If a changed Input Monitoring grant is not reflected immediately, use
**Relaunch Direttur** on the setup screen or under **Settings → General**.

### Config file

After first launch, the config is written to:
```
~/.config/direttur/config.json
```

You can edit this file directly in any text editor (**Settings → General → Open** jumps to it).
Direttur watches it and applies your edits as soon as you save. **Validate and Reload** does the
same by hand.

Direttur validates settings before applying them. Invalid files are left untouched
and settings errors appear in the app. The previous valid configuration is kept in
`config.json.backup`. **Restore Backup** preserves the current file under a unique
`config-before-restore-….json` name before restoring it. **Export…** saves a separate
copy of the settings.

The menu reports whether input processing is active or unavailable. If startup
fails, use **Retry** in the menu or **Retry Input Processing** under General.
Keyboard cleaning is available only while input processing is running and shows
the remaining lock duration. Launch-at-login changes take effect immediately;
registration errors and required approval appear under General.

Rule editors validate keys and show overlaps with mouse and window shortcuts. Mouse input
reassignment asks before replacing an existing mapping. Recording a shortcut
temporarily bypasses Direttur's remaps.

### Shortcuts

**Any trigger, any action.** Each shortcut is *When* (a key or shortcut, a key sequence, or a mouse
button click, hold or drag) and *Do* (remap the key, tap or hold, press another key, a window or strip
action, a system action, pause, the shelf, or Grab Text). So a side button dragged left can snap a window
to the left half, and a key sequence can open the strip overview. Remapping and tap-or-hold need a key.

Keyboard, mouse and windows share one **Input** pane. Its **Shortcuts** page lists every key remap,
tap-or-hold rule, key sequence, per-app remap, window and strip shortcut, system action, the pause and
shelf shortcuts and every mouse button gesture in one list. Search it, filter it by module, switch a row
off without losing it, or double-click to edit. **Add** makes a new one: press **Record a Key or Mouse Button** and press the key or mouse button
(it picks the right trigger type itself), or pick a type and record by hand (for a mouse gesture, **Detect Button**
listens for the next button you press). **Add Strip Swipe Gestures…** (under Restore) makes the
three-finger swipe on one mouse button: hold it and drag, and the strip follows your hand and settles with momentum; drag up for the overview, down to close it (the *Swipe the Strip* action; the button's own click is not passed on). A warning triangle
marks rows that share a key combo with another row that is switched on. Its **Options** page has the
Keyboard, Mouse and Windows switches, each followed by that module's settings: keyboard cleaning,
smooth scrolling and scroll direction, and window snapping, moves and **Quit on Close**, which quits an
app when you close its last window (apps still ask to save; Finder and any app you add stay running). The Strip, Shelf and General panes
link to the list instead of keeping shortcut rows of their own.

In `config.json` (version 7) all of these are one `bindings` list. The module sections keep only their
settings, so `windows.shortcuts`, `strip.shortcuts`, `general.pause_shortcut`, `shelf.shortcut`,
`mouse.button_mappings`, `mouse.gesture_mappings` and `keyboard.profiles` are no longer written.
Each binding has a trigger and an action:

```json
{
  "id": "caps-escape",
  "enabled": true,
  "apps": ["com.apple.Terminal"],
  "trigger": { "type": "key", "key": "caps_lock", "modifiers": [] },
  "action":  { "type": "remap", "key": "escape", "modifiers": [] }
}
```

- Triggers: `key` (`key`, `modifiers`), `sequence` (`keys`, `window_ms`) and `gesture` (`button` or
  `key` + `modifiers`, `direction` of `click`, `hold`, `left`, `right`, `up` or `down`,
  `drag_threshold_px`).
- Actions: `remap`, `keystroke` (`key`, `modifiers`), `tap_hold` (`tap`, `hold`, `threshold_ms`),
  `window`, `strip`, `system` (`action`), `pause`, `toggle_shelf` and `grab_text`.
- `apps` limits a `remap` to those bundle ids (`com.example.*` works); empty means everywhere.
- A binding with `"enabled": false` is kept but does nothing.
- A key that could start a `sequence` is held back until the next key (or `window_ms`) shows whether the sequence
  is typed: if it is, only the output happens; if not, the held keys are typed in order. Nothing is ever erased
  with Backspace, but the first key of a sequence appears with that short delay.
- Caps Lock rules work by mapping Caps Lock to F18 with `hidutil` while a rule needs it (removed on quit).
  If Direttur crashes, Caps Lock stays mapped until the next launch or a restart.

Older files are read as before and written in the new shape the next time Direttur saves. There are
no keyboard profiles any more: a file that has several keeps only the active one when it is saved.

### Pausing

**Pause Direttur** (the pause button in the menu header, or a shortcut you set; there is none by default) lets every key, click, scroll and trackpad swipe
through untouched until you resume. Tap-hold keys that are held down are released first, so nothing
gets stuck. The menu bar icon gets a slash while paused, and a brief message confirms a pause or resume.
While paused (and with no pause shortcut to listen for), Direttur stops intercepting input altogether. Change or clear the shortcut under
**Settings → General → Pause**, or as a `pause` action in **Shortcuts** (a `pause` binding in the config file; none means no shortcut).
The shortcut keeps working while paused.

**Pausing for an app.** Apps listed under **Settings → General → Pause While These Apps Are in Front**
(`general.auto_pause_bundle_ids`) pause Direttur whenever they are the active app, and it picks up again
when you switch away. DaVinci Resolve is on the list by default, because its timeline uses Option-scroll
and ⌘[ / ⌘]. Resuming by hand doesn't override an app on the list; pausing by hand outlasts it.

### Window shortcuts

Out of the box only the everyday ones are bound: **⌃⌥ ← → ↑ ↓** for halves, **⌃⌥ U / I / J / K** for
quarters, **⌃⌥↩** Maximize, **⌃⌥C** Center and **⌃⌥⌘ ← / →** Previous / Next Display. Every other
action (thirds, Almost Maximize, Larger / Smaller, Undo…) is still there to bind under
**Settings → Input → Shortcuts**, and **Restore Rectangle Defaults** binds the full Rectangle set.

- **Display moves.** ⌃⌥⌘ → moves the window to the display on the right (or below), ⌃⌥⌘ ← to the one on
  the left (or above), following the arrangement in System Settings; with no display there, nothing
  happens. The window glides, and joins that display's strip if it has one. Older config files get these
  keys only where they were free.

- **Cycling.** Pressing a half again steps it through ½ → ⅔ → ⅓. Moving the window in between starts
  again at ½. Optionally, a press after ⅓ moves the window on to the next display in that direction.
- **Glide.** Snaps, Maximize, Center, Undo and windows dropped on a snap zone glide into place over 150 ms
  (size and position together; in apps too slow to resize on every frame, resize first, then move), unless *Animate window moves* is off or Reduce Motion is on in System Settings.
  Pressing another shortcut while a window is still gliding carries on at its current speed instead of
  starting from rest. While dragging a window to a screen edge, a rounded preview glides from zone to zone.
- **Messages.** A brief on-screen message says when something didn't happen: no window to move, or an app
  that refused the size. Messages can be switched off under **General**.

### Window strip

The **Strip** tab (off by default) puts the windows of each display on one horizontal strip,
like a scrolling window manager. It works alongside the Windows tab.

**Layout.** By default every window gets its own full-width "screen" on the strip, with no gap
between neighbours, like swiping between full-screen apps. A window keeps whatever size it has
when it joins the strip and sits centered in its screen; resize it to anything (width and height) and
drag it anywhere inside its screen, and it stays there. Dragging it into a neighbour's screen reorders the
strip instead; Center (⌃⌥C) puts it back in the middle.
Turn off *Give every window its own full-width screen* for the tiled layout with gaps instead.
New windows join to the right of the focused one, gliding in from where their app opened them, and
their neighbours slide aside. When you close the window you are using, the others slide into the gap
and focus stays on the window that takes its place. Clicking an app in the Dock (or Cmd-Tab)
scrolls the strip to it.

The strip has no shortcuts out of the box. **Use Suggested Shortcuts** in the strip settings adds these
(all ⌃⌘, so they do not clash with the Rectangle-style ones):

| Action | Keys |
|---|---|
| Focus left / right | ⌃⌘ ← / → |
| Move window left / right | ⌃⌘⇧ ← / → |
| Cycle width (50% → 67% → 100%) | ⌃⌘ R |
| Center window | ⌃⌘ C |
| Float / tile window | ⌃⌘ T |
| Window overview | ⌃⌘ ↑ |
| Pin window | ⌃⌘ P |
| Show pinned window | ⌃⌘⇧ P |

**Rectangle-style shortcuts on a strip window.** Every window shortcut works on a strip window and gives
the same result as off the strip, while the window stays on the strip:

| Shortcut | On a strip window |
|---|---|
| Maximize (⌃⌥↩) | Fills the whole screen, like off the strip (menu bar and Dock stay); press again to go back |
| Almost Maximize | A screen of its own inside the strip's edge padding; press again to go back |
| Center (⌃⌥C) | 75 % of the screen, centered (Finder and Terminal: 940 × 430) |
| Center Half / Third / Two-Thirds / Three-Fourths | That width, full height, centered |
| Larger / Smaller | Grows or shrinks both ways |
| Wider / Narrower, Taller / Shorter, Maximize Height | Resizes in place |
| Move Left / Right | Swaps it with its neighbour on the strip (Up / Down do nothing) |
| Next / Previous Display | Joins that display's strip (leaves the strip if it's off there) |
| Undo | Reverts the last of these changes |

(Only Maximize, Center and Next / Previous Display have shortcuts by default; bind the others under
**Settings → Input → Shortcuts**.)

Halves, thirds, fourths and corners place a window at a fixed spot on the screen, which the strip can't
keep, so they take the window off the strip; Undo right after puts it back where it was. *Float / Tile
Window* also puts it back. A pinned window stays pinned when you tile it.

**Scrolling.** Hold **Option** and two-finger scroll, or turn on **Trackpad swipe** (three or four
fingers). macOS also reacts to those swipes, so switch the matching gesture off or to a different
finger count in System Settings → Trackpad → More Gestures; the Strip tab warns you about a clash.
Swipe uses a private Apple framework and turns itself off with a message if a macOS update breaks it.

**Pinning.** *Pin window* (⌃⌘P) takes the focused window off the strip without moving or resizing it.
Direttur raises it again whenever you move around the strip, so it tries to stay on top while you scroll.
macOS keeps the active app's windows above every other app's and lets no other app override that, so
once the strip lands on another app's window, the pinned window usually ends up behind it.
*Show pinned window* (⌃⌘⇧P, or **Show Pinned** in the menu) brings it properly to the front; press it
again to go back to the strip window you were on. With several pinned windows it brings up the newest. You can drag and resize a pinned window freely. Press the shortcut again or close it to unpin. Pins are not remembered after quitting Direttur.

#### Window overview

Swipe up with three fingers (or press ⌃⌘↑ with the suggested shortcuts, or drag up with a Swipe the Strip mouse
button) to zoom out and see the strip itself from further away: one row per display, with the windows in strip
order at their real relative sizes and positions, and live previews (refreshed about every 1.5 seconds). The
windows fly from where they are to their place in the row. A faint outline shows what is on screen now, and the
selected window has an accent border. With several displays that have a strip, **every display shows its own row
at once**; the keyboard goes to the display you were working on, and sideways swipes move along the row under the
pointer. A row that is too wide for the screen shrinks (down to a limit) and then pans to follow the selection.

- Move along the strip: ← / →, swipe sideways or scroll. Jump to a window: click it, press Return / Space, or press
  1–9 for the n-th window. The strip moves underneath while the chosen window flies to its real place.
- Reorder: drag a window along the row and drop it (⌘← / ⌘→ moves the selected window one place).
- Move a window to another display: drag its card off its row onto the other display. A copy follows the pointer,
  the target display lights up, and dropping puts the window on that display's strip at the dropped position.
  A display with no windows shows an empty note you can drop onto. Dropping back on the same display just reorders.
- Close a window: press ⌘W to close the selected window, or hover a card and click the small × at its top-left.
  The card shrinks away and the row closes the gap; the strip follows as the window disappears. The × presses
  the window's own close button through Accessibility, so apps that ask to save keep asking: if the window is
  still open after about half a second, its card comes back.
- Type to filter: typing letters narrows the row to windows whose title or app name contains what you typed
  (ignoring case and accents). A "Filter: …" label shows at the top centre; Backspace deletes. Other cards dim,
  ← / → and 1–9 skip them (1–9 count the matching cards), the selection jumps to the first match and Return
  picks it. Esc clears the filter first and closes the overview only when there is none. Digits are never
  filter text.
- Long rows: while you drag a card within 60 points of the left or right edge of a row that pans, the row
  scrolls on its own (faster the closer to the edge, up to about 900 points a second) and the drop position
  follows. Dragging out of the screen onto another display works as before.
- Leave the overview: swipe down, press Esc (with no filter typed), or click the background; the windows fly
  back to where they were.
- macOS also uses a three-finger swipe up for Mission Control and apps cannot cancel it. Turn it off in
  System Settings → Trackpad → More Gestures (or switch Direttur to four fingers).
- Previews need the Screen Recording permission (relaunch Direttur after allowing). Without it, app icons
  are shown and a message says so; the first time, System Settings opens at Screen Recording. The grant
  belongs to the bundle id, so a Conductor-era grant does not carry over to Direttur. Previews of windows scrolled off-screen may fall
  back to the icon on some macOS versions.

**Saved state.** The layout (order, widths, heights) is saved to `~/.config/direttur/strip-state.json`
and restored as your apps reopen. Windows that have not reopened yet keep their place in the saved
layout for two minutes, even if you rearrange the strip in the meantime. Windows scrolled out of view
are parked in a bottom corner of their display with a single pixel showing, choosing the corner that
doesn't reach onto another display; turning the strip off or quitting Direttur brings them back.

**Several displays.** Each display has its own strip, and a display that is plugged in gets an (empty)
strip straight away. A window peeking in from the edge is parked instead when more of it would land on the
neighbouring display than on its own. Swiping or Option-scrolling over a display with no strip windows
does nothing. The layout is remembered per display setup ("laptop only", "laptop + external"…), so
undocking and docking again puts every window back on its display, in order, at its width.
Displays are told apart by the system's display UUID, so two identical monitors keep separate strips.
If Direttur crashes or is force-quit while the strip is on, the next launch brings any stranded windows
back onto the main display.

Known limits: fixed-size windows (such as System Settings), dialogs, minimized and full-screen windows
stay free-floating; only windows on the current Space are managed.

### Shelf

The **Shelf** tab (off by default) adds a tray at the top of the screen for files, folders, links, text and
images that are on their way from one app to another.

**Motion.** The tray springs out of the notch when it opens, folds back into it when it closes, and
grows or shrinks from the middle the same way when you switch tabs or items come and go. What is inside
is revealed by the growing shape and crossfades between tabs.

**Opening it.** The tray hangs from a notch: the real one on a notched display, or a small tab at the top
centre of any other display (external displays included). Drag something toward the top centre of a
display and the tray opens under it; drop to add. You can also click the notch, rest the pointer on it,
or use a shortcut you set under the shelf settings (none by default). The tray opens on the
display your pointer is on, and you can switch the shelf off per display. Click anywhere else to close it.

**Tabs.** The tray has three tabs, shown as icons on the left of the notch: **Files**, **Clipboard** and
**Terminal** (hover an icon for its name).

**Terminal.** Your login shell, starting in your home folder. It keeps running while the shelf is closed,
so you come back to the same session; the **↻** button in the header starts a fresh one. While it
is showing, the tray stays open as you type; click anywhere outside to close it. Hover, click and the
shortcut reopen whichever tab you used last; dragging something to the notch always opens Files. **Bookmarks.** A bar above the terminal holds folders you have saved. Click one and the shell runs `cd` there
(whatever was typed at the prompt is cleared first; nothing happens while a program is running in the shell).
The bookmark button at the left of the bar saves the folder the terminal is in now. Right-click a folder to
remove it or show it in Finder; rename, add and remove them under **Shelf → Terminal Bookmarks**
(`shelf.terminal_bookmarks` in `config.json`: a list of `name` and `path`). Switch the
tab off under **Shelf → Terminal**. Drop files on the open terminal to type their quoted paths at the prompt;
drop a single folder to `cd` into it. The terminal uses [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)
(a Swift package in `project.yml`, so run `xcodegen generate` after pulling).

**Clipboard.** The **Clipboard** tab lists the last 50 things you copied anywhere (text, links, files,
images). Click one to copy it again, drag it into any app, or right-click to add it to the shelf. The history
is kept in memory only, and copies that password managers mark as concealed are skipped.

**Screenshots.** New screenshots are added to the shelf as soon as macOS saves them (found through Spotlight,
wherever they are saved). Both can be switched off under **Shelf → Clipboard and Screenshots**.

**Using it.** Drag an item out of the tray into any app. Double-click opens it (files and links) or copies
it (text). Right-click an item for Quick Look, Show in Finder, Copy, Share (AirDrop included) and Remove.
The header has the tabs on the left and, on the right, Clear (Files and Clipboard) or Restart (Terminal),
Settings and Close. The tray is always wide enough to keep everything clear of the notch.
To take several items at once, select them (click, ⌘-click, Shift-click or a box) and drag any one of the
selected items: every selected file, folder, image, link and text goes along, shown as a small stack under the
pointer. Dragging an item that is not selected carries just that item, and a selection of one is an ordinary
drag. With *Take an item off the shelf after I drag it out* on, every dragged item leaves the shelf when
something took them and they were dropped outside the tray.

**What is stored.** Files and folders are never copied: the shelf keeps a reference, follows the original
if you move or rename it, and greys the item out if it has gone. Links and text are kept on the shelf (text
is capped at 100 KB). An image with no original file, such as one dragged from a browser, is saved once as a
PNG in `~/Library/Application Support/Direttur/Shelf/Content`. The list lives in `shelf.json` next to it.
Items are kept for one day by default; choose *until Direttur quits* or *until I remove them* instead.

**Settings.** The triggers (hovering is on by default for new setups), the shortcut, the Terminal and
Clipboard tabs, screenshots, Drag to Convert, which displays the shelf appears on, how long items are kept,
whether an item leaves the shelf after you drag it out, and whether a small tab with the item count stays
at the top of the screen while the shelf has items.

Pausing Direttur switches the shelf's triggers off; what is already on the shelf stays. The shelf needs no
extra permissions, but macOS may ask for access the first time Direttur previews a file in Documents,
Desktop or Downloads.

### Drag to Convert

While dragging one or more files anywhere (Finder, the desktop, the shelf…), press **Shift**: a ring of
formats appears around the pointer. Drop the files on a format and the converted copies are saved next to
the originals (`Page 001.pdf` → `Page 001.jpg`; nothing is overwritten). Press **Shift** again to switch
to the actions ring.

| Dragging | Formats | Actions |
|---|---|---|
| Images | PNG, JPG, HEIC, WebP, AVIF (when this Mac can write them), TIFF, BMP, PDF, TXT (text read from the image) | Copy Text, Compress, Metadata, Crop, Add BG, Redact, Annotate, Edit |
| PDFs | JPG, PNG, TIFF (one per page, in a folder), TXT, DOCX, RTF, HTML | Same as images (editors use the first page) |
| Two or more PDFs and images | — | Merge, Copy Text |
| Documents (DOCX, DOC, RTF, ODT, HTML, TXT, Markdown) | PDF, DOCX, RTF, TXT, HTML, ODT | — |
| Video | MP4, MOV, M4A (audio only), GIF (first 15 s) | Compress, Metadata |
| Audio | M4A, WAV, AIFF | Compress |

*Merge* opens a small window listing the files in the order they were dragged; drag to reorder, then
Merge saves `Merged.pdf` next to the first file (images become pages). *Copy Text* copies the text of
images and PDFs instead of saving a file. Converted and merged files also go on the shelf, next to their
source if it is there (**Shelf › Drag to Convert**, `convert.add_results_to_shelf`).

**On the shelf.** Click an item to select it, ⌘-click to add or remove, Shift-click for a range, or drag a box from empty space
to select everything it touches (hold ⌘ or Shift to add to the selection). Right-click
for **Convert ▸** and **Actions ▸** (Merge into PDF when several are selected, Copy Text, Compress…), which
work on the selection. The results appear right after their source and are selected. Images that have
no original file are copied to Downloads first, and converted there.

*Compress* makes smaller copies (lossy images at most 3840 px, PDFs with recompressed images, medium-quality
video, 128 kbit/s audio). *Metadata* saves a copy without camera, location and other details. *Crop*, *Add
BG*, *Redact*, *Annotate* and *Edit* open a small editor (one file at a time) and save `… Cropped`, `… With
Background.png` and so on. Everything runs on this Mac with macOS's own frameworks. Pressing the key while
paused, or with an app on the auto-pause list in front, does nothing. Switch it off or use Control instead
under **Settings → Shelf → Drag to Convert** (`convert` in the config file).

### Look

On macOS 26, when built with Xcode 26, Direttur's own surfaces are Liquid Glass: the shelf (dark glass;
it stays black on a display with a hardware notch, so it still blends into the notch), toasts (a glass
capsule), the convert ring (a glass disc with translucent slices), the snap preview while dragging a
window (accent-tinted glass) and the settings sidebar (a floating glass panel). The menu bar popover and
standard controls pick up the system's glass by themselves. On earlier macOS, or with Xcode 16, they keep
the blurred materials and solid black shelf. Reduce Transparency and Increase Contrast in System Settings
apply to the glass automatically.

### Grab Text

**Grab Text** (in the menu bar popover, or bind it under Shortcuts) shows the system's crosshair, as
⇧⌘4 does: drag over anything on screen (Space picks a window, Esc cancels). The text in it is copied, or,
if there is a QR code or barcode, its contents (such as a link). A brief message says how many words were
copied. Right-click an image in the clipboard history for **Copy Text** too. Under **Shelf › Reading
Text**: keep line breaks or join lines into paragraphs, and the languages (codes such as `en-US`,
`it-IT`; empty means automatic). Reading the screen needs the **Screen Recording** permission; everything
happens on this Mac.

### Links

Other apps and scripts can run Direttur's actions with `direttur://` links: Terminal
(`open "direttur://window/left-half"`), Raycast, Alfred, a Stream Deck, the Shortcuts app's *Open URL*,
or a link in a note. **Copy Link** on a row in Shortcuts gives you the link for that action.

| Link | Does |
|---|---|
| `direttur://window/<action>` | Any window action: `left-half`, `maximize`, `center`, `next-display`… |
| `direttur://strip/<action>` | Any strip action: `overview`, `focus-left`, `move-right`, `pin`… |
| `direttur://system/<action>` | `mission-control`, `next-space`, `show-desktop`… |
| `direttur://pause`, `resume`, `toggle-pause` | Pause or resume Direttur |
| `direttur://shelf/toggle`, `open`, `close` | The shelf |
| `direttur://shelf/add?text=…` / `?url=…` / `?file=/path` | Put something on the shelf (repeat `file=`) |
| `direttur://grab-text` | Grab Text |
| `direttur://convert?to=png&file=/path` | Convert files (repeat `file=`) |
| `direttur://merge?file=/a.pdf&file=/b.png` | Merge into a PDF |
| `direttur://settings`, `settings/<pane>` | Open Settings (`general`, `input`, `shortcuts`, `keyboard`, `mouse`, `windows`, `strip`, `shelf`) |
| `direttur://module/<name>/on`, `off`, `toggle` | `input` (keyboard, mouse and windows together), `keyboard`, `windows`, `strip`, `shelf`, `mouse`, `convert` |

Links that add, convert or merge files ask first, naming the files, unless **General › Links › Let links
add, convert and merge files without asking** is on. No link can run commands. Switch links off
altogether under **General › Links**. Every link is logged (category `links`), by route only, never
with file paths or text.

Links that change settings (`module/…`, `pause`, `resume`, `toggle-pause`) also ask first, and links that send
input (copy, paste, middle-click, back, forward, tab switching) ask too, unless **Let links change settings
without asking** is on (`links_may_change_settings` in `config.json`).

### Shortcuts app

Direttur's actions are also **App Intents**: they appear in the Shortcuts app (under *Direttur*), in
Spotlight and in Siri suggestions, and can be chained with other actions. Running a shortcut is your own
request, so these never show the confirmations links do, and they work whether or not
**General › Links › Respond to direttur:// links** is on. Like links, they are logged (category `intents`) by
route only, never with file paths or text. None of them brings Direttur to the front.

| Action | Does | Returns |
|---|---|---|
| Run Window Action | Any window action (Left Half, Maximize, Move to Next Display…) on the front window | |
| Run Strip Action | Any strip action except *Swipe* (Window Overview, Focus Left, Pin…) | |
| Run System Action | Mission Control, Back, Next Space, Copy, Paste… (the keys-pressing ones act on the app in front) | |
| Pause Direttur | Pause, Resume or Toggle | |
| Switch Module On or Off | Input, Keyboard, Windows, Strip, Shelf, Mouse or Convert: On, Off or Toggle | |
| Grab Text from Screen | Shows the crosshair and hands back the text (or QR code contents). Nothing is copied unless you add *Copy to Clipboard* | Text |
| Add Files to Shelf, Add Text or Link to Shelf | Puts the input on the shelf | |
| Convert Files | Converts files to a format (PNG, PDF, MP4…) | The new files |
| Merge into PDF | Joins PDFs and images, in order | The merged PDF |

Spotlight and Siri know four phrases without any setup: *Grab text with Direttur*, *Pause or resume Direttur*,
*Show the window overview in Direttur* and *Snap window to the left half with Direttur*. An action fails with a
message when its module is switched off. The intents live in `Direttur/App/Intents/` and need no extra
entitlement or Info.plist key (the app is a menu-bar app, `LSUIElement`, which App Intents allow).

### Menu bar and settings window

Click the menu bar icon for the popover. At the top is Direttur's status with a pause button. Below
that are three tiles in a row: Input (Keyboard, Mouse and Windows together), Strip and Shelf. Click a tile to turn
it on or off, or click the small sliders icon on it to open its settings. Then come Pause and Clean Keyboard,
with Settings and Quit at the bottom. A banner appears at the top when
permissions are missing, input processing has stopped, or Direttur is paused (by you, or because an
app on the auto-pause list is in front). Right-click the icon for
a shorter menu.

Settings has a sidebar: **General** at the top, then the Input, Strip and Shelf modules. Press ⌘1 to ⌘4
to jump between panes. Each module pane has an on/off switch in its header; Input's switches Keyboard,
Mouse and Windows together, and each of the three has its own switch on the Input pane's Options page. Settings for a module dim while it is
off. The sidebar footer shows the same status as the menu and has its own pause button. Shortcuts are
drawn as key caps. Direttur's own
window floats above other windows while it is open.

When you add or move UI files, run `xcodegen generate` again so Xcode picks them up.

### Keeping it light

Every event Direttur intercepts passes through it before the app gets it, so the busy streams are only
requested when a setting uses them: window drags only for *Snap windows when dragged to screen edges*,
side-button drags only when a mouse button has an action, scrolling only for smooth scrolling, scroll
direction or the strip's Option-scroll. The shelf's hover check no longer wakes Direttur on pointer moves: it
listens passively (a listen-only event tap on the input thread) and only reacts when the pointer enters or
leaves the notch area or the open tray. If you don't use hover to open the shelf, you can still switch it
off in the Shelf settings, which removes the tap. Background timers (clipboard, permissions)
let macOS batch their wake-ups.

If you only use a trackpad, switching off **Input → Options → Smooth scrolling** keeps scroll events away from
Direttur. If you don't use the strip overview, switching off its swipe-up gesture stops Direttur
reading the trackpad while the strip is on.

### Logs

Direttur logs to the unified log. In Console.app, filter by subsystem `com.jacquesx.Direttur`
(categories: input, windows, strip, config, migration, links), or run
`log stream --predicate 'subsystem == "com.jacquesx.Direttur"'`.

### Importing from existing tools

On first run (after granting permissions), Direttur automatically detects and offers to import from:
- `~/.config/karabiner/karabiner.json`
- `~/Library/Application Support/Rectangle/RectangleConfig.json`
- `~/Library/Application Support/MacMouseFix/config.plist` (button actions become click actions on
  the Mouse tab, replacing what was set for the same button)

### Distribution build

```bash
# 1. Archive in Xcode → Product → Archive

# 2. Export with Developer ID signing (Xcode Organizer)
#    Export to .build/Export/ so make-dmg.sh finds it automatically,
#    or point APP_PATH at wherever you exported Direttur.app.

# 3. Package the exported app into Direttur.dmg
./scripts/make-dmg.sh

# 4. Notarize + staple in one go (requires stored notarytool credentials —
#    see the script's header comment for the one-time `store-credentials` setup)
NOTARIZE=1 APPLE_ID="your@email.com" TEAM_ID="YOUR_TEAM_ID" ./scripts/make-dmg.sh
```

`make-dmg.sh` also accepts `EXPORT_DIR`, `APP_PATH`, and `DMG_PATH` overrides, and
uses [create-dmg](https://github.com/create-dmg/create-dmg) for a drag-to-Applications
layout when it's installed (`brew install create-dmg`), falling back to plain
`hdiutil` otherwise.

---

# Design notes and history

Condensed from the original build plan (`build.md`, about 2,000 lines of plan, code samples and dated addenda; the
full text is in git history). Addenda marked "not yet built or run" describe changes nobody has compiled.

### Goals and non-goals

#### Goals
- Replace Karabiner-Elements, Rectangle, and Mac Mouse Fix with a single app
- Zero background daemons or kernel extensions (userspace only, at least initially)
- Unified config in one JSON file
- Menu bar app — no Dock icon, minimal UI footprint
- Import existing configs from all three tools on first launch
- macOS 13 (Ventura) minimum

#### Non-Goals
- App Store distribution (App Sandbox would block required APIs)
- Cross-platform support (this is inherently macOS-specific)
- Full Karabiner DriverKit parity on day one (CGEventTap covers ~90% of use cases)
- Replacing Karabiner's 2000+ community rules verbatim (support a compatible subset)

---

### Technology decisions

| Concern | Choice | Reason |
|---|---|---|
| Language | Swift 5.9+ | Native macOS APIs, async/await, SwiftUI |
| UI | SwiftUI | Good enough for settings window + menu bar popover |
| Event interception | CGEventTap | Userspace, no DriverKit approval needed |
| Window management | AXUIElement (Accessibility API) | Only way to move/resize other apps' windows |
| Config storage | JSON at `~/.config/direttur/config.json` | Human-readable, version-controlled easily |
| Launch at login | ServiceManagement (SMAppService) | Modern macOS 13+ API, no helper bundle needed |
| Build system | Xcode (no SPM app target) | Entitlements, code signing, notarization are simpler |
| Distribution | Developer ID + notarization | Direct download, no App Store constraints |

#### Why not DriverKit?
DriverKit creates a virtual HID device, which is how Karabiner achieves its deepest remapping (synthetic key injection that bypasses the event tap layer). It requires a special entitlement from Apple (`com.apple.developer.driverkit`), a separate system extension bundle, and a significantly more complex build/deploy pipeline. CGEventTap with `kCGHIDEventTap` placement handles all common use cases. DriverKit can be added as a later phase if needed.

#### Why not Tauri / Electron?
All three tools' core functionality (`CGEventTap`, `AXUIElement`, DriverKit) is native-only. A Tauri app would need a native Swift/Rust helper for 100% of actual functionality and a web layer just for the settings UI — net more complexity, not less.

---

### Entitlements and permissions

#### Direttur.entitlements
```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" ...>
<plist version="1.0">
<dict>
    <!-- No sandbox -->
    <key>com.apple.security.app-sandbox</key>
    <false/>

    <!-- Hardened Runtime — allow apple events for Accessibility -->
    <key>com.apple.security.automation.apple-events</key>
    <true/>
</dict>
</plist>
```

#### Runtime permissions required from user

| Permission | Used for | How to check | How to request |
|---|---|---|---|
| Accessibility | AXUIElement (window moving), CGEventTap | `AXIsProcessTrusted()` | Open `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` |
| Input Monitoring | CGEventTap (keyboard/mouse interception) | Attempt to create tap; check if enabled | Open `x-apple.systempreferences:com.apple.preference.security?Privacy_InputMonitoring` |

#### PermissionsManager flow
On first launch, and every launch until granted:
1. Show a setup screen listing required permissions
2. For each ungranted permission, show a button that opens System Settings to the right pane
3. After user returns to app, re-check and update UI
4. Poll `AXIsProcessTrusted()` on a 1-second timer when waiting
5. Once all permissions granted, dismiss setup and start event tap

---

### macOS API cheatsheet

#### CGEventTap

```swift
// Create tap
CGEvent.tapCreate(tap:place:options:eventsOfInterest:callback:userInfo:) -> CFMachPort?

// Enable/disable
CGEvent.tapEnable(tap: CFMachPort, enable: Bool)

// Tap placements
CGEventTapLocation.cghidEventTap        // earliest, before OS processes
CGEventTapLocation.cgSessionEventTap    // per-session, after OS annotations

// Get/set key code
event.getIntegerValueField(.keyboardEventKeycode)
event.setIntegerValueField(.keyboardEventKeycode, value: Int64)

// Get/set modifier flags
event.flags: CGEventFlags

// Get scroll delta
event.getDoubleValueField(.scrollWheelEventDeltaAxis1)   // vertical
event.getDoubleValueField(.scrollWheelEventDeltaAxis2)   // horizontal

// Is continuous (trackpad)?
event.getIntegerValueField(.scrollWheelEventIsContinuous)

// Create synthetic scroll event
CGEvent(scrollWheelEvent2Source:units:wheelCount:wheel1:wheel2:wheel3:)

// Post event
event.post(tap: .cghidEventTap)
event.tapPostEvent(proxy)  // post via existing tap proxy
```

#### AXUIElement (Window Management)

```swift
// Get frontmost app element
AXUIElementCreateApplication(pid: pid_t) -> AXUIElement

// Copy attribute
AXUIElementCopyAttributeValue(_ element: AXUIElement, _ attribute: CFString, _ value: inout CFTypeRef?) -> AXError

// Set attribute
AXUIElementSetAttributeValue(_ element: AXUIElement, _ attribute: CFString, _ value: CFTypeRef) -> AXError

// Key attributes
kAXFocusedWindowAttribute   // get focused window from app element
kAXPositionAttribute        // CGPoint (as AXValue)
kAXSizeAttribute            // CGSize (as AXValue)
kAXFrameAttribute           // CGRect (as AXValue) — read-only on some apps
kAXWindowIdentifierAttribute // unique window ID

// AXValue boxing/unboxing
AXValueCreate(.cgPoint, &point) -> AXValue
AXValueGetValue(axValue, .cgPoint, &point)

// Check permission
AXIsProcessTrusted() -> Bool
AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true]) -> Bool
```

#### NSScreen (Multi-display)

```swift
NSScreen.main             // screen with menu bar
NSScreen.screens          // all screens, main first
screen.frame              // full screen bounds (Quartz coordinates, bottom-left origin)
screen.visibleFrame       // minus menu bar and Dock
screen.localizedName      // e.g. "Built-in Retina Display"
```

#### ServiceManagement (Login Item)

```swift
import ServiceManagement
SMAppService.mainApp.register()    // throws
SMAppService.mainApp.unregister()  // throws
SMAppService.mainApp.status        // .enabled, .requiresApproval, .notFound, .notRegistered
```

---

### Addendum: Strip module (`Direttur/Modules/Strip/`)

Added after the original plan. `StripController` owns one ordered strip per display and moves real
windows (via Accessibility) to match; `StripModule` is the event-bus consumer for its hotkeys, modifier-scroll
and mouse-up. Pure, unit-tested pieces: `StripLayout` (geometry), `StripModel` (ordering/focus),
`SwipeTracker`, `OverviewLayout`. Other parts: `WindowWatcher` (AXObserver per app), `StripAnimator`,
`StripPersistence` (saved layout and restore matching), `Swipe/` (private MultitouchSupport access and
system-gesture conflict checks), `Overview/` (zoomed-out strip overview panel and ScreenCaptureKit previews).
Config lives under `strip` in `config.json` (config version 3); see the user guide for behaviour.

---

### Addendum: threading and testability (October 2026)

**Input thread.** The event tap no longer runs on the main run loop. `InputThread` owns a dedicated,
user-interactive thread with its own run loop; `EventBus.start()` adds the tap's source there.
`EventConsumer.handle` therefore runs on the input thread and must not touch AppKit or Accessibility;
modules hand that work to the main thread, as before. Tap-hold timers and rule resets in
`ComplexModificationEngine` run on the same thread (through `InputScheduling`), so the tap-hold state
machine is single-threaded. `EventConsumer.inputSuspended()` is called when input is paused or stopped
so modules can release keys they hold down. `EventBus.setPaused` / the pause shortcut bypass all modules.

**Accessibility timeout.** `AXUIElementSetMessagingTimeout(systemWide, 0.5)` at launch bounds every AX
call, so a hung app cannot stall the main thread for the ~6 s default.

**Strip controller.** `StripController` gets windows from a `WindowSource` (`WindowWatcher` in the app)
and displays/focus from a `StripEnvironment` (`SystemStripEnvironment`), and keeps one `Tracked` record
per window. `StripControllerTests` drives it with fake windows and a fake display. `WindowRescue` keeps
`~/.config/direttur/strip-running` while the strip runs and gathers stranded windows at the next launch
if the file survived.

**Other.** Smooth scrolling decays by elapsed time (`ScrollCurve.advance`) and sends gesture phases.
`PreferencesStore.startWatchingFile()` reloads `config.json` on external edits. Logging uses `os.Logger`
(`Log`). The build uses `SWIFT_STRICT_CONCURRENCY = targeted`.

---

#### Manual checklist (shelf)

- [ ] Drag a Finder file toward the top centre of an external display: the tray opens under the pointer; drop adds it.
- [ ] Same on a second display; the tray opens on the display the pointer is on.
- [ ] Drag a window by its title bar toward the top: the tray does *not* open.
- [ ] Drag selected text, a link from Safari and an image from a browser: each lands as text, link and image.
- [ ] Drag an item from the tray into Finder, Mail and a text editor.
- [ ] Rename or move an original: the item still opens. Delete it: the item greys out.
- [ ] Quick Look, Show in Finder, Copy, Share and Remove from the context menu.
- [ ] Click the tab, or press the shelf shortcut if one is set; click elsewhere to close.
- [ ] Hover trigger opens after the delay and closes when the pointer leaves.
- [ ] Count tab appears with items and disappears when the shelf is empty.
- [ ] Works over a full-screen app and across Spaces; never takes focus from the app in front.
- [ ] Pause Direttur: triggers stop, items stay. Quit and relaunch: items persist per the retention setting.

---

### Addendum: multi-display, lighter defaults, polish, shelf tabs, Drag to Convert — 29 October 2026

#### Multi-display fixes (strip)
- Strip windows that would sit mostly on a neighbouring display are parked instead
  (`StripLayout.isMostlyOnOtherDisplays`), so they no longer jump to the other screen.
- Parking falls back to below every display when both bottom corners would cover another display.
- After a display change, macOS's own window moves are ignored (no "touched" windows) and the layout runs
  again a second later. A newly connected display gets an empty strip at once; gestures over an empty
  display do nothing.
- Layouts are saved per display setup (`StripSetups`, `strip-state.json` version 2 with `setup` and
  `setups`); docking again restores each window's display, order and width.

#### Config version 5: fewer default shortcuts
- Only halves, quarters, Maximize and Center stay bound. Strip, pause and shelf shortcuts, the Caps Lock /
  ⌘-tap → Escape remaps and the side mouse buttons are unbound (`DiretturConfig.slimDownShortcuts`).
- `StripShortcut.suggested` keeps the old ⌃⌘ set for "Use Suggested Shortcuts".

#### Windows
- `SnapCycle`: repeated halves step ½ → ⅔ → ⅓, optionally on to the next display.
- `WindowGlide`: snaps, Maximize, Center and Undo resize once and glide (150 ms; Reduce Motion respected).
- New `windows` keys: `cycle_halves`, `edge_moves_to_next_display`, `animate`, `animation_duration_ms`.

#### Feedback and pausing
- `Toast` (UI/Components): brief messages for pin, pause, strip-off displays and failed moves
  (`general.show_toasts`).
- Auto-pause: `general.auto_pause_bundle_ids` (DaVinci Resolve by default) pauses Direttur while that app
  is in front. Manual and automatic pause are tracked separately in `EventBus`; the menu bar icon gets a
  slash.

#### Performance
- `EventBus.InputNeeds` builds the tap mask from the settings (left drags, other-button drags, scrolling).
- While paused with no pause shortcut the tap is disabled; keyboard cleaning re-enables it.
- Shelf hover returns early away from the top edge; clipboard and permission timers have tolerance.

#### Shelf
- Tabs: Files, Clipboard (`ClipboardHistory`, in memory, concealed types skipped) and Terminal
  (`ShelfTerminal`, SwiftTerm `LocalProcessTerminalView`, login shell, restart button, file drops type
  quoted paths). New screenshots are added via `ScreenshotWatcher` (Spotlight `kMDItemIsScreenCapture`).
- The panel takes the keyboard only while the Terminal tab shows (`ShelfPanel.acceptsKeyboard`).
- Header: icon tabs left of the notch, buttons right; `ShelfLayout.minimumWidth(tab:)` keeps both clear.
- New `shelf` keys: `terminal_enabled`, `clipboard_history`, `clipboard_history_limit`,
  `screenshots_to_shelf`; hover trigger on by default.

#### Drag to Convert (`Direttur/Modules/Convert/`)
- `ConvertController`: global monitors notice Shift (or Control) during a file drag and show
  `ConvertRingPanel` at the pointer; Shift again switches to the actions ring. Drops are received by
  `ConvertDropView`; `RingGeometry` does hit-testing.
- `ConvertFormats`: families, targets (WebP/AVIF only when ImageIO can write them), actions, output names.
- `FileConverter`: ImageIO, PDFKit, the text system (main thread), AVFoundation, Vision OCR and
  `afconvert`; Compress and Strip Metadata.
- `ImageEditor` + `EditorRendering`: Crop, Add Background, Redact, Annotate and Edit, saving next to
  the original.
- Config: `convert.enabled`, `convert.modifier`.
- Tests: `ConvertTests`, `SnapCycleTests`, `StripSetupsTests`, `ShelfTerminalTests`.

---

### Addendum: unified bindings (config version 6) — 3 November 2026

Keyboard remaps and rules, window and strip shortcuts, the pause and shelf shortcuts and mouse buttons
and gestures were five different shapes for the same idea. They are now one `InputBinding`
(`Core/Bindings.swift`): a trigger (`key`, `sequence`, `gesture`) and an action (`remap`, `keystroke`,
`tap_hold`, `window`, `strip`, `system`, `pause`, `toggle_shelf`), with `enabled`, `apps` and `label`.

**File.** `config.json` version 6 has a top-level `bindings` list. `windows.shortcuts`,
`strip.shortcuts`, `general.pause_shortcut`, `shelf.shortcut`, `mouse.button_mappings`,
`mouse.gesture_mappings` and `keyboard.profiles` are no longer written (each section's `encode(to:)`
leaves them out). The JSON shape is hand-written in `Bindings.swift`; the user guide documents it. Older files
decode through the old fields, then `PreferencesStore.decode` only bumps the version. Keyboard profiles are
gone: the active profile is kept.

**Runtime.** The modules are unchanged. The old per-module fields stay in memory as a projection of the
bindings, so `KeyboardModule`, `ComplexModificationEngine`, `WindowModule`, `StripModule`, `ButtonMapper`
and the importers read and write what they always did. `DiretturConfig.bindings` reads that projection as
one list (`projectedBindings` plus `disabledBindings`); assigning to it calls `applyBindings`, which
rebuilds the module fields from the enabled bindings and keeps switched-off ones, and ones no module can
run, in `disabledBindings`. `DiretturConfig.encode` writes `bindings`; `init(from:)` applies it when the
key is present. Ids carry a prefix when projected (`remap:`, `app:`, `complex:`) and `applyBindings`
strips it, so ids do not grow on each pass.

**Mapping.** Tap-hold is one binding (`key` → `tap_hold`). A mouse gesture with several filled slots is
one binding per slot. A key that triggers a system action is stored as a keyboard-triggered click gesture.
A switched-off binding cannot be stored in the module fields (window and strip shortcuts have no
`enabled`), which is why `disabledBindings` exists.

**UI.** New Shortcuts pane (`UI/Settings/ShortcutsSettingsView.swift`: list, filters, search, switch per
row, `InputBindingEditor`). The Keyboard pane keeps only the module switch and Keyboard Cleaning. The
Windows, Strip, Shelf, General and Mouse panes still edit the module fields directly, which is the same
data. Settings tabs were ⌘1…⌘7 (now ⌘1–⌘4, see *One Input pane* below).

**Not done.** The engines still read the per-module projection. A later step could have a single router
match triggers against the binding list and call the owning module; the tap-hold engine and the mouse
gesture state machine are why that was left alone. `inputWarnings` still enumerates the sources by hand.

**Tests.** `BindingsTests` (conversion both ways, ids, switched-off bindings, JSON shape, hand-written
files) and new cases in `ConfigMigrationTests` (version 5 → 6, profiles, file contents). The two strip
shortcut migration tests now build a version 5 file by hand because the encoder no longer writes the old
field. Written without a build: run the tests before relying on any of it.

---

### Addendum: motion overhaul — 4 November 2026

**One motion language.** `UI/Components/Motion.swift` holds every SwiftUI animation (`open`, `resize`,
`close`, `quick`, `fadeIn`, `fadeOut`), Core Animation curves and a `layerSpring` helper. With Reduce
Motion on, all of them become short dissolves, and window and strip glides become jumps.

**Glides.** `StripAnimator` (used by `WindowGlide`, the strip and the overview ring) now follows
`SpringCurve`, a critically damped spring that never overshoots and is at rest when its duration runs out.
It is driven by the display link on macOS 14 and later, capped at 60 frames a second because every frame
is an Accessibility call, and by a timer before that. A glide started while another runs carries on at
the running one's speed when both pass a signed `distance`; the overview passes the swipe's release speed
as `initialVelocity`. `WindowGlide` now reuses each window's animator for this. Windows dropped on a snap
zone glide too, and the drag preview is rounded and glides between zones.

**Shelf.** The tab-switch jump had three causes: the old and new tab content sat in a `VStack` while they
crossfaded (so each pushed the other down), the terminal (an AppKit view) went straight to its final size
outside the black shape, and the window was resized with `display: true` in the middle of the spring.
Now the controller starts every animation explicitly; the black shape is the only thing that changes
size, and everything inside is laid out at its final size and clipped to it, so the growing shape reveals
it; tab contents overlap in a `ZStack`; the selected-tab pill slides (`matchedGeometryEffect`); the
window grows without redrawing and shrinks after `Motion.settleTime`; `ShelfModel.offsetX` keeps the
shape where it belongs when the window is wider than the tray. Closing is the reverse of opening: fold
back to the tab, then hide it unless it shows the count (`showsCount`). Items scale in and out, and the
drop area leans in while something is dragged over it.

**Toast, convert ring, overview.** The toast is SwiftUI now: it springs in, shrinks away, and a new
message replaces the old one in place. The convert ring blooms open from the pointer, slices sweep in when
switching between formats and actions, the hovered slice leans out, and it shrinks back on hide (it stops
taking drops at once). The overview's ring springs up on open and sinks back on close (on a plain `stage`
layer, since the ring view's own layer belongs to AppKit), and card moves use a stronger ease-out.

**Tests.** `SpringCurveTests` (curve shape, speed, limits, animator completion and speed carry-over). The
strip controller tests that check glides still hold: the first frame is about 15 % of the way.

**Unverified.** Written without a build and without seeing it run. Spring values are first guesses to
tune on screen. The shelf relies on clicks passing through the window's transparent area during the
moment it is larger than the tray, as it did before.

---

### Addendum: Liquid Glass — 4 November 2026

`DesignSystem.swift` adds `LiquidGlass.isAvailable`, `View.glassSurface(in:tint:fallback:)` (SwiftUI
`glassEffect(_:in:)`, or a `Material` background) and `View.glassGroup(spacing:)` (`GlassEffectContainer`).
Every use is behind `#if compiler(>=6.2)` (Xcode 26) and `if #available(macOS 26.0, *)`, so Xcode 16
still builds the project and older systems keep the previous look.

- Shelf: `ShelfModel.usesGlass`, set per display by the controller: glass unless the display has a
  hardware notch (`safeAreaInsets.top > 0`), where black is what blends in. The shelf stays in dark
  appearance. Only the content is masked to the animating shape now (not the surface), so the glass keeps
  its edge highlight and shadow.
- Toast: a glass capsule (`ToastSurface`); the HUD material and shadow before macOS 26.
- Convert ring: a glass disc; slices and the centre become translucent so the glass shows through.
- Snap preview: `NSGlassEffectView` with an accent tint and 16 pt corners.
- Settings: the sidebar is a floating glass panel inset 8 pt from the window edges, with the window
  buttons inside it; no divider.
- Not glass on purpose: anything inside a glass surface (tab pill, drop area, item tiles), following
  Apple's rule against glass on glass; the overview's full-screen backdrop; the popover, whose system
  `NSPopover` turns glass by itself.

Unverified: written without the macOS 26 SDK at hand and without seeing it. Check the shelf's glass over
light and dark desktops, and how the glass follows the tray's spring.

---

### Plan: actions everywhere, PDF merge, OCR, converting on the shelf, `direttur://` links — 4 November 2026

Status: implemented 4 November 2026 (phase 2, then 1, 3 and 4), without a build. Differences from the plan:
the keyboard-triggered mouse mappings now read back as plain key triggers (`.key`), and a key bound to
pressing another key, a system action or Grab Text runs through them; images on the shelf with no original
file are copied to Downloads before converting; selected items cannot yet be dragged out together;
clearing the selection by clicking empty space may not register over the scroll view.

#### Phase 1 — any trigger runs any action

Today a binding works only where a module can run it: mouse gestures run only system actions
(`MouseButtonAction`), key sequences only type a key, and anything else (a gesture that snaps a window, a
sequence that opens the strip overview) is kept switched off in `disabledBindings`.

**`ActionRunner`** (new, `Core/ActionRunner.swift`, main thread). One place that runs any `BindingAction`:

| Action | Runs through |
|---|---|
| `window(_)` | `WindowModule.run(_:)` (today's private `perform(action:)`, made internal) |
| `strip(_)` | `StripController.current?.perform(_:)` |
| `system(_)` | `SystemActions.run(_:)`: the key and scroll injection now inside `ButtonMapper.executeAction`, moved out so everything can use it |
| `keystroke(_)` | `SystemActions.type(_:)` (synthetic key down and up, marked so the tap skips them) |
| `pause` | `EventBus.shared.togglePaused()` |
| `toggleShelf` | `ShelfController.current?.toggle()` |
| `grabText` (new, phase 2) | `TextGrabber.grabFromScreen()` |

`remap` and `tapHold` stay keyboard-only: they rewrite or hold keys, so they only make sense with a key
trigger. The editor does not offer them for other triggers.

**Triggers.** Input-thread code decides that a trigger fired, then hands the action to the main thread
(`DispatchQueue.main.async`), which is what the modules already do.
- Gestures: `ButtonMapper` keeps its state machine (click, hold, drag directions, keyboard-triggered
  gestures) but asks a lookup `(GestureSource, GestureDirection) -> BindingAction?` built from the
  bindings, instead of reading `MouseButtonAction` slots. `MouseGestureMapping` stays as the in-memory
  shape for the Mouse pane's capture UI; a new `extraActions: [GestureDirection: BindingAction]` holds the
  slots that are not system actions.
- Sequences: `ComplexModificationEngine` already detects a completed sequence and types its output;
  `ComplexModification` gains an optional `action: BindingAction`, run through the runner instead.
- Plain key combos keep their current paths (window, strip, shelf, pause), and a key combo bound to a
  system action or a keystroke becomes possible through the same lookup as gestures.

**Model.** `applyBindings` stops switching these combinations off. `BindingAction` gains `grabText`.
Old app versions reject unknown action types, which is acceptable for a single-user config.

**Editor.** `InputBindingEditor` becomes two independent pickers, *When* (key, tap or hold, sequence,
mouse button gesture) and *Do* (any action that fits the trigger), instead of the fixed pairs in
`BindingKind`. Mouse gestures become editable here (button chosen from a list or by pressing it, reusing
`MouseButtonRecorder`). Every row gets **Copy Link** once phase 4 lands.

**Tests.** Gesture lookup from bindings; sequence with a window action; `applyBindings` keeps gesture →
window enabled; `SystemActions` key codes match today's `ButtonMapper` table; Mouse pane round trip.

**Risks.** This touches input-thread code (the gesture state machine, the sequence engine). Keep their
logic and change only what they do once a trigger fires.

#### Phase 2 — PDF merge and OCR

**Merge.**
- `FileAction.merge`, offered in the actions ring only when two or more files are dragged and every one
  is a PDF or an image (`FileAction.actions(for:)` gains that check; `FileFamily` still reports mixed sets
  as `.other`).
- It opens a small **Merge** window (`MergeWindow`, like `ImageEditorWindow`): the files in drag order,
  drag to reorder, page count, **Merge**. Two files skip nothing; the window is quick to confirm.
- `FileConverter.mergePDF(_ urls: [URL]) -> URL`: PDFKit; PDF pages are copied in, each image becomes a
  page (`PDFPage(image:)`). Saved as `Merged.pdf` next to the first file with the existing no-overwrite
  naming, then a toast "Saved Merged.pdf (12 pages)".

**OCR.**
- `TextGrabber` (new, `Modules/Convert/TextGrabber.swift`):
  - `grabFromScreen()`: runs `/usr/sbin/screencapture -i -x` into a temporary file, which shows the
    system's own crosshair selection (Space for a window, Esc to cancel). `CGWindowListCreateImage` is
    unavailable in the SDK, and ScreenCaptureKit's screenshot call needs macOS 14, so the system tool
    covers macOS 13 too.
  - `text(in image: CGImage)`: `VNRecognizeTextRequest` (accurate; languages from settings, or automatic
    detection) plus `VNDetectBarcodesRequest`. A QR code or barcode wins: its payload is copied (and a link
    is mentioned in the toast).
  - The result goes to the clipboard, and a toast says "Copied 42 words" or "Copied link from QR code";
    nothing found says so. The temporary file is deleted.
- `FileConverter.recognizeText` moves into `TextGrabber` and gains the language and line-break options;
  the existing TXT conversion uses it.
- **Copy Text** action: `FileAction.copyText` for images and PDFs (all pages), which copies instead of
  saving; also in the shelf and clipboard context menus for image items.
- Triggers: `BindingAction.grabText` (bindable, no default shortcut), a **Grab Text** button in the menu
  bar popover, and `direttur://grab-text` in phase 4.
- Settings (Shelf › Drag to Convert, renamed **Convert and Text**): `convert.ocr_languages` (empty means
  automatic), `convert.ocr_keep_line_breaks` (default on). Optional keys, no config version bump.
- Permission: Screen Recording, which the overview already asks for. Without it, `screencapture` returns
  only the desktop background; detect an image with no text and point to the setting.

**Tests.** Merge page counts and order (PDFs and images, generated in the test), output naming, merge
offered only for two or more mergeable files; OCR on a rendered image of known text; QR payload from a
generated code (`CIQRCodeGenerator`).

#### Phase 3 — converting inside the shelf

- **Selection.** `ShelfModel.selection: Set<UUID>`. Click selects, ⌘-click toggles, Shift-click selects
  a range, Esc or a click on empty space clears; selected items get a highlight ring. Double-click still
  opens. Selection is cleared when the tray closes or the tab changes.
- **Context menu** (on the selection, or the item under the pointer): **Convert ▸** with
  `ConvertTarget.targets(for:)`, **Actions ▸** with `FileAction.actions(for:)` (merge and Copy Text
  included), then the existing Open / Quick Look / Show in Finder / Copy / Share / Remove. Only file,
  folder and image items take part; text and links are skipped.
- **Running.** `ConvertController.run(_:on:)` becomes internal and returns the files it wrote.
  `perform` collects them for the caller.
- **Results on the shelf.** Converted files from the shelf are added right after their source
  (`ShelfStore.addFile(_:after:)`), selected, and they scale in. A setting
  `convert.add_results_to_shelf` (default on) also adds results of drag-and-convert from Finder.
- **Not in this phase:** dragging several selected items out at once. SwiftUI's `onDrag` carries one
  item; a multi-item drag needs an AppKit dragging session in a representable. Planned separately.

**Tests.** Selection rules (click, ⌘, Shift ranges, clearing); `addFile(_:after:)` order and dedupe;
menu contents for mixed selections.

#### Phase 4 — `direttur://` links

- **Registering.** `CFBundleURLTypes` in `project.yml` (`info.properties`): scheme `direttur`, name
  `com.jacquesx.Direttur`. `AppDelegate.application(_:open:)` passes each URL to `LinkRouter`.
- **Routes** (`LinkCommand`, a pure parser, unit-tested). Action names are the raw values with `_` as
  `-`:
  - `window/<action>`: `direttur://window/left-half`, `…/maximize`, `…/next-display`
  - `strip/<action>`: `direttur://strip/overview`, `…/focus-left`
  - `system/<action>`: `direttur://system/mission-control`
  - `pause`, `resume`, `toggle-pause`
  - `shelf/toggle`, `shelf/open`, `shelf/close`, `shelf/add?text=…` / `?url=…` / `?file=/path`
  - `grab-text`
  - `convert?file=/path&to=png`, `merge?file=/a.pdf&file=/b.pdf`
  - `settings` or `settings/<pane>` (`shortcuts`, `windows`…)
  - `module/<name>/on|off|toggle`
- **Running.** Every route maps to an `ActionRunner` call (phase 1) or a shelf, convert or settings call.
- **Safety.**
  - Harmless routes run straight away: window, strip, system, pause, shelf toggle, adding text or a URL,
    grab text, settings, modules.
  - Routes that read or write files (`shelf/add?file=`, `convert`, `merge`) ask first in a Direttur
    alert that names the files. Setting *Allow links to use files without asking*, off by default.
  - No route runs shell commands, now or later.
  - Setting *Respond to direttur:// links* (on by default). Every link is logged (`Log.links`).
  - Unknown or malformed links show a toast and do nothing.
- **UI.** **Copy Link** on each Shortcuts row and in the action picker; a **Links** section in the user guide
  listing every route.
- **Later.** App Intents for the Shortcuts app and Spotlight, which can take inputs and return results
  (such as the recognised text).

**Tests.** `LinkCommand` parsing for every route, bad paths and unknown actions, `_`/`-` names, repeated
`file` parameters, percent-encoded paths; safety tier per route.

#### New and changed files (all phases)

New: `Core/ActionRunner.swift`, `Core/SystemActions.swift`, `Modules/Convert/TextGrabber.swift`,
`Modules/Convert/MergeWindow.swift`, `Core/LinkRouter.swift`, tests `ActionRunnerTests`,
`MergeTests`, `TextGrabberTests`, `ShelfSelectionTests`, `LinkCommandTests`.
Changed: `Bindings.swift`, `ConfigModel.swift` (`ComplexModification.action`, new optional settings),
`ButtonMapper.swift`, `ComplexModificationEngine.swift`, `WindowModule.swift`, `ConvertFormats.swift`,
`FileConverter.swift`, `ConvertController.swift`, `ShelfModel.swift`, `ShelfView.swift`, `ShelfStore.swift`,
`ShortcutsSettingsView.swift`, `ShelfSettingsView.swift`, `MenuBarPopoverView.swift`, `AppDelegate.swift`,
`project.yml`, the user guide.

### Addendum: one Input pane, and a cleanup (Nov 2026)

**Settings.** Keyboard, Mouse and Windows are no longer separate panes. The sidebar is General, Input,
Strip, Shelf (⌘1–⌘4). Input (`InputSettingsView`, in `SettingsView.swift`) has two pages: Shortcuts
(the binding list, `ShortcutsSettingsView`) and Options, one form with a `ModuleSwitchSection` per
module followed by its settings (`KeyboardSettingsView`, `MouseSettingsView`, `WindowSettingsView`
are now section content, not pages). `DiretturModule` lists the five switchable modules for the menu
bar tiles and the switches; `SettingsView.Tab` is only the panes. `SettingsRouter.open(_:)`,
`open(pane:)` and `showShortcuts(_:)` route there, so old `direttur://settings/keyboard|mouse|windows|shortcuts`
links still work. Menu bar tile counts now read `bindings` instead of the old keyboard profile.

**Cleanup.** Removed the old per-pane shortcut recorders (`ShortcutRowView`, Windows/Strip shortcut rows,
the Mouse pane's gesture editor) and unused helpers (`glassGroup`, `stopPolling`, `hasUnclaimed`,
`decayedVelocity`, `Adjustments.isIdentity`, `MouseGestureMapping.triggerDisplayName`). Fixed the
compiler's concurrency and capture warnings. `StableHostingView` (in `DesignSystem.swift`) hosts the
shelf, toast and convert ring and defers constraint requests made mid-pass, which fixed the shelf crash.


---

### Addendum: terminal bookmarks — 12 November 2026 (not yet built or run)

- `ShelfConfig.terminalBookmarks` (`shelf.terminal_bookmarks`, `[TerminalBookmark]` with `id`, `name`,
  `path`); older files decode to an empty list, so no config version change.
- `ShelfTerminal.changeDirectory(to:)` sends Control-U + `cd '<path>'` and returns `.busy` when the shell
  has a foreground program (`proc_bsdinfo.e_tpgid` differs from the shell's own group; background helpers don't count) or `.missing` when the folder is gone.
  `currentDirectory` reads the shell's cwd with `proc_pidinfo(PROC_PIDVNODEPATHINFO)`, because the shell
  does not report it (no OSC 7 under `TERM_PROGRAM=Direttur`).
- `ShelfView.bookmarksBar` above the terminal; `ShelfLayout.terminalAreaHeight` grew by
  `terminalBarHeight` (30) so the terminal keeps its size.
- Controller: `openBookmark`, `bookmarkCurrentDirectory`, `addBookmark`, `removeBookmark`, all saving
  through `PreferencesStore.persist()`, which feeds `update(config:)` and `model.terminalBookmarks`.
- Settings: **Shelf → Terminal Bookmarks** (rename, remove, Add Folder…).
- Tests: `ShelfTerminalTests` (config round trip, default names).
- To confirm on a build: `view.process.shellPid` is accessible in the pinned SwiftTerm version.

### Addendum: mouse buttons in the shortcut editor — 14 November 2026 (not yet built or run)

- The editor's key recorder only hears keyboard keys, so a side button pressed there recorded nothing. The
  editor now has **Record a Key or Mouse Button** (`MouseButtonRecorder`, which already captured both) and sets
  the trigger type and value from what was pressed; the key trigger shows a hint about mouse buttons.
- Shortcuts › Restore: **Add Strip Swipe Gestures…** records a mouse button and adds one binding, `strip-swipe-<n>`:
  gesture click → `strip` action `swipe`. Strip actions already on that button are replaced.
- Diagnostics added under `scripts/`: `hid-listen.swift` (raw HID usages) and `event-listen.swift` (what macOS delivers).

#### Strip focus actions: faster response (14 November 2026, not yet built or run)
- `StripController.perform`: one accessibility lookup of the focused window instead of two, and the strip
  starts sliding before the target window is raised (raising waits on the app). Applies to focus left / right
  and jump to first / last, from shortcuts and mouse gestures alike.

#### Swipe the Strip (mouse button) — 14 November 2026 (not yet built or run)
- New `StripAction.swipe` (`strip` action `"swipe"`, for a mouse-button `click` gesture). `ButtonMapper` enters a
  swipe state on button down: after 10 px it locks to sideways (feeds `began` / `moved` / `ended` with the release
  speed) or vertical (`vertical(up:)`), sending moves to the main thread at most 90 times a second.
- `StripController.mouseSwipe` converts pixels to the trackpad's scale and calls `handleSwipe(_, fromMouse: true)`,
  so it shares the trackpad's follow, momentum, snapping and overview handling, and works when the Trackpad swipe
  setting is off.
- Fixed: `ButtonMapper` labelled a drag up the screen as Down (screen y grows downward).

#### Swipe the Strip: swipe binding stayed switched off — 15 November 2026 (not yet built or run)
- **Add Strip Swipe Gestures…** only removed *strip* bindings on the button. If the button already had a Click
  action (Mac Mouse Fix import, a preset, a system action), `applyBindings` kept that one (first wins) and saved
  the swipe switched off, while the toast said it was added. It now also removes whatever held the button's Click slot.
- The shortcut editor always saves a Swipe the Strip binding as a Click gesture; on any other direction it did nothing
  (`ButtonMapper` only starts a swipe from `.click`, and `StripController.perform(.swipe)` is a no-op).
- Still to check on a build: the swipe needs the **Mouse** module on (it runs in `MouseModule`), and whether
  `CGAssociateMouseAndMouseCursorPosition(0)` freezes the pointer for a background app.

### Addendum: multi-display overview — 14 November 2026 (not yet built or run)

- `OverviewController` now owns one `OverviewPanel` + `OverviewView` per display (`show(displays:keyDisplayID:thumbnails:)`
  with `OverviewController.Display`); it keeps the per-display item lists and the shared thumbnails.
- Cross-display drag: a view whose dragged card leaves its bounds hides the card and reports the global pointer
  (`onDragOutside`); the controller shows a ghost panel (`NSPanel`, level above the panels, ignores mouse) and lights
  the ring under the pointer (`setDropHighlight`). On release outside (`onDropOutside`) the controller finds the
  display, computes the ring slot (`insertionIndex`), calls `onMove`, then `reload`s both rings. A failed move
  calls `restoreCards`.
- `StripController`: `toggleOverview` builds every enabled display's items (displays with the strip off are left
  out; empty strips are included so they can be drop targets); `overviewReordered(displayID, keys)`;
  `overviewMoved(key, to:, at:)` moves the item between `Strip`s like `moveToAdjacentDisplay` but at a chosen index.
  `overviewDisplay` is gone.
- Not done: the other ring does not open a gap where the window will land; the keyboard only drives one ring.

### Addendum: overview previews say why they are missing — 28 November 2026 (not yet built or run)

- The overview showed app icons instead of windows with no explanation. `OverviewThumbnails` returned
  silently when Screen Recording was missing (`CGRequestScreenCaptureAccess` only prompts the first time,
  and the rename to `com.jacquesx.Direttur` dropped the old grant) and swallowed every capture error.
- Now: without the permission, a toast once per launch, and System Settings › Screen Recording opens the
  first time ever (`UserDefaults` key `overviewOpenedScreenRecordingSettings`). Window-list and capture
  errors, and windows ScreenCaptureKit could not find, are logged under `strip`.

### Addendum: overview becomes the zoomed-out strip — 28 November 2026 (not yet built or run)

- **What changed.** The circle is gone. Each display's overview is now its strip seen from further away: one
  horizontal row, windows in strip order at their real relative sizes and positions, all scaled by one factor.
  `OverviewLayout` is pure and rewritten: `scale` (one viewport about 40 % of the panel's height, at most 0.5; shrinks
  to fit the whole strip but not below 0.18, then the row pans), `rowOrigin`, `cardRect`, `viewportRect`, `pan(toReveal:)`,
  `clampPan`, `insertionIndex(x:cardMidXs:)`, `nearest(toX:cardMidXs:)`, `relaid` (repacks slots in a new order, keeping
  each window's place inside its slot, like `StripLayout`) and `revealOffset` (mirrors `StripLayout.offsetToReveal`).
  `moved` stayed.
- **Data.** `OverviewController.Item` carries `stripFrame`, `slotFrame` (unscrolled strip, relative to the display's
  visible area), `liveFrame` (where the window is now, global AX) and `revealedFrame` (where it lands once selected,
  using the same `offsetToReveal` call as `reveal(_:)`). `Display` carries `viewport`, `stripOffset`, `edgeInset`,
  `slotGap` and `centerFocused`. `StripController.toggleOverview` fills them from `windowFrames`; `aspect` is gone.
- **View.** `OverviewView` keeps `selectedIndex` and `pan` instead of a rotation. Cards are `CardLayer`s built at
  their row size (picture, separate accent border layer, 20 pt app badge once the picture arrives, caption hidden on
  cards under 90 pt). The viewport outline is a rounded layer behind them. Swipe and scroll move a virtual cursor along
  the row; the selection is the card nearest to it, and releasing settles with `StripAnimator`. Dragging reorders by
  the pointer's x against the other cards' middles. Keys: arrows, ⌘-arrows, Return/Enter/Space, Esc, 1-9.
- **Motion.** Cards start over their real windows (`liveFrame`) and spring to the row (position and `transform.scale`);
  on selection the chosen card springs to `revealedFrame` while the rest and the backdrop fade, then the panel
  closes; Esc or a background click flies every card back to its `liveFrame`. `OverviewController.close(animated:exit:)`
  takes `.fade`, `.dismiss` or `.select(key)`. After a reorder or a cross-display move the items' own live and
  revealed frames are out of date, so the view works them out from the new layout (`layoutChanged`). Reduce Motion: fades only.
- **Previews.** `StripController` refreshes thumbnails every 1.5 s (a main-run-loop `Timer`, stopped from
  `overview.onClose`); `OverviewThumbnails` caps captures at 1600 px and skips a refresh while the last one is running.
- **Files.** `Overview/OverviewController.swift`, `Overview/OverviewLayout.swift`, `Overview/OverviewThumbnails.swift`,
  `StripController.swift`, `StripSettingsView.swift` (hint), `OverviewLayoutTests.swift` (rewritten). No new files.
- **Check on a build.** The entrance (do cards start exactly over their windows, on every display, including windows
  scrolled off to the side?); that the chosen card lands on the real window as the strip scrolls; that the viewport
  outline matches the screen with and without "Center the focused window", screen-slot mode, maximized and own-screen
  windows; a strip with many windows (row shrinks, then pans); reordering and ⌘-arrows, then selecting; dragging to
  another display (sizes are scaled to the target display); previews refreshing; Reduce Motion.
- **Not done.** No auto-pan while dragging a card near the panel edge.

### Addendum: animation pass — 28 November 2026 (not yet built or run)

Written without Xcode: nothing here has been compiled or tested.

1. **Overview flights match the strip.** Select and dismiss flights are critically damped and last the strip's
   glide time (`OverviewController.Display.glideDuration`, set from `StripController.animationDuration`), with the
   same ω as `SpringCurve`; `Motion.layerSpring` gained a `duration` parameter. The entrance keeps its spring.
2. **Frame rate and display per animator.** `StripAnimator(maxFrameRate:)` and `screen`; `DisplayTicker` follows
   that screen. The overview's animator runs at up to 120 fps on its own display (layer-only drawing); window-moving
   animators stay at 60 (every frame is an Accessibility call) but follow their display (`StripController.render`,
   `WindowGlide.move`).
3. **Reduce Motion means fades only.** `Motion.transition(_:)` and `Motion.scale(_:)`; used in `ConvertRing`,
   `Toast` and `ShelfView` (item and tab transitions are now computed properties). The shelf's shape still springs
   out of the notch under Reduce Motion (its size and offset change together, so a crossfade was not straightforward).
4. **Toasts don't overlap.** A new message changes the label inside the same capsule (crossfade, capsule resizes).
5. **Window glides animate size** together with position; the first per-frame `setFrame` is timed, and above 8 ms
   the glide falls back to resize-once-then-move, remembering the app (by pid) for the session.
6. **Consistency.** The hovered convert slice uses `Brand.accent`; the pre-glass toast fallback is a capsule.
7. **Overview exit timing.** The panel fade starts when the cards land (the returned flight time), not at 0.34 s.

Files: `Motion.swift`, `StripAnimator.swift`, `StripController.swift`, `OverviewController.swift`,
`WindowGlide.swift`, `ConvertRing.swift`, `Toast.swift`, `ShelfView.swift`, this file.

Check on a build: a selected overview card lands on its window with no wobble, on 60 and 120 Hz displays; strip
glides and snaps on a second display; snapping a window to a different size (smooth in Finder or TextEdit, falls
back in a heavy app, never sticks out of the display); two toasts in quick succession; Reduce Motion in the
convert ring, toast and shelf; the toast fallback shape on macOS before 26.

### Addendum: CI and input fixes — 28 November 2026 (not yet built or run)

Nothing here could be built or tested where it was written; run the tests first.

- **CI.** `.github/workflows/build.yml` (see *Continuous integration* under Build, run, test). Signing is turned off
  with command-line build settings only; `project.yml` is unchanged. The entitlements file is empty, so no
  signed app is needed to host the tests.
- **Key sequences hold keys back** (`ComplexModificationEngine`). A key that could start or continue a
  configured sequence is swallowed and remembered. Completed: the output or action runs and the held keys are
  dropped, and their key-ups are swallowed too. Broken (the next key continues no sequence) or timed out
  (`window_ms`): the held keys are sent on in order as synthetic events with their original flags (down, plus up
  if the key was already released; a key still down is sent as a down and its real key-up passes). Backspace is
  never injected. A repeat of a held key counts as a break (the held keys go out, that one repeat is dropped).
  The timeout runs on the input thread through `InputScheduling`, with a generation number so a timeout from
  an earlier state does nothing. Injected events arrive after the event being handled, so a plain typing key
  that broke a sequence is swallowed and re-sent behind the replayed keys, to keep the order. Shortcuts
  (⌘, ⌃, ⌥) and tap-hold keys pass through as they are, and can then arrive before the replayed key. Replayed and
  re-sent keys skip the global simple remaps (injected events are not processed again). A shorter sequence that is
  complete wins over a longer one it begins. The cost is that a sequence's first key is delayed until the next
  key or the timeout.
- **Tap-hold clock.** Pending decisions store `ProcessInfo.systemUptime` (monotonic) instead of `Date`; the
  engine takes an injectable `now`. Each press gets a number (`TapHoldState.generation`) and the hold timer only acts for
  its own press, replacing the elapsed-time re-check, so a late timer from an earlier press cannot hold a new one.
  `CGEvent.timestamp` was not used, so there is one clock.
- **Per-app remaps.** The bug was real: each per-app `KeyRemapper` only knew its own held keys, and the module
  consulted only the remapper for the app in front at key-up, so a key remapped in app A and released in app B
  stayed down. Now a key-up or repeat first asks every remapper (`applyHeld`); a key-up or repeat whose down
  was not remapped is never remapped; and `inputSuspended()`, `update(remaps:)` and replacing the per-app
  remappers post the key-up of every remapped key still down (`releaseHeldKeys`) instead of forgetting it.
  The held-key table stays guarded by the remapper's lock, so main and the input thread can both use it.
- **Tests.** `SequenceAndClockEngineTests` (`TapHoldEngineTests.swift`) and `KeyRemapperFollowTests`
  (`KeyRemapperTests.swift`).

### Addendum: speed fixes — 28 November 2026 (not yet built or run)

- **Document conversions** (`FileConverter`). `convertDocument` and `writeDocument` are now `async` and no longer
  run under `MainActor.run`. Reading (RTF, DOC, DOCX, ODT, plain text, Markdown) and writing TXT, RTF, DOCX and
  ODT run on the caller's background task. Two steps still hop to the main thread, on purpose: reading HTML or
  web archives (`NSAttributedString(url:)` uses WebKit, `readsOnMainThread`) and writing PDF (`NSPrintOperation`
  with an `NSTextView`) or HTML (`writesOnMainThread`). A view-free TextKit PDF renderer was not written because
  page breaks could not be compared without running it; so long documents converted to PDF still lay out on the
  main thread. Test: `testRTFConvertsToTextAndDocxOffTheMainThread`.
- **Accessibility observers.** `AXAppObserverHub` (in `WindowWatcher.swift`) owns one `AXObserver` per app, adds the
  run loop source to the main loop, registers each (element, notification) once with a client count, delivers each
  event to every client that asked for it, and removes the observer when the last client leaves the app.
  `WindowWatcher` (app: window created, focused window changed, application activated; windows: destroyed,
  miniaturized, deminiaturized) and `QuitOnClose` (app: window created; windows: destroyed) both use it.
  Delivery of a window-level notification falls back to all listeners of that notification on the app if the
  element no longer compares equal (a destroyed element).
- **Shelf hover: not changed.** The plan was an invisible tracking panel per display. A window only gets
  mouse-entered events if it accepts mouse events, and then it also takes the clicks: on displays without a notch
  the tab zone is 200 pt of the menu bar, which would stop working, and clicks on the tab would no longer reach the
  global `leftMouseDown` monitor that opens the shelf. Closing the open tray when the pointer leaves also relies on
  the monitor seeing the pointer anywhere. Doing it properly means forwarding clicks from the panel (or an event
  tap), which changes click behaviour, so it was left for a decision. The monitor is only installed while the
  hover trigger is on.

### Addendum: overview close/filter, shelf multi-drag, App Intents — 28 November 2026 (not yet built or run)

Written without Xcode: nothing here has been compiled or run, so treat it as unverified until a build and the
checks below are done.

**Overview: close, filter, edge auto-pan.**
- *Close.* `OverviewController.onCloseWindow` / `isWindowOpen`. The × is one shared `CALayer` that follows the
  card under the pointer (`NSTrackingArea` on `OverviewView`, `.mouseMoved`, `.activeAlways`, `.inVisibleRect`).
  `StripController.overviewCloseWindow` presses the window's close button through `ManagedWindow.requestClose()`
  (`kAXCloseButtonAttribute`, then `kAXPressAction`; the protocol has a no-op default so the test fakes are
  unchanged). The card leaves the view at once (`removeCard`, the row repacks with `OverviewLayout.relaid`); no
  `onReorder` is sent. `watcher(_:windowGone:)` used to close the whole overview, so the key goes in
  `overviewClosingKeys` first and that one disappearance is let through. After 0.6 s a window still open gets its
  card back (`reload`). When the last card of the last display goes the overview fades out.
- *Filter.* Pure in `OverviewLayout` (`fold`, `matches`, `nextMatch`, `nthMatch`). Letters and a few punctuation
  marks go into the query; digits stay selection keys; space is filter text only once a query exists. Dimmed cards
  are still clickable and draggable; ←/→, 1–9 and Return use the matching ones. The selection jumps to the first
  match on every change of the query.
- *Edge auto-pan.* `OverviewLayout.autoPanVelocity` (60 pt zone, 900 pt/s) drives a `DisplayTicker` (made
  internal in `StripAnimator.swift` for this) while a card is dragged; each tick pans, re-evaluates the insertion
  index and lays out without animation. A pointer outside the panel is the ghost's case and stops the ticker.
- Not done: the scale is not recomputed after closing windows, so a row that now fits stays at the old size.

**Shelf: dragging several items.** `onDrag` stays for single items. `ShelfItemView` has a
`DragGesture(minimumDistance: 0)` that tells `ShelfController.multiDragPress` the pressed item; when it belongs to
a selection of two or more, a *local* event monitor (installed only while the button is down) lets events
through until the pointer has moved 3 pt, then starts `beginDraggingSession` on the panel's content view with one
`NSDraggingItem` per selected item and returns nil, so SwiftUI never starts its own drag. The session's source is
`ShelfMultiDragSource` (`ShelfMultiDrag.swift`); the overlay-`NSView` idea was dropped because a view that takes
mouse events would also take the clicks, double-clicks and context menu. If the gesture fires late (only after
the first drag event) the drag silently stays a single-item one. Removal after drag-out is decided when the
session ends (something accepted the drop, and it ended outside the tray). This supersedes the "not in this
phase" notes in the 4 November plan.

**App Intents** (`Direttur/App/Intents/`). `DiretturIntents.swift` (actions, pause, modules, Grab Text, shelf,
convert, merge), `IntentActionEnums.swift` (the `AppEnum` mirrors of `WindowAction`, `StripAction` without
`swipe`, `MouseButtonAction` without `none`, `ConvertTarget`; written out as literals because the metadata
extractor cannot read computed tables, and `IntentEnumTests` keeps them in step) and `DiretturShortcuts.swift`.
`TextGrabber.grabFromScreen(delivering:completion:)` reports a `GrabOutcome`; the old call is unchanged.
`LinkRouter.run` became internal so module, pause and shelf intents share its code. Shortcuts runs are always
allowed (no alerts, links setting ignored). Not done: one shelf intent for files and text together (split in two
to avoid an optional array parameter), and "Add to shelf" for several URLs.

**To try on a build.** Overview: hover a card, click ×, ⌘W, close a document with unsaved changes (card returns),
type "saf", Backspace, Esc twice, drag a card to the edge of a long row, drag across displays. Shelf: select three
items and drag them to Finder and to a text field; ⌘-click, Shift-click, double-click, box select and the context
menu; drag an unselected item while others are selected; the remove-after-drag setting. Shortcuts: open the
Shortcuts app, find Direttur, run Grab Text, Convert Files and Merge into PDF; try the Spotlight phrases.

### Addendum: StripController split, one shortcut table — 28 November 2026 (not yet built or run)

Two restructurings with no intended change in behaviour. Neither was built or run: no Xcode here.

**StripController split.** `StripController.swift` keeps the stored properties, init, status, lifecycle, helpers,
adopting, rendering, actions, focus and the `WindowWatcherDelegate` methods. Seven extensions took the rest:
`+WindowActions` (Rectangle-style shortcuts on strip windows), `+Pinning`, `+Drags`, `+Overview`, `+Gestures`
(scroll modifier and swipe, with `MouseSwipeEvent`), `+Displays` (displays and Spaces) and `+Persistence`. The code
was moved by line range, not retyped. Members used from another file lost `private` (stored properties, `Tracked`,
`Ejected`, and the methods called across files); members used in only one file stay private. `private(set)` on
`config` and `isRunning` stays, since only the main file writes them. There are no `@objc` methods or selectors.

**One shortcut table.** `Core/ShortcutTable.swift` compiles enabled bindings with a plain key trigger and a
non-keyboard-rewriting action into `[ComboKey: Entry]`; `Core/ShortcutRouter.swift` is the input-thread consumer,
placed after keyboard and mouse. `EventBus` takes the pause combos from the same table (`setPauseCombos`;
`setPauseShortcut` is kept as a one-combo wrapper). Removed: key matching in `WindowModule` and `StripModule`, the
whole of `ShelfModule` (its file is now a comment and can be deleted), and the keyboard-trigger path in
`ButtonMapper` / `MouseModule`. Kept as before: priority (pause, keyboard rules, key-triggered system actions,
window, strip, shelf), repeat policy, a swallowed key-up whichever modifiers are down, and each module's switch.
`ActionRunner` now hops window and strip actions with `DispatchQueue.main.async` (as the modules did) instead of a
`Task`, so held shortcuts run in order. The per-module config fields (`windows.shortcuts` and so on) stay: the
settings screens, importers, validation and `inputWarnings` read them, and `config.json` (`bindings`, version 7)
is unchanged. Tests: `ShortcutTableTests.swift` (table and router).

**To try on a build.** Held ⌃⌥ + arrow (half, once) and grow/shrink (repeats); strip focus keys held; pause shortcut
while paused and while a remap exists; a key remapped into a window shortcut; a key bound to Mission Control, to a
key press and to Grab Text; the shelf shortcut; switching the window, strip, shelf and mouse modules off one by one;
editing shortcuts in Settings (the table is swapped on every change); release the modifier before the key.

### Addendum: shelf hover without waking the main thread — 28 November 2026 (not yet built or run)

The shelf's `.mouseMoved` global monitor is gone. `ShelfHoverWatcher` (new, `Modules/Shelf/ShelfHoverWatcher.swift`)
creates a listen-only `CGEvent` tap (`.cgSessionEventTap`, mouse moved only) whose run loop source sits on the
input thread, like `EventBus`'s tap. Listen-only taps never delay or change events and need only Input Monitoring.
`ShelfController` publishes a small list of hot rectangles in CG global coordinates (`ShelfHoverZones`, flipped from
`NSScreen` frames with `ScreenHelper.quartzToAX`): with the tray closed, the tab area (`ShelfLayout.isOnTab`) of
every enabled display; with the tray open from hover (and not on the Terminal tab), the tray plus its 12-point exit
margin; with the tray open any other way, no rectangles, so only the first move after publishing is reported (a
pointer move cancels a pending close, as before). The callback only compares `event.location` with the rectangles
(one lock read per event) and dispatches to the main thread when the zone changes, where the old `handleMouseMoved`
runs unchanged (hover timer, close-on-leave). Zones are republished when the tray opens, finishes opening, closes
or relays out, on display and settings changes, and when input is paused or resumed; the tap exists only while
hovering is wanted (trigger on, shelf on, not paused, a display enabled). If the tap cannot be created, the old
global monitor is used and one line is logged. Mouse down/up and drag monitors are unchanged.

One difference: with the tray open from hover, the 0.35 s close timer used to restart on every move outside the
tray, so it closed when the pointer rested; now it closes 0.35 s after the pointer leaves. Tests:
`ShelfHoverTests.swift` (zone matching and transitions). Added files need `xcodegen generate`.

**To try on a build.** Hover the notch (opens after the delay), leave before the delay (cancels), leave the open tray
(closes after about 0.35 s), re-enter quickly (stays open); a second display with the shelf on and one off; pause
and resume with the pointer on the tab; hover off in Settings (no tap, check Activity Monitor wakeups); drag-open
then move the pointer (the pending close cancels); the Terminal tab opened by hover stays open; Input Monitoring
revoked (fallback, one log line).

---

### Addendum: WhatsApp and other Catalyst windows on the strip, speed fixes — 8 December 2026 (not yet built or run)

Written without Xcode (no build, no tests run). Report: WhatsApp (a Mac Catalyst app) was not managed correctly
on the strip. Causes found by reading the code, not reproduced:

- **New windows got one chance.** `WindowWatcher` tried to register a created window once, 0.15 s after
  `kAXWindowCreatedNotification`; a window that was not yet a standard, resizable window then was never taken
  on (until a Space change). Catalyst windows can take longer. It now tries at 0.15, 0.5 and 1.5 s
  (`WindowWatcher.registrationDelays`).
- **Missed windows stayed missed.** When a window that is not on the list gets focus (focused window changed,
  or its app activated, e.g. reopening WhatsApp from the Dock), the watcher now registers it if it is eligible
  (`adoptFocusedWindow`), so it joins the strip instead of floating.
- **Closed windows that never reported closing** left an empty slot. On app activation the watcher drops that
  app's known windows whose element answers `kAXErrorInvalidUIElement` (`pruneVanishedWindows`).

Speed (from a read-only audit of the code):

- Option-scroll of the strip: events that arrive while the main thread is busy are summed into one step
  (`StripModule.pendingScroll`) instead of one Accessibility pass per event.
- Glides set position + size once per frame (`WindowMover.setFrameOnce`); the last frame keeps the two-pass
  `setFrame`. This halves the Accessibility calls per frame and stops normal apps landing in `slowPIDs`.
- The config watcher ignores writes to its directory unless `config.json`'s inode, size or modification time
  changed (`PreferencesStore.fileSignature`); `strip-state.json` writes no longer reopen and re-read the config.
- Quit on Close debounces its Space-change rescan (0.4 s) and skips windows it already watches.
- Swipe the Strip (mouse) no longer copies its sample array on every drag event.

Also fixed: `StripControllerTests.swift` did not compile (display-move and activation tests sat inside
`WindowRescueTests`), so CI had failed since 28 Nov without running any test; and a settings file from a newer
Direttur, or an invalid one, could be overwritten on the next save (`load` marked it as checked before decoding,
and `decode` accepted any version). Still failing on CI, not looked into: `testNeighboursGlideIntoTheGapWhenAWindowCloses`
and `testNewWindowGlidesFromWhereItsAppOpenedIt` count glide frames, which a headless runner may not tick.

Tests: `ConfigFileSignatureTests`, `WindowMoverPassTests` (both pass on CI). The watcher changes depend on live Accessibility
and have no unit test. To check: open and close WhatsApp's window, reopen it from the Dock, and watch the strip
(`log show --info --last 5m --predicate 'subsystem == "com.jacquesx.Direttur"'`).

Not changed, still open from the same audit: overview thumbnails captured at up to 1600 px every 1.5 s and
kept after the overview closes; clipboard images re-encoded to PNG on the main thread (up to 200 MB kept);
two global drag monitors (shelf, convert) waking the main thread on every drag; AX calls on every click
(snap-to-edges capture, strip mouse-up check); `CFPreferencesAppSynchronize` and a new `CVDisplayLink` per
scroll burst on the input thread.

# Audit (12 Nov 2026)

### Status (28 Nov 2026)

Steps 1–9 of the fix plan were committed on 12 Nov 2026 and the app has been in daily use since. The
findings below are kept as written; this is where each one stands.

**Fixed.** (Items marked "28 Nov" were fixed in the code that day, not yet built or run.) All of 1.1 (Step 2). In 1.2: the double activation, wrong-window fallback and reacting to its
own raises (Step 3); app-made moves counted as drags (Step 4); repeated re-layouts (debounced in Step 8).
In 1.3: display ids, other Spaces' windows, undebounced display changes (Step 8); a glide hiding drags on
another display (Step 4 removed the move observers). In 1.4: display lookups (cached, Step 8), the
notification flood (Step 4), hung apps stalling glides (back-off, Step 8). In 2.1: the uncommitted tree
(Step 1), Caps Lock, `install.sh` and scroll direction (Step 6), held shortcuts (Step 5). In 2.2: links
changing settings and logging content (Step 7), hold actions firing on release and drag scrolling paced
by polling rate (Step 6), window shortcuts passing key-up (Step 5). In 2.3: locks per event and key
parsing per keystroke (Step 5), drag-pasteboard queries and endless permission polling (Step 8), a new
event source per scroll frame (now one shared source). In 2.4: the Xcode version in `project.yml` (16.0)
and the stale docs (merged into this file). The glide's display link using the main screen (animation pass, 28 Nov).
Key sequences erasing earlier keys with Backspace (keys are now held back, 28 Nov). The tap-hold timer
using `Date()` (monotonic clock and a press number for stale timers, 28 Nov). Per-app remaps leaving a key
down after a front-app change (a key-up now follows its key-down, 28 Nov). Document conversions on the main
thread (reading and writing now run in the background; only HTML input and PDF/HTML output hop to main, 28 Nov).
Quit on Close and the strip creating two Accessibility observers per app (one shared `AXAppObserverHub`, 28 Nov).
`StripController` being one 1,898-line file (core plus seven `StripController+*.swift` extensions, 28 Nov).
Shortcuts living in two shapes at run time: key shortcuts are one compiled `ShortcutTable` run by `ShortcutRouter`,
and the window, strip, shelf and key-trigger matching in their modules is gone (28 Nov).
The shelf hover trigger waking the main thread on every pointer move: now a listen-only event tap on the input
thread that reports only zone changes (28 Nov, see the addendum "shelf hover without waking the main thread").

**Still open.**
- Gestures and keyboard actions can still pick different displays: the overview uses the pointer's display
  only when opened by a gesture, otherwise the focused window's (`activeDisplayID`).
- Parking with stacked or three-display layouts: not rechecked.
- Smooth scrolling still uses the deprecated `CVDisplayLink`.
- Shortcuts for plain keys are now one table, but they are still *stored* in per-module fields next to the flat
  `bindings` list, so `apps` filters on window/strip/system key shortcuts are not kept (see the 28 Nov addendum).
- No tests yet for app activation, `WindowModule` or `LinkRouter`.

### Findings (12 Nov 2026)

Covers the strip on multiple displays, Dock-click glitches, and a wider pass over the input core,
keyboard, mouse, windows, shelf, convert, links, permissions and the build setup.

**How this was done.** By reading `SETUP.md`, `build.md` and the source. Nothing was built, run or
changed, so causes are inferred from the code, not reproduced. Items marked *(to confirm)* need a
check on a live build.

---

### Part 1 — Strip, multiple displays and the Dock

#### 1.1 Why ⌃⌥⌘ doesn't move windows between displays

- **The binding is rewritten on every load.** `PreferencesStore.decode` (lines 84–90) changes any
  ⌃⌥⌘ display-move binding to ⌃⌥⇧. It is not version-gated, so a binding you set is undone at the
  next reload.
- **It is unbound by default.** The version 5 slim-down (`DiretturConfig.slimDownShortcuts`) removed
  Next / Previous Display from the defaults.
- **"Next" is not spatial.** `StripController.moveToAdjacentDisplay` and `ScreenHelper.nextScreen`
  follow `NSScreen.screens` order, so → can go to a display on the left.
- **A window can get stuck off the strip.** Moving to a display where the strip is off goes through
  `release(windowKey:)`, which marks the window as floating. Moving it back does not re-adopt it.
- **The non-strip move jumps.** `WindowModule.moveToScreen` sets the frame directly, with no glide.

#### 1.2 Dock-click glitches

- **Two handlers fire for one activation.** The Accessibility focus notification
  (`watcher(_:windowFocused:)`, 80 ms delay) and `appActivated` (120 ms delay) each scroll and
  render. `appActivated` then calls `raise()`, which triggers a third focus event.
- **The fallback picks the wrong window.** If the app's focused window isn't on the strip (a new
  window not adopted yet, a dialog, a pinned or floating window), `appActivated` scrolls to another
  window of that app and raises it. Opening a new Finder window from the Dock jumps to an old one,
  then back.
- **Direttur reacts to its own raises.** After a swipe or focus shortcut activates another app,
  `appActivated` runs again and can scroll back if the app hasn't updated its focused window yet.
  It does not check `ignoreFocusRevealUntil`.
- **App-made moves count as user drags.** `touched` is set by any move or resize notification, then
  acted on in `userInteractionEnded` at the next mouse-up anywhere, including a Dock click. That can
  reorder or resize windows nobody dragged.
- **Possible full re-layout** *(to confirm)*. If the Dock moving between displays posts a
  screen-parameters change, `screensChanged` re-lays out every strip without animation, twice.

#### 1.3 Other multi-display problems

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

#### 1.4 Strip efficiency

- **Display lookups are repeated every frame.** `geometry`, `otherDisplayFrames` and `parkingOrigin`
  rebuild ids from CoreGraphics calls for every screen, 60 times a second per strip.
- **Move notifications flood back.** Every animated move returns a notification that exists only to
  detect drags.
- **A hung app stalls glides.** `AXManagedWindow.setPosition` discards its result, so each frame
  waits the full 0.5 s timeout.

---

### Part 2 — Wider audit

#### 2.1 Fix first

- **Two and a half weeks of work is uncommitted.** The last commit is 25 October. Since then 41
  files changed and 21 are untracked, including all of Shelf, Convert, `Bindings.swift` and links.
- **Caps Lock remaps probably do nothing** *(to confirm)*. Caps Lock only sends a modifier-change
  event. `KeyRemapper` rewrites that event's key code, which doesn't produce an Escape press, and
  `ComplexModificationEngine.modifierFlag(for:)` has no entry for Caps Lock, so tap-hold skips it.
  The Shortcuts pane offers both as templates.
- **Held shortcuts repeat.** `WindowModule` and `StripModule` don't ignore key auto-repeat. Holding
  Pin, Overview, Float or Maximize toggles it about 30 times a second; holding a half cycles
  through its sizes.
- **`scripts/install.sh` kills Direttur with `pkill`.** That skips `applicationWillTerminate`, so
  parked strip windows are only recovered by `WindowRescue`, which cascades them onto the main
  display and loses their layout.
- **Scroll direction override only works with smooth scrolling on.** `ScrollTransformer.handle`
  returns early when smoothing is off, and treats a Magic Mouse as a trackpad, so the override is
  skipped there too.

#### 2.2 Correctness

- **Links can change settings without asking.** Any web page can open
  `direttur://module/keyboard/off`, `pause` or `system/paste`. Only file links ask first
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

#### 2.3 Efficiency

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

#### 2.4 Structure and build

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

### Part 3 — Fix plan

#### Step 1 — Commit the current tree

Commit everything as it stands before any fix, so each later step is a reviewable diff.

#### Step 2 — Display-move shortcut

- Delete the ⌃⌥⌘ → ⌃⌥⇧ rewrite in `PreferencesStore.decode`.
- Add config version 7: bind ⌃⌥⌘ ← / → to Previous / Next Display when those keys are free.
- Make the direction spatial (reuse `SnapCycle.neighbourIndex`), on and off the strip.
- Re-adopt a window when it arrives on a display with a strip; don't mark display moves as floating.
- Glide the non-strip move through `WindowGlide`.

Assumption: ⌃⌥⌘ ← / → moves the focused window to the neighbouring display's strip. If it should
move focus between displays instead, this step changes.

#### Step 3 — App activation (Dock, Cmd-Tab)

- Merge the two paths into one debounced handler.
- Ignore activations Direttur caused (record the pid and time of every internal `raise()`).
- Never fall back to another window when the app has a focused one; drop the extra `raise()`.

#### Step 4 — Drag detection

- Remove the move and resize observers and `touched` / `suppressUntil`.
- At mouse-up, compare the focused strip window's real frame with where the strip put it.
- This also removes the notification flood during glides.

#### Step 5 — One shortcut table

- Compile all key bindings into one table in `EventBus`: key → action, repeat policy, key-up
  handling. Build the key combo once per event.
- Replace per-module locks and config copies with one immutable snapshot swapped on change.
- Precompile key codes and flags for remaps, tap-hold rules and sequences.

#### Step 6 — Input fixes

- Caps Lock: turn its modifier-change event into a key press, or map it at the HID level.
- Scroll direction: apply it with smoothing off and for continuous-scroll mice.
- `install.sh`: quit normally and wait; add a termination-signal handler that stops the strip.
- Fire button hold actions at the threshold; pace drag scrolling by time, not by event.

#### Step 7 — Links

- Ask before links that change settings, pause, or send keys (or require a per-install token).
- Log the route only, not query values.

#### Step 8 — Displays and background cost

- Cache display ids and frames in one snapshot, rebuilt only on a screen change.
- Switch to the system display UUID, with a migration for `strip-state.json` and
  `disabled_displays`.
- Debounce `screensChanged`; skip it when nothing changed; animate when only the visible area did.
- Filter by current Space; use the pointer's display for all gestures; pick the parking corner with
  least overlap; skip unresponsive windows mid-glide.
- Check the drag pasteboard once per drag and share it between Shelf and Convert.
- Replace the hover monitor with a tracking window; stop permission polling once the tap runs and
  publish only on change.

#### Step 9 — Structure, tests, docs

- Split `StripController` (focus, pinning, display moves, gestures).
- Tests: activation, spatial display moves, round trips through a strip-off display, identical
  monitors, held shortcuts, `LinkRouter`, `WindowModule`.
- Bring `SETUP.md`, `build.md` and `project.yml` in line with the code.

Steps 2–4 address the reported problems. Steps 5–6 fix the remaining user-visible bugs. Steps 7–9
are hardening and speed.

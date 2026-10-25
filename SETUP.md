# Conductor — Setup Guide

## Prerequisites

- macOS 13.0 (Ventura) or later
- Xcode 15+
- Apple Developer account (free is fine for local builds; paid required for distribution)
- [xcodegen](https://github.com/yonaskolb/XcodeGen) — generates the `.xcodeproj` from `project.yml`

## First-time setup

```bash
# 1. Install xcodegen if you don't have it
brew install xcodegen

# 2. Clone / navigate to the project root
cd Conductor

# 3. Generate the Xcode project
xcodegen generate

# 4. Open in Xcode
open Conductor.xcodeproj
```

## In Xcode

1. The signing team is set in `project.yml` (`DEVELOPMENT_TEAM`), so `xcodegen generate` keeps it.
   Change it there if you use a different Apple Developer account. Leave it set: an empty team means
   ad-hoc signing, and macOS then forgets the Accessibility and Input Monitoring grants on every build.
2. Change the **Bundle Identifier** if desired (default: `com.conductor.Conductor`)
3. Build & Run (⌘R). Run the tests with ⌘U.

## Install in Applications

Xcode keeps development builds in Derived Data. To build, sign, install, and launch
the local app from `/Applications`, run:

```bash
./scripts/install.sh
```

It builds the optimised Release configuration, since Conductor sits in the path of every
keystroke and scroll. Use `CONFIGURATION=Debug ./scripts/install.sh` for a debug build.

On first launch, Conductor will show the onboarding screen asking for two permissions:
- **Accessibility** — to move and resize windows
- **Input Monitoring** — to intercept keyboard and mouse events

Both must be granted in **System Settings → Privacy & Security**.
If a changed Input Monitoring grant is not reflected immediately, use
**Relaunch Conductor** on the setup screen or under **Settings → General**.

## Config file

After first launch, the config is written to:
```
~/.config/conductor/config.json
```

You can edit this file directly in any text editor (**Settings → General → Open** jumps to it).
Conductor watches it and applies your edits as soon as you save. **Validate and Reload** does the
same by hand.

Conductor validates settings before applying them. Invalid files are left untouched
and settings errors appear in the app. The previous valid configuration is kept in
`config.json.backup`. **Restore Backup** preserves the current file under a unique
`config-before-restore-….json` name before restoring it. **Export…** saves a separate
copy of the settings.

The menu reports whether input processing is active or unavailable. If startup
fails, use **Retry** in the menu or **Retry Input Processing** under General.
Keyboard cleaning is available only while input processing is running and shows
the remaining lock duration. Launch-at-login changes take effect immediately;
registration errors and required approval appear under General.

Keyboard rules can be edited, duplicated, disabled, and deleted. Rule editors
validate keys and show overlaps with mouse and window shortcuts. Mouse input
reassignment asks before replacing an existing mapping. Recording a shortcut
temporarily bypasses Conductor's remaps.

## Pausing

**Pause Conductor** (in the menu, or ⌃⌥⌘P by default) lets every key, click, scroll and trackpad swipe
through untouched until you resume. Tap-hold keys that are held down are released first, so nothing
gets stuck. The menu bar icon is dimmed while paused. Change or clear the shortcut under
**Settings → General → Pause** (`general.pause_shortcut` in the config file; `null` means no shortcut).
The shortcut keeps working while paused.

## Window strip

The **Strip** tab (off by default) puts the windows of each display on one horizontal strip,
like a scrolling window manager. It works alongside the Windows tab.

**Layout.** By default every window gets its own full-width "screen" on the strip, with no gap
between neighbours, like swiping between full-screen apps. A window keeps whatever size it has
when it joins the strip and sits centered in its screen; resize it to anything (width and height).
Turn off *Give every window its own full-width screen* for the tiled layout with gaps instead.
New windows join to the right of the focused one, gliding in from where their app opened them, and
their neighbours slide aside. When you close the window you are using, the others slide into the gap
and focus stays on the window that takes its place. Clicking an app in the Dock (or Cmd-Tab)
scrolls the strip to it.

Default shortcuts (all ⌃⌘, so they do not clash with the Rectangle-style ones):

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
| Almost Maximize (⌃⌥⇧↩) | A screen of its own inside the strip's edge padding; press again to go back |
| Center (⌃⌥C) | 75 % of the screen, centered (Finder and Terminal: 940 × 430) |
| Center Half / Third / Two-Thirds / Three-Fourths | That width, full height, centered |
| Larger / Smaller (⌃⌥= / ⌃⌥-) | Grows or shrinks both ways |
| Wider / Narrower, Taller / Shorter, Maximize Height | Resizes in place |
| Move Left / Right | Swaps it with its neighbour on the strip (Up / Down do nothing) |
| Next / Previous Display (⌃⌥⌘→ / ←) | Joins that display's strip (leaves the strip if it's off there) |
| Undo (⌃⌥⌫) | Reverts the last of these changes |

Halves, thirds, fourths and corners place a window at a fixed spot on the screen, which the strip can't
keep, so they take the window off the strip; Undo right after puts it back where it was. *Float / Tile
Window* also puts it back. A pinned window stays pinned when you tile it.

**Scrolling.** Hold **Option** and two-finger scroll, or turn on **Trackpad swipe** (three or four
fingers). macOS also reacts to those swipes, so switch the matching gesture off or to a different
finger count in System Settings → Trackpad → More Gestures; the Strip tab warns you about a clash.
Swipe uses a private Apple framework and turns itself off with a message if a macOS update breaks it.

**Pinning.** *Pin window* (⌃⌘P) takes the focused window off the strip without moving or resizing it.
Conductor raises it again whenever you move around the strip, so it tries to stay on top while you scroll.
macOS keeps the active app's windows above every other app's and lets no other app override that, so
once the strip lands on another app's window, the pinned window usually ends up behind it.
*Show pinned window* (⌃⌘⇧P, or **Show Pinned** in the menu) brings it properly to the front; press it
again to go back to the strip window you were on. With several pinned windows it brings up the newest. You can drag and resize a pinned window freely. Press the shortcut again or close it to unpin. Pins are not remembered after quitting Conductor.

### Window overview (circular)

Swipe up with three fingers (or press ⌃⌘↑) to see the current display's strip windows as one
circle with live previews; the selected window is at the top.

- Rotate: swipe sideways, scroll, or ← / →. Jump to a window: click it, or press Return / Space.
- Reorder: drag a window around the ring and drop it (⌘← / ⌘→ moves the selected window).
- Close: swipe down, press Esc, or click the background.
- macOS also uses a three-finger swipe up for Mission Control and apps cannot cancel it. Turn it off in
  System Settings → Trackpad → More Gestures (or switch Conductor to four fingers).
- Previews need the Screen Recording permission (the first open asks for it; relaunch Conductor after
  allowing). Without it, app icons are shown instead. Previews of windows scrolled off-screen may fall
  back to the icon on some macOS versions.

**Saved state.** The layout (order, widths, heights) is saved to `~/.config/conductor/strip-state.json`
and restored as your apps reopen. Windows that have not reopened yet keep their place in the saved
layout for two minutes, even if you rearrange the strip in the meantime. Windows scrolled out of view
are parked just below the lowest display; turning the strip off or quitting Conductor brings them back.
If Conductor crashes or is force-quit while the strip is on, the next launch brings any stranded windows
back onto the main display. **Gather Off-Screen Windows** in the menu does the same at any time (it
leaves the strip's own parked windows alone).

Known limits: fixed-size windows (such as System Settings), dialogs, minimized and full-screen windows
stay free-floating; only windows on the current Space are managed.

## Menu bar and settings window

The menu bar icon opens a compact menu: status, switches for the Keyboard, Windows, Strip and Mouse
modules, Overview and Pin Window buttons (when the strip is on), Pause Conductor, Gather Off-Screen
Windows, Clean Keyboard, Settings and Quit. Right-click the icon for a shorter menu. Settings has tabs
along the top. Conductor's own window floats above other windows while it is open.

## Logs

Conductor logs to the unified log. In Console.app, filter by subsystem `com.conductor.Conductor`
(categories: input, windows, strip, config, migration), or run
`log stream --predicate 'subsystem == "com.conductor.Conductor"'`.

## Importing from existing tools

On first run (after granting permissions), Conductor automatically detects and offers to import from:
- `~/.config/karabiner/karabiner.json`
- `~/Library/Application Support/Rectangle/RectangleConfig.json`
- `~/Library/Application Support/MacMouseFix/config.plist` (button actions become click actions on
  the Mouse tab, replacing what was set for the same button)

## Distribution build

```bash
# 1. Archive in Xcode → Product → Archive

# 2. Export with Developer ID signing (Xcode Organizer)
#    Export to .build/Export/ so make-dmg.sh finds it automatically,
#    or point APP_PATH at wherever you exported Conductor.app.

# 3. Package the exported app into Conductor.dmg
./scripts/make-dmg.sh

# 4. Notarize + staple in one go (requires stored notarytool credentials —
#    see the script's header comment for the one-time `store-credentials` setup)
NOTARIZE=1 APPLE_ID="your@email.com" TEAM_ID="YOUR_TEAM_ID" ./scripts/make-dmg.sh
```

`make-dmg.sh` also accepts `EXPORT_DIR`, `APP_PATH`, and `DMG_PATH` overrides, and
uses [create-dmg](https://github.com/create-dmg/create-dmg) for a drag-to-Applications
layout when it's installed (`brew install create-dmg`), falling back to plain
`hdiutil` otherwise.

## Project structure

See [build.md](./build.md) for the full architectural plan and module breakdown.

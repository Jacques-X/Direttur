# Conductor — Setup Guide

## Prerequisites

- macOS 13.0 (Ventura) or later
- Xcode 16+ (the SwiftTerm package needs Swift 6 tools), with the **Metal Toolchain** component installed.
  Build with **Xcode 26** to get the Liquid Glass look on macOS 26 (see *Look* below); Xcode 16 builds
  keep the earlier look
  (Xcode → Settings → Components, or `xcodebuild -downloadComponent MetalToolchain`)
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

The first build downloads SwiftTerm. Xcode asks you to trust its build plugin once ("Trust & Enable").
From the command line, pass `-skipPackagePluginValidation` instead:

```bash
xcodebuild test -project Conductor.xcodeproj -scheme Conductor -destination 'platform=macOS' -skipPackagePluginValidation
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

Rule editors validate keys and show overlaps with mouse and window shortcuts. Mouse input
reassignment asks before replacing an existing mapping. Recording a shortcut
temporarily bypasses Conductor's remaps.

## Shortcuts

**Any trigger, any action.** Each shortcut is *When* (a key or shortcut, a key sequence, or a mouse
button click, hold or drag) and *Do* (remap the key, tap or hold, press another key, a window or strip
action, a system action, pause, the shelf, or Grab Text). So a side button dragged left can snap a window
to the left half, and a key sequence can open the strip overview. Remapping and tap-or-hold need a key.

Keyboard, mouse and windows share one **Input** pane. Its **Shortcuts** page lists every key remap,
tap-or-hold rule, key sequence, per-app remap, window and strip shortcut, system action, the pause and
shelf shortcuts and every mouse button gesture in one list. Search it, filter it by module, switch a row
off without losing it, or double-click to edit. **Add** makes a new one: pick a type, then record the
keys (for a mouse gesture, **Detect Button** listens for the next button you press). A warning triangle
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
  `window`, `strip`, `system` (`action`), `pause` and `toggle_shelf`.
- `apps` limits a `remap` to those bundle ids (`com.example.*` works); empty means everywhere.
- A binding with `"enabled": false` is kept but does nothing.

Older files are read as before and written in the new shape the next time Conductor saves. There are
no keyboard profiles any more: a file that has several keeps only the active one when it is saved.

## Pausing

**Pause Conductor** (the pause button in the menu header, or a shortcut you set; there is none by default) lets every key, click, scroll and trackpad swipe
through untouched until you resume. Tap-hold keys that are held down are released first, so nothing
gets stuck. The menu bar icon gets a slash while paused, and a brief message confirms a pause or resume.
While paused (and with no pause shortcut to listen for), Conductor stops intercepting input altogether. Change or clear the shortcut under
**Settings → General → Pause**, or as a `pause` action in **Shortcuts** (a `pause` binding in the config file; none means no shortcut).
The shortcut keeps working while paused.

**Pausing for an app.** Apps listed under **Settings → General → Pause While These Apps Are in Front**
(`general.auto_pause_bundle_ids`) pause Conductor whenever they are the active app, and it picks up again
when you switch away. DaVinci Resolve is on the list by default, because its timeline uses Option-scroll
and ⌘[ / ⌘]. Resuming by hand doesn't override an app on the list; pausing by hand outlasts it.

## Window shortcuts

Out of the box only the everyday ones are bound: **⌃⌥ ← → ↑ ↓** for halves, **⌃⌥ U / I / J / K** for
quarters, **⌃⌥↩** Maximize and **⌃⌥C** Center. Every other action (thirds, Almost Maximize, Larger /
Smaller, Next / Previous Display, Undo…) is still there to bind under **Settings → Windows**, and
**Restore Rectangle Defaults** binds the full Rectangle set.

- **Cycling.** Pressing a half again steps it through ½ → ⅔ → ⅓. Moving the window in between starts
  again at ½. Optionally, a press after ⅓ moves the window on to the next display in that direction.
- **Glide.** Snaps, Maximize, Center, Undo and windows dropped on a snap zone glide into place over 150 ms
  (resize first, then move), unless *Animate window moves* is off or Reduce Motion is on in System Settings.
  Pressing another shortcut while a window is still gliding carries on at its current speed instead of
  starting from rest. While dragging a window to a screen edge, a rounded preview glides from zone to zone.
- **Messages.** A brief on-screen message says when something didn't happen: no window to move, or an app
  that refused the size. Messages can be switched off under **General**.

## Window strip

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

(Only Maximize and Center have shortcuts by default; bind the others under **Settings → Windows**.)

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

Swipe up with three fingers (or press ⌃⌘↑ with the suggested shortcuts) to see the current display's strip windows as one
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
are parked in a bottom corner of their display with a single pixel showing, choosing the corner that
doesn't reach onto another display; turning the strip off or quitting Conductor brings them back.

**Several displays.** Each display has its own strip, and a display that is plugged in gets an (empty)
strip straight away. A window peeking in from the edge is parked instead when more of it would land on the
neighbouring display than on its own. Swiping or Option-scrolling over a display with no strip windows
does nothing. The layout is remembered per display setup ("laptop only", "laptop + external"…), so
undocking and docking again puts every window back on its display, in order, at its width.
If Conductor crashes or is force-quit while the strip is on, the next launch brings any stranded windows
back onto the main display. **Gather Off-Screen Windows** in the menu does the same at any time (it
leaves the strip's own parked windows alone).

Known limits: fixed-size windows (such as System Settings), dialogs, minimized and full-screen windows
stay free-floating; only windows on the current Space are managed.

## Shelf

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
shortcut reopen whichever tab you used last; dragging something to the notch always opens Files. Switch the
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

**What is stored.** Files and folders are never copied: the shelf keeps a reference, follows the original
if you move or rename it, and greys the item out if it has gone. Links and text are kept on the shelf (text
is capped at 100 KB). An image with no original file, such as one dragged from a browser, is saved once as a
PNG in `~/Library/Application Support/Conductor/Shelf/Content`. The list lives in `shelf.json` next to it.
Items are kept for one day by default; choose *until Conductor quits* or *until I remove them* instead.

**Settings.** The triggers (hovering is on by default for new setups), the shortcut, the Terminal and
Clipboard tabs, screenshots, Drag to Convert, which displays the shelf appears on, how long items are kept,
whether an item leaves the shelf after you drag it out, and whether a small tab with the item count stays
at the top of the screen while the shelf has items.

Pausing Conductor switches the shelf's triggers off; what is already on the shelf stays. The shelf needs no
extra permissions, but macOS may ask for access the first time Conductor previews a file in Documents,
Desktop or Downloads.

## Drag to Convert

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

**On the shelf.** Click an item to select it, ⌘-click to add or remove, Shift-click for a range. Right-click
for **Convert ▸** and **Actions ▸** (Merge into PDF when several are selected, Copy Text, Compress…), which
work on the selection. The results appear right after their source and are selected. Images that have
no original file are copied to Downloads first, and converted there.

*Compress* makes smaller copies (lossy images at most 3840 px, PDFs with recompressed images, medium-quality
video, 128 kbit/s audio). *Metadata* saves a copy without camera, location and other details. *Crop*, *Add
BG*, *Redact*, *Annotate* and *Edit* open a small editor (one file at a time) and save `… Cropped`, `… With
Background.png` and so on. Everything runs on this Mac with macOS's own frameworks. Pressing the key while
paused, or with an app on the auto-pause list in front, does nothing. Switch it off or use Control instead
under **Settings → Shelf → Drag to Convert** (`convert` in the config file).

## Look

On macOS 26, when built with Xcode 26, Conductor's own surfaces are Liquid Glass: the shelf (dark glass;
it stays black on a display with a hardware notch, so it still blends into the notch), toasts (a glass
capsule), the convert ring (a glass disc with translucent slices), the snap preview while dragging a
window (accent-tinted glass) and the settings sidebar (a floating glass panel). The menu bar popover and
standard controls pick up the system's glass by themselves. On earlier macOS, or with Xcode 16, they keep
the blurred materials and solid black shelf. Reduce Transparency and Increase Contrast in System Settings
apply to the glass automatically.

## Grab Text

**Grab Text** (in the menu bar popover, or bind it under Shortcuts) shows the system's crosshair, as
⇧⌘4 does: drag over anything on screen (Space picks a window, Esc cancels). The text in it is copied, or,
if there is a QR code or barcode, its contents (such as a link). A brief message says how many words were
copied. Right-click an image in the clipboard history for **Copy Text** too. Under **Shelf › Reading
Text**: keep line breaks or join lines into paragraphs, and the languages (codes such as `en-US`,
`it-IT`; empty means automatic). Reading the screen needs the **Screen Recording** permission; everything
happens on this Mac.

## Links

Other apps and scripts can run Conductor's actions with `conductor://` links: Terminal
(`open "conductor://window/left-half"`), Raycast, Alfred, a Stream Deck, the Shortcuts app's *Open URL*,
or a link in a note. **Copy Link** on a row in Shortcuts gives you the link for that action.

| Link | Does |
|---|---|
| `conductor://window/<action>` | Any window action: `left-half`, `maximize`, `center`, `next-display`… |
| `conductor://strip/<action>` | Any strip action: `overview`, `focus-left`, `move-right`, `pin`… |
| `conductor://system/<action>` | `mission-control`, `next-space`, `show-desktop`… |
| `conductor://pause`, `resume`, `toggle-pause` | Pause or resume Conductor |
| `conductor://shelf/toggle`, `open`, `close` | The shelf |
| `conductor://shelf/add?text=…` / `?url=…` / `?file=/path` | Put something on the shelf (repeat `file=`) |
| `conductor://grab-text` | Grab Text |
| `conductor://convert?to=png&file=/path` | Convert files (repeat `file=`) |
| `conductor://merge?file=/a.pdf&file=/b.png` | Merge into a PDF |
| `conductor://settings`, `settings/<pane>` | Open Settings (`general`, `input`, `shortcuts`, `keyboard`, `mouse`, `windows`, `strip`, `shelf`) |
| `conductor://module/<name>/on`, `off`, `toggle` | `input` (keyboard, mouse and windows together), `keyboard`, `windows`, `strip`, `shelf`, `mouse`, `convert` |

Links that add, convert or merge files ask first, naming the files, unless **General › Links › Let links
add, convert and merge files without asking** is on. No link can run commands. Switch links off
altogether under **General › Links**. Every link is logged (category `links`), by route only, never
with file paths or text.

Links that change settings (`module/…`, `pause`, `resume`, `toggle-pause`) also ask first, and links that send
input (copy, paste, middle-click, back, forward, tab switching) ask too, unless **Let links change settings
without asking** is on (`links_may_change_settings` in `config.json`).

### Notes on this version (not yet confirmed on a live build)

- **Display moves** are ⌃⌥⌘ ← / →. They follow the physical arrangement (right then below for next,
  left then above for previous), and do nothing when there is no neighbouring display. Upgrading adds them
  to config version 7 only where the keys are free.
- **Display ids** are now the system display UUID. Saved layouts and disabled-display lists are migrated
  on first launch; identical monitors no longer share an id.
- **Caps Lock** rules are applied by mapping Caps Lock to F18 with `hidutil` at launch (removed on quit).
  If Conductor crashes, Caps Lock stays remapped until the next launch or a restart.
- **Spaces**: only windows on the current Space are adopted on rescan.

## Menu bar and settings window

Click the menu bar icon for the popover. At the top is Conductor's status with a pause button. Below
that are three tiles in a row: Input (Keyboard, Mouse and Windows together), Strip and Shelf. Click a tile to turn
it on or off, or click the small sliders icon on it to open its settings. Then come Pause, Clean Keyboard and
Gather Off-Screen Windows, with Settings and Quit at the bottom. A banner appears at the top when
permissions are missing, input processing has stopped, or Conductor is paused (by you, or because an
app on the auto-pause list is in front). Right-click the icon for
a shorter menu.

Settings has a sidebar: **General** at the top, then the Input, Strip and Shelf modules. Press ⌘1 to ⌘4
to jump between panes. Each module pane has an on/off switch in its header; Input's switches Keyboard,
Mouse and Windows together, and each of the three has its own switch on the Input pane's Options page. Settings for a module dim while it is
off. The sidebar footer shows the same status as the menu and has its own pause button. Shortcuts are
drawn as key caps. Conductor's own
window floats above other windows while it is open.

When you add or move UI files, run `xcodegen generate` again so Xcode picks them up.

## Keeping it light

Every event Conductor intercepts passes through it before the app gets it, so the busy streams are only
requested when a setting uses them: window drags only for *Snap windows when dragged to screen edges*,
side-button drags only when a mouse button has an action, scrolling only for smooth scrolling, scroll
direction or the strip's Option-scroll. The shelf's hover check does nothing away from the top of the
screen, and background timers (clipboard, permissions) let macOS batch their wake-ups.

If you only use a trackpad, switching off **Mouse → Smooth scrolling** keeps scroll events away from
Conductor. If you don't use the strip overview, switching off its swipe-up gesture stops Conductor
reading the trackpad while the strip is on.

## Logs

Conductor logs to the unified log. In Console.app, filter by subsystem `com.conductor.Conductor`
(categories: input, windows, strip, config, migration, links), or run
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

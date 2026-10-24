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

1. Select the **Conductor** target → **Signing & Capabilities**
2. Set your **Team** (your Apple Developer account)
3. Change the **Bundle Identifier** if desired (default: `com.conductor.Conductor`)
4. Build & Run (⌘R)

## Install in Applications

Xcode keeps development builds in Derived Data. To build, sign, install, and launch
the local app from `/Applications`, run:

```bash
./scripts/install.sh
```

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

You can edit this file directly in any text editor. Conductor reads it on launch. Use
**Settings → General → Open** to jump to it, then **Validate and Reload** to apply
external edits without relaunching.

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

## Importing from existing tools

On first run (after granting permissions), Conductor automatically detects and offers to import from:
- `~/.config/karabiner/karabiner.json`
- `~/Library/Application Support/Rectangle/RectangleConfig.json`
- `~/Library/Application Support/MacMouseFix/config.plist`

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

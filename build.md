# Conductor — Build Plan

A native macOS menu bar utility that unifies the functionality of Karabiner-Elements, Rectangle, and Mac Mouse Fix into a single, self-contained app.

---

## Table of Contents

1. [Goals & Non-Goals](#1-goals--non-goals)
2. [Technology Decisions](#2-technology-decisions)
3. [Xcode Project Setup](#3-xcode-project-setup)
4. [Entitlements & Permissions](#4-entitlements--permissions)
5. [Project Structure](#5-project-structure)
6. [Core Infrastructure](#6-core-infrastructure)
7. [Module: Keyboard (Karabiner replacement)](#7-module-keyboard-karabiner-replacement)
8. [Module: Windows (Rectangle replacement)](#8-module-windows-rectangle-replacement)
9. [Module: Mouse (Mac Mouse Fix replacement)](#9-module-mouse-mac-mouse-fix-replacement)
10. [Unified Config Format](#10-unified-config-format)
11. [UI Design](#11-ui-design)
12. [Launch at Login](#12-launch-at-login)
13. [Migration Tools](#13-migration-tools)
14. [Build, Signing & Notarization](#14-build-signing--notarization)
15. [Testing Strategy](#15-testing-strategy)
16. [Implementation Phases](#16-implementation-phases)
17. [Key Reference: macOS API Cheatsheet](#17-key-reference-macos-api-cheatsheet)

---

## 1. Goals & Non-Goals

### Goals
- Replace Karabiner-Elements, Rectangle, and Mac Mouse Fix with a single app
- Zero background daemons or kernel extensions (userspace only, at least initially)
- Unified config in one JSON file
- Menu bar app — no Dock icon, minimal UI footprint
- Import existing configs from all three tools on first launch
- macOS 13 (Ventura) minimum

### Non-Goals
- App Store distribution (App Sandbox would block required APIs)
- Cross-platform support (this is inherently macOS-specific)
- Full Karabiner DriverKit parity on day one (CGEventTap covers ~90% of use cases)
- Replacing Karabiner's 2000+ community rules verbatim (support a compatible subset)

---

## 2. Technology Decisions

| Concern | Choice | Reason |
|---|---|---|
| Language | Swift 5.9+ | Native macOS APIs, async/await, SwiftUI |
| UI | SwiftUI | Good enough for settings window + menu bar popover |
| Event interception | CGEventTap | Userspace, no DriverKit approval needed |
| Window management | AXUIElement (Accessibility API) | Only way to move/resize other apps' windows |
| Config storage | JSON at `~/.config/conductor/config.json` | Human-readable, version-controlled easily |
| Launch at login | ServiceManagement (SMAppService) | Modern macOS 13+ API, no helper bundle needed |
| Build system | Xcode (no SPM app target) | Entitlements, code signing, notarization are simpler |
| Distribution | Developer ID + notarization | Direct download, no App Store constraints |

### Why not DriverKit?
DriverKit creates a virtual HID device, which is how Karabiner achieves its deepest remapping (synthetic key injection that bypasses the event tap layer). It requires a special entitlement from Apple (`com.apple.developer.driverkit`), a separate system extension bundle, and a significantly more complex build/deploy pipeline. CGEventTap with `kCGHIDEventTap` placement handles all common use cases. DriverKit can be added as a later phase if needed.

### Why not Tauri / Electron?
All three tools' core functionality (`CGEventTap`, `AXUIElement`, DriverKit) is native-only. A Tauri app would need a native Swift/Rust helper for 100% of actual functionality and a web layer just for the settings UI — net more complexity, not less.

---

## 3. Xcode Project Setup

### New project
- **Template**: macOS → App
- **Bundle ID**: `com.conductor.app` (or your reverse-domain)
- **Language**: Swift
- **Interface**: SwiftUI
- **Minimum Deployment**: macOS 13.0

### Targets
```
Conductor              — main app target
ConductorTests         — unit test target
ConductorUITests       — UI test target
```

No helper/daemon target needed initially. If DriverKit is added later, a `ConductorDriverExtension` target will be required.

### Capabilities (in Xcode's Signing & Capabilities tab)
- **Hardened Runtime**: ON (required for notarization)
- **App Sandbox**: OFF (CGEventTap and AXUIElement do not work inside the sandbox)
- Add runtime exception: none needed beyond disabling sandbox

### Info.plist keys
```xml
<!-- Hide from Dock — this is a menu bar app -->
<key>LSUIElement</key>
<true/>

<!-- Minimum OS -->
<key>LSMinimumSystemVersion</key>
<string>13.0</string>

<!-- Human-readable name for permission dialogs -->
<key>NSHumanReadableDescription</key>
<string>Conductor</string>

<!-- Required for Accessibility permission prompt -->
<key>NSAppleEventsUsageDescription</key>
<string>Conductor needs Accessibility access to move and resize windows.</string>

<!-- Required for Input Monitoring permission prompt -->
<key>NSInputMonitoringUsageDescription</key>  
<string>Conductor needs Input Monitoring access to remap keys and mouse buttons.</string>
```

---

## 4. Entitlements & Permissions

### Conductor.entitlements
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

### Runtime permissions required from user

| Permission | Used for | How to check | How to request |
|---|---|---|---|
| Accessibility | AXUIElement (window moving), CGEventTap | `AXIsProcessTrusted()` | Open `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` |
| Input Monitoring | CGEventTap (keyboard/mouse interception) | Attempt to create tap; check if enabled | Open `x-apple.systempreferences:com.apple.preference.security?Privacy_InputMonitoring` |

### PermissionsManager flow
On first launch, and every launch until granted:
1. Show a setup screen listing required permissions
2. For each ungranted permission, show a button that opens System Settings to the right pane
3. After user returns to app, re-check and update UI
4. Poll `AXIsProcessTrusted()` on a 1-second timer when waiting
5. Once all permissions granted, dismiss setup and start event tap

---

## 5. Project Structure

```
Conductor/
├── Conductor.xcodeproj/
├── Conductor/
│   ├── App/
│   │   ├── ConductorApp.swift           # @main, app entry point
│   │   ├── AppDelegate.swift         # NSApplicationDelegate for menu bar setup
│   │   └── PermissionsManager.swift  # Accessibility + Input Monitoring state
│   │
│   ├── Core/
│   │   ├── EventBus.swift            # Single CGEventTap, dispatches to modules
│   │   ├── EventBusEvent.swift       # Typed event model passed to modules
│   │   ├── PreferencesStore.swift    # Reads/writes ~/.config/conductor/config.json
│   │   ├── ConfigModel.swift         # Codable structs for the config schema
│   │   └── HotkeyParser.swift        # Parses "ctrl+option+←" strings to key combos
│   │
│   ├── Modules/
│   │   ├── Keyboard/
│   │   │   ├── KeyboardModule.swift          # Module entry point, receives events from EventBus
│   │   │   ├── KeyRemapper.swift             # Simple key-to-key substitution
│   │   │   ├── ComplexModificationEngine.swift # Tap-vs-hold, sequences, conditions
│   │   │   ├── ModificationState.swift       # Per-key state machine
│   │   │   ├── KeyCodes.swift                # CGKeyCode ↔ string name mapping
│   │   │   └── AppFilter.swift               # Bundle ID matching for app-specific rules
│   │   │
│   │   ├── Windows/
│   │   │   ├── WindowModule.swift            # Module entry point, listens for hotkeys
│   │   │   ├── WindowMover.swift             # AXUIElement get/set frame
│   │   │   ├── WindowActions.swift           # Enum of all snap actions + frame calculators
│   │   │   ├── ScreenHelper.swift            # NSScreen utilities, multi-display logic
│   │   │   ├── WindowHistory.swift           # Undo stack per window
│   │   │   └── ShortcutRegistry.swift        # Maps hotkeys → WindowAction
│   │   │
│   │   └── Mouse/
│   │       ├── MouseModule.swift             # Module entry point, receives events from EventBus
│   │       ├── ScrollTransformer.swift        # Smooth scrolling, speed, direction
│   │       ├── ScrollCurve.swift             # Acceleration curve math
│   │       ├── ButtonMapper.swift            # Mouse button → system action
│   │       └── DeviceClassifier.swift        # Distinguishes trackpad vs mouse events
│   │
│   ├── Migration/
│   │   ├── MigrationCoordinator.swift        # Detects installed tools, runs importers
│   │   ├── KarabinerImporter.swift           # Parses karabiner.json → Conductor config
│   │   ├── RectangleImporter.swift           # Parses RectangleConfig.json
│   │   └── MacMouseFixImporter.swift         # Parses MacMouseFix config.plist
│   │
│   ├── UI/
│   │   ├── MenuBar/
│   │   │   ├── MenuBarController.swift       # NSStatusItem setup
│   │   │   └── MenuBarPopoverView.swift      # Quick-glance status popover (SwiftUI)
│   │   │
│   │   ├── Settings/
│   │   │   ├── SettingsWindowController.swift
│   │   │   ├── SettingsView.swift            # Root NavigationSplitView
│   │   │   ├── KeyboardSettingsView.swift
│   │   │   ├── WindowSettingsView.swift
│   │   │   ├── MouseSettingsView.swift
│   │   │   └── GeneralSettingsView.swift     # Launch at login, updates, etc.
│   │   │
│   │   └── Onboarding/
│   │       ├── OnboardingView.swift          # First-run permission setup
│   │       └── MigrationView.swift           # Offer to import existing configs
│   │
│   └── Resources/
│       ├── Assets.xcassets/
│       │   └── MenuBarIcon.imageset/         # 16pt template image (black/white, @1x @2x)
│       └── DefaultConfig.json               # Bundled defaults used on first launch
│
└── ConductorTests/
    ├── KeyboardTests/
    │   ├── KeyRemapperTests.swift
    │   └── ComplexModificationTests.swift
    ├── WindowTests/
    │   ├── WindowActionsTests.swift
    │   └── ScreenHelperTests.swift
    └── MouseTests/
        └── ScrollCurveTests.swift
```

---

## 6. Core Infrastructure

### 6.1 EventBus

The `EventBus` is a singleton that owns the single `CGEventTap` and distributes events to all registered modules. There must be only one event tap — creating multiple taps causes ordering issues and performance overhead.

```swift
final class EventBus {
    static let shared = EventBus()
    
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var modules: [EventConsumer] = []

    func start() {
        // Event mask: keyboard down/up, flags changed, scroll, other mouse buttons
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
                              | (1 << CGEventType.keyUp.rawValue)
                              | (1 << CGEventType.flagsChanged.rawValue)
                              | (1 << CGEventType.scrollWheel.rawValue)
                              | (1 << CGEventType.otherMouseDown.rawValue)
                              | (1 << CGEventType.otherMouseUp.rawValue)

        // kCGHIDEventTap: intercept before the OS processes the event
        // kCGEventTapOptionDefault: can modify/suppress events
        tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        
        guard let tap else {
            // Permission not granted — PermissionsManager should handle this
            NotificationCenter.default.post(name: .eventTapFailed, object: nil)
            return
        }

        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func register(_ module: EventConsumer) {
        modules.append(module)
    }
}
```

The C-style callback bridges back to the Swift instance:

```swift
private func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passRetained(event) }
    let bus = Unmanaged<EventBus>.fromOpaque(refcon).takeUnretainedValue()
    return bus.handle(proxy: proxy, type: type, event: event)
}
```

Each module implements `EventConsumer`:

```swift
protocol EventConsumer: AnyObject {
    // Return nil to suppress the event, return the (possibly modified) event to pass it on
    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> CGEvent?
}
```

Modules are called in order. If a module returns `nil` (suppress), the chain stops. This means module order matters: Keyboard → Mouse → Windows (Windows module only needs hotkeys, which keyboard module may have already consumed).

### 6.2 EventBus tap invalidation recovery

CGEventTap can be disabled by the OS if the callback takes too long (> ~1 second). The EventBus must detect this and re-enable:

```swift
// In the tap callback, if type == .tapDisabledByTimeout or .tapDisabledByUserInput:
if type == .tapDisabledByTimeout {
    CGEvent.tapEnable(tap: tap, enable: true)
    return nil
}
```

### 6.3 PreferencesStore

Owns the lifecycle of the config file. All reads/writes go through this. Modules never touch the file directly.

```swift
@MainActor
final class PreferencesStore: ObservableObject {
    static let shared = PreferencesStore()
    
    @Published var config: ConductorConfig
    
    private let configURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/conductor", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "config.json")
    }()

    func load() { /* JSONDecoder, fall back to DefaultConfig.json if missing */ }
    func save() { /* JSONEncoder with .prettyPrinted */ }
    
    // Modules call this after mutating config
    func persist() {
        save()
        NotificationCenter.default.post(name: .configChanged, object: config)
    }
}
```

---

## 7. Module: Keyboard (Karabiner replacement)

### 7.1 Overview

The keyboard module intercepts `keyDown`, `keyUp`, and `flagsChanged` events. It applies rules in this priority order:

1. App-specific rules (matched by frontmost app bundle ID)
2. Complex modifications (stateful: tap-vs-hold, sequences)
3. Simple remaps (stateless key substitution)

If no rule matches, the event passes through unmodified.

### 7.2 Simple Remaps (KeyRemapper)

A simple remap is a direct substitution: key A → key B, with optional modifier override.

```swift
struct SimpleRemap: Codable {
    let from: KeyCombo   // e.g. { key: "caps_lock" }
    let to: KeyCombo     // e.g. { key: "escape" }
}

struct KeyCombo: Codable {
    let keyCode: CGKeyCode
    let modifiers: CGEventFlags  // .maskShift, .maskControl, etc.
}
```

Implementation:
```swift
func apply(event: CGEvent) -> CGEvent? {
    let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
    let flags = event.flags

    for remap in remaps {
        if remap.from.matches(keyCode: keyCode, flags: flags) {
            event.setIntegerValueField(.keyboardEventKeycode, value: Int64(remap.to.keyCode))
            event.flags = remap.to.modifiers
            return event
        }
    }
    return event  // no match, pass through
}
```

Special case — **Caps Lock**: Caps Lock sends `flagsChanged` events, not `keyDown`/`keyUp`. The flag bit is `CGEventFlags.maskAlphaShift`. To remap Caps Lock → Escape, intercept `flagsChanged`, check if the alpha shift bit toggled on, inject a synthetic `keyDown` + `keyUp` for Escape, and suppress the original event.

### 7.3 Complex Modifications (ComplexModificationEngine)

Complex modifications are stateful. The most important patterns are:

#### Pattern A: Tap vs Hold

Example: Left Command alone → Escape. Left Command + another key → Command.

```
State machine per key:

IDLE
  ↓ keyDown(cmd)
PENDING_TAP  [start 200ms timer]
  ↓ keyUp(cmd) before timer, no other key pressed
EMIT_TAP  → inject keyDown(escape) + keyUp(escape), go to IDLE
  ↓ keyDown(other) while PENDING_TAP
ACTING_AS_MODIFIER  → emit buffered keyDown(cmd), pass through original other key
  ↓ timer fires while PENDING_TAP
ACTING_AS_MODIFIER  → emit keyDown(cmd), go to IDLE (next keyUp(cmd) just passes through)
  ↓ keyUp(cmd) while ACTING_AS_MODIFIER
IDLE  → emit keyUp(cmd)
```

The tap threshold (default 200ms) is configurable per rule.

Key state is tracked in a dictionary `[CGKeyCode: KeyState]`. All pending buffered events are stored until the state is resolved.

#### Pattern B: Hyper Key

Caps Lock held → simultaneously acts as Ctrl+Cmd+Option+Shift (the "hyper" modifier). This is implemented as: remap Caps Lock → F18 (or another unused key), then create a complex modification where F18 held injects all four modifier flags.

Simpler approach: detect Caps Lock down, set a `isHyperActive` boolean, and in the event handler, OR in all four modifier flags to any subsequent keyDown while hyper is active.

#### Pattern C: Key Sequences

Example: tap Escape twice within 500ms → toggle Do Not Disturb.

Track timestamps of recent events per key. If the sequence matches, fire the action.

#### Pattern D: App-specific rules

Before evaluating any rule, check the frontmost application:

```swift
func frontmostBundleID() -> String? {
    NSWorkspace.shared.frontmostApplication?.bundleIdentifier
}
```

Rules with `appCondition` only activate when the bundle ID matches (or doesn't match, for exclusion rules).

### 7.4 KeyCodes

CGKeyCode values are hardware scan codes, not characters. Maintain a bidirectional mapping:

```swift
let keyCodeNames: [CGKeyCode: String] = [
    0:   "a",
    1:   "s",
    2:   "d",
    // ... all 128 standard keys
    53:  "escape",
    57:  "caps_lock",
    // function keys, numpad, etc.
]
```

The config JSON uses string names (`"caps_lock"`, `"escape"`, `"f18"`) for readability. `HotkeyParser` converts between string names and `CGKeyCode` values at config load time.

### 7.5 Synthetic Event Injection

When the engine needs to inject a synthetic event (e.g., emit a tap-substitute key):

```swift
func inject(keyCode: CGKeyCode, flags: CGEventFlags, type: CGEventType, proxy: CGEventTapProxy) {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: type == .keyDown) else { return }
    event.flags = flags
    event.tapPostEvent(proxy)  // inject via the tap proxy, not CGEvent.post()
    // Using tapPostEvent ensures the injected event goes through the same tap
    // and won't be intercepted again by this module (use a flag to mark synthetic events)
}
```

Mark synthetic events with a custom integer field to avoid re-processing:
```swift
let kSyntheticEventField = CGEventField(rawValue: 0x48)!  // unused field
event.setIntegerValueField(kSyntheticEventField, value: 1)
// At top of handler: if event.getIntegerValueField(kSyntheticEventField) == 1 { return event }
```

### 7.6 Config schema (keyboard section)

```json
"keyboard": {
  "enabled": true,
  "profiles": [
    {
      "id": "default",
      "name": "Default",
      "simple_remaps": [
        { "from": { "key": "caps_lock" }, "to": { "key": "escape" } },
        { "from": { "key": "right_option" }, "to": { "key": "f18" } }
      ],
      "complex_modifications": [
        {
          "id": "hyper_key",
          "description": "Caps Lock → Hyper (Ctrl+Cmd+Opt+Shift) when held, Escape when tapped",
          "type": "tap_hold",
          "from": { "key": "f18" },
          "tap": { "key": "escape" },
          "hold": { "key": "f18", "modifiers": ["ctrl", "cmd", "option", "shift"] },
          "tap_threshold_ms": 200
        },
        {
          "id": "cmd_tap_escape",
          "description": "Left Cmd alone → Escape",
          "type": "tap_hold",
          "from": { "key": "left_cmd" },
          "tap": { "key": "escape" },
          "hold": { "key": "left_cmd" },
          "tap_threshold_ms": 150
        }
      ],
      "app_specific": [
        {
          "app_bundle_id": "com.googlecode.iterm2",
          "simple_remaps": [
            { "from": { "key": "tab", "modifiers": ["ctrl"] }, "to": { "key": "tab", "modifiers": ["ctrl"] } }
          ]
        }
      ]
    }
  ],
  "active_profile": "default"
}
```

---

## 8. Module: Windows (Rectangle replacement)

### 8.1 Overview

The window module listens for registered global hotkeys and, when triggered, moves and resizes the frontmost window according to the configured action. It does not need to intercept all events — only specific hotkey combinations.

The keyboard module sees all key events first. The window module registers its hotkeys with the keyboard module (or a shared `ShortcutRegistry`), which calls back into the window module when a registered combo is detected.

Alternatively, the window module can use `NSEvent.addGlobalMonitorForEvents(matching: .keyDown)` for hotkey detection, but this approach does not let you suppress the event (the key event still reaches the frontmost app). Using the CGEventTap pipeline and returning `nil` from the callback suppresses the event correctly.

### 8.2 WindowMover

```swift
final class WindowMover {

    /// Get the focused window element from the frontmost application
    func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var windowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &windowRef) == .success else { return nil }
        return (windowRef as! AXUIElement)
    }

    /// Get the current frame of a window
    func getFrame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success else { return nil }

        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posRef as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        return CGRect(origin: position, size: size)
    }

    /// Move and resize a window to a given frame
    func setFrame(_ frame: CGRect, on window: AXUIElement) {
        var pos = frame.origin
        var size = frame.size

        let posValue = AXValueCreate(.cgPoint, &pos)!
        let sizeValue = AXValueCreate(.cgSize, &size)!

        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posValue)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
    }
}
```

**Important AXUIElement quirk**: Some apps (e.g., Terminal) constrain their window sizes to character cell multiples. Setting a frame may not result in exactly the requested frame. This is app-defined behavior and cannot be overridden.

**Frame coordinate system**: AXUIElement uses top-left origin (y increases downward), matching `NSScreen.frame`. However, `NSScreen.visibleFrame` uses bottom-left origin (Quartz coordinates). Always convert:

```swift
func nsScreenToAXFrame(_ rect: CGRect, screen: NSScreen) -> CGRect {
    // NSScreen.frame is in Quartz screen coordinates (bottom-left origin)
    // AXUIElement position is in screen coordinates (top-left origin, main screen relative)
    let mainScreenHeight = NSScreen.screens[0].frame.height
    return CGRect(
        x: rect.minX,
        y: mainScreenHeight - rect.maxY,
        width: rect.width,
        height: rect.height
    )
}
```

### 8.3 Window Actions

All snapping actions are calculated from the screen's `visibleFrame` (excludes menu bar + Dock):

```swift
enum WindowAction: String, CaseIterable, Codable {
    // Halves
    case leftHalf, rightHalf, topHalf, bottomHalf
    // Thirds (horizontal)
    case leftThird, centerThird, rightThird
    // Two thirds
    case leftTwoThirds, rightTwoThirds
    // Quarters / corners
    case topLeft, topRight, bottomLeft, bottomRight
    // Full / near-full
    case maximize, almostMaximize, maximizeHeight
    // Center
    case center, centerThirdVertical
    // Smaller / larger (relative)
    case makeLarger, makeSmaller
    // Multi-display
    case moveToNextDisplay, moveToPreviousDisplay
    // Undo
    case undo
}
```

Frame calculations for each action:

```swift
func targetFrame(for action: WindowAction, on screen: NSScreen) -> CGRect {
    let f = screen.visibleFrame  // Quartz coordinates
    switch action {
    case .leftHalf:
        return CGRect(x: f.minX, y: f.minY, width: f.width / 2, height: f.height)
    case .rightHalf:
        return CGRect(x: f.midX, y: f.minY, width: f.width / 2, height: f.height)
    case .topHalf:
        return CGRect(x: f.minX, y: f.midY, width: f.width, height: f.height / 2)
    case .bottomHalf:
        return CGRect(x: f.minX, y: f.minY, width: f.width, height: f.height / 2)
    case .leftThird:
        return CGRect(x: f.minX, y: f.minY, width: f.width / 3, height: f.height)
    // ... etc
    case .maximize:
        return f
    case .center:
        let w = f.width * 0.75, h = f.height * 0.75
        return CGRect(x: f.midX - w/2, y: f.midY - h/2, width: w, height: h)
    case .makeLarger:
        // Get current frame, expand by ~10% in each direction up to screen bounds
        // ...
    }
}
```

### 8.4 Multi-display support

```swift
func screen(containing window: AXUIElement) -> NSScreen {
    guard let frame = windowMover.getFrame(of: window) else { return NSScreen.main! }
    // Convert AX frame to Quartz coords, find which screen contains the window's center
    let center = CGPoint(x: frame.midX, y: frame.midY)
    return NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main!
}

func nextScreen(after screen: NSScreen) -> NSScreen {
    let screens = NSScreen.screens
    guard let idx = screens.firstIndex(of: screen) else { return screen }
    return screens[(idx + 1) % screens.count]
}
```

`moveToNextDisplay`: get current window frame relative to current screen's visible frame (as a unit-square ratio), apply those ratios to the next screen's visible frame.

### 8.5 Window history (undo)

```swift
final class WindowHistory {
    // Key: the window's AX element description or CGWindowID (obtained via kAXWindowIdentifierAttribute)
    private var stacks: [String: [CGRect]] = [:]
    private let maxDepth = 10

    func push(windowID: String, frame: CGRect) {
        var stack = stacks[windowID] ?? []
        stack.append(frame)
        if stack.count > maxDepth { stack.removeFirst() }
        stacks[windowID] = stack
    }

    func pop(windowID: String) -> CGRect? {
        guard var stack = stacks[windowID], !stack.isEmpty else { return nil }
        let frame = stack.removeLast()
        stacks[windowID] = stack
        return frame
    }
}
```

Before any snap action, push the current frame. The `undo` action pops and restores.

### 8.6 Config schema (windows section)

```json
"windows": {
  "enabled": true,
  "shortcuts": [
    { "action": "left_half",           "key": "left",   "modifiers": ["ctrl", "option"] },
    { "action": "right_half",          "key": "right",  "modifiers": ["ctrl", "option"] },
    { "action": "top_half",            "key": "up",     "modifiers": ["ctrl", "option"] },
    { "action": "bottom_half",         "key": "down",   "modifiers": ["ctrl", "option"] },
    { "action": "maximize",            "key": "return", "modifiers": ["ctrl", "option"] },
    { "action": "center",              "key": "c",      "modifiers": ["ctrl", "option"] },
    { "action": "top_left",            "key": "u",      "modifiers": ["ctrl", "option"] },
    { "action": "top_right",           "key": "i",      "modifiers": ["ctrl", "option"] },
    { "action": "bottom_left",         "key": "j",      "modifiers": ["ctrl", "option"] },
    { "action": "bottom_right",        "key": "k",      "modifiers": ["ctrl", "option"] },
    { "action": "move_to_next_display","key": "right",  "modifiers": ["ctrl", "option", "shift"] },
    { "action": "undo",                "key": "z",      "modifiers": ["ctrl", "option"] }
  ],
  "snap_to_edges": {
    "enabled": false,
    "threshold_px": 20
  },
  "undo_history_depth": 10
}
```

---

## 9. Module: Mouse (Mac Mouse Fix replacement)

### 9.1 Overview

The mouse module intercepts scroll wheel events and extra mouse button events. It does not touch left/right click or cursor movement.

### 9.2 Device Classification (trackpad vs mouse)

macOS tags scroll events with `kCGScrollWheelEventIsContinuous`:
- **Trackpad**: returns `1` (continuous, pixel-precise)
- **Mouse wheel**: returns `0` (discrete, line-based)

The scroll transformer only acts on discrete (mouse) scroll events. Trackpad events are already smooth and should pass through untouched.

```swift
func isTrackpadEvent(_ event: CGEvent) -> Bool {
    return event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
}
```

### 9.3 Smooth Scrolling (ScrollTransformer)

A physical mouse wheel produces a burst of `scrollWheel` events with integer `deltaY` values (typically ±1 to ±3 per notch). The goal is to replace this with smooth, momentum-style scrolling that feels like a trackpad.

**Approach: Event coalescing + animation timer**

1. Intercept raw discrete scroll events — **suppress** them (return `nil`)
2. Accumulate the delta into a velocity register
3. On a `CADisplayLink`-equivalent timer (60fps), emit a fraction of the accumulated velocity as a smooth scroll event, decaying the velocity each frame

```swift
final class ScrollTransformer {
    private var velocityY: CGFloat = 0
    private var velocityX: CGFloat = 0
    private var displayLink: CVDisplayLink?
    private let decayFactor: CGFloat = 0.88  // configurable

    func handle(event: CGEvent) -> CGEvent? {
        guard !isTrackpadEvent(event) else { return event }

        let rawDeltaY = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
        let rawDeltaX = event.getDoubleValueField(.scrollWheelEventDeltaAxis2)

        // Apply speed multiplier and acceleration curve
        let speed = PreferencesStore.shared.config.mouse.scrollSpeed
        velocityY += curve(rawDeltaY) * speed * (naturalScrolling ? 1 : -1)
        velocityX += curve(rawDeltaX) * speed

        ensureDisplayLinkRunning()
        return nil  // suppress original event
    }

    private func emitFrame() {
        guard abs(velocityY) > 0.1 || abs(velocityX) > 0.1 else {
            stopDisplayLink()
            return
        }

        // Emit a synthetic continuous (trackpad-style) scroll event
        let source = CGEventSource(stateID: .hidSystemState)
        if let scrollEvent = CGEvent(scrollWheelEvent2Source: source,
                                     units: .pixel,
                                     wheelCount: 2,
                                     wheel1: Int32(velocityY),
                                     wheel2: Int32(velocityX),
                                     wheel3: 0) {
            scrollEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            scrollEvent.post(tap: .cghidEventTap)
        }

        velocityY *= decayFactor
        velocityX *= decayFactor
    }
}
```

**Acceleration curve** (`ScrollCurve.swift`):

The raw delta from a mouse notch is typically 1 or 3. Map this to a perceived-natural velocity:

```swift
func curve(_ rawDelta: CGFloat) -> CGFloat {
    // Quadratic curve: small deltas → modest speed, large deltas → much faster
    let sign = rawDelta < 0 ? -1.0 : 1.0
    let abs = Swift.abs(rawDelta)
    return sign * (abs + abs * abs * 0.15) * 8.0
}
```

The exact coefficients should be user-tunable via a "scroll speed" slider (0.5x – 3.0x multiplier on top of the curve).

**CVDisplayLink setup** for the animation timer:

```swift
private func ensureDisplayLinkRunning() {
    guard displayLink == nil else { return }
    CVDisplayLinkCreateWithActiveCGDisplays(&displayLink)
    CVDisplayLinkSetOutputCallback(displayLink!, { _, _, _, _, _, context in
        let self_ = Unmanaged<ScrollTransformer>.fromOpaque(context!).takeUnretainedValue()
        self_.emitFrame()
        return kCVReturnSuccess
    }, Unmanaged.passUnretained(self).toOpaque())
    CVDisplayLinkStart(displayLink!)
}
```

### 9.4 Scroll Direction (Natural vs Traditional)

For mouse wheels specifically, natural scrolling (content follows finger) is often preferred differently from trackpad. The system setting applies to both. Conductor can override scroll direction for the mouse independently:

- If system natural scrolling = on and user wants traditional for mouse: multiply `deltaY` by -1
- If system natural scrolling = off and user wants natural for mouse: multiply `deltaY` by -1
- Detect system setting: `UserDefaults(suiteName: "com.apple.universalaccess")?.bool(forKey: "...") ` — actually read from `~/Library/Preferences/.GlobalPreferences.plist` key `com.apple.swipescrolldirection`

```swift
var systemNaturalScrolling: Bool {
    UserDefaults.standard.bool(forKey: "com.apple.swipescrolldirection")
}
```

### 9.5 Button Remapping (ButtonMapper)

Mouse buttons 3+ arrive as `otherMouseDown` / `otherMouseUp` events. The button number is in `CGMouseButton` (`.center` = 2, then 3, 4, 5...).

```swift
func handle(event: CGEvent) -> CGEvent? {
    let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
    guard let mapping = mappings[Int(buttonNumber)] else { return event }
    
    if event.type == .otherMouseDown {
        executeAction(mapping.action)
    }
    return nil  // suppress original button event
}
```

Supported actions:

| Action | Implementation |
|---|---|
| `mission_control` | `CGEvent` with key 160 (F3 with Expose flag), or NSWorkspace |
| `app_expose` | Key event for Mission Control + option |
| `launchpad` | Key event for key 131 |
| `show_desktop` | Simulate F11 / Mission Control shortcut |
| `back` / `forward` | Inject Cmd+[ / Cmd+] |
| `next_tab` / `prev_tab` | Cmd+Shift+] / Cmd+Shift+[ |
| `middle_click` | Pass through (default) |
| `copy` / `paste` | Inject Cmd+C / Cmd+V |
| Custom shortcut | Inject any configured key combo |

### 9.6 Config schema (mouse section)

```json
"mouse": {
  "enabled": true,
  "smooth_scrolling": {
    "enabled": true,
    "speed_multiplier": 1.0,
    "decay_factor": 0.88,
    "acceleration_curve": "natural"
  },
  "scroll_direction": {
    "override_system": true,
    "natural": false
  },
  "button_mappings": [
    { "button": 3, "action": "back" },
    { "button": 4, "action": "forward" }
  ]
}
```

---

## 10. Unified Config Format

Full schema at `~/.config/conductor/config.json`:

```json
{
  "version": 1,
  "keyboard": { ... },
  "windows": { ... },
  "mouse": { ... },
  "general": {
    "launch_at_login": true,
    "show_menu_bar_icon": true,
    "check_for_updates": true
  }
}
```

### Config versioning

The top-level `version` field allows migration. When the app loads a config with `version < current`, run migration transforms before parsing:

```swift
func migrate(config: [String: Any], from version: Int) -> [String: Any] {
    var config = config
    if version < 2 {
        // e.g., rename a key that changed in v2
    }
    return config
}
```

### Default config

`Resources/DefaultConfig.json` is bundled in the app. On first launch (no `~/.config/conductor/config.json` exists), this is copied to the user's config directory. It contains sensible defaults:
- Caps Lock → Escape (simple remap)
- Rectangle's default shortcut set
- Smooth scrolling at 1.0x speed, natural scroll off for mouse

---

## 11. UI Design

### 11.1 Menu Bar

`NSStatusItem` with a 16pt template image (renders correctly in both light/dark menu bar).

Left click → show popover (SwiftUI `NSPopover`).

Popover content (compact, ~280×200px):
```
[Conductor]                        ⚙
─────────────────────────────────
● Keyboard    Default profile
● Windows     12 shortcuts
● Mouse       Smooth scroll on
─────────────────────────────────
  Open Settings...    Quit
```

Each row has an enable/disable toggle. Clicking a row name opens Settings directly to that section.

### 11.2 Settings Window

`Settings {}` SwiftUI scene (opened via `NSApp.sendAction(Selector("showSettingsWindow:"), to: nil, from: nil)` on macOS 13+, or a regular `WindowGroup` opened programmatically).

Navigation: `NavigationSplitView` with sidebar.

Sidebar items:
- General
- Keyboard
- Windows
- Mouse

#### General tab
- Launch at login toggle (`SMAppService.mainApp`)
- Show menu bar icon toggle
- Check for updates
- Export config / Import config buttons
- "Open config file in editor" button

#### Keyboard tab
- Profile selector (+ add / - remove)
- Two sections: Simple Remaps, Complex Modifications
- Simple remaps: table with From/To key pickers, + add row
- Complex modifications: list with enable toggles, expand to see details
- App-specific rules: secondary table scoped to selected app bundle ID
- "Import from Karabiner" button (if karabiner.json is detected)

#### Windows tab
- Shortcut table: Action | Shortcut (editable key recorder cell)
- Key recorder: custom `NSView` wrapping — captures a keyDown event, displays modifiers + key name, saves on click-away
- Snap to edges section with threshold slider
- Undo history depth stepper

#### Mouse tab
- Smooth scrolling toggle
- Speed slider (0.5× to 3.0×) with live preview hint
- Scroll direction toggle (Natural / Traditional, labeled "for mouse only")
- Button mappings table: Button # | Action dropdown

### 11.3 Key Recorder Component

Rectangle, Karabiner, and others all implement this as a custom `NSView`. Implementation:

```swift
class KeyRecorderView: NSView {
    var currentCombo: KeyCombo?
    var onComboChanged: ((KeyCombo?) -> Void)?

    override func keyDown(with event: NSEvent) {
        // Don't pass to responder chain
        let newCombo = KeyCombo(from: event)
        currentCombo = newCombo
        onComboChanged?(newCombo)
        needsDisplay = true
    }
    
    override func flagsChanged(with event: NSEvent) {
        // Show modifier-only state while user is holding
        needsDisplay = true
    }
}
```

Wrap in `NSViewRepresentable` for SwiftUI.

### 11.4 Onboarding

Shown on first launch if permissions are not granted:

```
Welcome to Conductor
─────────────────────────────────
Conductor needs two permissions to work:

[✓] Accessibility          Grant →
    Required to move and resize windows

[✗] Input Monitoring       Grant →
    Required to remap keys and mouse buttons

─────────────────────────────────
[Continue]  (disabled until both granted)
```

After granting both, the "Continue" button enables. Tapping it triggers migration detection.

### 11.5 Migration Screen

```
Import your existing settings?
─────────────────────────────────
We found configs from:

[✓] Karabiner-Elements    (12 rules found)
[✓] Rectangle             (18 shortcuts found)
[✗] Mac Mouse Fix         (not installed)

─────────────────────────────────
[Skip]    [Import Selected]
```

---

## 12. Launch at Login

macOS 13+ approach using `ServiceManagement`:

```swift
import ServiceManagement

final class LoginItemManager {
    static func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Handle: user denied, or service management unavailable
        }
    }

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }
}
```

This requires no helper bundle. The main app itself is registered as a login item. macOS 13+ shows the app in System Settings → General → Login Items with the correct app name and icon, and the user can remove it from there as well.

---

## 13. Migration Tools

### 13.1 Detection

```swift
final class MigrationCoordinator {
    static func detectAvailableImports() -> [MigrationSource] {
        var sources: [MigrationSource] = []

        let karabinerPath = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/karabiner/karabiner.json")
        if FileManager.default.fileExists(atPath: karabinerPath.path) {
            sources.append(.karabiner(karabinerPath))
        }

        let rectPath = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Rectangle/RectangleConfig.json")
        if FileManager.default.fileExists(atPath: rectPath.path) {
            sources.append(.rectangle(rectPath))
        }

        let mmfPath = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/MacMouseFix/config.plist")
        if FileManager.default.fileExists(atPath: mmfPath.path) {
            sources.append(.macMouseFix(mmfPath))
        }

        return sources
    }
}
```

### 13.2 Karabiner Importer

Karabiner's JSON structure:
```json
{
  "profiles": [{
    "simple_modifications": [
      { "from": { "key_code": "caps_lock" }, "to": [{ "key_code": "escape" }] }
    ],
    "complex_modifications": {
      "rules": [
        { "manipulators": [ ... ] }
      ]
    }
  }]
}
```

Import strategy:
- `simple_modifications` → direct map to Conductor `simple_remaps`
- `complex_modifications.rules` → parse each manipulator:
  - Type `basic` with `to_if_alone` + `to_if_held_down` → `tap_hold` complex modification
  - Type `basic` with just `to` → simple remap
  - Unsupported types → log as skipped, don't fail

Key code mapping: Karabiner uses string names (`"caps_lock"`) — map to `CGKeyCode` via `KeyCodes.swift`.

### 13.3 Rectangle Importer

Rectangle's config JSON:
```json
{
  "alternateDefaultShortcuts": false,
  "shortcuts": {
    "leftHalf": { "keyCode": 123, "modifierFlags": 786432 },
    ...
  }
}
```

`modifierFlags` is an `NSEventModifierFlags` raw value. Decompose into individual modifiers:
```swift
let flags = NSEvent.ModifierFlags(rawValue: UInt(modifierFlags))
let mods = [
    flags.contains(.control) ? "ctrl" : nil,
    flags.contains(.option) ? "option" : nil,
    flags.contains(.command) ? "cmd" : nil,
    flags.contains(.shift) ? "shift" : nil,
].compactMap { $0 }
```

Map Rectangle's action names to `WindowAction` enum values (they're mostly the same naming convention).

### 13.4 Mac Mouse Fix Importer

Mac Mouse Fix stores config in a `.plist`. Relevant keys:
- `MFScrollConfig` — scroll speed, smooth scrolling toggle
- `MFButtonConfig` — button mappings array

Parse with `PropertyListDecoder` or `NSDictionary(contentsOf:)`.

---

## 14. Build, Signing & Notarization

### 14.1 Code Signing

- **Team**: personal Apple Developer account (free or paid)
- **Certificate**: Developer ID Application (required for direct distribution outside App Store)
- **App Sandbox**: OFF
- **Hardened Runtime**: ON (required for notarization, even without sandbox)
- Hardened Runtime exceptions needed: none for our use case

### 14.2 Notarization

Required for Gatekeeper to allow the app to run on other Macs. Steps:

```bash
# 1. Archive from Xcode → Product → Archive

# 2. Export with Developer ID signing
# Xcode's Organizer → Distribute App → Developer ID → Export

# 3. Notarize
xcrun notarytool submit Conductor.dmg \
    --apple-id "your@email.com" \
    --team-id "YOURTEAMID" \
    --password "@keychain:AC_PASSWORD" \
    --wait

# 4. Staple
xcrun stapler staple Conductor.dmg
```

Wrap this in a `Makefile` or shell script: `make release`.

### 14.3 DMG creation

Simple DMG with drag-to-Applications install:
```bash
create-dmg \
    --volname "Conductor" \
    --window-pos 200 120 \
    --window-size 600 400 \
    --icon-size 100 \
    --app-drop-link 450 185 \
    "Conductor.dmg" \
    "Conductor.app"
```

Or use `hdiutil` directly without the `create-dmg` tool.

### 14.4 Sparkle (auto-updates)

Integrate [Sparkle 2](https://sparkle-project.org/) for auto-updates:
- Add `Sparkle.framework` via Swift Package Manager
- Host an `appcast.xml` on GitHub Pages or a personal server
- Sign updates with `generate_keys` + `sign_update` (Sparkle's EdDSA signing)
- Add `SUFeedURL` to `Info.plist` pointing to the appcast

---

## 15. Testing Strategy

### 15.1 Unit Tests (no UI, no permissions needed)

**KeyRemapperTests**:
- Test that a simple remap transforms the correct keycode
- Test modifier flag manipulation
- Test that unmatched keys pass through unchanged

**ComplexModificationTests**:
- Test tap-vs-hold state machine transitions
- Test tap threshold timing (mock the clock)
- Test hyper key flag injection
- Test app-specific rule matching by bundle ID

**WindowActionsTests**:
- Test all frame calculations for each `WindowAction`
- Test on various simulated screen sizes and aspect ratios
- Test multi-display next/prev cycle
- Test `nsScreenToAXFrame` coordinate conversion

**ScreenHelperTests**:
- Test `screen(containing:)` with mock frames placed at various positions
- Test edge case: window straddling two screens (should pick the screen with more area)

**ScrollCurveTests**:
- Test that `curve(0)` returns 0
- Test that the curve is monotonically increasing for positive inputs
- Test that natural scroll inversion works
- Test velocity decay convergence (after N frames, velocity should be < threshold)

**ConfigModelTests**:
- Test round-trip encode/decode of full config
- Test migration from version 0 → 1 → current
- Test that missing keys fall back to defaults

### 15.2 Integration Tests

These require the simulator or a real macOS environment with permissions. Mark them with a custom `@RequiresAccessibility` attribute and skip them in CI unless a special flag is set.

- `WindowMoverIntegrationTest`: Open a test window (NSWindow owned by the test), snap it left, verify its frame equals expected.
- `EventBusTest`: Post a synthetic CGEvent, verify the registered module's callback is called.

### 15.3 UI Tests

Xcode UI Tests for:
- Settings window opens from menu bar
- Toggling a module enable/disable updates the menu bar popover status
- Adding a shortcut in the keyboard recorder saves to config
- Onboarding flow navigates correctly

### 15.4 Manual test checklist (run before each release)

- [ ] Caps Lock → Escape (simple remap works)
- [ ] Left Cmd tap → Escape, hold → normal Cmd (complex modification)
- [ ] Ctrl+Option+← → window snaps to left half
- [ ] Ctrl+Option+→ → window snaps to right half
- [ ] Ctrl+Option+Return → window maximizes
- [ ] Ctrl+Option+Z → window undo restores previous position
- [ ] Ctrl+Option+Shift+→ → window moves to next display
- [ ] Scroll wheel smooth on mouse, pass-through on trackpad
- [ ] Scroll speed slider has visible effect
- [ ] Mouse button 3 back / button 4 forward (in Safari)
- [ ] Launch at login toggle persists across reboot
- [ ] Config file updates when settings changed via UI
- [ ] Migration imports Karabiner simple remaps correctly
- [ ] Migration imports Rectangle shortcuts correctly
- [ ] App survives sleep/wake cycle without losing event tap
- [ ] App handles permission revocation gracefully (shows re-grant UI)

---

## 16. Implementation Phases

### Phase 1 — Project skeleton & permissions (Week 1)
- Create Xcode project with correct entitlements and Info.plist
- Implement `AppDelegate` + `NSStatusItem` (hardcoded label, no functionality)
- Implement `PermissionsManager` with real Accessibility + Input Monitoring checks
- Implement `OnboardingView` that blocks until both permissions are granted
- Implement `EventBus.start()` that creates the tap and verifies it works
- Verify: app launches, requests permissions, tap is created successfully

### Phase 2 — Window management (Week 2–3)
- Implement `WindowMover` with `getFrame` and `setFrame`
- Implement all `WindowAction` frame calculations
- Implement `ShortcutRegistry` — map hotkeys to actions using CGEventTap
- Implement `WindowHistory` for undo
- Implement `ScreenHelper` for multi-display
- Implement `WindowSettingsView` with key recorder
- Wire up `PreferencesStore` → `WindowModule`
- Verify: all snap actions work, undo works, multi-display works

### Phase 3 — Mouse (Week 3–4)
- Implement `DeviceClassifier` (trackpad vs mouse detection)
- Implement `ScrollCurve` math
- Implement `ScrollTransformer` with CVDisplayLink animation
- Implement `ButtonMapper` with supported actions
- Implement `MouseSettingsView`
- Wire up config
- Verify: smooth scrolling on mouse, trackpad unaffected, button mappings work

### Phase 4 — Keyboard (Week 4–6)
- Implement `KeyCodes.swift` — full keycode ↔ name table
- Implement `KeyRemapper` — simple substitutions
- Implement `ModificationState` — per-key state machine
- Implement `ComplexModificationEngine` — tap-vs-hold, timing
- Implement `AppFilter` — bundle ID matching
- Implement `KeyboardSettingsView`
- Wire up config and profiles
- Verify: Caps Lock remap, hyper key, Cmd-tap-Escape, app-specific rules

### Phase 5 — Migration & onboarding polish (Week 7)
- Implement `KarabinerImporter`
- Implement `RectangleImporter`
- Implement `MacMouseFixImporter`
- Implement `MigrationView`
- Wire migration into first-launch flow
- Verify: existing configs import correctly

### Phase 6 — Release (Week 8)
- Implement Sparkle update framework
- Write `make release` script (archive → export → notarize → staple → create-dmg)
- Final manual test checklist pass
- Write brief README (usage, where config lives, how to reset)

---

## 17. Key Reference: macOS API Cheatsheet

### CGEventTap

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

### AXUIElement (Window Management)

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

### NSScreen (Multi-display)

```swift
NSScreen.main             // screen with menu bar
NSScreen.screens          // all screens, main first
screen.frame              // full screen bounds (Quartz coordinates, bottom-left origin)
screen.visibleFrame       // minus menu bar and Dock
screen.localizedName      // e.g. "Built-in Retina Display"
```

### ServiceManagement (Login Item)

```swift
import ServiceManagement
SMAppService.mainApp.register()    // throws
SMAppService.mainApp.unregister()  // throws
SMAppService.mainApp.status        // .enabled, .requiresApproval, .notFound, .notRegistered
```

---

*End of build plan. Start with Phase 1 — get the skeleton and permissions flow working before touching any remapping logic.*

---

## Addendum: Strip module (`Conductor/Modules/Strip/`)

Added after the original plan. `StripController` owns one ordered strip per display and moves real
windows (via Accessibility) to match; `StripModule` is the event-bus consumer for its hotkeys, modifier-scroll
and mouse-up. Pure, unit-tested pieces: `StripLayout` (geometry), `StripModel` (ordering/focus),
`SwipeTracker`, `OverviewLayout`. Other parts: `WindowWatcher` (AXObserver per app), `StripAnimator`,
`StripPersistence` (saved layout and restore matching), `Swipe/` (private MultitouchSupport access and
system-gesture conflict checks), `Overview/` (circular overview panel and ScreenCaptureKit previews).
Config lives under `strip` in `config.json` (config version 3); see SETUP.md for behaviour.

---

## Addendum: threading and testability (October 2026)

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
`~/.config/conductor/strip-running` while the strip runs and gathers stranded windows at the next launch
if the file survived.

**Other.** Smooth scrolling decays by elapsed time (`ScrollCurve.advance`) and sends gesture phases.
`PreferencesStore.startWatchingFile()` reloads `config.json` on external edits. Logging uses `os.Logger`
(`Log`). The build uses `SWIFT_STRICT_CONCURRENCY = targeted`.

---

## Addendum: Shelf module plan (`Conductor/Modules/Shelf/`) — October 2026

Status: implemented (October 2026) and documented in SETUP.md; written without a build, so check it compiles and run the manual checklist below. Decisions: the target Mac has no notch and uses external displays, so the
shelf hangs from a **virtual notch**; it holds files, folders, text, URLs and images; files are
**references only** (nothing is copied).

### Behaviour

A temporary holding tray at the top-centre of a display. Drag something toward the top edge and a
notch-shaped tab expands into a tray. Drop to add; drag items out later into any app. Off by default.

- **Virtual notch.** `NotchGeometry` returns a real notch rectangle when `NSScreen.safeAreaInsets.top > 0`
  (from the auxiliary top-left/right areas), otherwise a centred tab of about 200 pt width that hangs
  from the top edge. The collapsed tab is invisible; a thin hot zone at the top-centre of each display
  catches drags, clicks and (optional) hover.
- **Displays.** The tray opens on the display the cursor or drag is on. One panel, moved between displays.
  Per-display on/off, reusing `StripDisplays`. Full-screen apps work through `.fullScreenAuxiliary`.
- **Triggers.** Dragging content near the top-centre (default); click on the hot zone; hover with a
  0.4 s dwell (off by default, to avoid opening it when going for the menu bar); a global shortcut;
  a tile in the menu bar popover. Pause switches triggers off but keeps the items.
- **Panel.** Borderless non-activating `NSPanel` above the menu bar level, same approach as
  `OverviewController`. The SwiftUI shape animates from the tab to the tray.
- **No new permissions.** Global mouse monitors need no Input Monitoring, and drag detection stays
  out of the event tap so ordinary drags pay no cost.

### Items (`ShelfStore`)

Persisted at `~/Library/Application Support/Conductor/Shelf/shelf.json`, not in `config.json`.

| Kind | Stored as |
|---|---|
| File, folder | Bookmark data to the original (follows moves and renames); never copied. Missing targets show greyed out. |
| URL | The URL string and title. |
| Text | Inline, capped at about 100 KB. |
| Image with no source file (browser drags, screenshots) | One PNG under `Shelf/Content/`. The only content Conductor writes, because there is no original to reference. |

Duplicates are ignored (same file ID, same URL, same text). Retention: until quit, one day, or forever.

### Tray actions

Drag out (several at once; optionally remove after drag-out), Quick Look on Space, Reveal in Finder,
Open, Copy, Share/AirDrop, Remove, Clear All. Thumbnails come from `QLThumbnailGenerator`.
Drag-in handles file URLs, `NSFilePromiseReceiver` (browser images), URLs and plain text.

### Config (version 4)

New `shelf` section: `enabled`, `triggers` (drag, click, hover, shortcut), `shortcut`,
`disabledDisplays`, `retention`, `removeAfterDragOut`, `showCountBadge`. Validation currently requires
`version == 3`, so bump to 4 and decode the new section as optional, as the strip section did, and
update `ConfigMigrationTests`.

### UI integration

- `SettingsView.Tab.shelf` with a pane built on `SettingsPage`; the sidebar and popover grid pick it up
  from `Tab.allCases` and `enabledKeyPath` (the popover grid then has five tiles; the last spans the row).
- `AppDelegate` owns a `ShelfController` with `start()`, `stop()` and `update(config:)`, like `StripController`.

### Files

`ShelfController`, `ShelfStore`, `ShelfItem`, `NotchGeometry`, `ShelfLayout`, `DragSessionDetector`,
`ShelfPanel`, `ShelfView`, `ShelfItemView`, `ShelfThumbnails`, `ShelfSettingsView`.

### Tests

Unit tests for `NotchGeometry` (notch and no-notch screens, several displays), `ShelfLayout` (tab, tray
and hot-zone frames), `ShelfStore` (add, dedupe, bookmark resolve, missing files, retention, persistence),
`DragSessionDetector` (state machine with injected pasteboard change counts), and config 3 → 4.

### Phases

1. **Spike:** a panel above the menu bar on an external display; detect a file drag; accept a drop without taking focus.
2. **Core:** store, geometry, panel, drop and list.
3. **Interactions:** drag-out, thumbnails, Quick Look, share, text/URL/image items.
4. **Integration:** triggers, Shelf pane, popover tile, config v4, per-display toggles.
5. **Polish:** animation, full-screen apps, VoiceOver, SETUP.md and this document.

### Risks

- macOS may ask for access when Conductor thumbnails a file in Documents, Desktop or Downloads.
- The tray covers any menu bar items under it while it is open.
- Drag detection relies on the drag pasteboard's change count; the spike has to confirm it is reliable across Finder, browsers and Mail.
- A black tab on a light external menu bar needs a good look; a menu-bar-matching style may be wanted.

### Manual checklist (shelf)

- [ ] Drag a Finder file toward the top centre of an external display: the tray opens under the pointer; drop adds it.
- [ ] Same on a second display; the tray opens on the display the pointer is on.
- [ ] Drag a window by its title bar toward the top: the tray does *not* open.
- [ ] Drag selected text, a link from Safari and an image from a browser: each lands as text, link and image.
- [ ] Drag an item from the tray into Finder, Mail and a text editor.
- [ ] Rename or move an original: the item still opens. Delete it: the item greys out.
- [ ] Quick Look, Show in Finder, Copy, Share and Remove from the context menu.
- [ ] Click the tab, or press ⌃⌥S; click elsewhere to close.
- [ ] Hover trigger opens after the delay and closes when the pointer leaves.
- [ ] Count tab appears with items and disappears when the shelf is empty.
- [ ] Works over a full-screen app and across Spaces; never takes focus from the app in front.
- [ ] Pause Conductor: triggers stop, items stay. Quit and relaunch: items persist per the retention setting.

---

## Addendum: multi-display, lighter defaults, polish, shelf tabs, Drag to Convert — 29 October 2026

### Multi-display fixes (strip)
- Strip windows that would sit mostly on a neighbouring display are parked instead
  (`StripLayout.isMostlyOnOtherDisplays`), so they no longer jump to the other screen.
- Parking falls back to below every display when both bottom corners would cover another display.
- After a display change, macOS's own window moves are ignored (no "touched" windows) and the layout runs
  again a second later. A newly connected display gets an empty strip at once; gestures over an empty
  display do nothing.
- Layouts are saved per display setup (`StripSetups`, `strip-state.json` version 2 with `setup` and
  `setups`); docking again restores each window's display, order and width.

### Config version 5: fewer default shortcuts
- Only halves, quarters, Maximize and Center stay bound. Strip, pause and shelf shortcuts, the Caps Lock /
  ⌘-tap → Escape remaps and the side mouse buttons are unbound (`ConductorConfig.slimDownShortcuts`).
- `StripShortcut.suggested` keeps the old ⌃⌘ set for "Use Suggested Shortcuts".

### Windows
- `SnapCycle`: repeated halves step ½ → ⅔ → ⅓, optionally on to the next display.
- `WindowGlide`: snaps, Maximize, Center and Undo resize once and glide (150 ms; Reduce Motion respected).
- New `windows` keys: `cycle_halves`, `edge_moves_to_next_display`, `animate`, `animation_duration_ms`.

### Feedback and pausing
- `Toast` (UI/Components): brief messages for pin, pause, strip-off displays and failed moves
  (`general.show_toasts`).
- Auto-pause: `general.auto_pause_bundle_ids` (DaVinci Resolve by default) pauses Conductor while that app
  is in front. Manual and automatic pause are tracked separately in `EventBus`; the menu bar icon gets a
  slash.

### Performance
- `EventBus.InputNeeds` builds the tap mask from the settings (left drags, other-button drags, scrolling).
- While paused with no pause shortcut the tap is disabled; keyboard cleaning re-enables it.
- Shelf hover returns early away from the top edge; clipboard and permission timers have tolerance.

### Shelf
- Tabs: Files, Clipboard (`ClipboardHistory`, in memory, concealed types skipped) and Terminal
  (`ShelfTerminal`, SwiftTerm `LocalProcessTerminalView`, login shell, restart button, file drops type
  quoted paths). New screenshots are added via `ScreenshotWatcher` (Spotlight `kMDItemIsScreenCapture`).
- The panel takes the keyboard only while the Terminal tab shows (`ShelfPanel.acceptsKeyboard`).
- Header: icon tabs left of the notch, buttons right; `ShelfLayout.minimumWidth(tab:)` keeps both clear.
- New `shelf` keys: `terminal_enabled`, `clipboard_history`, `clipboard_history_limit`,
  `screenshots_to_shelf`; hover trigger on by default.

### Drag to Convert (`Conductor/Modules/Convert/`)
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

## Addendum: unified bindings (config version 6) — 3 November 2026

Keyboard remaps and rules, window and strip shortcuts, the pause and shelf shortcuts and mouse buttons
and gestures were five different shapes for the same idea. They are now one `InputBinding`
(`Core/Bindings.swift`): a trigger (`key`, `sequence`, `gesture`) and an action (`remap`, `keystroke`,
`tap_hold`, `window`, `strip`, `system`, `pause`, `toggle_shelf`), with `enabled`, `apps` and `label`.

**File.** `config.json` version 6 has a top-level `bindings` list. `windows.shortcuts`,
`strip.shortcuts`, `general.pause_shortcut`, `shelf.shortcut`, `mouse.button_mappings`,
`mouse.gesture_mappings` and `keyboard.profiles` are no longer written (each section's `encode(to:)`
leaves them out). The JSON shape is hand-written in `Bindings.swift`; SETUP.md documents it. Older files
decode through the old fields, then `PreferencesStore.decode` only bumps the version. Keyboard profiles are
gone: the active profile is kept.

**Runtime.** The modules are unchanged. The old per-module fields stay in memory as a projection of the
bindings, so `KeyboardModule`, `ComplexModificationEngine`, `WindowModule`, `StripModule`, `ButtonMapper`
and the importers read and write what they always did. `ConductorConfig.bindings` reads that projection as
one list (`projectedBindings` plus `disabledBindings`); assigning to it calls `applyBindings`, which
rebuilds the module fields from the enabled bindings and keeps switched-off ones, and ones no module can
run, in `disabledBindings`. `ConductorConfig.encode` writes `bindings`; `init(from:)` applies it when the
key is present. Ids carry a prefix when projected (`remap:`, `app:`, `complex:`) and `applyBindings`
strips it, so ids do not grow on each pass.

**Mapping.** Tap-hold is one binding (`key` → `tap_hold`). A mouse gesture with several filled slots is
one binding per slot. A key that triggers a system action is stored as a keyboard-triggered click gesture.
A switched-off binding cannot be stored in the module fields (window and strip shortcuts have no
`enabled`), which is why `disabledBindings` exists.

**UI.** New Shortcuts pane (`UI/Settings/ShortcutsSettingsView.swift`: list, filters, search, switch per
row, `InputBindingEditor`). The Keyboard pane keeps only the module switch and Keyboard Cleaning. The
Windows, Strip, Shelf, General and Mouse panes still edit the module fields directly, which is the same
data. Settings tabs are ⌘1…⌘7.

**Not done.** The engines still read the per-module projection. A later step could have a single router
match triggers against the binding list and call the owning module; the tap-hold engine and the mouse
gesture state machine are why that was left alone. `inputWarnings` still enumerates the sources by hand.

**Tests.** `BindingsTests` (conversion both ways, ids, switched-off bindings, JSON shape, hand-written
files) and new cases in `ConfigMigrationTests` (version 5 → 6, profiles, file contents). The two strip
shortcut migration tests now build a version 5 file by hand because the encoder no longer writes the old
field. Written without a build: run the tests before relying on any of it.

---

## Addendum: motion overhaul — 4 November 2026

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

## Addendum: Liquid Glass — 4 November 2026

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

## Plan: actions everywhere, PDF merge, OCR, converting on the shelf, `conductor://` links — 4 November 2026

Status: implemented 4 November 2026 (phase 2, then 1, 3 and 4), without a build. Differences from the plan:
the keyboard-triggered mouse mappings now read back as plain key triggers (`.key`), and a key bound to
pressing another key, a system action or Grab Text runs through them; images on the shelf with no original
file are copied to Downloads before converting; selected items cannot yet be dragged out together;
clearing the selection by clicking empty space may not register over the scroll view.

### Phase 1 — any trigger runs any action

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

### Phase 2 — PDF merge and OCR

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
  bar popover, and `conductor://grab-text` in phase 4.
- Settings (Shelf › Drag to Convert, renamed **Convert and Text**): `convert.ocr_languages` (empty means
  automatic), `convert.ocr_keep_line_breaks` (default on). Optional keys, no config version bump.
- Permission: Screen Recording, which the overview already asks for. Without it, `screencapture` returns
  only the desktop background; detect an image with no text and point to the setting.

**Tests.** Merge page counts and order (PDFs and images, generated in the test), output naming, merge
offered only for two or more mergeable files; OCR on a rendered image of known text; QR payload from a
generated code (`CIQRCodeGenerator`).

### Phase 3 — converting inside the shelf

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

### Phase 4 — `conductor://` links

- **Registering.** `CFBundleURLTypes` in `project.yml` (`info.properties`): scheme `conductor`, name
  `com.conductor.Conductor`. `AppDelegate.application(_:open:)` passes each URL to `LinkRouter`.
- **Routes** (`LinkCommand`, a pure parser, unit-tested). Action names are the raw values with `_` as
  `-`:
  - `window/<action>`: `conductor://window/left-half`, `…/maximize`, `…/next-display`
  - `strip/<action>`: `conductor://strip/overview`, `…/focus-left`
  - `system/<action>`: `conductor://system/mission-control`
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
  - Routes that read or write files (`shelf/add?file=`, `convert`, `merge`) ask first in a Conductor
    alert that names the files. Setting *Allow links to use files without asking*, off by default.
  - No route runs shell commands, now or later.
  - Setting *Respond to conductor:// links* (on by default). Every link is logged (`Log.links`).
  - Unknown or malformed links show a toast and do nothing.
- **UI.** **Copy Link** on each Shortcuts row and in the action picker; a **Links** section in SETUP.md
  listing every route.
- **Later.** App Intents for the Shortcuts app and Spotlight, which can take inputs and return results
  (such as the recognised text).

**Tests.** `LinkCommand` parsing for every route, bad paths and unknown actions, `_`/`-` names, repeated
`file` parameters, percent-encoded paths; safety tier per route.

### New and changed files (all phases)

New: `Core/ActionRunner.swift`, `Core/SystemActions.swift`, `Modules/Convert/TextGrabber.swift`,
`Modules/Convert/MergeWindow.swift`, `Core/LinkRouter.swift`, tests `ActionRunnerTests`,
`MergeTests`, `TextGrabberTests`, `ShelfSelectionTests`, `LinkCommandTests`.
Changed: `Bindings.swift`, `ConfigModel.swift` (`ComplexModification.action`, new optional settings),
`ButtonMapper.swift`, `ComplexModificationEngine.swift`, `WindowModule.swift`, `ConvertFormats.swift`,
`FileConverter.swift`, `ConvertController.swift`, `ShelfModel.swift`, `ShelfView.swift`, `ShelfStore.swift`,
`ShortcutsSettingsView.swift`, `ShelfSettingsView.swift`, `MenuBarPopoverView.swift`, `AppDelegate.swift`,
`project.yml`, SETUP.md.


## Addendum: one Input pane, and a cleanup (Nov 2026)

**Settings.** Keyboard, Mouse and Windows are no longer separate panes. The sidebar is General, Input,
Strip, Shelf (⌘1–⌘4). Input (`InputSettingsView`, in `SettingsView.swift`) has two pages: Shortcuts
(the binding list, `ShortcutsSettingsView`) and Options, one form with a `ModuleSwitchSection` per
module followed by its settings (`KeyboardSettingsView`, `MouseSettingsView`, `WindowSettingsView`
are now section content, not pages). `ConductorModule` lists the five switchable modules for the menu
bar tiles and the switches; `SettingsView.Tab` is only the panes. `SettingsRouter.open(_:)`,
`open(pane:)` and `showShortcuts(_:)` route there, so old `conductor://settings/keyboard|mouse|windows|shortcuts`
links still work. Menu bar tile counts now read `bindings` instead of the old keyboard profile.

**Cleanup.** Removed the old per-pane shortcut recorders (`ShortcutRowView`, Windows/Strip shortcut rows,
the Mouse pane's gesture editor) and unused helpers (`glassGroup`, `stopPolling`, `hasUnclaimed`,
`decayedVelocity`, `Adjustments.isIdentity`, `MouseGestureMapping.triggerDisplayName`). Fixed the
compiler's concurrency and capture warnings. `StableHostingView` (in `DesignSystem.swift`) hosts the
shelf, toast and convert ring and defers constraint requests made mid-pass, which fixed the shelf crash.


---

> **Note (Nov 2026):** the audit changes (display ids, Caps Lock via F18, spatial display moves, input
> pipeline) were written without a compiler or test run. Treat this document's behaviour descriptions as
> unverified until the project has been built and `xcodebuild test` passes.

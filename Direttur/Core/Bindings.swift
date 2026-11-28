import Foundation
import CoreGraphics

// MARK: - Unified bindings
//
// An InputBinding says "when this trigger happens, run this action". `config.json` (version 6) stores
// every shortcut, remap, rule and mouse mapping as one `bindings` list.
//
// The settings still keep per-module fields (`windows.shortcuts`, the keyboard profile,
// `mouse.gestureMappings`…) that the settings screens and importers edit. They are a projection of the
// bindings: `DiretturConfig.bindings` reads them as one list, and assigning to it rebuilds them.
//
// At run time, plain key shortcuts (window, strip, system, key press, pause, shelf, grab text) do not
// read those fields: `ShortcutTable.compile` turns the enabled bindings into one table, and
// `ShortcutRouter` / `EventBus` match keys against it. Only the stateful engines still read module
// fields: the key remapper and tap-hold/sequence engine (keyboard profile) and the button mapper
// (`mouse.gestureMappings`, mouse buttons only).

/// Which part of Direttur runs a binding's action. A binding is inert while its module is off.
enum BindingModule: String, Codable, CaseIterable {
    case keyboard, windows, strip, mouse, shelf, general
}

/// Where a gesture starts: an extra mouse button, or a keyboard key (with modifiers).
enum GestureSource: Equatable {
    case mouseButton(Int)
    case key(KeySpec)
}

/// What the pointer does after the gesture starts. `click` and `hold` need no movement.
enum GestureDirection: String, Codable, CaseIterable {
    case click, hold, left, right, up, down

    var displayName: String {
        switch self {
        case .click: return "Click"
        case .hold: return "Hold"
        case .left: return "Drag Left"
        case .right: return "Drag Right"
        case .up: return "Drag Up"
        case .down: return "Drag Down"
        }
    }
}

enum BindingTrigger: Equatable {
    /// A key or combo is pressed.
    case key(KeySpec)
    /// The keys are pressed one after another within the window.
    case sequence([KeySpec], windowMs: Int)
    /// A mouse button or key gesture.
    case gesture(GestureSource, GestureDirection, dragThresholdPx: Double)
}

enum BindingAction: Equatable {
    /// Rewrites the key press itself, so later stages (window shortcuts and so on) see the new key.
    case remap(KeySpec)
    /// Sends a key press without rewriting the original; the injected keys skip later stages.
    case keystroke(KeySpec)
    /// One key, two behaviours: `tap` when pressed alone, `hold` while it is held or combined.
    case tapHold(tap: KeySpec, hold: KeySpec, thresholdMs: Int)
    case window(WindowAction)
    case strip(StripAction)
    /// The mouse module's built-in actions (Mission Control, Back, Next Space, scroll…).
    case system(MouseButtonAction)
    case pause
    case toggleShelf
    /// Copies the text (or QR code) in a part of the screen you select.
    case grabText
}

extension BindingAction {
    /// What the action does, for lists, menus and warnings.
    var title: String {
        switch self {
        case .remap(let spec): return "Remap to \(spec.displayString)"
        case .keystroke(let spec): return "Press \(spec.displayString)"
        case .tapHold(let tap, let hold, _): return "Tap: \(tap.displayString) · Hold: \(hold.displayString)"
        case .window(let action): return action.displayName
        case .strip(let action): return action.displayName
        case .system(let action): return action.displayName
        case .pause: return "Pause Direttur"
        case .toggleShelf: return "Toggle Shelf"
        case .grabText: return "Grab Text from Screen"
        }
    }

    /// Actions any trigger can run (through `ActionRunner`). Remap and tap-or-hold only make sense on a key.
    var runsAnywhere: Bool {
        switch self {
        case .remap, .tapHold: return false
        case .keystroke, .window, .strip, .system, .pause, .toggleShelf, .grabText: return true
        }
    }

    /// Actions that are stored as a keyboard-triggered gesture in `mouse.gestureMappings` when their trigger
    /// is a key press. (Window and strip actions, pause and the shelf have their own settings fields.) At
    /// run time every one of these key shortcuts is an entry in `ShortcutTable`, not a gesture.
    var runsFromKeyPress: Bool {
        switch self {
        case .keystroke, .system, .grabText: return true
        case .remap, .tapHold, .window, .strip, .pause, .toggleShelf: return false
        }
    }
}

struct InputBinding: Identifiable, Equatable, Codable {
    var id: String
    var enabled: Bool = true
    var trigger: BindingTrigger
    var action: BindingAction
    /// Bundle ids this applies to ("com.example.*" works). Empty means everywhere.
    var apps: [String] = []
    /// A short name for the editor, such as a rule's description.
    var label: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, enabled, trigger, action, apps, label
    }

    /// The module that owns this binding, which decides whether it is active.
    var module: BindingModule {
        switch action {
        case .window: return .windows
        case .strip: return .strip
        case .system: return .mouse
        case .toggleShelf: return .shelf
        case .pause, .grabText: return .general
        case .remap, .keystroke, .tapHold:
            if case .gesture = trigger { return .mouse }
            return .keyboard
        }
    }

    /// The key combo that fires this binding, for triggers that are a plain key press.
    var keyCombo: HotkeyParser.Combo? {
        if case .key(let spec) = trigger { return HotkeyParser.Combo(keySpec: spec) }
        return nil
    }

    /// Every key named anywhere in the binding, for validation.
    var keySpecs: [KeySpec] {
        var specs: [KeySpec] = []
        switch trigger {
        case .key(let spec): specs.append(spec)
        case .sequence(let keys, _): specs.append(contentsOf: keys)
        case .gesture(let source, _, _):
            if case .key(let spec) = source { specs.append(spec) }
        }
        switch action {
        case .remap(let spec), .keystroke(let spec): specs.append(spec)
        case .tapHold(let tap, let hold, _): specs.append(contentsOf: [tap, hold])
        case .window, .strip, .system, .pause, .toggleShelf, .grabText: break
        }
        return specs
    }
}

extension InputBinding {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let trigger = try c.decode(BindingTrigger.self, forKey: .trigger)
        let action = try c.decode(BindingAction.self, forKey: .action)
        let apps = try c.decodeIfPresent([String].self, forKey: .apps) ?? []
        let label = try c.decodeIfPresent(String.self, forKey: .label)
        self.init(id: id, enabled: enabled, trigger: trigger, action: action, apps: apps, label: label)
    }
}

// MARK: - JSON shape
//
//   { "id": "…", "enabled": true, "apps": ["com.apple.Terminal"], "label": "…",
//     "trigger": { "type": "key", "key": "caps_lock", "modifiers": [] },
//     "action":  { "type": "remap", "key": "escape", "modifiers": [] } }
//
// trigger types: key, sequence (keys, window_ms), gesture (button or key+modifiers, direction, drag_threshold_px)
// action types:  remap, keystroke, tap_hold (tap, hold, threshold_ms), window, strip, system (action),
//                pause, toggle_shelf

/// A key written inline in a trigger or action (`"key": …, "modifiers": […]`); modifiers may be left out.
private func readInlineKeySpec<K: CodingKey>(_ c: KeyedDecodingContainer<K>, key: K, modifiers: K) throws -> KeySpec {
    KeySpec(key: try c.decode(String.self, forKey: key),
            modifiers: try c.decodeIfPresent([String].self, forKey: modifiers) ?? [])
}

extension BindingTrigger: Codable {
    private enum Keys: String, CodingKey {
        case type, key, modifiers, keys, button, direction
        case windowMs = "window_ms"
        case dragThresholdPx = "drag_threshold_px"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "key":
            self = .key(try readInlineKeySpec(c, key: .key, modifiers: .modifiers))
        case "sequence":
            let keys = try c.decode([KeySpec].self, forKey: .keys)
            let windowMs = try c.decodeIfPresent(Int.self, forKey: .windowMs) ?? 750
            self = .sequence(keys, windowMs: windowMs)
        case "gesture":
            let source: GestureSource
            if let button = try c.decodeIfPresent(Int.self, forKey: .button) {
                source = .mouseButton(button)
            } else {
                source = .key(try readInlineKeySpec(c, key: .key, modifiers: .modifiers))
            }
            let direction = try c.decodeIfPresent(GestureDirection.self, forKey: .direction) ?? .click
            let threshold = try c.decodeIfPresent(Double.self, forKey: .dragThresholdPx) ?? 24
            self = .gesture(source, direction, dragThresholdPx: threshold)
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c,
                                                   debugDescription: "Unknown trigger type \(type)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .key(let spec):
            try c.encode("key", forKey: .type)
            try c.encode(spec.key, forKey: .key)
            try c.encode(spec.modifiers, forKey: .modifiers)
        case .sequence(let keys, let windowMs):
            try c.encode("sequence", forKey: .type)
            try c.encode(keys, forKey: .keys)
            try c.encode(windowMs, forKey: .windowMs)
        case .gesture(let source, let direction, let threshold):
            try c.encode("gesture", forKey: .type)
            switch source {
            case .mouseButton(let button):
                try c.encode(button, forKey: .button)
            case .key(let spec):
                try c.encode(spec.key, forKey: .key)
                try c.encode(spec.modifiers, forKey: .modifiers)
            }
            try c.encode(direction, forKey: .direction)
            try c.encode(threshold, forKey: .dragThresholdPx)
        }
    }
}

extension BindingAction: Codable {
    private enum Keys: String, CodingKey {
        case type, key, modifiers, action, tap, hold
        case thresholdMs = "threshold_ms"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "remap":
            self = .remap(try readInlineKeySpec(c, key: .key, modifiers: .modifiers))
        case "keystroke":
            self = .keystroke(try readInlineKeySpec(c, key: .key, modifiers: .modifiers))
        case "tap_hold":
            let tap = try c.decode(KeySpec.self, forKey: .tap)
            let hold = try c.decode(KeySpec.self, forKey: .hold)
            let threshold = try c.decodeIfPresent(Int.self, forKey: .thresholdMs) ?? 200
            self = .tapHold(tap: tap, hold: hold, thresholdMs: threshold)
        case "window":
            self = .window(try c.decode(WindowAction.self, forKey: .action))
        case "strip":
            self = .strip(try c.decode(StripAction.self, forKey: .action))
        case "system":
            self = .system(try c.decode(MouseButtonAction.self, forKey: .action))
        case "pause":
            self = .pause
        case "toggle_shelf":
            self = .toggleShelf
        case "grab_text":
            self = .grabText
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c,
                                                   debugDescription: "Unknown action type \(type)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .remap(let spec):
            try c.encode("remap", forKey: .type)
            try c.encode(spec.key, forKey: .key)
            try c.encode(spec.modifiers, forKey: .modifiers)
        case .keystroke(let spec):
            try c.encode("keystroke", forKey: .type)
            try c.encode(spec.key, forKey: .key)
            try c.encode(spec.modifiers, forKey: .modifiers)
        case .tapHold(let tap, let hold, let threshold):
            try c.encode("tap_hold", forKey: .type)
            try c.encode(tap, forKey: .tap)
            try c.encode(hold, forKey: .hold)
            try c.encode(threshold, forKey: .thresholdMs)
        case .window(let action):
            try c.encode("window", forKey: .type)
            try c.encode(action, forKey: .action)
        case .strip(let action):
            try c.encode("strip", forKey: .type)
            try c.encode(action, forKey: .action)
        case .system(let action):
            try c.encode("system", forKey: .type)
            try c.encode(action, forKey: .action)
        case .pause:
            try c.encode("pause", forKey: .type)
        case .toggleShelf:
            try c.encode("toggle_shelf", forKey: .type)
        case .grabText:
            try c.encode("grab_text", forKey: .type)
        }
    }
}

// MARK: - Config <-> bindings

extension DiretturConfig {

    func isEnabled(_ module: BindingModule) -> Bool {
        switch module {
        case .keyboard: return keyboard.enabled
        case .windows: return windows.enabled
        case .strip: return strip.enabled
        case .mouse: return mouse.enabled
        case .shelf: return shelf.enabled
        case .general: return true
        }
    }

    /// Every shortcut, remap, rule and mouse mapping as one flat list, switched-off ones included.
    /// Assigning rebuilds the module settings: enabled bindings go to the module that runs them,
    /// switched-off ones are kept in `disabledBindings`.
    var bindings: [InputBinding] {
        get { projectedBindings + disabledBindings }
        set { applyBindings(newValue) }
    }

    /// The bindings the module settings currently express, in a fixed order (keyboard, windows,
    /// strip, pause and shelf, mouse). Only the active keyboard profile is read.
    var projectedBindings: [InputBinding] {
        var out: [InputBinding] = []

        if let profile = keyboard.currentProfile {
            for remap in profile.simpleRemaps {
                out.append(InputBinding(id: "remap:\(remap.id)", enabled: remap.enabled,
                                        trigger: .key(remap.from), action: .remap(remap.to)))
            }
            for group in profile.appSpecific {
                for remap in group.simpleRemaps {
                    out.append(InputBinding(id: "app:\(remap.id)", enabled: remap.enabled,
                                            trigger: .key(remap.from), action: .remap(remap.to),
                                            apps: [group.appBundleId]))
                }
            }
            for rule in profile.complexModifications {
                switch rule.type {
                case .tapHold:
                    if let tap = rule.tap, let hold = rule.hold {
                        out.append(InputBinding(id: "complex:\(rule.id)", enabled: rule.enabled,
                                                trigger: .key(rule.from),
                                                action: .tapHold(tap: tap, hold: hold, thresholdMs: rule.tapThresholdMs),
                                                label: rule.description))
                    }
                case .sequence:
                    if let keys = rule.sequence, !keys.isEmpty,
                       let action = rule.action ?? rule.tap.map({ BindingAction.keystroke($0) }) {
                        out.append(InputBinding(id: "complex:\(rule.id)", enabled: rule.enabled,
                                                trigger: .sequence(keys, windowMs: rule.sequenceWindowMs ?? 750),
                                                action: action, label: rule.description))
                    }
                }
            }
        }

        for shortcut in windows.shortcuts {
            out.append(InputBinding(id: "window:\(shortcut.id)",
                                    trigger: .key(KeySpec(key: shortcut.key, modifiers: shortcut.modifiers)),
                                    action: .window(shortcut.action)))
        }
        for shortcut in strip.shortcuts {
            let mods = shortcut.modifiers.joined()
            out.append(InputBinding(id: "strip:\(shortcut.action.rawValue)-\(shortcut.key)-\(mods)",
                                    trigger: .key(KeySpec(key: shortcut.key, modifiers: shortcut.modifiers)),
                                    action: .strip(shortcut.action)))
        }

        if let pause = general.pauseShortcut {
            out.append(InputBinding(id: "pause", trigger: .key(pause), action: .pause))
        }
        if let shortcut = shelf.shortcut {
            out.append(InputBinding(id: "shelf", trigger: .key(shortcut), action: .toggleShelf))
        }

        // Gestures win; the old one-action-per-button list only counts when there are none
        // (the same rule ButtonMapper.update applies).
        let gestures = mouse.gestureMappings.isEmpty
            ? mouse.buttonMappings.map { MouseGestureMapping(button: $0.button, clickAction: $0.action) }
            : mouse.gestureMappings
        for mapping in gestures {
            if let code = mapping.triggerKeyCode {
                // A key that runs an action (a system action, or pressing another key). Only its click
                // can fire: hold and drags need a real mouse button.
                guard let name = KeyCodes.name(for: CGKeyCode(code)),
                      let action = mapping.resolvedAction(.click) else { continue }
                out.append(InputBinding(id: "mouse:\(mapping.triggerID):click",
                                        trigger: .key(KeySpec(key: name, modifiers: mapping.triggerModifiers ?? [])),
                                        action: action))
                continue
            }
            for direction in GestureDirection.allCases {
                guard let action = mapping.resolvedAction(direction) else { continue }
                out.append(InputBinding(id: "mouse:\(mapping.triggerID):\(direction.rawValue)",
                                        trigger: .gesture(.mouseButton(mapping.button), direction,
                                                          dragThresholdPx: mapping.dragThresholdPx),
                                        action: action))
            }
        }

        return out
    }

    /// Puts an action in a gesture's slot: system actions in the built-in slots, anything else alongside.
    static func assign(_ action: BindingAction, to direction: GestureDirection, of mapping: inout MouseGestureMapping) {
        guard case .system(let system) = action else {
            mapping.extraActions[direction] = action
            return
        }
        mapping.extraActions[direction] = nil
        switch direction {
        case .click: mapping.clickAction = system
        case .hold: mapping.holdAction = system
        case .left: mapping.leftAction = system
        case .right: mapping.rightAction = system
        case .up: mapping.upAction = system
        case .down: mapping.downAction = system
        }
    }

    /// Removes the id prefix that `projectedBindings` adds, so a binding's id does not grow each time
    /// it goes through the module settings and back.
    static func strippedBindingID(_ id: String) -> String {
        for prefix in ["remap:", "app:", "complex:"] where id.hasPrefix(prefix) {
            return String(id.dropFirst(prefix.count))
        }
        return id
    }

    /// Rebuilds the module settings from a binding list. Anything the modules cannot express (such as
    /// a window action on a mouse gesture) is kept, switched off, in `disabledBindings`.
    mutating func applyBindings(_ list: [InputBinding]) {
        var profile = KeyboardProfile()
        var appGroups: [AppSpecificRules] = []
        var windowShortcuts: [WindowShortcut] = []
        var stripShortcuts: [StripShortcut] = []
        var pause: KeySpec?
        var shelfShortcut: KeySpec?
        var gestures: [MouseGestureMapping] = []
        var kept: [InputBinding] = []

        // The mapping that already exists for this source, or a new one.
        func gestureIndex(for source: GestureSource, threshold: Double) -> Int {
            switch source {
            case .mouseButton(let button):
                if let i = gestures.firstIndex(where: { $0.triggerKeyCode == nil && $0.button == button }) {
                    gestures[i].dragThresholdPx = threshold
                    return i
                }
                var created = MouseGestureMapping(button: button)
                created.dragThresholdPx = threshold
                gestures.append(created)
            case .key(let spec):
                let code = Int(spec.keyCode)
                let flags = CGEventFlags(modifierStrings: spec.modifiers)
                if let i = gestures.firstIndex(where: {
                    $0.triggerKeyCode == code && CGEventFlags(modifierStrings: $0.triggerModifiers ?? []) == flags
                }) {
                    return i
                }
                var created = MouseGestureMapping(button: 0, triggerKeyCode: code, triggerModifiers: spec.modifiers)
                created.dragThresholdPx = threshold
                gestures.append(created)
            }
            return gestures.count - 1
        }

        for binding in list {
            guard binding.enabled else { kept.append(binding); continue }
            let ruleID = Self.strippedBindingID(binding.id)
            var handled = true

            switch (binding.trigger, binding.action) {
            case (.key(let from), .remap(let to)):
                if binding.apps.isEmpty {
                    profile.simpleRemaps.append(SimpleRemap(id: ruleID, from: from, to: to))
                } else {
                    for app in binding.apps {
                        let remapID = binding.apps.count > 1 ? "\(ruleID)@\(app)" : ruleID
                        let remap = SimpleRemap(id: remapID, from: from, to: to)
                        if let i = appGroups.firstIndex(where: { $0.appBundleId == app }) {
                            appGroups[i].simpleRemaps.append(remap)
                        } else {
                            appGroups.append(AppSpecificRules(id: "app-\(app)", appBundleId: app, simpleRemaps: [remap]))
                        }
                    }
                }

            case (.key(let from), .tapHold(let tap, let hold, let threshold)):
                profile.complexModifications.append(ComplexModification(
                    id: ruleID, description: binding.label ?? "", type: .tapHold,
                    from: from, tap: tap, hold: hold, tapThresholdMs: threshold))

            case (.sequence(let keys, let windowMs), .keystroke(let output)):
                guard let first = keys.first else { handled = false; break }
                profile.complexModifications.append(ComplexModification(
                    id: ruleID, description: binding.label ?? "", type: .sequence,
                    from: first, tap: output, sequence: keys, sequenceWindowMs: windowMs))

            case (.sequence(let keys, let windowMs), let action) where action.runsAnywhere:
                guard let first = keys.first else { handled = false; break }
                profile.complexModifications.append(ComplexModification(
                    id: ruleID, description: binding.label ?? "", type: .sequence,
                    from: first, sequence: keys, sequenceWindowMs: windowMs, action: action))

            case (.key(let spec), .window(let action)):
                windowShortcuts.append(WindowShortcut(action: action, key: spec.key, modifiers: spec.modifiers))

            case (.key(let spec), .strip(let action)):
                stripShortcuts.append(StripShortcut(action: action, key: spec.key, modifiers: spec.modifiers))

            // There is one pause key and one shelf key; a second one is kept, switched off.
            case (.key(let spec), .pause) where pause == nil:
                pause = spec

            case (.key(let spec), .toggleShelf) where shelfShortcut == nil:
                shelfShortcut = spec

            case (.key(let spec), let action) where action.runsFromKeyPress:
                // A key that runs a system action, presses another key or grabs text is handled like a
                // keyboard-triggered click gesture (in the mouse module, after the keyboard rules).
                guard KeyCodes.code(for: spec.key) != nil else { kept.append(binding); continue }
                let i = gestureIndex(for: .key(spec), threshold: 24)
                // One action per key; a second one is kept, switched off.
                if gestures[i].resolvedAction(.click) != nil { handled = false; break }
                Self.assign(action, to: .click, of: &gestures[i])

            case (.gesture(.key(let spec), .click, _), let action) where action.runsAnywhere:
                // Written by an earlier version: the same as a key trigger.
                guard KeyCodes.code(for: spec.key) != nil else { kept.append(binding); continue }
                let i = gestureIndex(for: .key(spec), threshold: 24)
                if gestures[i].resolvedAction(.click) != nil { handled = false; break }
                Self.assign(action, to: .click, of: &gestures[i])

            case (.gesture(.mouseButton(let button), let direction, let threshold), let action) where action.runsAnywhere:
                let i = gestureIndex(for: .mouseButton(button), threshold: threshold)
                // One action per button and direction; a second one is kept, switched off.
                if gestures[i].resolvedAction(direction) != nil { handled = false; break }
                Self.assign(action, to: direction, of: &gestures[i])

            default:
                handled = false
            }

            if !handled {
                var inert = binding
                inert.enabled = false
                kept.append(inert)
            }
        }

        profile.appSpecific = appGroups
        keyboard.profiles = [profile]
        keyboard.activeProfile = profile.id
        windows.shortcuts = windowShortcuts
        strip.shortcuts = stripShortcuts
        general.pauseShortcut = pause
        shelf.shortcut = shelfShortcut
        mouse.buttonMappings = []
        mouse.gestureMappings = gestures
        disabledBindings = kept
    }
}

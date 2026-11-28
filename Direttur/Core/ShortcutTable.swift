import CoreGraphics
import Foundation

/// The one compiled table of plain key shortcuts: every enabled binding whose trigger is a key
/// press and whose action does not rewrite the keyboard. That is `window`, `strip`, `system`,
/// `keystroke`, `toggle_shelf` and `grab_text`, plus `pause`, which is kept apart (see `pauseCombos`).
///
/// Remaps, tap-hold, key sequences and mouse-button gestures are stateful engines and stay in the
/// keyboard and mouse modules. The table is immutable: when the configuration changes a new one is
/// compiled and swapped in whole (see `ShortcutRouter.update`), so the input thread never sees a
/// half-built table.
struct ShortcutTable: Equatable {

    /// A key and its modifiers, normalised to `CGEventFlags.standardModifiers`, so a combo built from
    /// the config compares equal to one built from a live event.
    typealias ComboKey = HotkeyParser.Combo

    /// What happens when the key is held down and the system sends key-downs again.
    enum RepeatPolicy: Equatable {
        /// The action runs for the first key-down only (the repeats are swallowed).
        case once
        /// Every repeat runs the action: the step-wise window actions (grow, shrink, nudge) and moving along the strip.
        case whileHeld
    }

    struct Entry: Equatable {
        /// The binding this came from (for conflict reports).
        let bindingID: String
        let action: BindingAction
        /// Bundle ids the shortcut is limited to ("com.example.*" works). Empty means everywhere.
        let apps: [String]
        let repeatPolicy: RepeatPolicy

        /// Whether the shortcut applies while the app with this bundle id is in front. The bundle id is only
        /// looked up when the shortcut is limited to some apps.
        func applies(toApp bundleID: @autoclosure () -> String?) -> Bool {
            if apps.isEmpty { return true }
            guard let bundleID = bundleID() else { return false }
            return apps.contains { AppFilter.matches(bundleId: bundleID, pattern: $0) }
        }
    }

    /// Two bindings on the same key combo: the first (see `compile`) is kept, the other never runs.
    struct Conflict: Equatable {
        let combo: ComboKey
        let keptBindingID: String
        let keptTitle: String
        let droppedBindingID: String
        let droppedTitle: String

        var message: String {
            "\(combo.displayString): ‘\(droppedTitle)’ is shadowed by ‘\(keptTitle)’."
        }
    }

    /// Shortcuts the router runs, by key combo. Never contains a pause combo.
    private(set) var entries: [ComboKey: Entry] = [:]
    /// Combos that pause and resume Direttur. `EventBus` listens for them before any module and even
    /// while paused, so they are not in `entries`.
    private(set) var pauseCombos: Set<ComboKey> = []
    /// Bindings that lost their combo to an earlier one, in the order they were found.
    private(set) var conflicts: [Conflict] = []

    static let empty = ShortcutTable()

    var isEmpty: Bool { entries.isEmpty }

    // MARK: - What the table covers

    /// The module whose switch decides whether a key shortcut for `action` is live, or nil for actions
    /// the table does not handle (remap and tap-hold rewrite the keyboard and stay in the keyboard module).
    /// This matches where each kind of key shortcut ran before the table existed: key-triggered system
    /// actions, key presses and Grab Text were run by the mouse module, so they follow its switch.
    static func gate(for action: BindingAction) -> BindingModule? {
        switch action {
        case .remap, .tapHold: return nil
        case .window: return .windows
        case .strip: return .strip
        case .system, .keystroke, .grabText: return .mouse
        case .toggleShelf: return .shelf
        case .pause: return .general
        }
    }

    /// When two bindings share a combo, the lower rank wins. This is the order the modules used to see
    /// a key in: the mouse module's key triggers, then window shortcuts, strip shortcuts, the shelf.
    private static func rank(of action: BindingAction) -> Int {
        switch action {
        case .system, .keystroke, .grabText: return 0
        case .window: return 1
        case .strip: return 2
        case .toggleShelf: return 3
        case .pause, .remap, .tapHold: return 4
        }
    }

    static func repeatPolicy(for action: BindingAction) -> RepeatPolicy {
        switch action {
        case .window(let window): return window.repeatsWhenHeld ? .whileHeld : .once
        case .strip(let strip): return strip.repeatsWhenHeld ? .whileHeld : .once
        default: return .once
        }
    }

    // MARK: - Compiling

    /// Builds the table from a binding list. Switched-off bindings, bindings of a module that is off
    /// (`isEnabled`), other triggers than a plain key and keys that do not exist are left out.
    /// Pause combos are collected first and win over everything, as they do in `EventBus`; among the
    /// rest the first binding by rank (see `rank(of:)`), then by list order, keeps the combo.
    static func compile(bindings: [InputBinding], isEnabled: (BindingModule) -> Bool) -> ShortcutTable {
        var table = ShortcutTable()
        var candidates: [(rank: Int, binding: InputBinding, combo: ComboKey)] = []

        for binding in bindings where binding.enabled {
            guard case .key(let spec) = binding.trigger,
                  let module = gate(for: binding.action), isEnabled(module),
                  let combo = ComboKey(key: spec.key, modifiers: spec.modifiers) else { continue }
            if case .pause = binding.action {
                table.pauseCombos.insert(combo)
            } else {
                candidates.append((rank(of: binding.action), binding, combo))
            }
        }

        // `sorted` is not stable, so the list position breaks ties.
        let ordered = candidates.enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
            .map(\.element)
        var owners: [ComboKey: InputBinding] = [:]
        for candidate in ordered {
            let binding = candidate.binding
            if let owner = owners[candidate.combo] {
                table.conflicts.append(Conflict(combo: candidate.combo,
                                                keptBindingID: owner.id, keptTitle: owner.action.title,
                                                droppedBindingID: binding.id, droppedTitle: binding.action.title))
            } else if table.pauseCombos.contains(candidate.combo) {
                table.conflicts.append(Conflict(combo: candidate.combo,
                                                keptBindingID: "pause", keptTitle: BindingAction.pause.title,
                                                droppedBindingID: binding.id, droppedTitle: binding.action.title))
            } else {
                owners[candidate.combo] = binding
                table.entries[candidate.combo] = Entry(bindingID: binding.id, action: binding.action,
                                                       apps: binding.apps,
                                                       repeatPolicy: repeatPolicy(for: binding.action))
            }
        }
        return table
    }

    /// Builds the table from the configuration: its bindings, and which modules are switched on.
    static func compile(config: DiretturConfig) -> ShortcutTable {
        compile(bindings: config.bindings, isEnabled: { config.isEnabled($0) })
    }
}

import Foundation
import CoreGraphics

// MARK: - Actions

enum StripAction: String, Codable, CaseIterable {
    case focusLeft = "focus_left"
    case focusRight = "focus_right"
    case moveLeft = "move_left"
    case moveRight = "move_right"
    case cycleWidth = "cycle_width"
    case cycleWidthBack = "cycle_width_back"
    case centerWindow = "center_window"
    case jumpToFirst = "jump_to_first"
    case jumpToLast = "jump_to_last"
    case toggleFloating = "toggle_floating"
    case toggleOverview = "toggle_overview"
    case togglePin = "toggle_pin"
    case recallPinned = "recall_pinned"

    var displayName: String {
        switch self {
        case .focusLeft: return "Focus Left"
        case .focusRight: return "Focus Right"
        case .moveLeft: return "Move Window Left"
        case .moveRight: return "Move Window Right"
        case .cycleWidth: return "Cycle Width"
        case .cycleWidthBack: return "Cycle Width (Reverse)"
        case .centerWindow: return "Center Window"
        case .jumpToFirst: return "Jump to First"
        case .jumpToLast: return "Jump to Last"
        case .toggleFloating: return "Float / Tile Window"
        case .toggleOverview: return "Window Overview"
        case .togglePin: return "Pin Window to Side"
        case .recallPinned: return "Show Pinned Window"
        }
    }
}

struct StripShortcut: Codable, Identifiable, Equatable {
    var id: String { action.rawValue }
    var action: StripAction
    var key: String
    var modifiers: [String]

    var combo: HotkeyParser.Combo? { HotkeyParser.Combo(key: key, modifiers: modifiers) }

    /// Two-modifier defaults (⌃⌘), kept clear of the Rectangle-style window shortcuts (⌃⌥ + key).
    static var defaults: [StripShortcut] {
        let base = ["ctrl", "cmd"]
        return [
            .init(action: .focusLeft, key: "left", modifiers: base),
            .init(action: .focusRight, key: "right", modifiers: base),
            .init(action: .moveLeft, key: "left", modifiers: base + ["shift"]),
            .init(action: .moveRight, key: "right", modifiers: base + ["shift"]),
            .init(action: .cycleWidth, key: "r", modifiers: base),
            .init(action: .centerWindow, key: "c", modifiers: base),
            .init(action: .toggleFloating, key: "t", modifiers: base),
            .init(action: .toggleOverview, key: "up", modifiers: base),
            .init(action: .togglePin, key: "p", modifiers: base),
            .init(action: .recallPinned, key: "p", modifiers: base + ["shift"]),
        ]
    }

    /// The earlier three-modifier defaults. A saved list that is exactly one of these (never customised)
    /// is replaced by the shorter defaults when the config loads.
    /// Earlier default lists. A saved list that is exactly one of these (never customised)
    /// is replaced by the current defaults when the config loads.
    static var legacyDefaultSets: [Set<String>] {
        let base = ["ctrl", "option", "shift"]
        let original: [StripShortcut] = [
            .init(action: .focusLeft, key: "left", modifiers: base),
            .init(action: .focusRight, key: "right", modifiers: base),
            .init(action: .moveLeft, key: "left", modifiers: base + ["cmd"]),
            .init(action: .moveRight, key: "right", modifiers: base + ["cmd"]),
            .init(action: .cycleWidth, key: "r", modifiers: base),
            .init(action: .centerWindow, key: "c", modifiers: base),
            .init(action: .toggleFloating, key: "f", modifiers: base),
        ]
        let extra: [StripShortcut] = [
            .init(action: .toggleOverview, key: "up", modifiers: base),
            .init(action: .togglePin, key: "p", modifiers: base),
        ]
        // The ⌃⌘ defaults from before "Show Pinned Window" existed: an untouched list gains it.
        let ctrlCmd = ["ctrl", "cmd"]
        let beforeRecall: [StripShortcut] = [
            .init(action: .focusLeft, key: "left", modifiers: ctrlCmd),
            .init(action: .focusRight, key: "right", modifiers: ctrlCmd),
            .init(action: .moveLeft, key: "left", modifiers: ctrlCmd + ["shift"]),
            .init(action: .moveRight, key: "right", modifiers: ctrlCmd + ["shift"]),
            .init(action: .cycleWidth, key: "r", modifiers: ctrlCmd),
            .init(action: .centerWindow, key: "c", modifiers: ctrlCmd),
            .init(action: .toggleFloating, key: "t", modifiers: ctrlCmd),
            .init(action: .toggleOverview, key: "up", modifiers: ctrlCmd),
            .init(action: .togglePin, key: "p", modifiers: ctrlCmd),
        ]
        return [original, original + extra, beforeRecall].map { Set($0.map(\.signature)) }
    }

    fileprivate var signature: String {
        "\(action.rawValue)|\(key)|\(modifiers.sorted().joined(separator: "+"))"
    }

    static func migrated(_ saved: [StripShortcut]) -> [StripShortcut] {
        let current = Set(saved.map(\.signature))
        return legacyDefaultSets.contains(current) ? defaults : saved
    }
}

// MARK: - Swipe

struct StripSwipeConfig: Codable, Equatable {
    var enabled: Bool = false
    /// Number of fingers (3 or 4) that scroll the strip.
    var fingerCount: Int = 3
    var sensitivity: Double = 1.0
    /// Reverses the direction of both swipe and modifier-scroll.
    var invertDirection: Bool = false
    var momentum: Bool = true

    enum CodingKeys: String, CodingKey {
        case enabled
        case fingerCount = "finger_count"
        case sensitivity
        case invertDirection = "invert_direction"
        case momentum
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        fingerCount = try c.decodeIfPresent(Int.self, forKey: .fingerCount) ?? 3
        sensitivity = try c.decodeIfPresent(Double.self, forKey: .sensitivity) ?? 1.0
        invertDirection = try c.decodeIfPresent(Bool.self, forKey: .invertDirection) ?? false
        momentum = try c.decodeIfPresent(Bool.self, forKey: .momentum) ?? true
    }
}

// MARK: - Strip

struct StripConfig: Codable, Equatable {
    var enabled: Bool = false
    /// Space between windows, in points.
    var gap: Double = 12
    /// Space between the strip and the screen edges, in points.
    var outerPadding: Double = 12
    /// Width fractions (of the usable screen width) that "Cycle Width" steps through.
    var widthPresets: [Double] = [0.5, 0.667, 1.0]
    var newWindowWidth: Double = 0.5
    /// Center the focused window instead of scrolling the minimum distance.
    var centerFocused: Bool = false
    /// Every window gets its own full-width screen on the strip (no gaps), and can be resized inside it.
    var screenPerWindow: Bool = true
    /// A swipe up with the swipe finger count opens the circular window overview.
    var overviewGesture: Bool = true
    var excludedBundleIds: [String] = []
    /// Stable display identifiers (see StripDisplays) where the strip is switched off.
    var disabledDisplays: [String] = []
    var shortcuts: [StripShortcut] = StripShortcut.defaults
    var scrollModifierEnabled: Bool = true
    /// Hold this modifier while two-finger scrolling to move the strip.
    var scrollModifier: String = "option"
    var swipe: StripSwipeConfig = StripSwipeConfig()

    enum CodingKeys: String, CodingKey {
        case enabled, gap
        case outerPadding = "outer_padding"
        case widthPresets = "width_presets"
        case newWindowWidth = "new_window_width"
        case centerFocused = "center_focused"
        case screenPerWindow = "screen_per_window"
        case overviewGesture = "overview_gesture"
        case excludedBundleIds = "excluded_bundle_ids"
        case disabledDisplays = "disabled_displays"
        case shortcuts
        case scrollModifierEnabled = "scroll_modifier_enabled"
        case scrollModifier = "scroll_modifier"
        case swipe
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        gap = try c.decodeIfPresent(Double.self, forKey: .gap) ?? 12
        outerPadding = try c.decodeIfPresent(Double.self, forKey: .outerPadding) ?? 12
        widthPresets = try c.decodeIfPresent([Double].self, forKey: .widthPresets) ?? [0.5, 0.667, 1.0]
        newWindowWidth = try c.decodeIfPresent(Double.self, forKey: .newWindowWidth) ?? 0.5
        centerFocused = try c.decodeIfPresent(Bool.self, forKey: .centerFocused) ?? false
        screenPerWindow = try c.decodeIfPresent(Bool.self, forKey: .screenPerWindow) ?? true
        overviewGesture = try c.decodeIfPresent(Bool.self, forKey: .overviewGesture) ?? true
        excludedBundleIds = try c.decodeIfPresent([String].self, forKey: .excludedBundleIds) ?? []
        disabledDisplays = try c.decodeIfPresent([String].self, forKey: .disabledDisplays) ?? []
        shortcuts = StripShortcut.migrated(
            try c.decodeIfPresent([StripShortcut].self, forKey: .shortcuts) ?? StripShortcut.defaults)
        scrollModifierEnabled = try c.decodeIfPresent(Bool.self, forKey: .scrollModifierEnabled) ?? true
        scrollModifier = try c.decodeIfPresent(String.self, forKey: .scrollModifier) ?? "option"
        swipe = try c.decodeIfPresent(StripSwipeConfig.self, forKey: .swipe) ?? StripSwipeConfig()
    }
}

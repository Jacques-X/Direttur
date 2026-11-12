import Foundation
import CoreGraphics

// MARK: - Root

struct ConductorConfig: Codable {
    var version: Int = 7
    var keyboard: KeyboardConfig = KeyboardConfig()
    var windows: WindowsConfig = WindowsConfig()
    var strip: StripConfig = StripConfig()
    var shelf: ShelfConfig = ShelfConfig()
    var convert: ConvertConfig = ConvertConfig()
    var mouse: MouseConfig = MouseConfig()
    var general: GeneralConfig = GeneralConfig()
    /// Bindings that are switched off, or that no module can run. Enabled bindings live in the module
    /// settings (see `bindings` in Bindings.swift); the file stores them all in one `bindings` list.
    var disabledBindings: [InputBinding] = []

    enum CodingKeys: String, CodingKey {
        case version, keyboard, windows, strip, shelf, convert, mouse, general, bindings
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        keyboard = try c.decode(KeyboardConfig.self, forKey: .keyboard)
        windows = try c.decode(WindowsConfig.self, forKey: .windows)
        // Added in version 3; older files simply don't have it.
        strip = try c.decodeIfPresent(StripConfig.self, forKey: .strip) ?? StripConfig()
        // Added in version 4; older files simply don't have it.
        shelf = try c.decodeIfPresent(ShelfConfig.self, forKey: .shelf) ?? ShelfConfig()
        // Added later; older files simply don't have it.
        convert = try c.decodeIfPresent(ConvertConfig.self, forKey: .convert) ?? ConvertConfig()
        mouse = try c.decode(MouseConfig.self, forKey: .mouse)
        general = try c.decode(GeneralConfig.self, forKey: .general)
        // Version 6 keeps every shortcut, remap and mouse mapping in one list. Older files have none
        // and keep the per-module fields they were decoded with.
        if let list = try c.decodeIfPresent([InputBinding].self, forKey: .bindings) {
            applyBindings(list)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(keyboard, forKey: .keyboard)
        try c.encode(windows, forKey: .windows)
        try c.encode(strip, forKey: .strip)
        try c.encode(shelf, forKey: .shelf)
        try c.encode(convert, forKey: .convert)
        try c.encode(mouse, forKey: .mouse)
        try c.encode(general, forKey: .general)
        try c.encode(bindings, forKey: .bindings)
    }
}

// MARK: - General

struct GeneralConfig: Codable {
    var launchAtLogin: Bool = false
    var showMenuBarIcon: Bool = true
    /// Pauses and resumes all of Conductor's input handling, and keeps working while paused.
    /// nil means no shortcut.
    var pauseShortcut: KeySpec? = GeneralConfig.defaultPauseShortcut
    /// Brief on-screen messages such as "Paused" or "Window pinned".
    var showToasts: Bool = true
    /// Apps that pause Conductor while they are in front (bundle ids; "com.example.*" works too).
    var autoPauseBundleIds: [String] = GeneralConfig.defaultAutoPauseBundleIds
    /// Respond to conductor:// links.
    var linksEnabled: Bool = true
    /// Let links add, convert or merge files without asking each time.
    var linksMayUseFiles: Bool = false
    /// Let links switch modules on or off, pause Conductor and send keys or clicks without asking each time.
    var linksMayChangeSettings: Bool = false

    /// DaVinci Resolve (Studio and the free version): its timeline uses Option-scroll and ⌘[ / ⌘].
    static let defaultAutoPauseBundleIds = ["com.blackmagic-design.DaVinciResolve",
                                            "com.blackmagic-design.DaVinciResolveLite"]

    /// No pause shortcut by default (the pause button in the menu bar is always there).
    static let defaultPauseShortcut: KeySpec? = nil
    /// The shortcut earlier versions set up by default; config version 5 clears an untouched one.
    static let previousDefaultPauseShortcut = KeySpec(key: "p", modifiers: ["ctrl", "option"])
    /// The earlier three-modifier default; an untouched saved value is moved to the current default on load.
    static let legacyPauseShortcut = KeySpec(key: "p", modifiers: ["ctrl", "option", "cmd"])

    enum CodingKeys: String, CodingKey {
        case launchAtLogin = "launch_at_login"
        case showMenuBarIcon = "show_menu_bar_icon"
        case pauseShortcut = "pause_shortcut"
        case showToasts = "show_toasts"
        case autoPauseBundleIds = "auto_pause_bundle_ids"
        case linksEnabled = "links_enabled"
        case linksMayUseFiles = "links_may_use_files"
        case linksMayChangeSettings = "links_may_change_settings"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? true
        // Missing (older files) → the default shortcut; an explicit null → no shortcut.
        if c.contains(.pauseShortcut) {
            pauseShortcut = try c.decodeIfPresent(KeySpec.self, forKey: .pauseShortcut)
            if pauseShortcut == Self.legacyPauseShortcut { pauseShortcut = Self.defaultPauseShortcut }
        } else {
            pauseShortcut = Self.defaultPauseShortcut
        }
        showToasts = try c.decodeIfPresent(Bool.self, forKey: .showToasts) ?? true
        autoPauseBundleIds = try c.decodeIfPresent([String].self, forKey: .autoPauseBundleIds)
            ?? Self.defaultAutoPauseBundleIds
        linksEnabled = try c.decodeIfPresent(Bool.self, forKey: .linksEnabled) ?? true
        linksMayUseFiles = try c.decodeIfPresent(Bool.self, forKey: .linksMayUseFiles) ?? false
        linksMayChangeSettings = try c.decodeIfPresent(Bool.self, forKey: .linksMayChangeSettings) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(showMenuBarIcon, forKey: .showMenuBarIcon)
        // The pause shortcut is stored in the file's `bindings` list (version 6).
        try c.encode(showToasts, forKey: .showToasts)
        try c.encode(autoPauseBundleIds, forKey: .autoPauseBundleIds)
        try c.encode(linksEnabled, forKey: .linksEnabled)
        try c.encode(linksMayUseFiles, forKey: .linksMayUseFiles)
        try c.encode(linksMayChangeSettings, forKey: .linksMayChangeSettings)
    }
}

// MARK: - Keyboard

struct KeyboardConfig: Codable {
    var enabled: Bool = true
    /// Version 6 has no profiles: the one profile here is rebuilt from the file's `bindings` list.
    /// Older files that have several keep only the active one.
    var activeProfile: String = "default"
    var profiles: [KeyboardProfile] = [KeyboardProfile()]

    enum CodingKeys: String, CodingKey {
        case enabled
        case activeProfile = "active_profile"
        case profiles
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        activeProfile = try c.decodeIfPresent(String.self, forKey: .activeProfile) ?? "default"
        profiles = try c.decodeIfPresent([KeyboardProfile].self, forKey: .profiles) ?? [KeyboardProfile()]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
    }

    var currentProfile: KeyboardProfile? {
        profiles.first { $0.id == activeProfile }
    }
}

struct KeyboardProfile: Codable, Identifiable {
    var id: String = "default"
    var name: String = "Default"
    var simpleRemaps: [SimpleRemap] = []
    var complexModifications: [ComplexModification] = []
    var appSpecific: [AppSpecificRules] = []

    enum CodingKeys: String, CodingKey {
        case id, name
        case simpleRemaps = "simple_remaps"
        case complexModifications = "complex_modifications"
        case appSpecific = "app_specific"
    }
}

struct KeySpec: Codable, Equatable {
    var key: String           // e.g. "escape", "left_cmd", "a"
    var modifiers: [String]   // e.g. ["ctrl", "shift"]

    var keyCode: CGKeyCode { KeyCodes.code(for: key) ?? 0 }
    var cgFlags: CGEventFlags { CGEventFlags(modifierStrings: modifiers) }
}

struct SimpleRemap: Codable, Identifiable {
    var id: String = UUID().uuidString
    var from: KeySpec
    var to: KeySpec
    var enabled: Bool = true

    enum CodingKeys: String, CodingKey { case id, from, to, enabled }

    init(id: String = UUID().uuidString, from: KeySpec, to: KeySpec, enabled: Bool = true) {
        self.id = id; self.from = from; self.to = to; self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        from = try values.decode(KeySpec.self, forKey: .from)
        to = try values.decode(KeySpec.self, forKey: .to)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

enum ComplexModificationType: String, Codable {
    case tapHold = "tap_hold"
    case sequence = "sequence"
}

struct ComplexModification: Codable, Identifiable {
    var id: String
    var description: String
    var enabled: Bool = true
    var type: ComplexModificationType
    var from: KeySpec
    var tap: KeySpec?
    var hold: KeySpec?
    var tapThresholdMs: Int = 200
    var sequence: [KeySpec]?
    var sequenceWindowMs: Int?
    /// For a sequence: what to do when it is typed, instead of typing `tap` (any action, such as a window
    /// move). nil types `tap`.
    var action: BindingAction? = nil

    enum CodingKeys: String, CodingKey {
        case id, description, enabled, type, from, tap, hold
        case tapThresholdMs = "tap_threshold_ms"
        case sequence
        case sequenceWindowMs = "sequence_window_ms"
        case action
    }
}

struct AppSpecificRules: Codable, Identifiable {
    var id: String = UUID().uuidString
    var appBundleId: String
    var simpleRemaps: [SimpleRemap] = []

    enum CodingKeys: String, CodingKey {
        case id
        case appBundleId = "app_bundle_id"
        case simpleRemaps = "simple_remaps"
    }
}

// MARK: - Windows

struct WindowsConfig: Codable {
    var enabled: Bool = true
    var shortcuts: [WindowShortcut] = WindowShortcut.defaults
    var snapToEdges: SnapToEdgesConfig = SnapToEdgesConfig()
    var undoHistoryDepth: Int = 10
    /// Pressing a half shortcut again steps through ½ → ⅔ → ⅓.
    var cycleHalves: Bool = true
    /// After ⅓, pressing again moves the window to the next display in that direction.
    var edgeMovesToNextDisplay: Bool = false
    /// Snaps, Maximize, Center and Undo glide into place instead of jumping.
    var animate: Bool = true
    var animationDurationMs: Int = 150
    /// Quit an app when its last window is closed.
    var quitOnClose: Bool = false
    /// Apps that keep running with no windows (Finder can't be quit).
    var quitOnCloseExcluded: [String] = WindowsConfig.defaultQuitOnCloseExcluded

    static let defaultQuitOnCloseExcluded = ["com.apple.finder"]

    enum CodingKeys: String, CodingKey {
        case enabled, shortcuts
        case snapToEdges = "snap_to_edges"
        case undoHistoryDepth = "undo_history_depth"
        case cycleHalves = "cycle_halves"
        case edgeMovesToNextDisplay = "edge_moves_to_next_display"
        case animate
        case animationDurationMs = "animation_duration_ms"
        case quitOnClose = "quit_on_close"
        case quitOnCloseExcluded = "quit_on_close_excluded"
    }
}

// In an extension so the memberwise and default initializers stay available.
extension WindowsConfig {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        shortcuts = try c.decodeIfPresent([WindowShortcut].self, forKey: .shortcuts) ?? WindowShortcut.defaults
        snapToEdges = try c.decodeIfPresent(SnapToEdgesConfig.self, forKey: .snapToEdges) ?? SnapToEdgesConfig()
        undoHistoryDepth = try c.decodeIfPresent(Int.self, forKey: .undoHistoryDepth) ?? 10
        // Added later; older files simply don't have them.
        cycleHalves = try c.decodeIfPresent(Bool.self, forKey: .cycleHalves) ?? true
        edgeMovesToNextDisplay = try c.decodeIfPresent(Bool.self, forKey: .edgeMovesToNextDisplay) ?? false
        animate = try c.decodeIfPresent(Bool.self, forKey: .animate) ?? true
        animationDurationMs = try c.decodeIfPresent(Int.self, forKey: .animationDurationMs) ?? 150
        quitOnClose = try c.decodeIfPresent(Bool.self, forKey: .quitOnClose) ?? false
        quitOnCloseExcluded = try c.decodeIfPresent([String].self, forKey: .quitOnCloseExcluded)
            ?? WindowsConfig.defaultQuitOnCloseExcluded
    }

    /// The shortcuts are stored in the file's `bindings` list (version 6).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(snapToEdges, forKey: .snapToEdges)
        try c.encode(undoHistoryDepth, forKey: .undoHistoryDepth)
        try c.encode(cycleHalves, forKey: .cycleHalves)
        try c.encode(edgeMovesToNextDisplay, forKey: .edgeMovesToNextDisplay)
        try c.encode(animate, forKey: .animate)
        try c.encode(animationDurationMs, forKey: .animationDurationMs)
        try c.encode(quitOnClose, forKey: .quitOnClose)
        try c.encode(quitOnCloseExcluded, forKey: .quitOnCloseExcluded)
    }
}

struct WindowShortcut: Codable, Identifiable {
    var id: String { "\(action.rawValue)-\(key)-\(modifiers.joined())" }
    var action: WindowAction
    var key: String
    var modifiers: [String]

    var keyCode: CGKeyCode { KeyCodes.code(for: key) ?? 0 }
    var cgFlags: CGEventFlags { CGEventFlags(modifierStrings: modifiers) }

    /// The window actions bound out of the box: halves, quarters, Maximize and Center.
    /// Everything else stays available to bind in Settings (or via "Restore Rectangle Defaults").
    static let defaultActions: Set<WindowAction> = [
        .leftHalf, .rightHalf, .topHalf, .bottomHalf,
        .topLeft, .topRight, .bottomLeft, .bottomRight,
        .maximize, .center,
        .moveToPrevDisplay, .moveToNextDisplay,
    ]

    static var defaults: [WindowShortcut] {
        rectangleDefaults.filter { defaultActions.contains($0.action) }
    }

    static var rectangleDefaults: [WindowShortcut] {
        [
            .init(action: .leftHalf, key: "left", modifiers: ["ctrl", "option"]),
            .init(action: .rightHalf, key: "right", modifiers: ["ctrl", "option"]),
            .init(action: .topHalf, key: "up", modifiers: ["ctrl", "option"]),
            .init(action: .bottomHalf, key: "down", modifiers: ["ctrl", "option"]),
            .init(action: .topLeft, key: "u", modifiers: ["ctrl", "option"]),
            .init(action: .topRight, key: "i", modifiers: ["ctrl", "option"]),
            .init(action: .bottomLeft, key: "j", modifiers: ["ctrl", "option"]),
            .init(action: .bottomRight, key: "k", modifiers: ["ctrl", "option"]),
            .init(action: .maximize, key: "return", modifiers: ["ctrl", "option"]),
            .init(action: .maximizeHeight, key: "up", modifiers: ["ctrl", "option", "shift"]),
            .init(action: .moveToPrevDisplay, key: "left", modifiers: ["ctrl", "option", "cmd"]),
            .init(action: .moveToNextDisplay, key: "right", modifiers: ["ctrl", "option", "cmd"]),
            .init(action: .makeLarger, key: "equal_sign", modifiers: ["ctrl", "option"]),
            .init(action: .makeSmaller, key: "hyphen", modifiers: ["ctrl", "option"]),
            .init(action: .center, key: "c", modifiers: ["ctrl", "option"]),
            .init(action: .undo, key: "delete_or_backspace", modifiers: ["ctrl", "option"]),
            .init(action: .leftThird, key: "d", modifiers: ["ctrl", "option"]),
            .init(action: .leftTwoThirds, key: "e", modifiers: ["ctrl", "option"]),
            .init(action: .centerThird, key: "f", modifiers: ["ctrl", "option"]),
            .init(action: .rightTwoThirds, key: "t", modifiers: ["ctrl", "option"]),
            .init(action: .rightThird, key: "g", modifiers: ["ctrl", "option"]),
        ]
    }
}

struct SnapToEdgesConfig: Codable {
    var enabled: Bool = false
    /// Fraction of each screen dimension (0–1) used as the snap zone near an edge.
    /// Default 0.025 = 2.5 % of screen width (horizontal edges) or height (vertical edges).
    var thresholdFraction: Double = 0.025
    enum CodingKeys: String, CodingKey {
        case enabled
        case thresholdFraction = "threshold_fraction"
    }
    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        thresholdFraction = try values.decodeIfPresent(Double.self, forKey: .thresholdFraction) ?? 0.025
    }
}

extension WindowAction {
    /// Whether holding the shortcut keeps repeating the action. Only the step-wise ones do (growing,
    /// shrinking, nudging); holding Maximize, a half, Float or Undo runs it once, not 30 times a second.
    var repeatsWhenHeld: Bool {
        switch self {
        case .makeLarger, .makeSmaller, .makeWider, .makeNarrower, .makeTaller, .makeShorter,
             .moveLeft, .moveRight, .moveUp, .moveDown:
            return true
        default:
            return false
        }
    }
}

enum WindowAction: String, Codable, CaseIterable {
    case leftHalf = "left_half"
    case rightHalf = "right_half"
    case topHalf = "top_half"
    case bottomHalf = "bottom_half"
    case leftThird = "left_third"
    case centerThird = "center_third"
    case rightThird = "right_third"
    case leftTwoThirds = "left_two_thirds"
    case centerTwoThirds = "center_two_thirds"
    case rightTwoThirds = "right_two_thirds"
    case leftFourth = "left_fourth"
    case centerLeftFourth = "center_left_fourth"
    case centerRightFourth = "center_right_fourth"
    case rightFourth = "right_fourth"
    case leftThreeFourths = "left_three_fourths"
    case centerThreeFourths = "center_three_fourths"
    case rightThreeFourths = "right_three_fourths"
    case topLeft = "top_left"
    case topRight = "top_right"
    case bottomLeft = "bottom_left"
    case bottomRight = "bottom_right"
    case maximize = "maximize"
    case almostMaximize = "almost_maximize"
    case maximizeHeight = "maximize_height"
    case center = "center"
    case centerHalf = "center_half"
    case makeLarger = "make_larger"
    case makeSmaller = "make_smaller"
    case makeWider = "make_wider"
    case makeNarrower = "make_narrower"
    case makeTaller = "make_taller"
    case makeShorter = "make_shorter"
    case moveLeft = "move_left"
    case moveRight = "move_right"
    case moveUp = "move_up"
    case moveDown = "move_down"
    case moveToNextDisplay = "move_to_next_display"
    case moveToPrevDisplay = "move_to_prev_display"
    case undo = "undo"

    var displayName: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .leftThird: return "Left Third"
        case .centerThird: return "Center Third"
        case .rightThird: return "Right Third"
        case .leftTwoThirds: return "Left Two-Thirds"
        case .centerTwoThirds: return "Center Two-Thirds"
        case .rightTwoThirds: return "Right Two-Thirds"
        case .leftFourth: return "Left Fourth"
        case .centerLeftFourth: return "Center-Left Fourth"
        case .centerRightFourth: return "Center-Right Fourth"
        case .rightFourth: return "Right Fourth"
        case .leftThreeFourths: return "Left Three-Fourths"
        case .centerThreeFourths: return "Center Three-Fourths"
        case .rightThreeFourths: return "Right Three-Fourths"
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        case .maximize: return "Maximize"
        case .almostMaximize: return "Almost Maximize"
        case .maximizeHeight: return "Maximize Height"
        case .center: return "Center"
        case .centerHalf: return "Center Half"
        case .makeLarger: return "Make Larger"
        case .makeSmaller: return "Make Smaller"
        case .makeWider: return "Make Wider"
        case .makeNarrower: return "Make Narrower"
        case .makeTaller: return "Make Taller"
        case .makeShorter: return "Make Shorter"
        case .moveLeft: return "Move Left"
        case .moveRight: return "Move Right"
        case .moveUp: return "Move Up"
        case .moveDown: return "Move Down"
        case .moveToNextDisplay: return "Move to Next Display"
        case .moveToPrevDisplay: return "Move to Prev Display"
        case .undo: return "Undo"
        }
    }
}

// MARK: - Mouse

struct MouseConfig: Codable {
    var enabled: Bool = true
    var smoothScrolling: SmoothScrollingConfig = SmoothScrollingConfig()
    var scrollDirection: ScrollDirectionConfig = ScrollDirectionConfig()
    var buttonMappings: [ButtonMapping] = []
    var gestureMappings: [MouseGestureMapping] = []

    enum CodingKeys: String, CodingKey {
        case enabled
        case smoothScrolling = "smooth_scrolling"
        case scrollDirection = "scroll_direction"
        case buttonMappings = "button_mappings"
        case gestureMappings = "gesture_mappings"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        smoothScrolling = try values.decodeIfPresent(SmoothScrollingConfig.self, forKey: .smoothScrolling) ?? .init()
        scrollDirection = try values.decodeIfPresent(ScrollDirectionConfig.self, forKey: .scrollDirection) ?? .init()
        buttonMappings = try values.decodeIfPresent([ButtonMapping].self, forKey: .buttonMappings) ?? []
        gestureMappings = try values.decodeIfPresent([MouseGestureMapping].self, forKey: .gestureMappings) ?? []
    }

    /// Button and gesture mappings are stored in the file's `bindings` list (version 6).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(smoothScrolling, forKey: .smoothScrolling)
        try c.encode(scrollDirection, forKey: .scrollDirection)
    }
}

struct SmoothScrollingConfig: Codable {
    var enabled: Bool = true
    var speedMultiplier: Double = 1.0
    var decayFactor: Double = 0.88

    enum CodingKeys: String, CodingKey {
        case enabled
        case speedMultiplier = "speed_multiplier"
        case decayFactor = "decay_factor"
    }
}

struct ScrollDirectionConfig: Codable {
    var overrideSystem: Bool = false
    var natural: Bool = false

    enum CodingKeys: String, CodingKey {
        case overrideSystem = "override_system"
        case natural
    }
}

struct ButtonMapping: Codable, Identifiable {
    var id: Int { button }
    var button: Int
    var action: MouseButtonAction
}

enum MouseButtonAction: String, Codable, CaseIterable {
    case none
    case back
    case forward
    case missionControl = "mission_control"
    case appExpose = "app_expose"
    case launchpad
    case showDesktop = "show_desktop"
    case nextTab = "next_tab"
    case prevTab = "prev_tab"
    case middleClick = "middle_click"
    case copy
    case paste
    case previousSpace = "previous_space"
    case nextSpace = "next_space"
    case scrollUp = "scroll_up"
    case scrollDown = "scroll_down"
    case scrollLeft = "scroll_left"
    case scrollRight = "scroll_right"

    var displayName: String {
        switch self {
        case .none: return "None"
        case .back: return "Back"
        case .forward: return "Forward"
        case .missionControl: return "Mission Control"
        case .appExpose: return "App Exposé"
        case .launchpad: return "Launchpad"
        case .showDesktop: return "Show Desktop"
        case .nextTab: return "Next Tab"
        case .prevTab: return "Previous Tab"
        case .middleClick: return "Middle Click"
        case .copy: return "Copy"
        case .paste: return "Paste"
        case .previousSpace: return "Previous Space"
        case .nextSpace: return "Next Space"
        case .scrollUp: return "Scroll Up"
        case .scrollDown: return "Scroll Down"
        case .scrollLeft: return "Scroll Left"
        case .scrollRight: return "Scroll Right"
        }
    }
}

enum MouseGesturePreset: String, Codable, CaseIterable {
    case spacesAndMissionControl = "spaces_and_mission_control"
    case scrollAndNavigate = "scroll_and_navigate"
    case custom

    var displayName: String {
        switch self {
        case .spacesAndMissionControl: return "Spaces and Mission Control"
        case .scrollAndNavigate: return "Scroll and Navigate"
        case .custom: return "Custom"
        }
    }
}

struct MouseGestureMapping: Codable, Identifiable, Equatable {
    var id: String { triggerID }
    var button: Int
    var triggerKeyCode: Int?
    var triggerModifiers: [String]?
    var preset: MouseGesturePreset = .custom
    var clickAction: MouseButtonAction = .none
    var holdAction: MouseButtonAction = .none
    var leftAction: MouseButtonAction = .none
    var rightAction: MouseButtonAction = .none
    var upAction: MouseButtonAction = .none
    var downAction: MouseButtonAction = .none
    var dragThresholdPx: Double = 24
    /// Actions other than the built-in system ones, by direction (a window move, a strip action, typing a
    /// key…). They come from the Shortcuts list and win over the slot of the same direction.
    var extraActions: [GestureDirection: BindingAction] = [:]

    // `extraActions` is rebuilt from the bindings and never stored in this shape.
    enum CodingKeys: String, CodingKey {
        case button, triggerKeyCode, triggerModifiers, preset
        case clickAction, holdAction, leftAction, rightAction, upAction, downAction
        case dragThresholdPx
    }

    var isKeyboardTrigger: Bool { triggerKeyCode != nil }

    /// What the gesture does in `direction`, or nil when that slot is empty.
    func resolvedAction(_ direction: GestureDirection) -> BindingAction? {
        if let extra = extraActions[direction] { return extra }
        let slot: MouseButtonAction
        switch direction {
        case .click: slot = clickAction
        case .hold: slot = holdAction
        case .left: slot = leftAction
        case .right: slot = rightAction
        case .up: slot = upAction
        case .down: slot = downAction
        }
        return slot == .none ? nil : .system(slot)
    }

    var triggerID: String {
        if let triggerKeyCode {
            let modifiers = CGEventFlags(modifierStrings: triggerModifiers ?? []).modifierStrings.joined(separator: "+")
            return "key:\(triggerKeyCode):\(modifiers)"
        }
        return "button:\(button)"
    }

    var triggerCombo: HotkeyParser.Combo? {
        guard let triggerKeyCode else { return nil }
        return HotkeyParser.Combo(
            keyCode: CGKeyCode(triggerKeyCode),
            flags: CGEventFlags(modifierStrings: triggerModifiers ?? [])
        )
    }

    static func preset(_ preset: MouseGesturePreset, button: Int) -> MouseGestureMapping {
        switch preset {
        case .spacesAndMissionControl:
            return .init(button: button, preset: preset, clickAction: .missionControl,
                         leftAction: .previousSpace, rightAction: .nextSpace,
                         upAction: .missionControl, downAction: .appExpose)
        case .scrollAndNavigate:
            return .init(button: button, preset: preset, clickAction: .middleClick,
                         leftAction: .scrollLeft, rightAction: .scrollRight,
                         upAction: .scrollUp, downAction: .scrollDown)
        case .custom:
            return .init(button: button)
        }
    }
}

// MARK: - CGEventFlags helpers

extension CGEventFlags {
    init(modifierStrings: [String]) {
        var flags: CGEventFlags = []
        for mod in modifierStrings {
            switch mod.lowercased() {
            case "ctrl", "control": flags.insert(.maskControl)
            case "option", "opt", "alt": flags.insert(.maskAlternate)
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "fn": flags.insert(.maskSecondaryFn)
            default: break
            }
        }
        self = flags
    }

    var modifierStrings: [String] {
        var mods: [String] = []
        if contains(.maskControl)   { mods.append("ctrl") }
        if contains(.maskAlternate) { mods.append("option") }
        if contains(.maskCommand)   { mods.append("cmd") }
        if contains(.maskShift)     { mods.append("shift") }
        return mods
    }
}

// MARK: - Configuration validation

struct ConfigurationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension ConductorConfig {
    func validate() throws {
        func require(_ condition: Bool, _ message: String) throws {
            if !condition { throw ConfigurationError(message: message) }
        }
        func validateKey(_ spec: KeySpec) throws {
            try require(KeyCodes.code(for: spec.key) != nil, "Unknown key: \(spec.key)")
            let supported = Set(["ctrl", "control", "option", "opt", "alt", "cmd", "command", "shift", "fn"])
            try require(spec.modifiers.allSatisfy { supported.contains($0.lowercased()) }, "Unknown modifier for \(spec.key).")
        }
        func unique(_ ids: [String]) throws {
            try require(Set(ids).count == ids.count, "Duplicate rule or profile identifiers.")
        }
        try require(version == 7, "Unsupported configuration version \(version).")
        try require(keyboard.currentProfile != nil, "The active keyboard profile does not exist.")
        try unique(keyboard.profiles.map(\.id))
        for profile in keyboard.profiles {
            try unique(profile.simpleRemaps.map(\.id))
            try unique(profile.complexModifications.map(\.id))
            try unique(profile.appSpecific.map(\.id))
            for remap in profile.simpleRemaps + profile.appSpecific.flatMap(\.simpleRemaps) {
                try validateKey(remap.from)
                try validateKey(remap.to)
            }
            for group in profile.appSpecific {
                try require(!group.appBundleId.trimmingCharacters(in: .whitespaces).isEmpty, "Choose an application or enter a bundle ID.")
                try unique(group.simpleRemaps.map(\.id))
            }
            for rule in profile.complexModifications {
                if rule.type == .tapHold {
                    try validateKey(rule.from)
                    try require(rule.hold != nil, "Tap-hold rules need a hold key.")
                    if let hold = rule.hold { try validateKey(hold) }
                } else {
                    try require(!(rule.sequence ?? []).isEmpty, "A sequence must contain at least one key.")
                    for key in rule.sequence ?? [] { try validateKey(key) }
                    try require((50...5000).contains(rule.sequenceWindowMs ?? 750), "Sequence timeout must be 50–5000 ms.")
                }
                try require(rule.tap != nil || (rule.type == .sequence && rule.action != nil),
                            "Rules need an output key.")
                if let tap = rule.tap { try validateKey(tap) }
                try require((50...5000).contains(rule.tapThresholdMs), "Tap timeout must be 50–5000 ms.")
            }
        }
        for shortcut in windows.shortcuts {
            try validateKey(KeySpec(key: shortcut.key, modifiers: shortcut.modifiers))
        }
        try require((1...100).contains(windows.undoHistoryDepth), "Undo history must be 1–100.")
        try require((0.001...0.25).contains(windows.snapToEdges.thresholdFraction), "Invalid snap threshold.")
        try require((0...1000).contains(windows.animationDurationMs), "Window animation must be 0–1000 ms.")
        if let pause = general.pauseShortcut {
            try validateKey(pause)
            try require(!pause.modifiers.isEmpty, "The pause shortcut needs at least one modifier key.")
        }
        try require((0...100).contains(strip.gap), "Strip gap must be 0–100 points.")
        try require((0...100).contains(strip.outerPadding), "Strip edge padding must be 0–100 points.")
        try require(!strip.widthPresets.isEmpty && strip.widthPresets.allSatisfy { (0.2...1).contains($0) },
                    "Strip width presets must be between 20% and 100%.")
        try require((0.2...1).contains(strip.newWindowWidth), "New window width must be between 20% and 100%.")
        try require((3...4).contains(strip.swipe.fingerCount), "Swipe finger count must be 3 or 4.")
        try require((0.2...4).contains(strip.swipe.sensitivity), "Swipe sensitivity must be between 0.2 and 4.")
        try require(["ctrl", "option", "cmd", "shift"].contains(strip.scrollModifier), "Unknown scroll modifier.")
        for shortcut in strip.shortcuts {
            try validateKey(KeySpec(key: shortcut.key, modifiers: shortcut.modifiers))
        }
        if let shortcut = shelf.shortcut {
            try validateKey(shortcut)
            try require(!shortcut.modifiers.isEmpty, "The shelf shortcut needs at least one modifier key.")
        }
        try require((100...2000).contains(shelf.hoverDelayMs), "Shelf hover delay must be 100–2000 ms.")
        try require((0.1...10).contains(mouse.smoothScrolling.speedMultiplier), "Invalid scroll speed.")
        try require((0...0.999).contains(mouse.smoothScrolling.decayFactor), "Scroll momentum must be below 1.")
        for binding in disabledBindings {
            for spec in binding.keySpecs { try validateKey(spec) }
        }
        try unique(mouse.gestureMappings.map(\.id))
        for mapping in mouse.gestureMappings {
            try require((0...31).contains(mapping.button), "Invalid mouse button.")
            try require((1...1000).contains(mapping.dragThresholdPx), "Invalid drag threshold.")
            if let code = mapping.triggerKeyCode {
                try require((0...127).contains(code), "Invalid keyboard trigger code.")
                try validateKey(KeySpec(key: KeyCodes.name(for: CGKeyCode(code)) ?? "", modifiers: mapping.triggerModifiers ?? []))
            }
        }
    }
}

extension ConductorConfig {
    func editingActiveProfile(_ update: (inout KeyboardProfile) -> Void) -> ConductorConfig {
        var copy = self
        if let index = copy.keyboard.profiles.firstIndex(where: { $0.id == copy.keyboard.activeProfile }) {
            update(&copy.keyboard.profiles[index])
        }
        return copy
    }

    /// Warnings are scoped to enabled modules and the active profile. Remapped events
    /// continue through Mouse and Windows; injected complex-rule outputs bypass them.
    var inputWarnings: [String] {
        struct Input {
            var combo: HotkeyParser.Combo
            var label: String
            var output: HotkeyParser.Combo?
            var app: String?
        }
        var inputs: [Input] = []
        if keyboard.enabled, let profile = keyboard.currentProfile {
            for group in profile.appSpecific {
                for rule in group.simpleRemaps where rule.enabled {
                    inputs.append(Input(combo: .init(keySpec: rule.from), label: "app remap (\(group.appBundleId))", output: .init(keySpec: rule.to), app: group.appBundleId))
                }
            }
            for rule in profile.complexModifications where rule.enabled {
                if rule.type == .tapHold {
                    inputs.append(Input(combo: .init(keySpec: rule.from), label: "tap-hold ‘\(rule.description)’"))
                } else if let first = rule.sequence?.first {
                    inputs.append(Input(combo: .init(keySpec: first), label: "sequence ‘\(rule.description)’ (prefix)"))
                }
            }
            for rule in profile.simpleRemaps where rule.enabled {
                inputs.append(Input(combo: .init(keySpec: rule.from), label: "keyboard remap", output: .init(keySpec: rule.to)))
            }
        }
        var downstream: [Input] = []
        if let pause = general.pauseShortcut {
            downstream.append(Input(combo: .init(keySpec: pause), label: "pause shortcut"))
        }
        if shelf.enabled, let shortcut = shelf.shortcut {
            downstream.append(Input(combo: .init(keySpec: shortcut), label: "shelf shortcut"))
        }
        if mouse.enabled {
            for mapping in mouse.gestureMappings {
                if let combo = mapping.triggerCombo, let action = mapping.resolvedAction(.click) {
                    downstream.append(Input(combo: combo, label: "key action ‘\(action.title)’"))
                }
            }
        }
        if windows.enabled {
            for shortcut in windows.shortcuts {
                if let combo = HotkeyParser.Combo(key: shortcut.key, modifiers: shortcut.modifiers) {
                    downstream.append(Input(combo: combo, label: "window action ‘\(shortcut.action.displayName)’"))
                }
            }
        }
        if strip.enabled {
            for shortcut in strip.shortcuts {
                if let combo = shortcut.combo {
                    downstream.append(Input(combo: combo, label: "strip action ‘\(shortcut.action.displayName)’"))
                }
            }
        }
        let all = inputs + downstream
        var warnings: [String] = []
        for i in all.indices {
            for j in all.indices where j > i && all[i].combo == all[j].combo {
                if let a = all[i].app, let b = all[j].app, a != b && !a.contains("*") && !b.contains("*") { continue }
                warnings.append("\(all[i].combo.displayString): \(all[i].label) overlaps \(all[j].label). Processing order: app remaps → complex rules → global remaps → mouse → windows; sequences may pass their prefix through.")
            }
        }
        for input in inputs {
            guard let output = input.output, output != input.combo else { continue }
            for later in downstream where output == later.combo {
                warnings.append("\(input.combo.displayString) is remapped to \(output.displayString), which can trigger \(later.label).")
            }
        }
        return Array(Set(warnings)).sorted()
    }
}

// MARK: - Version 7: display moves

extension ConductorConfig {
    /// Binds ⌃⌥⌘ ← / → to Previous / Next Display, each only if that key is not used by another
    /// binding. Window shortcuts live in the window module's list; everything else is checked through
    /// the flat binding list.
    mutating func addDisplayMoveShortcuts() {
        let wanted: [(WindowAction, String)] = [(.moveToPrevDisplay, "left"), (.moveToNextDisplay, "right")]
        let modifiers = ["ctrl", "option", "cmd"]
        for (action, key) in wanted {
            let taken = projectedBindings.contains { binding in
                guard case .key(let spec) = binding.trigger else { return false }
                return spec.key == key && Set(spec.modifiers) == Set(modifiers)
            } || disabledBindings.contains { binding in
                guard case .key(let spec) = binding.trigger else { return false }
                return spec.key == key && Set(spec.modifiers) == Set(modifiers)
            }
            if !taken { windows.shortcuts.append(WindowShortcut(action: action, key: key, modifiers: modifiers)) }
        }
    }
}

// MARK: - Display ids

extension ConductorConfig {
    /// Replaces old display ids (vendor-model-serial) in the lists of switched-off displays with the
    /// displays' current ids (see `StripDisplays.legacyIDMap`). Returns true when something changed.
    @discardableResult
    mutating func migrateDisplayIDs(using map: [String: String]) -> Bool {
        guard !map.isEmpty else { return false }
        var changed = false
        let stripList = StripDisplays.migrated(strip.disabledDisplays, using: map)
        if stripList != strip.disabledDisplays { strip.disabledDisplays = stripList; changed = true }
        let shelfList = StripDisplays.migrated(shelf.disabledDisplays, using: map)
        if shelfList != shelf.disabledDisplays { shelf.disabledDisplays = shelfList; changed = true }
        return changed
    }
}

// MARK: - Version 5: fewer shortcuts

extension ConductorConfig {
    /// Unbinds everything except the window halves, quarters, Maximize and Center: strip shortcuts,
    /// the pause and shelf shortcuts, the Caps Lock / ⌘-tap → Escape remaps and the side mouse
    /// buttons' Back / Forward. The actions themselves stay and can be bound again in Settings.
    mutating func slimDownShortcuts() {
        // Display moves were not among the version 5 defaults; version 7 binds them again.
        let kept = WindowShortcut.defaultActions.subtracting([.moveToPrevDisplay, .moveToNextDisplay])
        windows.shortcuts.removeAll { !kept.contains($0.action) }
        strip.shortcuts = []
        shelf.shortcut = nil
        general.pauseShortcut = nil

        let escape = KeySpec(key: "escape", modifiers: [])
        for i in keyboard.profiles.indices {
            keyboard.profiles[i].simpleRemaps.removeAll {
                $0.from == KeySpec(key: "caps_lock", modifiers: []) && $0.to == escape
            }
            keyboard.profiles[i].complexModifications.removeAll {
                $0.id == "cmd_tap_escape" || ($0.type == .tapHold && $0.from.key == "left_cmd" && $0.tap == escape)
            }
        }

        let backForward: Set<MouseButtonAction> = [.back, .forward]
        mouse.buttonMappings.removeAll { backForward.contains($0.action) }
        mouse.gestureMappings.removeAll { m in
            !m.isKeyboardTrigger && backForward.contains(m.clickAction)
                && [m.holdAction, m.leftAction, m.rightAction, m.upAction, m.downAction].allSatisfy { $0 == .none }
        }
    }
}

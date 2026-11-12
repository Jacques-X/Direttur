import Foundation

/// How long shelf items are kept.
enum ShelfRetention: String, Codable, CaseIterable {
    /// Cleared every time Conductor starts.
    case session
    /// Removed one day after they were added.
    case day
    case forever

    var displayName: String {
        switch self {
        case .session: return "Until Conductor quits"
        case .day: return "One day"
        case .forever: return "Until I remove them"
        }
    }
}

/// Settings for the shelf. The items themselves are not settings; they live in `ShelfStore`.
struct ShelfConfig: Codable, Equatable {
    var enabled: Bool = false
    /// Dragging a file, link, text or image toward the top-centre of a display opens the tray.
    var dragTrigger: Bool = true
    /// Clicking the notch (or the tab hanging from the top edge) opens the tray.
    var clickTrigger: Bool = true
    /// Resting the pointer on the notch (the top middle of the screen) opens the tray.
    var hoverTrigger: Bool = true
    var hoverDelayMs: Int = 400
    /// Opens and closes the tray. nil means no shortcut.
    var shortcut: KeySpec? = ShelfConfig.defaultShortcut
    /// Stable display identifiers (see StripDisplays) where the shelf is switched off.
    var disabledDisplays: [String] = []
    var retention: ShelfRetention = .day
    /// Take an item off the shelf once it has been dragged out and dropped somewhere else.
    var removeAfterDragOut: Bool = false
    /// Keep a small tab with the item count at the top of the display while the shelf has items.
    var showCountBadge: Bool = true
    /// The tray has a Terminal tab next to Files: a shell that keeps running while the shelf is closed.
    var terminalEnabled: Bool = true
    /// The tray has a Clipboard tab with the last things you copied (kept in memory only).
    var clipboardHistory: Bool = true
    var clipboardHistoryLimit: Int = 50
    /// New screenshots are added to the shelf as soon as macOS saves them.
    var screenshotsToShelf: Bool = true

    /// No shortcut by default; the tray still opens from the notch tab and the menu bar.
    static let defaultShortcut: KeySpec? = nil
    /// The shortcut earlier versions set up by default; config version 5 clears an untouched one.
    static let previousDefaultShortcut = KeySpec(key: "s", modifiers: ["ctrl", "option"])
    static let legacyShortcut = KeySpec(key: "s", modifiers: ["ctrl", "option", "cmd"])

    enum CodingKeys: String, CodingKey {
        case enabled
        case dragTrigger = "drag_trigger"
        case clickTrigger = "click_trigger"
        case hoverTrigger = "hover_trigger"
        case hoverDelayMs = "hover_delay_ms"
        case shortcut
        case disabledDisplays = "disabled_displays"
        case retention
        case removeAfterDragOut = "remove_after_drag_out"
        case showCountBadge = "show_count_badge"
        case terminalEnabled = "terminal_enabled"
        case clipboardHistory = "clipboard_history"
        case clipboardHistoryLimit = "clipboard_history_limit"
        case screenshotsToShelf = "screenshots_to_shelf"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        dragTrigger = try c.decodeIfPresent(Bool.self, forKey: .dragTrigger) ?? true
        clickTrigger = try c.decodeIfPresent(Bool.self, forKey: .clickTrigger) ?? true
        hoverTrigger = try c.decodeIfPresent(Bool.self, forKey: .hoverTrigger) ?? true
        hoverDelayMs = try c.decodeIfPresent(Int.self, forKey: .hoverDelayMs) ?? 400
        // Missing → the default shortcut; an explicit null → no shortcut.
        if c.contains(.shortcut) {
            shortcut = try c.decodeIfPresent(KeySpec.self, forKey: .shortcut)
            if shortcut == Self.legacyShortcut { shortcut = Self.defaultShortcut }
        } else {
            shortcut = Self.defaultShortcut
        }
        disabledDisplays = try c.decodeIfPresent([String].self, forKey: .disabledDisplays) ?? []
        retention = try c.decodeIfPresent(ShelfRetention.self, forKey: .retention) ?? .day
        removeAfterDragOut = try c.decodeIfPresent(Bool.self, forKey: .removeAfterDragOut) ?? false
        showCountBadge = try c.decodeIfPresent(Bool.self, forKey: .showCountBadge) ?? true
        terminalEnabled = try c.decodeIfPresent(Bool.self, forKey: .terminalEnabled) ?? true
        clipboardHistory = try c.decodeIfPresent(Bool.self, forKey: .clipboardHistory) ?? true
        clipboardHistoryLimit = try c.decodeIfPresent(Int.self, forKey: .clipboardHistoryLimit) ?? 50
        screenshotsToShelf = try c.decodeIfPresent(Bool.self, forKey: .screenshotsToShelf) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(dragTrigger, forKey: .dragTrigger)
        try c.encode(clickTrigger, forKey: .clickTrigger)
        try c.encode(hoverTrigger, forKey: .hoverTrigger)
        try c.encode(hoverDelayMs, forKey: .hoverDelayMs)
        // The shortcut is stored in the file's `bindings` list (version 6).
        try c.encode(disabledDisplays, forKey: .disabledDisplays)
        try c.encode(retention, forKey: .retention)
        try c.encode(removeAfterDragOut, forKey: .removeAfterDragOut)
        try c.encode(showCountBadge, forKey: .showCountBadge)
        try c.encode(terminalEnabled, forKey: .terminalEnabled)
        try c.encode(clipboardHistory, forKey: .clipboardHistory)
        try c.encode(clipboardHistoryLimit, forKey: .clipboardHistoryLimit)
        try c.encode(screenshotsToShelf, forKey: .screenshotsToShelf)
    }
}

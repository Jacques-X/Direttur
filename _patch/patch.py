import sys, pathlib

root = pathlib.Path.home() / "mnt" / "Conductor" / "Conductor"

def patch(rel, edits):
    p = root / rel
    text = p.read_text(encoding="utf-8")
    for old, new in edits:
        n = text.count(old)
        if n != 1:
            print(f"FAIL {rel}: expected 1 match, found {n} for:\n{old[:80]!r}")
            sys.exit(1)
        text = text.replace(old, new)
    p.write_text(text, encoding="utf-8")
    print(f"patched {rel} ({len(edits)} edits)")

# ---------------- ConfigModel.swift ----------------
patch("Core/ConfigModel.swift", [
(
"""struct ConductorConfig: Codable {
    var version: Int = 2
    var keyboard: KeyboardConfig = KeyboardConfig()
    var windows: WindowsConfig = WindowsConfig()
    var mouse: MouseConfig = MouseConfig()
    var general: GeneralConfig = GeneralConfig()
}
""",
"""struct ConductorConfig: Codable {
    var version: Int = 3
    var keyboard: KeyboardConfig = KeyboardConfig()
    var windows: WindowsConfig = WindowsConfig()
    var strip: StripConfig = StripConfig()
    var mouse: MouseConfig = MouseConfig()
    var general: GeneralConfig = GeneralConfig()

    enum CodingKeys: String, CodingKey {
        case version, keyboard, windows, strip, mouse, general
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        keyboard = try c.decode(KeyboardConfig.self, forKey: .keyboard)
        windows = try c.decode(WindowsConfig.self, forKey: .windows)
        // Added in version 3; older files simply don't have it.
        strip = try c.decodeIfPresent(StripConfig.self, forKey: .strip) ?? StripConfig()
        mouse = try c.decode(MouseConfig.self, forKey: .mouse)
        general = try c.decode(GeneralConfig.self, forKey: .general)
    }
}
"""),
(
"""        try require(version == 2, "Unsupported configuration version \\(version).")""",
"""        try require(version == 3, "Unsupported configuration version \\(version).")"""),
(
"""        try require((0.001...0.25).contains(windows.snapToEdges.thresholdFraction), "Invalid snap threshold.")
""",
"""        try require((0.001...0.25).contains(windows.snapToEdges.thresholdFraction), "Invalid snap threshold.")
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
"""),
(
"""        let all = inputs + downstream
""",
"""        if strip.enabled {
            for shortcut in strip.shortcuts {
                if let combo = shortcut.combo {
                    downstream.append(Input(combo: combo, label: "strip action ‘\\(shortcut.action.displayName)’"))
                }
            }
        }
        let all = inputs + downstream
"""),
])

# ---------------- PreferencesStore.swift ----------------
patch("Core/PreferencesStore.swift", [
(
"""            config.version = 2
        }
        try config.validate()""",
"""            config.version = 2
        }
        // Version 3 added the window strip. Older files just gain its default (disabled) settings.
        if config.version < 3 { config.version = 3 }
        try config.validate()"""),
])

# ---------------- SettingsView.swift ----------------
patch("UI/Settings/SettingsView.swift", [
(
"""        case windows  = "Windows"
        case mouse    = "Mouse"
""",
"""        case windows  = "Windows"
        case strip    = "Strip"
        case mouse    = "Mouse"
"""),
(
"""            case .windows:  return "rectangle.3.group"
""",
"""            case .windows:  return "rectangle.3.group"
            case .strip:    return "rectangle.split.3x1"
"""),
(
"""            case .windows:  return .purple
""",
"""            case .windows:  return .purple
            case .strip:    return .teal
"""),
(
"""            case .windows:  WindowSettingsView()
""",
"""            case .windows:  WindowSettingsView()
            case .strip:    StripSettingsView()
"""),
])

# ---------------- AppDelegate.swift ----------------
patch("App/AppDelegate.swift", [
(
"""    private var windowModule: WindowModule?
""",
"""    private var windowModule: WindowModule?
    private var stripController: StripController?
    private var stripModule: StripModule?
"""),
(
"""    func applicationWillTerminate(_ notification: Notification) {
        EventBus.shared.stop()""",
"""    func applicationWillTerminate(_ notification: Notification) {
        // Brings any windows parked off-screen by the strip back before quitting.
        stripController?.stop()
        EventBus.shared.stop()"""),
(
"""    @objc private func permissionsRevoked() {
        EventBus.shared.stop()""",
"""    @objc private func permissionsRevoked() {
        stripController?.stop()
        EventBus.shared.stop()"""),
(
"""        keyboardModule = keyboard
        mouseModule = mouse
        windowModule = windows

        bus.replaceConsumers([keyboard, mouse, windows])

        bus.start()
""",
"""        keyboardModule = keyboard
        mouseModule = mouse
        windowModule = windows

        // Strip: the controller owns the windows; the module feeds it hotkeys and scrolls.
        stripController?.stop()
        let strip = StripController(config: prefs.config.strip)
        StripController.current = strip
        stripController = strip
        let stripInput = StripModule(config: prefs.config.strip, controller: strip)
        stripModule = stripInput

        bus.replaceConsumers([keyboard, mouse, windows, stripInput])

        bus.start()
        if prefs.config.strip.enabled { strip.start() }
"""),
(
"""        windowModule?.update(config: cfg.windows)
""",
"""        windowModule?.update(config: cfg.windows)
        stripModule?.update(config: cfg.strip)
        stripController?.update(config: cfg.strip)
"""),
])

# ---------------- WindowModule.swift ----------------
patch("Modules/Windows/WindowModule.swift", [
(
"""        let id = mover.windowIdentifier(of: window)
        drag = DragState(""",
"""        let id = mover.windowIdentifier(of: window)
        // Windows on the strip are placed by the strip, so edge snapping leaves them alone.
        if StripController.current?.isManaged(windowKey: id) == true { return }
        drag = DragState("""),
(
"""        let windowId = mover.windowIdentifier(of: window)

        // Get current frame in AX space""",
"""        let windowId = mover.windowIdentifier(of: window)

        // A tiling shortcut takes the window off the strip so the two don't fight over it.
        if action != .undo { StripController.current?.release(windowKey: windowId) }

        // Get current frame in AX space"""),
])

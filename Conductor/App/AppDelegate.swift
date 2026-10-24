import AppKit
import ApplicationServices
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var menuBarController: MenuBarController?
    private var keyboardModule: KeyboardModule?
    private var mouseModule: MouseModule?
    private var windowModule: WindowModule?
    private var stripController: StripController?
    private var stripModule: StripModule?

    /// Longest a single Accessibility request may take before it fails (seconds).
    private static let accessibilityTimeout: Float = 0.5

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        // Never show in the Dock
        NSApp.setActivationPolicy(.accessory)

        // Bound every Accessibility call. Without this a hung app can block Conductor's main
        // thread for the system default of about six seconds per call.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.accessibilityTimeout)

        // Boot preferences, and pick up edits made to config.json in a text editor.
        PreferencesStore.shared.startWatchingFile()

        // Set up menu bar icon
        menuBarController = MenuBarController()

        NotificationCenter.default.addObserver(self, selector: #selector(configChanged(_:)),
                                               name: .configChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(permissionsGranted),
                                               name: .permissionsAllGranted, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(permissionsRevoked),
                                               name: .permissionsRevoked, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(retryPipeline),
                                               name: .retryPipeline, object: nil)

        // Check permissions; if granted straight away, start the event pipeline
        let perms = PermissionsManager.shared
        perms.checkAll()

        perms.startPolling()
        if perms.allGranted {
            startPipeline()
        } else {
            SettingsWindowController.shared.show()
        }

        // Apply launch-at-login preference
        applyLaunchAtLogin()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Brings any windows parked off-screen by the strip back before quitting.
        stripController?.stop()
        EventBus.shared.stop()
    }

    // MARK: - Pipeline

    @objc private func permissionsGranted() {
        startPipeline()
    }

    @objc private func permissionsRevoked() {
        stripController?.stop()
        EventBus.shared.stop()
    }

    @objc private func retryPipeline() {
        PermissionsManager.shared.checkAll()
        if PermissionsManager.shared.allGranted { startPipeline() }
    }

    private func startPipeline() {
        let bus = EventBus.shared
        guard !bus.isRunning else { return }

        let prefs = PreferencesStore.shared

        // Start tracking the frontmost app on the main thread BEFORE the tap runs,
        // so the tap thread never has to query NSWorkspace itself.
        AppFilter.startTracking()

        // Register modules in priority order
        let keyboard = KeyboardModule(config: prefs.config.keyboard)
        let mouse = MouseModule(config: prefs.config.mouse)
        let windows = WindowModule(config: prefs.config.windows)
        keyboardModule = keyboard
        mouseModule = mouse
        windowModule = windows

        // Windows the strip parked off-screen are stranded if Conductor crashed or was force-quit.
        if WindowRescue.previousSessionEndedUncleanly {
            Log.strip.notice("The strip did not shut down cleanly last time; gathering off-screen windows.")
            WindowRescue.gatherOffscreenWindows()
            WindowRescue.clearMarker()
        }

        // Strip: the controller owns the windows; the module feeds it hotkeys and scrolls.
        stripController?.stop()
        let strip = StripController(config: prefs.config.strip)
        StripController.current = strip
        stripController = strip
        let stripInput = StripModule(config: prefs.config.strip, controller: strip)
        stripModule = stripInput

        bus.replaceConsumers([keyboard, mouse, windows, stripInput])
        bus.setPauseShortcut(prefs.config.general.pauseShortcut.map(HotkeyParser.Combo.init(keySpec:)))

        bus.start()
        if prefs.config.strip.enabled { strip.start() }

    }

    @objc private func configChanged(_ note: Notification) {
        guard let cfg = note.object as? ConductorConfig else { return }
        applyLaunchAtLogin()
        EventBus.shared.setPauseShortcut(cfg.general.pauseShortcut.map(HotkeyParser.Combo.init(keySpec:)))
        keyboardModule?.update(config: cfg.keyboard)
        mouseModule?.update(config: cfg.mouse)
        windowModule?.update(config: cfg.windows)
        stripModule?.update(config: cfg.strip)
        stripController?.update(config: cfg.strip)
    }

    // MARK: - Login Item

    func applyLaunchAtLogin() {
        let desired = PreferencesStore.shared.config.general.launchAtLogin
        let current = LoginItemManager.isEnabled
        if desired != current {
            LoginItemManager.shared.setEnabled(desired)
        }
    }
}

// MARK: - Notification names

extension Notification.Name {
    static let permissionsRevoked = Notification.Name("com.conductor.permissionsRevoked")
    static let retryPipeline = Notification.Name("com.conductor.retryPipeline")
    static let permissionsAllGranted = Notification.Name("com.conductor.permissionsAllGranted")
}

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
    private var shelfController: ShelfController?
    private var convertController: ConvertController?
    private var shortcutRouter: ShortcutRouter?

    /// Termination signals (`kill`, a shell script stopping the app) end up in a normal quit, so the
    /// strip's parked windows come back instead of being left for `WindowRescue`.
    private var signalSources: [DispatchSourceSignal] = []

    /// The settings the modules were last given, to tell them only about what changed.
    private var lastAppliedConfig: DiretturConfig?

    /// Longest a single Accessibility request may take before it fails (seconds).
    private static let accessibilityTimeout: Float = 0.5

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        // Never show in the Dock
        NSApp.setActivationPolicy(.accessory)

        installTerminationHandlers()
        migrateDisplayIDs()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            // A display that was away when the ids changed gets its new id once it is back.
            Task { @MainActor in
                StripDisplays.invalidate()
                self?.migrateDisplayIDs()
            }
        }

        // Bound every Accessibility call. Without this a hung app can block Direttur's main
        // thread for the system default of about six seconds per call.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.accessibilityTimeout)

        // Boot preferences, and pick up edits made to config.json in a text editor.
        PreferencesStore.shared.startWatchingFile()

        // Set up menu bar icon
        menuBarController = MenuBarController()

        // The shelf watches the mouse itself, so it works before (and without) the event pipeline.
        let shelf = ShelfController(config: PreferencesStore.shared.config.shelf)
        ShelfController.current = shelf
        shelfController = shelf
        shelf.start()

        // Drag-to-convert watches the mouse itself too.
        let convert = ConvertController(config: PreferencesStore.shared.config.convert)
        ConvertController.current = convert
        convertController = convert
        convert.start()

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

    /// direttur:// links (registered in Info.plist).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { LinkRouter.handle(url) }
    }

    /// Display ids used to be vendor-model-serial; they are the system UUIDs now. Moves the lists of
    /// switched-off displays over for the displays connected.
    private func migrateDisplayIDs() {
        let store = PreferencesStore.shared
        var config = store.config
        if config.migrateDisplayIDs(using: StripDisplays.legacyIDMap()) {
            store.config = config
            store.persist()
        }
    }

    private func installTerminationHandlers() {
        for number in [SIGTERM, SIGHUP, SIGINT] {
            signal(number, SIG_IGN)       // handled by the dispatch source below instead
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        PreferencesStore.shared.flushPendingPersist()
        // Brings any windows parked off-screen by the strip back before quitting.
        stripController?.stop()
        shelfController?.stop()
        convertController?.stop()
        EventBus.shared.stop()
        CapsLockMapping.clear()   // Caps Lock goes back to being Caps Lock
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
        WindowModule.current = windows

        // Windows the strip parked off-screen are stranded if Direttur crashed or was force-quit.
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

        // One table for the plain key shortcuts (window, strip, system, key press, shelf, grab text).
        // The router comes after the keyboard module (remaps and tap-hold see keys first) and the mouse module.
        let table = ShortcutTable.compile(config: prefs.config)
        let router = ShortcutRouter(table: table)
        shortcutRouter = router
        logConflicts(of: table)

        bus.replaceConsumers([keyboard, mouse, router, windows, stripInput])
        bus.setPauseCombos(table.pauseCombos)
        bus.setAutoPauseApps(prefs.config.general.autoPauseBundleIds)
        bus.setInputNeeds(Self.inputNeeds(prefs.config))

        bus.start()
        if prefs.config.strip.enabled { strip.start() }

    }

    @objc private func configChanged(_ note: Notification) {
        guard let cfg = note.object as? DiretturConfig else { return }
        let old = lastAppliedConfig
        lastAppliedConfig = cfg
        applyLaunchAtLogin()
        // The shortcut table is rebuilt for every change and swapped in whole, only when it differs.
        let table = ShortcutTable.compile(config: cfg)
        if let router = shortcutRouter, router.table != table {
            router.update(table: table)
            EventBus.shared.setPauseCombos(table.pauseCombos)
            logConflicts(of: table)
        }
        EventBus.shared.setAutoPauseApps(cfg.general.autoPauseBundleIds)
        EventBus.shared.setInputNeeds(Self.inputNeeds(cfg))
        // Each module is only told when its own part of the settings changed (a slider drag used to
        // restart the shelf's mouse monitors and redo layouts for every unrelated change).
        if old == nil || differs(old?.keyboard, cfg.keyboard) { keyboardModule?.update(config: cfg.keyboard) }
        if old == nil || differs(old?.mouse, cfg.mouse) { mouseModule?.update(config: cfg.mouse) }
        if old == nil || differs(old?.windows, cfg.windows) { windowModule?.update(config: cfg.windows) }
        if old?.strip != cfg.strip {
            stripModule?.update(config: cfg.strip)
            stripController?.update(config: cfg.strip)
        }
        if old?.shelf != cfg.shelf {
            shelfController?.update(config: cfg.shelf)
        }
        convertController?.update(config: cfg.convert)
    }

    private func logConflicts(of table: ShortcutTable) {
        for conflict in table.conflicts {
            Log.input.notice("Shortcut conflict: \(conflict.message, privacy: .public)")
        }
    }

    /// Keyboard, mouse and window settings aren't Equatable, so they are compared by their encoded form.
    private func differs<T: Encodable>(_ a: T?, _ b: T) -> Bool {
        guard let a else { return true }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(a)) != (try? encoder.encode(b))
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
    static let permissionsRevoked = Notification.Name("com.jacquesx.direttur.permissionsRevoked")
    static let retryPipeline = Notification.Name("com.jacquesx.direttur.retryPipeline")
    static let permissionsAllGranted = Notification.Name("com.jacquesx.direttur.permissionsAllGranted")
}


extension AppDelegate {
    /// Which busy event streams the settings actually use (see `EventBus.InputNeeds`).
    static func inputNeeds(_ cfg: DiretturConfig) -> EventBus.InputNeeds {
        let mouse = cfg.mouse.enabled
        return EventBus.InputNeeds(
            leftMouseDrags: cfg.windows.enabled && cfg.windows.snapToEdges.enabled,
            otherMouseDrags: mouse && !(cfg.mouse.gestureMappings.isEmpty && cfg.mouse.buttonMappings.isEmpty),
            scrolling: (mouse && (cfg.mouse.smoothScrolling.enabled || cfg.mouse.scrollDirection.overrideSystem))
                || (cfg.strip.enabled && cfg.strip.scrollModifierEnabled)
        )
    }
}

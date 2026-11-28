import AppKit
import Combine
import SwiftUI

extension Notification.Name {
    /// Asks the menu bar popover to close (posted before a popover button opens something else).
    static let closeMenuBarPopover = Notification.Name("com.jacquesx.direttur.closeMenuBarPopover")
}

@MainActor
final class SettingsWindowController: NSWindowController {

    static let shared = SettingsWindowController()

    private static func makeContent() -> NSHostingController<some View> {
        NSHostingController(rootView: AppSettingsRootView()
            .environmentObject(PreferencesStore.shared)
            .environmentObject(PermissionsManager.shared)
            .environmentObject(KeyboardCleaningMode.shared))
    }

    private var closeObserver: NSObjectProtocol?
    private var lastSize = NSSize(width: 860, height: 620)

    private init() {
        let window = NSWindow(contentViewController: Self.makeContent())
        window.title = "Direttur"
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.setContentSize(NSSize(width: 860, height: 620))
        window.minSize = NSSize(width: 720, height: 520)
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)

        // A normal window, like Spazju's and Folja's: it no longer floats above everything else.
        window.hidesOnDeactivate = false

        // A closed settings window keeps no views alive: the whole SwiftUI tree (and everything it
        // observes) is dropped, and built again the next time the window opens.
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            guard let self, let window else { return }
            self.lastSize = window.contentLayoutRect.size
            DispatchQueue.main.async { window.contentViewController = nil }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Shows the settings window, optionally on a specific pane.
    func show(tab: SettingsView.Tab? = nil) {
        if let tab { SettingsRouter.shared.tab = tab }
        if let window, window.contentViewController == nil {
            window.contentViewController = Self.makeContent()
            window.setContentSize(lastSize)
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct AppSettingsRootView: View {

    @EnvironmentObject var permissions: PermissionsManager
    @AppStorage("hasCompletedInitialSetup") private var didCompleteOnboarding = false

    var body: some View {
        if didCompleteOnboarding {
            SettingsView()
        } else {
            OnboardingView {
                didCompleteOnboarding = true
            }
        }
    }
}

@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var eventMonitor: Any?
    private var contextMenu: NSMenu?
    private var pauseItem: NSMenuItem?
    private var pauseObserver: AnyCancellable?
    private var manualPauseObserver: AnyCancellable?

    override init() {
        super.init()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem?.button {
            // The Direttur baton-and-windows glyph (a template image, so macOS tints it for
            // light and dark menu bars). Falls back to a system symbol if the asset is missing.
            let glyph = NSImage(named: "MenuBarIcon")
                ?? NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: nil)
            glyph?.isTemplate = true
            glyph?.accessibilityDescription = "Direttur"
            button.image = glyph
            button.action = #selector(togglePopover)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        buildMenu()

        // While paused the icon gets a slash and dims, so it is obvious that remaps and shortcuts
        // are off; the tooltip says whether you paused it or an app on the auto-pause list did.
        let bus = EventBus.shared
        pauseObserver = Publishers.CombineLatest3(bus.$isPaused, bus.$isManuallyPaused, bus.$autoPausedFor)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] paused, manual, app in
                guard let self, let button = self.statusItem?.button else { return }
                button.image = paused ? self.pausedGlyph : self.glyph
                button.appearsDisabled = paused
                button.toolTip = manual ? "Direttur is paused"
                    : app.map { "Direttur is paused while \($0) is in front" } ?? "Direttur"
                self.pauseItem?.title = manual ? "Resume Direttur" : "Pause Direttur"
            }
        // A pause or resume by hand gets a brief on-screen message. Switching to an app on the
        // auto-pause list happens all the time, so that only shows in the icon.
        manualPauseObserver = bus.$isManuallyPaused
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { manual in
                if manual {
                    Toast.shared.show("Direttur paused", symbol: "pause.fill")
                } else if let app = EventBus.shared.autoPausedFor {
                    Toast.shared.show("Still paused while \(app) is in front", symbol: "pause.fill")
                } else {
                    Toast.shared.show("Direttur resumed", symbol: "play.fill")
                }
            }
    }

    /// The menu bar glyph, and the same with a slash through it for "paused".
    private lazy var glyph: NSImage? = statusItem?.button?.image
    private lazy var pausedGlyph: NSImage? = glyph.map(MenuBarController.slashed)

    private static func slashed(_ base: NSImage) -> NSImage {
        let size = base.size
        let image = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            let slash = NSBezierPath()
            slash.move(to: CGPoint(x: rect.minX + 1.5, y: rect.maxY - 1.5))
            slash.line(to: CGPoint(x: rect.maxX - 1.5, y: rect.minY + 1.5))
            slash.lineCapStyle = .round
            // Cut a gap around the slash so it reads clearly against the glyph, then draw it.
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            slash.lineWidth = 3.5
            slash.stroke()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setStroke()
            slash.lineWidth = 1.5
            slash.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Direttur (paused)"
        return image
    }

    // MARK: - Popover

    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp {
            closePopover()
            contextMenu?.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
            return
        }

        if let popover, popover.isShown {
            closePopover()
        } else {
            showPopover(from: button)
        }
    }

    private func showPopover(from button: NSButton) {
        PermissionsManager.shared.checkAll()
        if popover == nil {
            let p = NSPopover()
            p.behavior = .transient
            p.delegate = self
            p.contentViewController = NSHostingController(
                rootView: MenuBarPopoverView()
                    .environmentObject(PreferencesStore.shared)
                    .environmentObject(PermissionsManager.shared)
                    .environmentObject(KeyboardCleaningMode.shared)
            )
            popover = p
        }
        popover?.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)

        // Close popover when user clicks elsewhere
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.closePopover()
        }
    }

    /// However it closed (a click elsewhere, Escape, the button), the popover's views are let go and
    /// the click monitor removed; both are made again the next time it opens.
    func popoverDidClose(_ notification: Notification) {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        popover?.contentViewController = nil
        popover = nil
    }

    private func closePopover() {
        popover?.performClose(nil)
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    // MARK: - Right-click menu

    private func buildMenu() {
        let menu = NSMenu()
        let settingsItem = NSMenuItem(title: "Open Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        let pause = NSMenuItem(title: "Pause Direttur", action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)
        pauseItem = pause
        let cleaningItem = NSMenuItem(title: "Keyboard Cleaning Mode", action: #selector(toggleKeyboardCleaningMode), keyEquivalent: "")
        cleaningItem.target = self
        menu.addItem(cleaningItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Direttur", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp
        menu.addItem(quitItem)
        contextMenu = menu

        NotificationCenter.default.addObserver(forName: .closeMenuBarPopover, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.closePopover() }
        }
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.show()
    }

    @objc private func togglePause() {
        EventBus.shared.togglePaused()
    }

    @objc private func toggleKeyboardCleaningMode() {
        if KeyboardCleaningMode.shared.isActive {
            KeyboardCleaningMode.shared.stop()
        } else if EventBus.shared.isRunning {
            KeyboardCleaningMode.shared.start()
        }
    }
}

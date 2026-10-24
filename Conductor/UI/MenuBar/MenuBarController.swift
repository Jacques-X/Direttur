import AppKit
import Combine
import SwiftUI

extension Notification.Name {
    /// Asks the menu bar popover to close (posted before a popover button opens something else).
    static let closeMenuBarPopover = Notification.Name("com.conductor.closeMenuBarPopover")
}

@MainActor
final class SettingsWindowController: NSWindowController {

    static let shared = SettingsWindowController()

    private init() {
        let rootView = AppSettingsRootView()
            .environmentObject(PreferencesStore.shared)
            .environmentObject(PermissionsManager.shared)
            .environmentObject(KeyboardCleaningMode.shared)
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Conductor"
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.setContentSize(NSSize(width: 720, height: 540))
        window.minSize = NSSize(width: 420, height: 480)
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)

        // Conductor's own window floats above other windows while it is open.
        window.level = .floating
        window.hidesOnDeactivate = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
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
final class MenuBarController {

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var eventMonitor: Any?
    private var contextMenu: NSMenu?
    private var pauseItem: NSMenuItem?
    private var pauseObserver: AnyCancellable?

    init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem?.button {
            // The Conductor baton-and-windows glyph (a template image, so macOS tints it for
            // light and dark menu bars). Falls back to a system symbol if the asset is missing.
            let glyph = NSImage(named: "MenuBarIcon")
                ?? NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: nil)
            glyph?.isTemplate = true
            glyph?.accessibilityDescription = "Conductor"
            button.image = glyph
            button.action = #selector(togglePopover)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        buildMenu()

        // While paused the icon is dimmed, so it is obvious that remaps and shortcuts are off.
        pauseObserver = EventBus.shared.$isPaused
            .receive(on: DispatchQueue.main)
            .sink { [weak self] paused in
                self?.statusItem?.button?.appearsDisabled = paused
                self?.pauseItem?.title = paused ? "Resume Conductor" : "Pause Conductor"
            }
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
        let pause = NSMenuItem(title: "Pause Conductor", action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)
        pauseItem = pause
        let gatherItem = NSMenuItem(title: "Gather Off-Screen Windows", action: #selector(gatherWindows), keyEquivalent: "")
        gatherItem.target = self
        menu.addItem(gatherItem)
        let cleaningItem = NSMenuItem(title: "Keyboard Cleaning Mode", action: #selector(toggleKeyboardCleaningMode), keyEquivalent: "")
        cleaningItem.target = self
        menu.addItem(cleaningItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Conductor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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

    @objc private func gatherWindows() {
        guard PermissionsManager.shared.hasAccessibility else { return }
        WindowRescue.gatherOffscreenWindows { StripController.current?.isManaged(windowKey: $0) == true }
    }

    @objc private func toggleKeyboardCleaningMode() {
        if KeyboardCleaningMode.shared.isActive {
            KeyboardCleaningMode.shared.stop()
        } else if EventBus.shared.isRunning {
            KeyboardCleaningMode.shared.start()
        }
    }
}

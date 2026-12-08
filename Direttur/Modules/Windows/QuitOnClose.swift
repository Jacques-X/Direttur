import AppKit
import ApplicationServices

/// Quits an app when you close its last window, the way apps work on other systems.
///
/// Only a window you close counts: an app that starts without windows, has its windows minimised,
/// is hidden, or still has a window on another Space is left running. Apps on the excluded list (Finder by default)
/// and apps that live only in the menu bar are never quit. Apps that ask to save changes still ask,
/// because Direttur asks them to quit the normal way.
final class QuitOnClose {
    static let shared = QuitOnClose()

    private var isRunning = false
    private var excluded: Set<String> = []
    /// Apps subscribed to on the shared hub (one Accessibility observer per app, shared with the strip).
    private var observed: Set<pid_t> = []
    private lazy var hubClient: AXAppObserverHub.Client = AXAppObserverHub.Client { [weak self] element, notification in
        self?.handle(element, notification)
    }
    /// Every window seen per app, on any Space. Accessibility lists only the current Space's windows,
    /// so these are what tell Direttur an app still has a window somewhere else.
    private var seen: [pid_t: [AXUIElement]] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []
    /// One pending check per app, so closing several windows at once checks once.
    private var pendingChecks: [pid_t: DispatchWorkItem] = [:]
    private var rescanWork: DispatchWorkItem?
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    /// How long to wait after a window closes before looking. Apps that swap one window for another
    /// (a welcome window for a document, say) open the new one within this time.
    private static let settleDelay: TimeInterval = 0.6

    /// Applies the Windows settings. Call on the main thread.
    func update(config: WindowsConfig) {
        excluded = Set(config.quitOnCloseExcluded)
        let wanted = config.enabled && config.quitOnClose
        if wanted && !isRunning { start() } else if !wanted && isRunning { stop() }
    }

    // MARK: - Lifecycle

    private func start() {
        guard AXIsProcessTrusted() else { return }
        isRunning = true
        for app in NSWorkspace.shared.runningApplications where isCandidate(app) { observe(app) }

        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.runningApplication else { return }
            // A launching app often isn't ready to be observed yet.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.isRunning, self.isCandidate(app) else { return }
                self.observe(app)
            }
        })
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.runningApplication else { return }
            self?.forget(app.processIdentifier)
        })
        // Windows on other Spaces become visible to Accessibility once you go there.
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.scheduleRescan() })
        Log.windows.info("Quit on close is on")
    }

    private func stop() {
        isRunning = false
        for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspaceTokens.removeAll()
        rescanWork?.cancel()
        rescanWork = nil
        for pid in Array(observed) { forget(pid) }
    }

    /// Swiping through several Spaces sends one notification per Space; sweep once they stop.
    private func scheduleRescan() {
        rescanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rescan() }
        rescanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func rescan() {
        rescanWork = nil
        guard isRunning else { return }
        for pid in observed {
            let known = seen[pid] ?? []
            for window in AXUIElementCreateApplication(pid).windows ?? []
            where !known.contains(where: { CFEqual($0, window) }) && Self.isWindow(window) {
                watch(window, pid: pid)
            }
        }
    }

    private func forget(_ pid: pid_t) {
        pendingChecks.removeValue(forKey: pid)?.cancel()
        seen[pid] = nil
        if observed.remove(pid) != nil {
            AXAppObserverHub.shared.unsubscribe(hubClient, pid: pid)
        }
    }

    // MARK: - Observing

    /// Ordinary apps with a Dock icon, other than Direttur. The excluded list is checked when a
    /// window closes, so editing it takes effect straight away.
    private func isCandidate(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && app.processIdentifier != ownPID && !app.isTerminated
    }

    private func observe(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard !observed.contains(pid) else { return }
        let axApp = AXUIElementCreateApplication(pid)
        guard AXAppObserverHub.shared.subscribe(hubClient, pid: pid, element: axApp, appLevel: true,
                                                notifications: [kAXWindowCreatedNotification]) else { return }
        observed.insert(pid)
        for window in Self.windows(of: axApp) { watch(window, pid: pid) }
    }

    private func watch(_ window: AXUIElement, pid: pid_t) {
        var list = seen[pid] ?? []
        guard !list.contains(where: { CFEqual($0, window) }) else { return }
        list.append(window)
        seen[pid] = list
        AXAppObserverHub.shared.subscribe(hubClient, pid: pid, element: window, appLevel: false,
                                          notifications: [kAXUIElementDestroyedNotification])
    }

    private func handle(_ element: AXUIElement, _ notification: String) {
        guard isRunning else { return }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, observed.contains(pid) else { return }
        switch notification {
        case kAXWindowCreatedNotification:
            pendingChecks.removeValue(forKey: pid)?.cancel()
            watch(element, pid: pid)
        case kAXUIElementDestroyedNotification:
            scheduleCheck(pid)
        default:
            break
        }
    }

    // MARK: - Deciding

    private func scheduleCheck(_ pid: pid_t) {
        pendingChecks.removeValue(forKey: pid)?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingChecks[pid] = nil
            self.quitIfWindowless(pid)
        }
        pendingChecks[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    private func quitIfWindowless(_ pid: pid_t) {
        guard isRunning, !EventBus.shared.isPaused,
              let app = NSRunningApplication(processIdentifier: pid),
              isCandidate(app),
              !app.isHidden
        else { return }
        if let id = app.bundleIdentifier, excluded.contains(id) { return }
        let axApp = AXUIElementCreateApplication(pid)
        // Windows seen earlier that still exist, wherever they are now.
        let remaining = (seen[pid] ?? []).filter(Self.isWindow)
        seen[pid] = remaining
        guard remaining.isEmpty, Self.windows(of: axApp).isEmpty else { return }
        Log.windows.info("Quitting \(app.localizedName ?? "an app", privacy: .public): its last window closed")
        app.terminate()
    }

    /// The app's windows that Accessibility can see on this Space, minimised ones included.
    private static func windows(of axApp: AXUIElement) -> [AXUIElement] {
        (axApp.windows ?? []).filter(isWindow)
    }

    /// A standard window or dialog that still exists. Palettes, popovers and other floating panels
    /// don't keep an app open; a closed window no longer answers at all.
    private static func isWindow(_ element: AXUIElement) -> Bool {
        let subrole = element.string(kAXSubroleAttribute)
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
    }
}

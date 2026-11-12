import AppKit
import ApplicationServices

/// Quits an app when you close its last window, the way apps work on other systems.
///
/// Only a window you close counts: an app that starts without windows, has its windows minimised,
/// is hidden, or still has a window on another Space is left running. Apps on the excluded list (Finder by default)
/// and apps that live only in the menu bar are never quit. Apps that ask to save changes still ask,
/// because Conductor asks them to quit the normal way.
final class QuitOnClose {
    static let shared = QuitOnClose()

    private var isRunning = false
    private var excluded: Set<String> = []
    private var observers: [pid_t: AXObserver] = [:]
    /// Every window seen per app, on any Space. Accessibility lists only the current Space's windows,
    /// so these are what tell Conductor an app still has a window somewhere else.
    private var seen: [pid_t: [AXUIElement]] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []
    /// One pending check per app, so closing several windows at once checks once.
    private var pendingChecks: [pid_t: DispatchWorkItem] = [:]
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
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            // A launching app often isn't ready to be observed yet.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.isRunning, self.isCandidate(app) else { return }
                self.observe(app)
            }
        })
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.forget(app.processIdentifier)
        })
        // Windows on other Spaces become visible to Accessibility once you go there.
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.rescan() })
        Log.windows.info("Quit on close is on")
    }

    private func stop() {
        isRunning = false
        for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspaceTokens.removeAll()
        for pid in Array(observers.keys) { forget(pid) }
    }

    private func rescan() {
        guard isRunning else { return }
        for (pid, observer) in observers {
            for window in Self.windows(of: AXUIElementCreateApplication(pid)) { watch(window, pid: pid, with: observer) }
        }
    }

    private func forget(_ pid: pid_t) {
        pendingChecks.removeValue(forKey: pid)?.cancel()
        seen[pid] = nil
        if let observer = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    // MARK: - Observing

    /// Ordinary apps with a Dock icon, other than Conductor. The excluded list is checked when a
    /// window closes, so editing it takes effect straight away.
    private func isCandidate(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && app.processIdentifier != ownPID && !app.isTerminated
    }

    private var refcon: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func observe(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard observers[pid] == nil else { return }
        var created: AXObserver?
        guard AXObserverCreate(pid, QuitOnClose.callback, &created) == .success, let observer = created else { return }
        let axApp = AXUIElementCreateApplication(pid)
        _ = AXObserverAddNotification(observer, axApp, kAXWindowCreatedNotification as CFString, refcon)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
        for window in Self.windows(of: axApp) { watch(window, pid: pid, with: observer) }
    }

    private func watch(_ window: AXUIElement, pid: pid_t, with observer: AXObserver) {
        var list = seen[pid] ?? []
        guard !list.contains(where: { CFEqual($0, window) }) else { return }
        list.append(window)
        seen[pid] = list
        _ = AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString, refcon)
    }

    private static let callback: AXObserverCallback = { _, element, notification, refcon in
        guard let refcon else { return }
        let owner = Unmanaged<QuitOnClose>.fromOpaque(refcon).takeUnretainedValue()
        owner.handle(element, notification as String)
    }

    private func handle(_ element: AXUIElement, _ notification: String) {
        guard isRunning else { return }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, let observer = observers[pid] else { return }
        switch notification {
        case kAXWindowCreatedNotification:
            pendingChecks.removeValue(forKey: pid)?.cancel()
            watch(element, pid: pid, with: observer)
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
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &ref) == .success,
              let list = ref as? [AXUIElement] else { return [] }
        return list.filter(isWindow)
    }

    /// A standard window or dialog that still exists. Palettes, popovers and other floating panels
    /// don't keep an app open; a closed window no longer answers at all.
    private static func isWindow(_ element: AXUIElement) -> Bool {
        var subrole: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success else {
            return false
        }
        let value = subrole as? String
        return value == kAXStandardWindowSubrole || value == kAXDialogSubrole
    }
}

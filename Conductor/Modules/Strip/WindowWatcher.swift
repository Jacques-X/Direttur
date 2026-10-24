import AppKit
import ApplicationServices

protocol WindowWatcherDelegate: AnyObject {
    func watcher(_ watcher: WindowWatcher, windowAppeared window: ManagedWindow)
    func watcher(_ watcher: WindowWatcher, windowGone key: String)
    func watcher(_ watcher: WindowWatcher, windowFocused key: String)
    /// A window moved or resized (this includes moves made by the strip itself).
    func watcher(_ watcher: WindowWatcher, windowChanged key: String)
}

/// Follows windows across all running apps using Accessibility observers.
/// Everything runs on the main run loop, so delegate calls happen on the main thread.
final class WindowWatcher {

    weak var delegate: WindowWatcherDelegate?
    var excludedBundleIds: Set<String> = []
    private(set) var isRunning = false

    private var observers: [pid_t: AXObserver] = [:]
    private var known: [String: AXManagedWindow] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    var allWindows: [ManagedWindow] { Array(known.values) }

    func window(forKey key: String) -> ManagedWindow? { known[key] }

    // MARK: - Lifecycle

    /// Starts observing and returns every eligible window that already exists.
    func start() -> [ManagedWindow] {
        guard !isRunning else { return [] }
        isRunning = true

        var found: [ManagedWindow] = []
        for app in NSWorkspace.shared.runningApplications where shouldObserve(app) {
            found.append(contentsOf: observe(app))
        }

        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            // A launching app usually has no windows yet; look again shortly.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.isRunning, self.shouldObserve(app) else { return }
                for window in self.observe(app) {
                    self.delegate?.watcher(self, windowAppeared: window)
                }
            }
        })
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            self.forget(pid: app.processIdentifier)
        })
        return found
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspaceTokens.removeAll()
        for observer in observers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observers.removeAll()
        known.removeAll()
    }

    /// Looks for windows that were not seen before (for example after switching Spaces).
    func rescan() -> [ManagedWindow] {
        guard isRunning else { return [] }
        var found: [ManagedWindow] = []
        for app in NSWorkspace.shared.runningApplications where shouldObserve(app) {
            found.append(contentsOf: observe(app))
        }
        return found
    }

    // MARK: - Observation

    private func shouldObserve(_ app: NSRunningApplication) -> Bool {
        guard app.activationPolicy == .regular,
              app.processIdentifier != ownPID,
              !app.isTerminated
        else { return false }
        if let id = app.bundleIdentifier, excludedBundleIds.contains(id) { return false }
        return true
    }

    private var refcon: UnsafeMutableRawPointer {
        Unmanaged.passUnretained(self).toOpaque()
    }

    private func observe(_ app: NSRunningApplication) -> [ManagedWindow] {
        let pid = app.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)

        if observers[pid] == nil {
            var created: AXObserver?
            guard AXObserverCreate(pid, WindowWatcher.callback, &created) == .success, let observer = created else {
                return []
            }
            let appNotifications = [
                kAXWindowCreatedNotification,
                kAXFocusedWindowChangedNotification,
                kAXApplicationActivatedNotification,
            ]
            for notification in appNotifications {
                _ = AXObserverAddNotification(observer, axApp, notification as CFString, refcon)
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            observers[pid] = observer
        }

        var result: [ManagedWindow] = []
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &ref) == .success,
           let list = ref as? [AXUIElement] {
            for element in list {
                if let window = register(element) { result.append(window) }
            }
        }
        return result
    }

    private func register(_ element: AXUIElement) -> AXManagedWindow? {
        guard let window = AXManagedWindow(element: element) else { return nil }
        guard known[window.key] == nil else { return nil }
        guard !excludedBundleIds.contains(window.bundleId), window.isEligible else { return nil }
        known[window.key] = window

        if let observer = observers[window.pid] {
            let windowNotifications = [
                kAXUIElementDestroyedNotification,
                kAXWindowMovedNotification,
                kAXWindowResizedNotification,
                kAXWindowMiniaturizedNotification,
                kAXWindowDeminiaturizedNotification,
            ]
            for notification in windowNotifications {
                _ = AXObserverAddNotification(observer, element, notification as CFString, refcon)
            }
        }
        return window
    }

    private func forget(pid: pid_t) {
        if let observer = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        for (key, window) in known where window.pid == pid {
            known[key] = nil
            delegate?.watcher(self, windowGone: key)
        }
    }

    // MARK: - Notifications

    private static let callback: AXObserverCallback = { _, element, notification, refcon in
        guard let refcon else { return }
        let watcher = Unmanaged<WindowWatcher>.fromOpaque(refcon).takeUnretainedValue()
        watcher.handle(element: element, notification: notification as String)
    }

    /// The key of a window we already track. Called for every move and resize notification, which
    /// the strip triggers once per window per animation frame, so it must not scan every window.
    private func knownKey(for element: AXUIElement) -> String? {
        // Fast path: the window's id is its key.
        let key = WindowMover.shared.windowIdentifier(of: element)
        if let window = known[key], window.isSame(as: element) { return key }
        // A destroyed element may no longer report its id; fall back to comparing elements.
        return known.values.first(where: { $0.isSame(as: element) })?.key
    }

    /// For app-level notifications the element is the application; ask it for its focused window.
    private func focusedKey(ofApp element: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &ref) == .success,
              let value = ref,
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return knownKey(for: value as! AXUIElement)
    }

    private func handle(element: AXUIElement, notification: String) {
        guard isRunning else { return }
        switch notification {
        case kAXWindowCreatedNotification:
            // Windows often report incomplete attributes at the instant they are created.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.isRunning, let window = self.register(element) else { return }
                self.delegate?.watcher(self, windowAppeared: window)
            }

        case kAXFocusedWindowChangedNotification:
            // The element is normally the newly focused window itself.
            if let key = knownKey(for: element) ?? focusedKey(ofApp: element) {
                delegate?.watcher(self, windowFocused: key)
            }

        case kAXApplicationActivatedNotification:
            if let key = focusedKey(ofApp: element) {
                delegate?.watcher(self, windowFocused: key)
            }

        case kAXUIElementDestroyedNotification:
            guard let key = knownKey(for: element) else { return }
            known[key] = nil
            delegate?.watcher(self, windowGone: key)

        case kAXWindowMiniaturizedNotification:
            guard let key = knownKey(for: element) else { return }
            known[key] = nil
            delegate?.watcher(self, windowGone: key)

        case kAXWindowDeminiaturizedNotification:
            if let window = register(element) {
                delegate?.watcher(self, windowAppeared: window)
            }

        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            if let key = knownKey(for: element) {
                delegate?.watcher(self, windowChanged: key)
            }

        default:
            break
        }
    }
}

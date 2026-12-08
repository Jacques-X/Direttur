import AppKit
import ApplicationServices

protocol WindowWatcherDelegate: AnyObject {
    func watcher(_ watcher: WindowSource, windowAppeared window: ManagedWindow)
    func watcher(_ watcher: WindowSource, windowGone key: String)
    func watcher(_ watcher: WindowSource, windowFocused key: String)
}

/// One Accessibility observer per app, shared by everything that wants window notifications (the strip's
/// `WindowWatcher` and `QuitOnClose`). Main thread only. The hub owns the `AXObserver` and its run loop source
/// (main run loop, common modes), counts which clients want which notification on which element, registers
/// each (element, notification) once, and tears the observer down when the last client lets go of the app.
final class AXAppObserverHub {
    static let shared = AXAppObserverHub()

    /// A subscriber. Keep it for as long as you want events; identity is what the hub counts.
    final class Client {
        let handler: (_ element: AXUIElement, _ notification: String) -> Void
        init(_ handler: @escaping (_ element: AXUIElement, _ notification: String) -> Void) {
            self.handler = handler
        }
    }

    private final class Registration {
        let element: AXUIElement
        let notification: String
        /// Registered on the application element: delivered whatever element the event names
        /// (`kAXFocusedWindowChangedNotification` names the window).
        let appLevel: Bool
        var clients: [Client] = []
        /// False if the system refused the registration; the next subscriber tries again.
        var isActive = false
        init(element: AXUIElement, notification: String, appLevel: Bool) {
            self.element = element
            self.notification = notification
            self.appLevel = appLevel
        }
        func matches(element other: AXUIElement, notification name: String, appLevel isApp: Bool) -> Bool {
            notification == name && appLevel == isApp && (appLevel || CFEqual(element, other))
        }
    }

    private final class Entry {
        let observer: AXObserver
        var registrations: [Registration] = []
        init(observer: AXObserver) { self.observer = observer }
    }

    private var entries: [pid_t: Entry] = [:]

    private var refcon: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    /// Asks for `notifications` on `element` (the application element when `appLevel`) of the app `pid`.
    /// Creates the app's observer on first use. Returns false if no observer could be created.
    @discardableResult
    func subscribe(_ client: Client, pid: pid_t, element: AXUIElement, appLevel: Bool,
                   notifications: [String]) -> Bool {
        guard let entry = entry(for: pid) else { return false }
        for name in notifications {
            let registration: Registration
            if let existing = entry.registrations.first(where: {
                $0.matches(element: element, notification: name, appLevel: appLevel)
            }) {
                registration = existing
            } else {
                registration = Registration(element: element, notification: name, appLevel: appLevel)
                entry.registrations.append(registration)
            }
            if !registration.clients.contains(where: { $0 === client }) { registration.clients.append(client) }
            if !registration.isActive {
                let result = AXObserverAddNotification(entry.observer, element, name as CFString, refcon)
                registration.isActive = result == .success || result == .notificationAlreadyRegistered
            }
        }
        return true
    }

    /// Drops everything `client` asked for on the app `pid`. The observer goes when nobody is left.
    func unsubscribe(_ client: Client, pid: pid_t) {
        guard let entry = entries[pid] else { return }
        entry.registrations.removeAll { registration in
            registration.clients.removeAll { $0 === client }
            guard registration.clients.isEmpty else { return false }
            if registration.isActive {
                _ = AXObserverRemoveNotification(entry.observer, registration.element, registration.notification as CFString)
            }
            return true
        }
        if entry.registrations.isEmpty { tearDown(pid) }
    }

    /// Drops everything `client` asked for, on every app.
    func unsubscribeAll(_ client: Client) {
        for pid in Array(entries.keys) { unsubscribe(client, pid: pid) }
    }

    /// Number of apps with a live observer (for tests and diagnostics).
    var observedAppCount: Int { entries.count }

    private func entry(for pid: pid_t) -> Entry? {
        if let entry = entries[pid] { return entry }
        var created: AXObserver?
        guard AXObserverCreate(pid, AXAppObserverHub.callback, &created) == .success, let observer = created else {
            return nil
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        let entry = Entry(observer: observer)
        entries[pid] = entry
        return entry
    }

    private func tearDown(_ pid: pid_t) {
        guard let entry = entries.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
    }

    private static let callback: AXObserverCallback = { observer, element, notification, refcon in
        guard let refcon else { return }
        let hub = Unmanaged<AXAppObserverHub>.fromOpaque(refcon).takeUnretainedValue()
        hub.dispatch(observer: observer, element: element, notification: notification as String)
    }

    private func dispatch(observer: AXObserver, element: AXUIElement, notification: String) {
        guard let entry = entries.values.first(where: { CFEqual($0.observer, observer) }) else { return }
        let named = entry.registrations.filter { $0.notification == notification }
        var matching = named.filter { $0.appLevel || CFEqual($0.element, element) }
        // A destroyed element may no longer compare equal to the one registered: tell everyone who
        // listens for this notification on the app, as the per-client observers used to.
        if matching.isEmpty { matching = named }
        var targets: [Client] = []
        for registration in matching {
            for client in registration.clients where !targets.contains(where: { $0 === client }) {
                targets.append(client)
            }
        }
        for client in targets { client.handler(element, notification) }
    }
}

/// Follows windows across all running apps using Accessibility observers (shared through `AXAppObserverHub`).
/// Everything runs on the main run loop, so delegate calls happen on the main thread.
final class WindowWatcher {

    weak var delegate: WindowWatcherDelegate?
    var excludedBundleIds: Set<String> = []
    private(set) var isRunning = false

    /// Apps this watcher has subscribed to on the hub.
    private var observedPIDs: Set<pid_t> = []
    private lazy var hubClient: AXAppObserverHub.Client = AXAppObserverHub.Client { [weak self] element, notification in
        self?.handle(element: element, notification: notification)
    }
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
            guard let app = note.runningApplication else { return }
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
            guard let self, let app = note.runningApplication else { return }
            self.forget(pid: app.processIdentifier)
        })
        return found
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspaceTokens.removeAll()
        AXAppObserverHub.shared.unsubscribeAll(hubClient)
        observedPIDs.removeAll()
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

    private func observe(_ app: NSRunningApplication) -> [ManagedWindow] {
        let pid = app.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)

        if !observedPIDs.contains(pid) {
            let appNotifications = [
                kAXWindowCreatedNotification,
                kAXFocusedWindowChangedNotification,
                kAXApplicationActivatedNotification,
            ]
            guard AXAppObserverHub.shared.subscribe(hubClient, pid: pid, element: axApp, appLevel: true,
                                                    notifications: appNotifications) else {
                return []
            }
            observedPIDs.insert(pid)
        }

        var result: [ManagedWindow] = []
        for element in axApp.windows ?? [] {
            if let window = register(element) { result.append(window) }
        }
        return result
    }

    private func register(_ element: AXUIElement) -> AXManagedWindow? {
        guard let window = AXManagedWindow(element: element) else { return nil }
        guard known[window.key] == nil else { return nil }
        guard !excludedBundleIds.contains(window.bundleId), window.isEligible else { return nil }
        known[window.key] = window

        if observedPIDs.contains(window.pid) {
            let windowNotifications = [
                kAXUIElementDestroyedNotification,
                kAXWindowMiniaturizedNotification,
                kAXWindowDeminiaturizedNotification,
            ]
            AXAppObserverHub.shared.subscribe(hubClient, pid: window.pid, element: element, appLevel: false,
                                              notifications: windowNotifications)
        }
        return window
    }

    private func forget(pid: pid_t) {
        if observedPIDs.remove(pid) != nil {
            AXAppObserverHub.shared.unsubscribe(hubClient, pid: pid)
        }
        for (key, window) in known where window.pid == pid {
            known[key] = nil
            delegate?.watcher(self, windowGone: key)
        }
    }

    // MARK: - Notifications

    /// The key of a window we already track. It must not scan every window on the fast path.
    private func knownKey(for element: AXUIElement) -> String? {
        // Fast path: the window's id is its key.
        let key = WindowMover.shared.windowIdentifier(of: element)
        if let window = known[key], window.isSame(as: element) { return key }
        // A destroyed element may no longer report its id; fall back to comparing elements.
        return known.values.first(where: { $0.isSame(as: element) })?.key
    }

    /// For app-level notifications the element is the application; ask it for its focused window.
    private func focusedKey(ofApp element: AXUIElement) -> String? {
        guard let window = element.focusedWindow else { return nil }
        return knownKey(for: window)
    }

    /// Seconds after `kAXWindowCreatedNotification` at which to try to register a new window.
    /// Windows often report incomplete attributes at the instant they are created, and Mac Catalyst
    /// apps (WhatsApp, Messages-style apps) can take most of a second before the window has its
    /// standard subrole and a settable size. A window that is still not eligible after the last try
    /// (a dialog, a fixed-size panel) is left alone; focusing it later tries once more.
    static let registrationDelays: [TimeInterval] = [0.15, 0.5, 1.5]

    private func registerWhenReady(_ element: AXUIElement, attempt: Int) {
        let delays = Self.registrationDelays
        guard attempt < delays.count else { return }
        let wait = delays[attempt] - (attempt > 0 ? delays[attempt - 1] : 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.isRunning else { return }
            if let window = self.register(element) {
                self.delegate?.watcher(self, windowAppeared: window)
            } else if self.knownKey(for: element) == nil {
                self.registerWhenReady(element, attempt: attempt + 1)
            }
        }
    }

    /// Takes on a focused window that was missed when it was created (it was not ready in time, or
    /// its app reuses a window it had ordered out, as some Catalyst apps do when reopened from the
    /// Dock). Returns its key once it is on the strip's list.
    private func adoptFocusedWindow(ofApp element: AXUIElement, candidate: AXUIElement?) -> String? {
        let window: AXUIElement?
        if let candidate, candidate.string(kAXRoleAttribute) == kAXWindowRole {
            window = candidate
        } else {
            window = element.focusedWindow
        }
        guard let window, let managed = register(window) else { return nil }
        delegate?.watcher(self, windowAppeared: managed)
        return managed.key
    }

    /// Drops this app's windows that no longer exist but whose close was never reported. Some apps
    /// (Mac Catalyst ones such as WhatsApp among them) do not always send
    /// `kAXUIElementDestroyedNotification`, which left an empty slot on the strip. Runs when the app
    /// is activated, so it costs one Accessibility call per known window of that app only.
    private func pruneVanishedWindows(of app: AXUIElement) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(app, &pid) == .success else { return }
        for (key, window) in known where window.pid == pid {
            var role: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(window.element, kAXRoleAttribute as CFString, &role)
            guard result == .invalidUIElement else { continue }
            known[key] = nil
            delegate?.watcher(self, windowGone: key)
        }
    }

    private func handle(element: AXUIElement, notification: String) {
        guard isRunning else { return }
        switch notification {
        case kAXWindowCreatedNotification:
            registerWhenReady(element, attempt: 0)

        case kAXFocusedWindowChangedNotification:
            // The element is normally the newly focused window itself.
            if let key = knownKey(for: element) ?? focusedKey(ofApp: element) ?? adoptFocusedWindow(ofApp: element, candidate: element) {
                delegate?.watcher(self, windowFocused: key)
            }

        case kAXApplicationActivatedNotification:
            pruneVanishedWindows(of: element)
            if let key = focusedKey(ofApp: element) ?? adoptFocusedWindow(ofApp: element, candidate: nil) {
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

        default:
            break
        }
    }
}

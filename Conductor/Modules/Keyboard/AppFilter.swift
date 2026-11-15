import AppKit

/// Checks whether app-specific rules should apply based on the frontmost application.
///
/// NSWorkspace must not be queried from the event-tap thread (it is not documented
/// thread-safe and adds latency to the input path), so the frontmost bundle ID is
/// cached here: updated on the main thread via workspace notifications and read
/// from the tap thread under a lock.
enum AppFilter {

    private static let lock = NSLock()
    private static var cachedBundleID: String?
    private static var observer: NSObjectProtocol?

    /// Call once from the main thread (e.g. at pipeline start) before the tap runs.
    @MainActor
    static func startTracking() {
        guard observer == nil else { return }
        setCached(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { note in
            let app = note.runningApplication
            setCached(app?.bundleIdentifier)
        }
    }

    /// Safe to call from any thread, including the event-tap callback.
    static func frontmostBundleID() -> String? {
        lock.withLock { cachedBundleID }
    }

    private static func setCached(_ id: String?) {
        lock.withLock { cachedBundleID = id }
    }

    /// Returns true when bundleId matches the pattern.
    /// Pattern can be an exact bundle ID or a wildcard suffix, e.g. "com.apple.*"
    static func matches(bundleId: String, pattern: String) -> Bool {
        if pattern.hasSuffix(".*") {
            let prefix = String(pattern.dropLast(2))
            return bundleId.hasPrefix(prefix)
        }
        return bundleId == pattern
    }
}

extension Notification {
    /// The app an NSWorkspace launch, activation or termination notification is about.
    var runningApplication: NSRunningApplication? {
        userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }
}

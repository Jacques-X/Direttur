import AppKit
import ApplicationServices
import CoreGraphics

@MainActor
final class PermissionsManager: ObservableObject {

    static let shared = PermissionsManager()

    @Published var hasAccessibility: Bool = false
    @Published var hasInputMonitoring: Bool = false
    @Published var inputMonitoringDetectedByEventTap: Bool = false

    var allGranted: Bool { hasAccessibility && hasInputMonitoring }

    private var pollTimer: Timer?
    private var activationObserver: NSObjectProtocol?

    private init() {
        checkAll()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.checkAll()
                self?.startPolling()
            }
        }
    }

    // MARK: - Check

    func checkAll() {
        let wasAllGranted = allGranted
        hasAccessibility = AXIsProcessTrusted()
        let preflightGranted = checkInputMonitoring()
        inputMonitoringDetectedByEventTap = !preflightGranted && EventBus.canCreateEventTap()
        hasInputMonitoring = preflightGranted || inputMonitoringDetectedByEventTap
        if !wasAllGranted && allGranted {
            NotificationCenter.default.post(name: .permissionsAllGranted, object: nil)
            startPolling()   // slow down to the background rate
        } else if wasAllGranted && !allGranted {
            Log.input.notice("A required permission was revoked.")
            NotificationCenter.default.post(name: .permissionsRevoked, object: nil)
            startPolling()   // speed up until it is granted again
        }
    }

    private func checkInputMonitoring() -> Bool {
        CGPreflightListenEventAccess()
    }

    // MARK: - Request

    func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        startPolling()
        openSystemSettingsIfStillMissing(pane: "Privacy_Accessibility") { $0.hasAccessibility }
    }

    func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
        checkAll()
        startPolling()
        openSystemSettingsIfStillMissing(pane: "Privacy_InputMonitoring") { $0.hasInputMonitoring }
    }

    func openSystemSettings(pane: String) {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
        NSWorkspace.shared.open(url)
    }

    func openAccessibilitySettings() {
        openSystemSettings(pane: "Privacy_Accessibility")
    }

    func openInputMonitoringSettings() {
        openSystemSettings(pane: "Privacy_InputMonitoring")
    }

    func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", Bundle.main.bundleURL.path]
        try? process.run()
        NSApp.terminate(nil)
    }

    private func openSystemSettingsIfStillMissing(
        pane: String,
        isGranted: @escaping (PermissionsManager) -> Bool
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self else { return }
            self.checkAll()
            if !isGranted(self) {
                self.openSystemSettings(pane: pane)
            }
        }
    }

    // MARK: - Polling

    /// Checks every second while a permission is missing, and every few seconds once everything
    /// is granted, so a permission revoked in System Settings is noticed promptly. (Conductor is a
    /// menu bar app and rarely becomes active, so the activation check alone is not enough.)
    func startPolling() {
        let interval: TimeInterval = allGranted ? 5 : 1
        if let pollTimer, pollTimer.isValid, pollTimer.timeInterval == interval { return }
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkAll() }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }
}

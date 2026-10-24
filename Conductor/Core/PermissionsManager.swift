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
            stopPolling()
        } else if wasAllGranted && !allGranted {
            NotificationCenter.default.post(name: .permissionsRevoked, object: nil)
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

    /// Poll until all permissions are granted, then stop.
    func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkAll()
                if self?.allGranted == true {
                    self?.stopPolling()
                }
            }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }
}

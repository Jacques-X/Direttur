import AppKit
import ApplicationServices

/// A window the strip can place. A protocol so the controller logic can be tested with fakes.
protocol ManagedWindow: AnyObject {
    var key: String { get }
    var bundleId: String { get }
    var pid: pid_t { get }
    var title: String { get }
    /// Current frame in AX space (top-left origin).
    var frame: CGRect? { get }
    /// Standard, resizable, not minimized, not full screen.
    var isEligible: Bool { get }
    func setPosition(_ origin: CGPoint)
    func setFrame(_ frame: CGRect)
    func raise()
    /// Brings the window above other windows without making its app active.
    func raiseKeepingFocus()
}

final class AXManagedWindow: ManagedWindow {

    let element: AXUIElement
    let pid: pid_t
    let bundleId: String
    let key: String
    private let mover: WindowMover

    init?(element: AXUIElement, mover: WindowMover = .shared) {
        var processID: pid_t = 0
        guard AXUIElementGetPid(element, &processID) == .success else { return nil }
        self.element = element
        self.pid = processID
        self.bundleId = NSRunningApplication(processIdentifier: processID)?.bundleIdentifier ?? "pid.\(processID)"
        self.mover = mover
        self.key = mover.windowIdentifier(of: element)
    }

    // MARK: - Attributes

    private func string(_ attribute: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private func bool(_ attribute: String) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref as? Bool
    }

    var title: String { string(kAXTitleAttribute) ?? "" }

    var frame: CGRect? { mover.getFrame(of: element) }

    /// A normal document window that is on screen (not minimized, not full screen).
    var isStandardWindow: Bool {
        guard string(kAXRoleAttribute) == kAXWindowRole,
              string(kAXSubroleAttribute) == kAXStandardWindowSubrole
        else { return false }
        if bool(kAXMinimizedAttribute) == true { return false }
        if bool("AXFullScreen") == true { return false }
        return true
    }

    var isEligible: Bool {
        guard isStandardWindow else { return false }
        // Fixed-size windows (e.g. System Settings) cannot be tiled, so they stay free-floating.
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable) == .success,
              settable.boolValue
        else { return false }
        return true
    }

    func isSame(as other: AXUIElement) -> Bool {
        CFEqual(element, other)
    }

    // MARK: - Actions

    func setPosition(_ origin: CGPoint) {
        var point = origin
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        _ = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    }

    func setFrame(_ frame: CGRect) {
        _ = mover.setFrame(frame, on: element)
    }

    func raiseKeepingFocus() {
        _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    func raise() {
        // Asking the app to become frontmost through Accessibility works even though
        // Conductor itself is never the active app (a plain activate() would be ignored).
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        _ = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
}

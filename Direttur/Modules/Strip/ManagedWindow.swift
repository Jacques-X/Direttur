import AppKit
import ApplicationServices
import QuartzCore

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
    /// Asks the window to close the way its close button would (apps that ask to save still ask).
    /// Returns whether the request was delivered; the window may still stay open.
    @discardableResult func requestClose() -> Bool
}

extension ManagedWindow {
    /// Windows that cannot be closed from here (test fakes) ignore the request.
    @discardableResult func requestClose() -> Bool { false }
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

    var title: String { element.string(kAXTitleAttribute) ?? "" }

    var frame: CGRect? { mover.getFrame(of: element) }

    /// A normal document window that is on screen (not minimized, not full screen).
    var isStandardWindow: Bool {
        guard element.string(kAXRoleAttribute) == kAXWindowRole,
              element.string(kAXSubroleAttribute) == kAXStandardWindowSubrole
        else { return false }
        if element.bool(kAXMinimizedAttribute) == true { return false }
        if element.bool("AXFullScreen") == true { return false }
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

    /// A window whose app does not answer makes every Accessibility call wait for the full timeout, which
    /// would stall a glide at one frame per timeout. After a failed call the window is skipped for a
    /// moment, and the latest position is applied once it answers again.
    private var unresponsiveUntil: CFTimeInterval = 0
    private var pendingOrigin: CGPoint?
    private var retryScheduled = false

    func setPosition(_ origin: CGPoint) {
        let now = CACurrentMediaTime()
        if now < unresponsiveUntil {
            pendingOrigin = origin
            scheduleRetry()
            return
        }
        pendingOrigin = nil
        var point = origin
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        let result = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
        if result == .cannotComplete {
            unresponsiveUntil = now + 1.0
            pendingOrigin = origin
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        guard !retryScheduled else { return }
        retryScheduled = true
        let delay = max(0.05, unresponsiveUntil - CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.retryScheduled = false
            if let origin = self.pendingOrigin {
                self.pendingOrigin = nil
                self.setPosition(origin)
            }
        }
    }

    func setFrame(_ frame: CGRect) {
        _ = mover.setFrame(frame, on: element)
    }

    func raiseKeepingFocus() {
        _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    /// Presses the window's close button through Accessibility.
    @discardableResult func requestClose() -> Bool {
        guard let value = element.attribute(kAXCloseButtonAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return false }
        let button = value as! AXUIElement
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    func raise() {
        // Asking the app to become frontmost through Accessibility works even though
        // Direttur itself is never the active app (a plain activate() would be ignored).
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        _ = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
}

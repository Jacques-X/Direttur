import AppKit
import ApplicationServices

/// Wraps AXUIElement calls for getting and setting window frames.
final class WindowMover: ObservableObject {
    static let shared = WindowMover()
    @Published private(set) var errorMessage: String?
    private let setAttribute: (AXUIElement, CFString, CFTypeRef) -> AXError

    init(setAttribute: @escaping (AXUIElement, CFString, CFTypeRef) -> AXError = AXUIElementSetAttributeValue) {
        self.setAttribute = setAttribute
    }

    // MARK: - Focused window

    func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var windowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
              let windowRef,
              CFGetTypeID(windowRef) == AXUIElementGetTypeID()
        else { return nil }
        return (windowRef as! AXUIElement)
    }

    // MARK: - Frame get/set (AX coordinate space)

    /// Returns the window frame in AX coordinates (top-left origin).
    func getFrame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
            AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
            let posRef,
            let sizeRef,
            CFGetTypeID(posRef) == AXValueGetTypeID(),
            CFGetTypeID(sizeRef) == AXValueGetTypeID()
        else { return nil }

        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: pos, size: size)
    }

    /// Sets the window frame. Frame must be in AX coordinate space (top-left origin).
    ///
    /// We apply the frame **twice** using a position-first ordering:
    ///
    /// 1. Position first — avoids temporary off-screen expansion during resize, which macOS
    ///    would clamp, leaving the window in a wrong intermediate state.
    /// 2. Size second — expand/contract from the already-correct origin.
    ///
    /// The sequence repeats because some apps (Terminal, many Electron apps) partially resist
    /// the first pass (character-grid snapping, minimum-size constraints, etc.).  On the
    /// second pass the window is already near the target, so constraints are satisfied and the
    /// exact frame is accepted.  This is the same two-pass approach used by Rectangle.
    @discardableResult
    func setFrame(_ frame: CGRect, on window: AXUIElement) -> Bool {
        errorMessage = nil
        var pos = frame.origin
        var size = frame.size

        guard let posVal  = AXValueCreate(.cgPoint, &pos),
              let sizeVal = AXValueCreate(.cgSize,  &size) else { return false }

        // Apply position → size twice.
        var positionResult: AXError = .failure
        var sizeResult: AXError = .failure
        for _ in 0..<2 {
            positionResult = setAttribute(window, kAXPositionAttribute as CFString, posVal)
            sizeResult = setAttribute(window, kAXSizeAttribute as CFString, sizeVal)
        }
        let succeeded = positionResult == .success && sizeResult == .success
        if !succeeded {
            errorMessage = "The app rejected the window move or resize. Check Accessibility permission and whether this window can be resized."
        }
        return succeeded
    }

    /// Moves a window without resizing it (one Accessibility call, cheap enough for animation frames).
    @discardableResult
    func setPosition(_ origin: CGPoint, on window: AXUIElement) -> Bool {
        var point = origin
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success
    }

    // MARK: - Window identifier (for history keying)

    /// Returns a stable identifier for the window.
    ///
    /// Preferred: the CGWindowID obtained via the private `_AXUIElementGetWindow` function,
    /// which stays constant across minimize/restore cycles.
    ///
    /// Fallback: a composite of the owning process PID and the window title, which is stable
    /// as long as the title doesn't change.  This is less precise but avoids depending on a
    /// private symbol on builds that strip them.
    func windowIdentifier(of window: AXUIElement) -> String {
        // Try the private API first — it exists in all macOS versions Conductor targets (13+).
        var windowID: CGWindowID = 0
        let result = _AXUIElementGetWindow(window, &windowID)
        if result == .success, windowID != 0 {
            return "cgwid:\(windowID)"
        }

        // Fallback: PID + title composite
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        var titleRef: CFTypeRef?
        let title: String
        if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
           let t = titleRef as? String {
            title = t
        } else {
            // Last resort: CFHash (unstable, but keeps things working)
            return "hash:\(CFHash(window))"
        }
        return "pid:\(pid)/\(title)"
    }
}

// MARK: - Private AX function declaration

/// _AXUIElementGetWindow is a private but stable CoreServices symbol available on macOS 10.10+.
/// It returns the CGWindowID (layer-server window number) for an AXUIElement, which is stable
/// across the window's lifetime regardless of how many new AXUIElement references are created.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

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
        return AXUIElementCreateApplication(app.processIdentifier).focusedWindow
    }

    // MARK: - Frame get/set (AX coordinate space)

    /// Returns the window frame in AX coordinates (top-left origin).
    func getFrame(of window: AXUIElement) -> CGRect? {
        guard
            let posRef = window.attribute(kAXPositionAttribute),
            let sizeRef = window.attribute(kAXSizeAttribute),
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

    /// Sets position then size once. For animation frames: the two-pass `setFrame` doubles the
    /// Accessibility calls, and the final frame of a glide is set with `setFrame` anyway.
    @discardableResult
    func setFrameOnce(_ frame: CGRect, on window: AXUIElement) -> Bool {
        var pos = frame.origin
        var size = frame.size
        guard let posVal = AXValueCreate(.cgPoint, &pos),
              let sizeVal = AXValueCreate(.cgSize, &size) else { return false }
        let positionResult = setAttribute(window, kAXPositionAttribute as CFString, posVal)
        let sizeResult = setAttribute(window, kAXSizeAttribute as CFString, sizeVal)
        return positionResult == .success && sizeResult == .success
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
        // Try the private API first — it exists in all macOS versions Direttur targets (13+).
        var windowID: CGWindowID = 0
        let result = _AXUIElementGetWindow(window, &windowID)
        if result == .success, windowID != 0 {
            return "cgwid:\(windowID)"
        }

        // Fallback: PID + title composite
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        // Last resort: CFHash (unstable, but keeps things working)
        guard let title = window.string(kAXTitleAttribute) else { return "hash:\(CFHash(window))" }
        return "pid:\(pid)/\(title)"
    }
}

// MARK: - Reading attributes

extension AXUIElement {
    /// The value of an Accessibility attribute, or nil when the element doesn't answer.
    func attribute(_ name: String) -> CFTypeRef? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &ref) == .success else { return nil }
        return ref
    }

    func string(_ name: String) -> String? { attribute(name) as? String }

    func bool(_ name: String) -> Bool? { attribute(name) as? Bool }

    /// An application element's windows, or nil when the app doesn't answer.
    var windows: [AXUIElement]? { attribute(kAXWindowsAttribute) as? [AXUIElement] }

    /// An application element's focused window.
    var focusedWindow: AXUIElement? {
        guard let value = attribute(kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }
}

// MARK: - Private AX function declaration

/// _AXUIElementGetWindow is a private but stable CoreServices symbol available on macOS 10.10+.
/// It returns the CGWindowID (layer-server window number) for an AXUIElement, which is stable
/// across the window's lifetime regardless of how many new AXUIElement references are created.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

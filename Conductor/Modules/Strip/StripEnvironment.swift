import AppKit
import ApplicationServices

/// Where the strip's windows come from. `WindowWatcher` follows real windows through
/// Accessibility; tests use a fake.
protocol WindowSource: AnyObject {
    var delegate: WindowWatcherDelegate? { get set }
    var excludedBundleIds: Set<String> { get set }
    var allWindows: [ManagedWindow] { get }
    /// Starts observing and returns every eligible window that already exists.
    func start() -> [ManagedWindow]
    func stop()
    /// Windows that were not seen before (for example after switching Spaces).
    func rescan() -> [ManagedWindow]
    func window(forKey key: String) -> ManagedWindow?
}

extension WindowWatcher: WindowSource {}

extension StripEnvironment {
    func otherDisplayFrames(excluding displayID: String) -> [CGRect] { [] }
    func displayFrame(for displayID: String) -> CGRect? { nil }
}

/// What the strip needs to know about displays and focus. All geometry is in AX space
/// (top-left origin). `SystemStripEnvironment` asks AppKit and Accessibility; tests use a fake.
protocol StripEnvironment: AnyObject {
    /// Stable display ids (see `StripDisplays`), the menu-bar display first.
    var displayIDs: [String] { get }
    func geometry(for displayID: String, config: StripConfig) -> StripLayout.Geometry?
    /// The display that holds most of `rect` (the main display if none does).
    func displayID(containing rect: CGRect) -> String
    /// The display under `point`, if any.
    func displayID(at point: CGPoint) -> String?
    var mouseLocation: CGPoint { get }
    /// Where a scrolled-out window of `size` is parked on a display (its top-left corner).
    func parkingOrigin(on displayID: String, windowSize size: CGSize) -> CGPoint
    /// Full frames of every other connected display, so a strip doesn't spill onto them.
    func otherDisplayFrames(excluding displayID: String) -> [CGRect]
    /// The full frame of a display (AX space), so "next display" can follow how displays are arranged.
    /// nil when unknown; then displays are taken in list order.
    func displayFrame(for displayID: String) -> CGRect?
    /// The window that has keyboard focus, as a strip key.
    func focusedWindowKey() -> String?
    /// The focused window of one app, as a strip key.
    func focusedWindowKey(pid: pid_t) -> String?
    /// Only used to place the overview panel.
    func screen(for displayID: String) -> NSScreen?
}

final class SystemStripEnvironment: StripEnvironment {

    var displayIDs: [String] {
        let screens = NSScreen.screens
        return screens.map { StripDisplays.id(for: $0, among: screens) }
    }

    func geometry(for displayID: String, config: StripConfig) -> StripLayout.Geometry? {
        guard let screen = StripDisplays.screen(withID: displayID) else { return nil }
        return StripDisplays.geometry(for: screen, config: config)
    }

    func displayID(containing rect: CGRect) -> String {
        StripDisplays.id(for: ScreenHelper.screen(containingAXRect: rect))
    }

    func displayID(at point: CGPoint) -> String? {
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { ScreenHelper.quartzToAX(rect: $0.frame).contains(point) }) else {
            return nil
        }
        return StripDisplays.id(for: screen, among: screens)
    }

    var mouseLocation: CGPoint {
        // Flipping y is its own inverse, so the AX→Quartz point helper also converts Quartz→AX.
        ScreenHelper.axToQuartz(point: NSEvent.mouseLocation)
    }

    func parkingOrigin(on displayID: String, windowSize size: CGSize) -> CGPoint {
        let screens = NSScreen.screens
        guard let screen = StripDisplays.screen(withID: displayID) else {
            return CGPoint(x: 0, y: StripDisplays.parkingY)
        }
        return StripLayout.parkingOrigin(
            in: ScreenHelper.quartzToAX(rect: screen.visibleFrame),
            windowSize: size,
            otherDisplays: screens.filter { $0 != screen }.map { ScreenHelper.quartzToAX(rect: $0.frame) },
            fallbackY: StripDisplays.parkingY)
    }

    func otherDisplayFrames(excluding displayID: String) -> [CGRect] {
        let screens = NSScreen.screens
        return screens
            .filter { StripDisplays.id(for: $0, among: screens) != displayID }
            .map { ScreenHelper.quartzToAX(rect: $0.frame) }
    }

    func displayFrame(for displayID: String) -> CGRect? {
        StripDisplays.screen(withID: displayID).map { ScreenHelper.quartzToAX(rect: $0.frame) }
    }

    func focusedWindowKey() -> String? {
        guard let element = WindowMover.shared.focusedWindow() else { return nil }
        return WindowMover.shared.windowIdentifier(of: element)
    }

    func focusedWindowKey(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &ref) == .success,
              let value = ref, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return WindowMover.shared.windowIdentifier(of: value as! AXUIElement)
    }

    func screen(for displayID: String) -> NSScreen? {
        StripDisplays.screen(withID: displayID)
    }
}

import AppKit
import ApplicationServices
import QuartzCore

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
    var legacyDisplayIDs: [String: String] { [:] }
    func refreshDisplays() {}
    func isOnCurrentSpace(windowKey: String) -> Bool { true }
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
    /// Old display ids (before display UUIDs) of the connected displays, mapped to their current ids.
    var legacyDisplayIDs: [String: String] { get }
    /// The displays changed: forget anything remembered about them.
    func refreshDisplays()
    /// False for a window that lives on another Space. Those are not adopted: focusing one would
    /// switch Spaces.
    func isOnCurrentSpace(windowKey: String) -> Bool
    /// The window that has keyboard focus, as a strip key.
    func focusedWindowKey() -> String?
    /// The focused window of one app, as a strip key.
    func focusedWindowKey(pid: pid_t) -> String?
    /// Only used to place the overview panel.
    func screen(for displayID: String) -> NSScreen?
}

final class SystemStripEnvironment: StripEnvironment {

    var displayIDs: [String] {
        StripDisplays.entries.map(\.id)
    }

    var legacyDisplayIDs: [String: String] { StripDisplays.legacyIDMap() }

    func refreshDisplays() { StripDisplays.invalidate() }

    func isOnCurrentSpace(windowKey: String) -> Bool {
        guard let number = OverviewThumbnails.windowNumber(forKey: windowKey) else { return true }
        return Self.onScreenWindowNumbers().contains(number)
    }

    /// The window numbers of every window on screen now (that is, on the current Space), cached for a
    /// moment because a rescan asks about many windows in a row.
    private static var onScreenCache: (numbers: Set<CGWindowID>, at: CFTimeInterval)?
    private static func onScreenWindowNumbers() -> Set<CGWindowID> {
        let now = CACurrentMediaTime()
        if let cache = onScreenCache, now - cache.at < 0.3 { return cache.numbers }
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        let numbers = Set(list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
        onScreenCache = (numbers, now)
        return numbers
    }

    func geometry(for displayID: String, config: StripConfig) -> StripLayout.Geometry? {
        guard let screen = StripDisplays.screen(withID: displayID) else { return nil }
        return StripDisplays.geometry(for: screen, config: config)
    }

    func displayID(containing rect: CGRect) -> String {
        let entries = StripDisplays.entries
        func overlap(_ frame: CGRect) -> CGFloat {
            let i = frame.intersection(rect)
            return i.isNull ? 0 : i.width * i.height
        }
        // The display holding most of the rect (the menu-bar display if none does).
        return entries.max { overlap($0.frame) < overlap($1.frame) }?.id ?? entries.first?.id ?? ""
    }

    func displayID(at point: CGPoint) -> String? {
        StripDisplays.entries.first { $0.frame.contains(point) }?.id
    }

    var mouseLocation: CGPoint {
        // Flipping y is its own inverse, so the AX→Quartz point helper also converts Quartz→AX.
        ScreenHelper.axToQuartz(point: NSEvent.mouseLocation)
    }

    func parkingOrigin(on displayID: String, windowSize size: CGSize) -> CGPoint {
        let entries = StripDisplays.entries
        guard let entry = entries.first(where: { $0.id == displayID }) else {
            return CGPoint(x: 0, y: StripDisplays.parkingY)
        }
        return StripLayout.parkingOrigin(
            in: entry.visibleFrame,
            windowSize: size,
            otherDisplays: entries.filter { $0.id != displayID }.map(\.frame),
            fallbackY: StripDisplays.parkingY)
    }

    func otherDisplayFrames(excluding displayID: String) -> [CGRect] {
        StripDisplays.entries.filter { $0.id != displayID }.map(\.frame)
    }

    func displayFrame(for displayID: String) -> CGRect? {
        StripDisplays.entries.first { $0.id == displayID }?.frame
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

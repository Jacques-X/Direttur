import AppKit

/// Stable display identifiers and the strip geometry for a display.
///
/// Everything about the connected displays (id, frame, visible frame, in AX space) is worked out once
/// and kept in one snapshot until the displays change. The strip asks for these dozens of times per
/// second while it glides, and each answer used to mean fresh CoreGraphics calls for every screen.
enum StripDisplays {

    /// One connected display. Frames are in AX space (top-left origin).
    struct Entry {
        let screen: NSScreen
        let id: String
        let frame: CGRect
        let visibleFrame: CGRect
    }

    private static let lock = NSLock()
    private static var cached: [Entry]?
    private static var observer: NSObjectProtocol?

    /// The connected displays, menu-bar display first. Rebuilt only after `invalidate()` or a change
    /// of screen parameters.
    static var entries: [Entry] {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
            ) { _ in invalidate() }
        }
        let built = NSScreen.screens.map { screen in
            Entry(screen: screen,
                  id: uuidString(of: screen) ?? baseID(screen),
                  frame: ScreenHelper.quartzToAX(rect: screen.frame),
                  visibleFrame: ScreenHelper.quartzToAX(rect: screen.visibleFrame))
        }
        cached = built
        return built
    }

    /// Forget the snapshot; the next question rebuilds it.
    static func invalidate() {
        lock.lock()
        cached = nil
        lock.unlock()
    }

    /// Identifier that survives restarts and display re-ordering: the display's system UUID. Two
    /// identical monitors have different UUIDs, so they no longer swap places.
    static func id(for screen: NSScreen, among screens: [NSScreen] = NSScreen.screens) -> String {
        entries.first { $0.screen == screen }?.id ?? uuidString(of: screen) ?? baseID(screen)
    }

    static func screen(withID id: String) -> NSScreen? {
        entries.first { $0.id == id }?.screen
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(number.uint32Value)
    }

    private static func uuidString(of screen: NSScreen) -> String? {
        guard let display = displayID(of: screen),
              let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue(),
              let string = CFUUIDCreateString(kCFAllocatorDefault, uuid)
        else { return nil }
        return string as String
    }

    // MARK: - Ids from before the UUID switch

    /// Vendor, model and serial. Earlier versions identified displays this way, with the screen's
    /// position appended for identical monitors.
    private static func baseID(_ screen: NSScreen) -> String {
        guard let display = displayID(of: screen) else { return "unknown" }
        return "\(CGDisplayVendorNumber(display))-\(CGDisplayModelNumber(display))-\(CGDisplaySerialNumber(display))"
    }

    /// Old id → current id for the displays connected now, to move saved layouts and the lists of
    /// switched-off displays over to UUIDs. A bare vendor-model-serial id (saved while only one of two
    /// identical monitors was connected) maps to the first of them.
    static func legacyIDMap() -> [String: String] {
        let screens = NSScreen.screens
        var map: [String: String] = [:]
        for screen in screens {
            let base = baseID(screen)
            let same = screens.filter { baseID($0) == base }
            let current = id(for: screen)
            if same.count > 1 {
                map["\(base)#\(same.firstIndex(of: screen) ?? 0)"] = current
                if map[base] == nil { map[base] = current }
            } else {
                map[base] = current
            }
        }
        return map
    }

    /// Display ids in a list, with any old ones replaced by their current id.
    static func migrated(_ ids: [String], using map: [String: String]) -> [String] {
        var seen = Set<String>()
        return ids.map { map[$0] ?? $0 }.filter { seen.insert($0).inserted }
    }

    // MARK: - Geometry

    static func geometry(for screen: NSScreen, config: StripConfig) -> StripLayout.Geometry {
        let visible = entries.first { $0.screen == screen }?.visibleFrame
            ?? ScreenHelper.quartzToAX(rect: screen.visibleFrame)
        return StripLayout.Geometry(
            viewport: visible,
            padding: CGFloat(config.outerPadding),
            gap: CGFloat(config.gap),
            screenSlots: config.screenPerWindow
        )
    }

    /// Vertical position (AX space) just below the lowest display. Only a fallback for parking when
    /// a display has gone away; see `StripLayout.parkingOrigin` for the normal spot.
    static var parkingY: CGFloat {
        let lowest = entries.map { $0.frame.maxY }.max() ?? 0
        return lowest + 40
    }

    struct Info: Identifiable {
        let id: String
        let name: String
    }

    /// Every connected display, for the settings UI.
    static var connected: [Info] {
        entries.map { Info(id: $0.id, name: $0.screen.localizedName) }
    }
}

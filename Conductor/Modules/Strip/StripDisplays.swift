import AppKit

/// Stable display identifiers and the strip geometry for a display.
enum StripDisplays {

    /// Identifier that survives restarts and display re-ordering (vendor, model and serial).
    /// If two identical displays share an identifier, their position in the screen list is appended.
    static func id(for screen: NSScreen, among screens: [NSScreen] = NSScreen.screens) -> String {
        let base = baseID(screen)
        let same = screens.filter { baseID($0) == base }
        guard same.count > 1, let index = same.firstIndex(of: screen) else { return base }
        return "\(base)#\(index)"
    }

    private static func baseID(_ screen: NSScreen) -> String {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return "unknown"
        }
        let display = CGDirectDisplayID(number.uint32Value)
        return "\(CGDisplayVendorNumber(display))-\(CGDisplayModelNumber(display))-\(CGDisplaySerialNumber(display))"
    }

    static func screen(withID id: String) -> NSScreen? {
        let screens = NSScreen.screens
        return screens.first { Self.id(for: $0, among: screens) == id }
    }

    static func geometry(for screen: NSScreen, config: StripConfig) -> StripLayout.Geometry {
        StripLayout.Geometry(
            viewport: ScreenHelper.quartzToAX(rect: screen.visibleFrame),
            padding: CGFloat(config.outerPadding),
            gap: CGFloat(config.gap),
            screenSlots: config.screenPerWindow
        )
    }

    /// Vertical position (AX space) just below the lowest display. Only a fallback for parking when
    /// a display has gone away; see `StripLayout.parkingOrigin` for the normal spot.
    static var parkingY: CGFloat {
        let lowest = NSScreen.screens
            .map { ScreenHelper.quartzToAX(rect: $0.frame).maxY }
            .max() ?? 0
        return lowest + 40
    }

    struct Info: Identifiable {
        let id: String
        let name: String
    }

    /// Every connected display, for the settings UI.
    static var connected: [Info] {
        let screens = NSScreen.screens
        return screens.map { Info(id: id(for: $0, among: screens), name: $0.localizedName) }
    }
}

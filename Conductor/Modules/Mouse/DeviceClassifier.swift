import CoreGraphics

/// Distinguishes trackpad scroll events from physical mouse wheel events.
enum DeviceClassifier {

    /// Returns true if the scroll event originated from a trackpad (continuous/pixel-precise).
    /// Physical mouse wheels produce discrete (non-continuous) events.
    static func isTrackpad(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
    }

    /// Returns true if the scroll event came from a mouse: a wheel (discrete events), or a mouse with
    /// a touch surface such as the Magic Mouse (continuous events that the system still marks as
    /// coming from a mouse, not a trackpad).
    static func isMouse(_ event: CGEvent) -> Bool {
        !isTrackpad(event) || event.getIntegerValueField(instantMouserField) != 0
    }

    /// kCGScrollWheelEventInstantMouser: set for scrolls that come from a mouse, not a trackpad.
    private static let instantMouserField = CGEventField(rawValue: 14)!

    /// Returns the scroll deltas in line units (mouse wheel) or pixel units (trackpad).
    static func scrollDeltas(_ event: CGEvent) -> (vertical: Double, horizontal: Double) {
        let v = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
        let h = event.getDoubleValueField(.scrollWheelEventDeltaAxis2)
        return (vertical: v, horizontal: h)
    }
}

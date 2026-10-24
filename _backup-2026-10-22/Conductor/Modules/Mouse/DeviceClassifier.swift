import CoreGraphics

/// Distinguishes trackpad scroll events from physical mouse wheel events.
enum DeviceClassifier {

    /// Returns true if the scroll event originated from a trackpad (continuous/pixel-precise).
    /// Physical mouse wheels produce discrete (non-continuous) events.
    static func isTrackpad(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
    }

    /// Returns the scroll deltas in line units (mouse wheel) or pixel units (trackpad).
    static func scrollDeltas(_ event: CGEvent) -> (vertical: Double, horizontal: Double) {
        let v = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
        let h = event.getDoubleValueField(.scrollWheelEventDeltaAxis2)
        return (vertical: v, horizontal: h)
    }
}

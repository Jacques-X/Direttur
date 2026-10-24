import Foundation

/// Maps raw discrete scroll delta (typically ±1–3 per notch) to
/// a smooth perceived-natural velocity value.
enum ScrollCurve {

    /// Default curve: quadratic with a linear component for natural feel.
    /// `multiplier` is the user-configured speed multiplier (0.5 – 3.0).
    static func apply(rawDelta: Double, multiplier: Double) -> Double {
        guard rawDelta != 0 else { return 0 }
        let sign: Double = rawDelta < 0 ? -1 : 1
        let abs = Swift.abs(rawDelta)
        // Quadratic: fast start, grows with large flicks
        let curved = abs + abs * abs * 0.12
        return sign * curved * 9.0 * multiplier
    }

    /// Velocity decay: multiply by this each animation frame (60fps).
    /// At decayFactor = 0.88 and 60fps, velocity reaches ~1% of original after ~36 frames (~600ms).
    static func decayedVelocity(_ velocity: Double, factor: Double) -> Double {
        velocity * factor
    }

    /// Returns true when velocity is negligible enough to stop the animation.
    static func isStopped(_ velocity: Double) -> Bool {
        Swift.abs(velocity) < 0.5
    }
}

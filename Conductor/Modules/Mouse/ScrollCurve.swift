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

    /// The reference frame length that `factor` and velocities are expressed in.
    static let referenceFrame: Double = 1.0 / 60.0

    /// Advances a decaying scroll by `elapsed` seconds.
    ///
    /// `velocity` is in pixels per 1/60 s and `factor` is how much of it survives each 1/60 s
    /// (0.88 → about 1 % left after 0.6 s). Working from elapsed time instead of counting display
    /// frames makes the glide last just as long on a 120 Hz ProMotion screen as on a 60 Hz one.
    /// At exactly 1/60 s per call this reproduces the old per-frame model step for step.
    ///
    /// Returns the new velocity and the distance (pixels) covered during `elapsed`.
    static func advance(velocity: Double, factor: Double, elapsed: Double) -> (velocity: Double, distance: Double) {
        let frames = max(0, elapsed) / referenceFrame
        guard factor < 1 else { return (velocity, velocity * frames) }
        guard factor > 0, frames > 0 else { return frames > 0 ? (0, 0) : (velocity, 0) }
        let decay = pow(factor, frames)
        // Sum of v·f, v·f², … over `frames` steps, generalised to fractional steps:
        // v·f·(1 − f^frames) / (1 − f).
        let distance = velocity * factor * (1 - decay) / (1 - factor)
        return (velocity * decay, distance)
    }

    /// Velocity decay for one 1/60 s step.
    static func decayedVelocity(_ velocity: Double, factor: Double) -> Double {
        velocity * factor
    }

    /// Returns true when velocity is negligible enough to stop the animation.
    static func isStopped(_ velocity: Double) -> Bool {
        Swift.abs(velocity) < 0.5
    }
}

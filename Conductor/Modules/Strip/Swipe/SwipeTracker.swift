import Foundation

enum SwipeEvent: Equatable {
    case began
    /// Horizontal finger movement since the last event, in trackpad widths (+ is right).
    case moved(dx: Double)
    /// Fingers lifted. Velocity is in trackpad widths per second (+ is right).
    case ended(velocity: Double)
    /// The fingers moved mostly vertically (sent once per gesture). `up` is away from the user.
    /// No horizontal `moved` events follow for the rest of that gesture.
    case vertical(up: Bool)
}

/// Turns raw multitouch frames (finger count and average horizontal position) into swipe events.
/// Pure and deterministic, so it can be unit-tested without a trackpad.
struct SwipeTracker {

    var fingerCount: Int = 3
    /// The finger count must stay stable this long before a swipe starts. This ignores the
    /// brief moments when a 4-finger gesture passes through 3 fingers while landing.
    var stableTime: Double = 0.05
    /// Only the most recent samples (seconds) are used to estimate release velocity.
    var velocityWindow: Double = 0.12

    private var candidateSince: Double?
    private var isActive = false
    private var lastX: Double = 0
    private var startX: Double = 0
    private var startY: Double = 0
    private var verticalLocked = false
    /// Vertical travel (in trackpad heights) before a gesture counts as a vertical swipe.
    var verticalLock: Double = 0.06
    private var history: [(t: Double, x: Double)] = []

    var isSwiping: Bool { isActive }

    init(fingerCount: Int = 3) {
        self.fingerCount = fingerCount
    }

    mutating func reset() {
        candidateSince = nil
        isActive = false
        verticalLocked = false
        history.removeAll()
    }

    mutating func feed(fingers: Int, centroidX: Double, centroidY: Double = 0.5, time: Double) -> [SwipeEvent] {
        var events: [SwipeEvent] = []

        if fingers == fingerCount {
            if !isActive {
                if candidateSince == nil { candidateSince = time }
                if let since = candidateSince, time - since >= stableTime {
                    isActive = true
                    lastX = centroidX
                    startX = centroidX
                    startY = centroidY
                    verticalLocked = false
                    history = [(time, centroidX)]
                    events.append(.began)
                }
            } else {
                let dx = centroidX - lastX
                lastX = centroidX
                history.append((time, centroidX))
                history.removeAll { time - $0.t > velocityWindow }

                let totalDX = centroidX - startX
                let totalDY = centroidY - startY
                if !verticalLocked, abs(totalDY) >= verticalLock, abs(totalDY) > 1.5 * abs(totalDX) {
                    verticalLocked = true
                    events.append(.vertical(up: totalDY > 0))
                }
                if !verticalLocked, dx != 0 { events.append(.moved(dx: dx)) }
            }
        } else {
            candidateSince = nil
            if isActive {
                isActive = false
                let v = verticalLocked ? 0 : releaseVelocity()
                verticalLocked = false
                history.removeAll()
                events.append(.ended(velocity: v))
            }
        }
        return events
    }

    private func releaseVelocity() -> Double {
        guard let first = history.first, let last = history.last, last.t - first.t > 0.01 else { return 0 }
        return (last.x - first.x) / (last.t - first.t)
    }
}

import CoreGraphics

/// Pressing a half shortcut again cycles its size: ½ → ⅔ → ⅓ → ½ (widths for left/right, heights for
/// top/bottom), as in Rectangle. Pure geometry plus a little bookkeeping, so it is unit-testable.
/// Frames are Quartz/NS space (bottom-left origin), like `WindowActions`.
enum SnapCycle {

    /// The sizes a half shortcut steps through, as a fraction of the visible screen.
    static let fractions: [CGFloat] = [1.0 / 2.0, 2.0 / 3.0, 1.0 / 3.0]

    /// Two frames this close (in points) count as the same spot.
    static let tolerance: CGFloat = 4

    /// What the last cycling snap did, so the next press can tell whether it is a repeat.
    struct Last: Equatable {
        var windowId: String
        var action: WindowAction
        var step: Int
        /// Where the snap put the window (AX space). `actual` is where it really ended up, which
        /// differs when an app enforces a minimum size.
        var target: CGRect
        var actual: CGRect?
    }

    static func cycles(_ action: WindowAction) -> Bool {
        switch action {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf: return true
        default: return false
        }
    }

    /// The step for this press: one past the last one if it is the same shortcut on the same window
    /// and the window has not been moved since, otherwise 0 (½). Not wrapped: callers decide what a
    /// step past the end means (start again, or move to the next display).
    static func nextStep(after last: Last?, action: WindowAction, windowId: String, currentAXFrame: CGRect) -> Int {
        guard let last, last.windowId == windowId, last.action == action else { return 0 }
        let unmoved = same(currentAXFrame, last.target) || last.actual.map { same(currentAXFrame, $0) } == true
        return unmoved ? last.step + 1 : 0
    }

    /// The frame for `action` at `step` (wrapped around) on a visible frame (Quartz space).
    static func frame(for action: WindowAction, step: Int, visibleFrame f: CGRect) -> CGRect? {
        let fraction = fractions[((step % fractions.count) + fractions.count) % fractions.count]
        switch action {
        case .leftHalf:
            return CGRect(x: f.minX, y: f.minY, width: f.width * fraction, height: f.height)
        case .rightHalf:
            let w = f.width * fraction
            return CGRect(x: f.maxX - w, y: f.minY, width: w, height: f.height)
        case .topHalf:
            let h = f.height * fraction
            return CGRect(x: f.minX, y: f.maxY - h, width: f.width, height: h)
        case .bottomHalf:
            return CGRect(x: f.minX, y: f.minY, width: f.width, height: f.height * fraction)
        default:
            return nil
        }
    }

    /// The half on the far side, used when a window crosses to the next display:
    /// pushing left past the edge lands in the right half of the display on the left.
    static func opposite(_ action: WindowAction) -> WindowAction {
        switch action {
        case .leftHalf: return .rightHalf
        case .rightHalf: return .leftHalf
        case .topHalf: return .bottomHalf
        case .bottomHalf: return .topHalf
        default: return action
        }
    }

    /// Index of the display next to `current` in the direction of `action`, if any. Displays are
    /// frames in one shared space (either orientation works as long as all use the same one); only
    /// displays that overlap `current` across the direction of travel count, and the nearest wins.
    /// `yUp` says whether larger y is higher up (Quartz) or lower down (AX).
    static func neighbourIndex(of current: CGRect, toward action: WindowAction, among displays: [CGRect], yUp: Bool = true) -> Int? {
        let candidates = displays.enumerated().compactMap { index, d -> (Int, CGFloat)? in
            guard d != current else { return nil }
            let overlapsVertically = d.minY < current.maxY && d.maxY > current.minY
            let overlapsHorizontally = d.minX < current.maxX && d.maxX > current.minX
            let up = (yUp ? d.minY >= current.maxY - 1 : d.maxY <= current.minY + 1)
            let down = (yUp ? d.maxY <= current.minY + 1 : d.minY >= current.maxY - 1)
            switch action {
            case .leftHalf where overlapsVertically && d.maxX <= current.minX + 1:
                return (index, current.minX - d.maxX)
            case .rightHalf where overlapsVertically && d.minX >= current.maxX - 1:
                return (index, d.minX - current.maxX)
            case .topHalf where overlapsHorizontally && up:
                return (index, yUp ? d.minY - current.maxY : current.minY - d.maxY)
            case .bottomHalf where overlapsHorizontally && down:
                return (index, yUp ? current.minY - d.maxY : d.minY - current.maxY)
            default:
                return nil
            }
        }
        return candidates.min { $0.1 < $1.1 }?.0
    }

    /// The display a "Next Display" (`forward`) or "Previous Display" shortcut leads to. It is spatial:
    /// Next is the display on the right (or below, with stacked displays), Previous the one on the left
    /// (or above), so → never lands on a display that is to the left. Only when no display touches
    /// `current` in any direction (a diagonal arrangement) does it fall back to list order.
    /// Returns nil when there is no display that way.
    static func displayNeighbourIndex(of current: CGRect, forward: Bool, among displays: [CGRect], yUp: Bool = true) -> Int? {
        let directions: [WindowAction] = forward ? [.rightHalf, .bottomHalf] : [.leftHalf, .topHalf]
        for direction in directions {
            if let index = neighbourIndex(of: current, toward: direction, among: displays, yUp: yUp) { return index }
        }
        let anyNeighbour = [WindowAction.leftHalf, .rightHalf, .topHalf, .bottomHalf].contains {
            neighbourIndex(of: current, toward: $0, among: displays, yUp: yUp) != nil
        }
        if anyNeighbour { return nil }
        guard displays.count > 1, let at = displays.firstIndex(of: current) else { return nil }
        return (at + (forward ? 1 : displays.count - 1)) % displays.count
    }

    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}

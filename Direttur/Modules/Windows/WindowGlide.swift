import AppKit
import ApplicationServices

/// Moves a window to a new frame with a short glide instead of a jump. Main thread only.
///
/// When the size changes too, size and position glide together: every frame sets the whole frame
/// (clamped into the display, since macOS shrinks a window that would stick out). The first such frame is
/// timed; if it takes longer than `slowFrame` the app is too heavy to resize on every frame, so that glide
/// switches to the cheap way (set the final size once, then glide only the position) and the app is
/// remembered for the rest of the session. The last step sets the exact frame.
/// A new move for a window that is still gliding carries on at its current speed.
final class WindowGlide {

    /// A resize that takes longer than this (seconds) is too slow to repeat on every frame.
    private static let slowFrame: CFTimeInterval = 0.008

    private let mover: WindowMover
    private var animators: [String: StripAnimator] = [:]
    /// Apps whose windows were too slow to resize on every frame.
    private var slowPIDs = Set<pid_t>()

    init(mover: WindowMover = .shared) {
        self.mover = mover
    }

    /// "Reduce motion" in System Settings › Accessibility › Display.
    static var reduceMotion: Bool { Motion.reduceMotion }

    /// All frames are AX space. `bounds` is the visible frame of the display the window ends up on.
    /// A move that is already underway for the same window is replaced, starting from where it is.
    func move(_ window: AXUIElement, id: String, from: CGRect, to target: CGRect, within bounds: CGRect,
              duration: TimeInterval, completion: (() -> Void)? = nil) {
        let distance = hypot(target.minX - from.minX, target.minY - from.minY)
        let resizes = abs(target.width - from.width) > 0.5 || abs(target.height - from.height) > 0.5
        // A change of size alone (Larger, Smaller, Maximize Height…) glides too, unless the app is slow.
        guard duration > 0.01, !Self.reduceMotion, distance > 2 || resizes else {
            animators[id]?.cancel()
            animators[id] = nil
            mover.setFrame(target, on: window)
            completion?()
            return
        }

        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        let together = resizes && !slowPIDs.contains(pid)

        // Reusing the window's animator lets a move that interrupts another keep its speed.
        let animator = animators[id] ?? StripAnimator()
        animators[id] = animator
        animator.screen = ScreenHelper.screen(containingAXRect: bounds)

        // Where the position-only glide starts. Moving size and position together starts at `from` and
        // only falls back to this when the app turns out to be slow.
        var start = from.origin
        var positionOnly = !together
        var switchProgress: Double = 0
        var timed = false
        if positionOnly {
            // Resize once, near where the window is but shifted so the new size fits the display.
            start = StripController.origin(from.origin, fitting: target.size, in: bounds)
            mover.setFrame(CGRect(origin: start, size: target.size), on: window)
        }

        let dx = target.minX - start.x, dy = target.minY - start.y
        let lead = abs(dx) >= abs(dy) ? dx : dy
        animator.animate(duration: duration, distance: Double(lead), frame: { [weak self] t in
            guard let self else { return }
            if !positionOnly {
                let rect = Self.interpolated(from: from, to: target, progress: CGFloat(t), within: bounds)
                let began = CACurrentMediaTime()
                // One pass per frame; the completion sets the exact frame with the two-pass setFrame.
                self.mover.setFrameOnce(rect, on: window)
                if !timed {
                    timed = true
                    if CACurrentMediaTime() - began > Self.slowFrame {
                        // Too slow to do every frame: finish the resize now, then only move.
                        self.slowPIDs.insert(pid)
                        positionOnly = true
                        switchProgress = t
                        start = StripController.origin(rect.origin, fitting: target.size, in: bounds)
                        self.mover.setFrame(CGRect(origin: start, size: target.size), on: window)
                    }
                }
                return
            }
            // Progress along what is left of the glide (all of it unless this glide switched midway).
            let p = (t - switchProgress) / max(1 - switchProgress, 0.0001)
            let point = CGPoint(x: start.x + (target.minX - start.x) * p,
                                y: start.y + (target.minY - start.y) * p)
            self.mover.setPosition(point, on: window)
        }, completion: { [weak self] in
            self?.mover.setFrame(target, on: window)
            self?.animators[id] = nil
            completion?()
        })
    }

    /// The frame `progress` of the way from `from` to `target`, moved (never resized) to lie inside `bounds`
    /// so no intermediate frame sticks out of the display.
    static func interpolated(from: CGRect, to target: CGRect, progress t: CGFloat, within bounds: CGRect) -> CGRect {
        let size = CGSize(width: from.width + (target.width - from.width) * t,
                          height: from.height + (target.height - from.height) * t)
        let origin = CGPoint(x: from.minX + (target.minX - from.minX) * t,
                             y: from.minY + (target.minY - from.minY) * t)
        return CGRect(origin: StripController.origin(origin, fitting: size, in: bounds), size: size)
    }

    func cancel(id: String) {
        animators[id]?.cancel()
        animators[id] = nil
    }
}

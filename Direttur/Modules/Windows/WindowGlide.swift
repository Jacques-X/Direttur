import AppKit
import ApplicationServices

/// Moves a window to a new frame with a short glide instead of a jump. Main thread only.
///
/// The window is resized once at the start, near where it is but shifted so the new size fits the
/// display (macOS shrinks a window that would stick out), and then only its position glides.
/// Resizing on every frame would stutter in heavy apps. The last step sets the exact frame.
/// A new move for a window that is still gliding carries on at its current speed.
final class WindowGlide {

    private let mover: WindowMover
    private var animators: [String: StripAnimator] = [:]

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
        guard duration > 0.01, !Self.reduceMotion, distance > 2 else {
            animators[id]?.cancel()
            animators[id] = nil
            mover.setFrame(target, on: window)
            completion?()
            return
        }

        let start = StripController.origin(from.origin, fitting: target.size, in: bounds)
        mover.setFrame(CGRect(origin: start, size: target.size), on: window)

        // Reusing the window's animator lets a move that interrupts another keep its speed.
        let animator = animators[id] ?? StripAnimator()
        animators[id] = animator
        let dx = target.minX - start.x, dy = target.minY - start.y
        let lead = abs(dx) >= abs(dy) ? dx : dy
        animator.animate(duration: duration, distance: Double(lead), frame: { [weak self] t in
            let point = CGPoint(x: start.x + (target.minX - start.x) * t,
                                y: start.y + (target.minY - start.y) * t)
            self?.mover.setPosition(point, on: window)
        }, completion: { [weak self] in
            self?.mover.setFrame(target, on: window)
            self?.animators[id] = nil
            completion?()
        })
    }

    func cancel(id: String) {
        animators[id]?.cancel()
        animators[id] = nil
    }
}

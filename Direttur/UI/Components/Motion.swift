import AppKit
import QuartzCore
import SwiftUI

/// Direttur's motion language, in one place so everything moves alike.
///
/// - Things that open or arrive spring in with a little give (`open`).
/// - Things that change size or layout while open settle without bouncing much (`resize`).
/// - Things that close shrink away without bouncing (`close`).
/// - Hover, selection and switches change quickly (`quick`).
///
/// With Reduce Motion on (System Settings › Accessibility › Display), every animation becomes a short
/// dissolve, and window glides become jumps.
enum Motion {

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// `transition` under normal motion, a plain fade under Reduce Motion (no scaling or sliding).
    static func transition(_ transition: AnyTransition) -> AnyTransition {
        reduceMotion ? .opacity : transition
    }

    /// `scale` under normal motion, 1 (no scaling) under Reduce Motion.
    static func scale(_ scale: CGFloat) -> CGFloat {
        reduceMotion ? 1 : scale
    }

    // MARK: SwiftUI

    static var open: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.42, dampingFraction: 0.8)
    }

    static var resize: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.36, dampingFraction: 0.86)
    }

    static var close: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 1)
    }

    static var quick: Animation {
        .easeOut(duration: reduceMotion ? 0.1 : 0.14)
    }

    /// Content that appears once its container has made room for it.
    static var fadeIn: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.2).delay(0.06)
    }

    /// Content leaving ahead of its container.
    static var fadeOut: Animation {
        .easeIn(duration: 0.1)
    }

    /// How long `open`, `resize` and `close` take to come to rest, for work that waits on them.
    static let settleTime: TimeInterval = 0.45

    /// Applies a change with no animation, even inside an animated update.
    static func instantly(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    // MARK: Core Animation

    /// A strong ease-out for layer moves (Core Animation has no spring timing function).
    static let easeOutCurve = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
    static let easeInCurve = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.75, 0)

    /// A layer spring with the same feel as `open`: `response` is roughly the time to the target,
    /// `damping` 1 means no bounce. `duration` overrides how long the animation runs (default: until the
    /// spring has settled).
    static func layerSpring(keyPath: String, from: Any?, to: Any?,
                            response: Double = 0.42, damping: Double = 0.8,
                            duration: TimeInterval? = nil) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.mass = 1
        animation.stiffness = CGFloat(pow(2 * Double.pi / response, 2))
        animation.damping = CGFloat(4 * Double.pi * damping / response)
        animation.duration = duration ?? animation.settlingDuration
        return animation
    }
}

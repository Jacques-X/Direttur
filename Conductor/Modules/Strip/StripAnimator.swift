import AppKit
import QuartzCore

/// The curve every glide follows: a critically damped spring from 0 to 1. It never overshoots, starts
/// from `initialVelocity` (progress per second) and is within 0.2 % of the end when `duration` runs out.
/// Pure, so it can be tested.
struct SpringCurve {
    /// ω × duration. At 8.5 the spring is within 0.2 % of the target at the end, and halfway there after
    /// a fifth of the time: as quick off the mark as an ease-out, without its sudden start.
    static let settle: Double = 8.5

    let duration: TimeInterval
    let omega: Double
    let initialVelocity: Double

    init(duration: TimeInterval, initialVelocity: Double = 0) {
        self.duration = max(duration, 0.001)
        omega = Self.settle / self.duration
        // Faster than ω would carry the motion past the target; far backwards would end short of it.
        self.initialVelocity = min(max(initialVelocity, -2 * omega), 0.9 * omega)
    }

    func value(at time: TimeInterval) -> Double {
        if time <= 0 { return 0 }
        if time >= duration { return 1 }
        let b = initialVelocity - omega
        return 1 + (-1 + b * time) * exp(-omega * time)
    }

    func velocity(at time: TimeInterval) -> Double {
        if time <= 0 { return initialVelocity }
        if time >= duration { return 0 }
        let b = initialVelocity - omega
        return (initialVelocity - omega * b * time) * exp(-omega * time)
    }
}

/// Drives one glide at a time in step with the display: window moves, the strip and the overview's ring.
/// Main thread only.
///
/// Starting a new glide while one is running keeps the running one's speed (when both say how far they
/// go), so pressing a shortcut again or letting go of a swipe flows on instead of stopping and starting.
final class StripAnimator {

    private(set) var isRunning = false
    private var curve = SpringCurve(duration: 0.3)
    private var startTime: CFTimeInterval = 0
    private var distance: Double = 0
    private var frameHandler: ((Double) -> Void)?
    private var completionHandler: (() -> Void)?
    private var ticker: DisplayTicker?
    private var generation = 0

    /// Calls `frame` with the progress (0 to 1, a little below 0 at first when reversing) on every
    /// display frame, then `frame(1)` and `completion`.
    /// - Parameters:
    ///   - distance: how far this glide goes, signed, in any unit (points, ring slots). A glide that
    ///     replaces a running one with a distance carries on at the same speed.
    ///   - initialVelocity: starting speed in progress per second, such as a released swipe. Wins over
    ///     the carried speed.
    func animate(duration: TimeInterval, distance: Double? = nil, initialVelocity: Double? = nil,
                 frame: @escaping (Double) -> Void, completion: @escaping () -> Void) {
        var velocity = initialVelocity ?? 0
        if initialVelocity == nil, isRunning, let distance {
            velocity = Self.carriedVelocity(from: curve, elapsed: CACurrentMediaTime() - startTime,
                                            oldDistance: self.distance, newDistance: distance)
        }

        stop()
        generation += 1
        isRunning = true
        frameHandler = frame
        completionHandler = completion
        self.distance = distance ?? 0
        curve = SpringCurve(duration: duration, initialVelocity: velocity)
        startTime = CACurrentMediaTime()

        guard duration > 0.01, !Motion.reduceMotion else {
            // Jump, but on the next turn of the run loop like a real glide's first frame.
            let generation = self.generation
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation, self.isRunning else { return }
                self.finish()
            }
            return
        }

        let ticker = DisplayTicker { [weak self] in self?.step() }
        self.ticker = ticker
        ticker.start()
    }

    func cancel() {
        stop()
    }

    /// The starting speed (progress per second) for a glide of `newDistance` that takes over from one of
    /// `oldDistance` that has been running for `elapsed` seconds on `curve`: the same speed in real units.
    /// Opposite signs mean the new glide goes the other way, so it starts by slowing down.
    static func carriedVelocity(from curve: SpringCurve, elapsed: TimeInterval,
                                oldDistance: Double, newDistance: Double) -> Double {
        guard abs(oldDistance) > 0.0001, abs(newDistance) > 0.0001 else { return 0 }
        return curve.velocity(at: elapsed) * oldDistance / newDistance
    }

    private func step() {
        let elapsed = CACurrentMediaTime() - startTime
        if elapsed >= curve.duration {
            finish()
        } else {
            frameHandler?(curve.value(at: elapsed))
        }
    }

    private func finish() {
        let frame = frameHandler
        let completion = completionHandler
        stop()
        frame?(1)
        completion?()
    }

    private func stop() {
        ticker?.stop()
        ticker = nil
        isRunning = false
        frameHandler = nil
        completionHandler = nil
    }
}

/// Calls back once per display refresh, at up to 60 frames a second: window moves go through
/// Accessibility, and asking apps for more than that makes heavy apps stutter. Uses the display link on
/// macOS 14 and later, and a timer before that.
private final class DisplayTicker: NSObject {

    private let tick: () -> Void
    private var link: AnyObject?
    private var timer: Timer?

    init(tick: @escaping () -> Void) {
        self.tick = tick
        super.init()
    }

    func start() {
        if #available(macOS 14.0, *), let screen = NSScreen.main ?? NSScreen.screens.first {
            let link = screen.displayLink(target: self, selector: #selector(step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
            return
        }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func step(_ sender: Any) {
        tick()
    }

    func stop() {
        if #available(macOS 14.0, *) {
            (link as? CADisplayLink)?.invalidate()
        }
        link = nil
        timer?.invalidate()
        timer = nil
    }
}

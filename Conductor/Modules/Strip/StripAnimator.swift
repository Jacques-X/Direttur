import Foundation
import QuartzCore

/// Drives a short eased animation on the main run loop. One instance per display.
final class StripAnimator {

    private var timer: Timer?
    private(set) var isRunning = false

    /// Calls `frame` with an eased progress value from 0 to 1, then `completion`.
    func animate(duration: TimeInterval, frame: @escaping (Double) -> Void, completion: @escaping () -> Void) {
        cancel()
        isRunning = true
        let start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            let raw = min(1, (CACurrentMediaTime() - start) / max(duration, 0.001))
            let eased = 1 - pow(1 - raw, 3)   // ease-out cubic
            frame(eased)
            if raw >= 1 {
                timer.invalidate()
                self?.timer = nil
                self?.isRunning = false
                completion()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        isRunning = false
    }
}

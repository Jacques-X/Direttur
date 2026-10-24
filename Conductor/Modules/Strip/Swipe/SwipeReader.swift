import AppKit

/// Connects the raw multitouch frames to `SwipeTracker` and delivers events on the main thread.
/// Movement is coalesced to roughly 60 updates per second so window moves keep up.
final class SwipeReader {

    var onEvent: ((SwipeEvent) -> Void)?

    private(set) var isRunning = false
    private(set) var failureReason: String?

    private let lock = NSLock()
    private var tracker = SwipeTracker()
    private var pendingDX = 0.0
    private var flushScheduled = false
    private var wakeToken: NSObjectProtocol?

    func configure(fingerCount: Int) {
        lock.withLock {
            if tracker.fingerCount != fingerCount {
                tracker = SwipeTracker(fingerCount: fingerCount)
            }
        }
    }

    func start() {
        guard !isRunning else { return }
        let started = MultitouchBridge.shared.start { [weak self] frame in
            self?.ingest(frame)
        }
        isRunning = started
        failureReason = started ? nil : MultitouchBridge.shared.unavailableReason

        if started, wakeToken == nil {
            // Trackpads can disappear and reappear around sleep; reconnect after waking.
            wakeToken = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self, self.isRunning else { return }
                self.stop(keepWatchingWake: true)
                self.start()
            }
        }
    }

    func stop() {
        stop(keepWatchingWake: false)
    }

    private func stop(keepWatchingWake: Bool) {
        MultitouchBridge.shared.stop()
        isRunning = false
        lock.withLock {
            tracker.reset()
            pendingDX = 0
        }
        if !keepWatchingWake, let token = wakeToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            wakeToken = nil
        }
    }

    // MARK: - Private-thread side

    private func ingest(_ frame: MultitouchBridge.Frame) {
        let events: [SwipeEvent] = lock.withLock {
            tracker.feed(fingers: frame.fingers, centroidX: frame.centroidX,
                         centroidY: frame.centroidY, time: frame.timestamp)
        }
        for event in events {
            switch event {
            case .began:
                DispatchQueue.main.async { [weak self] in self?.onEvent?(.began) }
            case .moved(let dx):
                lock.withLock { pendingDX += dx }
                scheduleFlush()
            case .ended:
                DispatchQueue.main.async { [weak self] in
                    self?.flushPending()
                    self?.onEvent?(event)
                }
            case .vertical:
                DispatchQueue.main.async { [weak self] in
                    self?.flushPending()
                    self?.onEvent?(event)
                }
            }
        }
    }

    private func scheduleFlush() {
        let shouldSchedule: Bool = lock.withLock {
            if flushScheduled { return false }
            flushScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { [weak self] in
            self?.flushPending()
        }
    }

    // MARK: - Main-thread side

    private func flushPending() {
        let dx: Double = lock.withLock {
            let value = pendingDX
            pendingDX = 0
            flushScheduled = false
            return value
        }
        if dx != 0 { onEvent?(.moved(dx: dx)) }
    }
}

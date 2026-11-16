import CoreGraphics
import CoreVideo
import Foundation
import QuartzCore

/// Intercepts discrete mouse-wheel scroll events and replaces them with
/// smooth, momentum-style continuous scroll events.
final class ScrollTransformer {

    /// Scroll gesture phases (kCGScrollWheelEventScrollPhase values). Apps such as Safari use them
    /// to know when a scroll starts and ends (rubber-band bounce, end-of-scroll snapping).
    private enum Phase: Int64 {
        case began = 1
        case changed = 2
        case ended = 4
    }
    /// One event source for every posted frame, instead of a new one each time.
    private static let eventSource = CGEventSource(stateID: .hidSystemState)
    private static let scrollPhaseField = CGEventField(rawValue: 99)!     // kCGScrollWheelEventScrollPhase
    private static let momentumPhaseField = CGEventField(rawValue: 123)!  // kCGScrollWheelEventMomentumPhase

    // All mutable state is shared between the input thread (handle), the display link thread
    // (emitFrame) and the main thread (update), so everything is protected by `lock`.
    private let lock = NSLock()
    private var config: SmoothScrollingConfig
    private var directionConfig: ScrollDirectionConfig
    private var velocityV: Double = 0
    private var velocityH: Double = 0
    // Sub-pixel remainders: carry fractional pixel amounts across frames so that
    // slow-decaying tails (< 1 px/frame) aren't silently truncated to zero.
    private var remainderV: Double = 0
    private var remainderH: Double = 0
    /// When the previous frame was emitted; nil before the first frame of a scroll.
    private var lastFrameTime: CFTimeInterval?
    /// Whether the current smooth scroll has sent its "began" event.
    private var gestureBegan = false

    private var displayLink: CVDisplayLink?

    init(config: SmoothScrollingConfig, direction: ScrollDirectionConfig) {
        self.config = config
        self.directionConfig = direction
    }

    func update(config: SmoothScrollingConfig, direction: ScrollDirectionConfig) {
        lock.withLock {
            self.config = config
            self.directionConfig = direction
            // If smooth scrolling was just disabled, kill any in-flight animation immediately.
            if !config.enabled {
                velocityV = 0
                velocityH = 0
                remainderV = 0
                remainderH = 0
            }
        }
        if !config.enabled {
            stopDisplayLink(sendEnd: true)
        }
    }

    // MARK: - Event handling

    /// Returns nil to suppress the original discrete event (we handle scrolling ourselves),
    /// or the original event if smooth scrolling is disabled or the event is from a trackpad.
    func handle(event: CGEvent) -> CGEvent? {
        let (config, direction) = lock.withLock { (self.config, self.directionConfig) }
        let fromMouse = DeviceClassifier.isMouse(event)
        guard config.enabled, !DeviceClassifier.isTrackpad(event) else {
            // No smoothing (it is off, or a Magic Mouse / trackpad sends the event): the direction
            // setting still applies to a mouse, by reversing the event itself.
            if fromMouse { Self.reverseIfNeeded(event, direction: direction) }
            return event
        }

        // Modified scrolls (ctrl+scroll = accessibility zoom, cmd/shift+scroll app
        // behaviors) must keep their modifiers. Our synthetic events would drop them,
        // so bypass smoothing and let the original event through (reversed, if asked).
        if !event.flags.intersection(.standardModifiers).isEmpty {
            Self.reverseIfNeeded(event, direction: direction)
            return event
        }

        let (rawV, rawH) = DeviceClassifier.scrollDeltas(event)

        // Determine scroll direction (override system setting per user preference)
        let directionMultiplier = Self.directionMultiplier(for: direction)

        let dv = ScrollCurve.apply(rawDelta: rawV, multiplier: config.speedMultiplier) * directionMultiplier
        let dh = ScrollCurve.apply(rawDelta: rawH, multiplier: config.speedMultiplier)

        lock.withLock {
            velocityV += dv
            velocityH += dh
        }

        ensureDisplayLinkRunning()
        return nil  // suppress original event
    }

    // MARK: - Animation loop

    private func ensureDisplayLinkRunning() {
        // Fast path under lock; creation outside would race, so do it all under lock —
        // CVDisplayLink creation/start do not call back into us synchronously.
        lock.lock()
        defer { lock.unlock() }
        guard displayLink == nil else { return }

        var dl: CVDisplayLink?
        CVDisplayLinkCreateWithActiveCGDisplays(&dl)
        guard let dl else { return }

        CVDisplayLinkSetOutputCallback(dl, { _, _, _, _, _, ctx -> CVReturn in
            guard let ctx else { return kCVReturnSuccess }
            let self_ = Unmanaged<ScrollTransformer>.fromOpaque(ctx).takeUnretainedValue()
            self_.emitFrame()
            return kCVReturnSuccess
        }, Unmanaged.passUnretained(self).toOpaque())

        lastFrameTime = nil
        gestureBegan = false
        CVDisplayLinkStart(dl)
        displayLink = dl
    }

    private func emitFrame() {
        let now = CACurrentMediaTime()
        // Decay velocity by the real time since the last frame (so 60 Hz and 120 Hz displays
        // glide for the same time) and compute integer pixel amounts using sub-pixel
        // accumulators so the tail of a scroll is not silently truncated.
        let (wheel1, wheel2, stopped, phase): (Int32, Int32, Bool, Phase) = lock.withLock {
            // Clamp so a stalled display link can't produce one huge jump.
            let elapsed = min(lastFrameTime.map { now - $0 } ?? ScrollCurve.referenceFrame, 0.05)
            lastFrameTime = now

            let v = ScrollCurve.advance(velocity: velocityV, factor: config.decayFactor, elapsed: elapsed)
            let h = ScrollCurve.advance(velocity: velocityH, factor: config.decayFactor, elapsed: elapsed)
            velocityV = v.velocity
            velocityH = h.velocity
            remainderV += v.distance
            remainderH += h.distance

            let pixV = remainderV.rounded(.towardZero)
            let pixH = remainderH.rounded(.towardZero)
            remainderV -= pixV
            remainderH -= pixH

            let stopped = ScrollCurve.isStopped(velocityV) && abs(remainderV) < 0.5
                       && ScrollCurve.isStopped(velocityH) && abs(remainderH) < 0.5
            let phase: Phase = gestureBegan ? .changed : .began
            if !stopped && (pixV != 0 || pixH != 0) { gestureBegan = true }
            return (Int32(pixV), Int32(pixH), stopped, phase)
        }

        if stopped {
            stopDisplayLink(sendEnd: true)
            return
        }

        guard wheel1 != 0 || wheel2 != 0 else { return }
        Self.post(wheel1: wheel1, wheel2: wheel2, phase: phase)
    }

    /// Emit a continuous (trackpad-style) scroll event with a gesture phase, so apps treat the
    /// smooth scroll like one trackpad gesture with a clear beginning and end.
    private static func post(wheel1: Int32, wheel2: Int32, phase: Phase) {
        guard let scrollEvent = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: wheel1,
            wheel2: wheel2,
            wheel3: 0
        ) else { return }

        scrollEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        scrollEvent.setIntegerValueField(scrollPhaseField, value: phase.rawValue)
        scrollEvent.setIntegerValueField(momentumPhaseField, value: 0)
        // Mark as synthetic so EventBus doesn't re-process it
        scrollEvent.setIntegerValueField(EventBus.syntheticMarkerField, value: 1)
        scrollEvent.post(tap: .cghidEventTap)
    }

    private func stopDisplayLink(sendEnd: Bool) {
        let (dl, began): (CVDisplayLink?, Bool) = lock.withLock {
            let dl = displayLink
            let began = gestureBegan
            displayLink = nil
            remainderV = 0
            remainderH = 0
            lastFrameTime = nil
            gestureBegan = false
            return (dl, began)
        }
        if let dl { CVDisplayLinkStop(dl) }
        // Close the gesture so apps finish their scroll (snap back from overscroll, etc.).
        if sendEnd && began { Self.post(wheel1: 0, wheel2: 0, phase: .ended) }
    }

    // MARK: - Direction

    private static func directionMultiplier(for directionConfig: ScrollDirectionConfig) -> Double {
        guard directionConfig.overrideSystem else { return 1.0 }
        let wantNatural = directionConfig.natural
        return (systemNaturalScrolling() == wantNatural) ? 1.0 : -1.0
    }

    /// Flips the vertical direction of an event in place when the settings ask for the opposite of
    /// the system's "natural scrolling". Used for events that are passed on as they are.
    private static func reverseIfNeeded(_ event: CGEvent, direction: ScrollDirectionConfig) {
        guard directionMultiplier(for: direction) < 0 else { return }
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1,
                                   value: -event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1,
                                   value: -event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1,
                                  value: -event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
    }

    /// Reads "natural scrolling" from NSGlobalDomain. UserDefaults.standard only sees
    /// the app's own domain, so it must NOT be used for this key.
    private static func systemNaturalScrolling() -> Bool {
        // Read at most twice a second: this runs for every scroll event.
        let now = CACurrentMediaTime()
        if let cached = naturalCache.withLock({ $0 }), now - cached.at < 0.5 { return cached.value }
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let value = CFPreferencesCopyValue(
            "com.apple.swipescrolldirection" as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let natural = (value as? Bool) ?? true  // macOS default is natural = on
        naturalCache.withLock { $0 = (natural, now) }
        return natural
    }

    /// The last value read from the system and when (see `systemNaturalScrolling`).
    private static let naturalCache = LockedBox<(value: Bool, at: CFTimeInterval)?>(nil)
}

/// A value shared between threads, read and changed under a lock.
final class LockedBox<T> {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

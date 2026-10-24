import CoreGraphics
import CoreVideo
import Foundation

/// Intercepts discrete mouse-wheel scroll events and replaces them with
/// smooth, momentum-style continuous scroll events.
final class ScrollTransformer {

    private var config: SmoothScrollingConfig
    private var directionConfig: ScrollDirectionConfig

    // Shared mutable state. Updated from the event tap callback thread and consumed
    // by the display link (different thread); `displayLink` itself is also touched
    // from the main thread via update(). All protected with the same lock.
    private let lock = NSLock()
    private var velocityV: Double = 0
    private var velocityH: Double = 0
    // Sub-pixel remainders: carry fractional pixel amounts across frames so that
    // slow-decaying tails (< 1 px/frame) aren't silently truncated to zero.
    private var remainderV: Double = 0
    private var remainderH: Double = 0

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
            stopDisplayLink()
        }
    }

    // MARK: - Event handling

    /// Returns nil to suppress the original discrete event (we handle scrolling ourselves),
    /// or the original event if smooth scrolling is disabled or the event is from a trackpad.
    func handle(event: CGEvent) -> CGEvent? {
        guard config.enabled else { return event }
        guard !DeviceClassifier.isTrackpad(event) else { return event }

        // Modified scrolls (ctrl+scroll = accessibility zoom, cmd/shift+scroll app
        // behaviors) must keep their modifiers. Our synthetic events would drop them,
        // so bypass smoothing entirely and let the original event through untouched.
        if !event.flags.intersection(.standardModifiers).isEmpty {
            return event
        }

        let (rawV, rawH) = DeviceClassifier.scrollDeltas(event)

        // Determine scroll direction (override system setting per user preference)
        let directionMultiplier = resolvedDirectionMultiplier()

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

        CVDisplayLinkStart(dl)
        displayLink = dl
    }

    private func emitFrame() {
        // Decay velocity and compute integer pixel amounts using sub-pixel accumulators
        // so that the tail of a scroll (velocity < 1 px/frame) is not silently truncated.
        let (wheel1, wheel2, stopped): (Int32, Int32, Bool) = lock.withLock {
            velocityV = ScrollCurve.decayedVelocity(velocityV, factor: config.decayFactor)
            velocityH = ScrollCurve.decayedVelocity(velocityH, factor: config.decayFactor)

            remainderV += velocityV
            remainderH += velocityH

            let pixV = remainderV.rounded(.towardZero)
            let pixH = remainderH.rounded(.towardZero)
            remainderV -= pixV
            remainderH -= pixH

            let stopped = ScrollCurve.isStopped(velocityV) && abs(remainderV) < 0.5
                       && ScrollCurve.isStopped(velocityH) && abs(remainderH) < 0.5
            return (Int32(pixV), Int32(pixH), stopped)
        }

        if stopped {
            stopDisplayLink()
            return
        }

        guard wheel1 != 0 || wheel2 != 0 else { return }

        // Emit a continuous (trackpad-style) scroll event so the OS applies
        // momentum scrolling rendering in apps.
        let source = CGEventSource(stateID: .hidSystemState)
        guard let scrollEvent = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 2,
            wheel1: wheel1,
            wheel2: wheel2,
            wheel3: 0
        ) else { return }

        scrollEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        // Mark as synthetic so EventBus doesn't re-process it
        scrollEvent.setIntegerValueField(EventBus.syntheticMarkerField, value: 1)
        scrollEvent.post(tap: .cghidEventTap)
    }

    private func stopDisplayLink() {
        let dl: CVDisplayLink? = lock.withLock {
            let dl = displayLink
            displayLink = nil
            remainderV = 0
            remainderH = 0
            return dl
        }
        if let dl { CVDisplayLinkStop(dl) }
    }

    // MARK: - Direction

    private func resolvedDirectionMultiplier() -> Double {
        guard directionConfig.overrideSystem else { return 1.0 }
        let wantNatural = directionConfig.natural
        return (Self.systemNaturalScrolling() == wantNatural) ? 1.0 : -1.0
    }

    /// Reads "natural scrolling" from NSGlobalDomain. UserDefaults.standard only sees
    /// the app's own domain, so it must NOT be used for this key.
    private static func systemNaturalScrolling() -> Bool {
        let value = CFPreferencesCopyValue(
            "com.apple.swipescrolldirection" as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        return (value as? Bool) ?? true  // macOS default is natural = on
    }
}

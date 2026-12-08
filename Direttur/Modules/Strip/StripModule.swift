import CoreGraphics
import Foundation

/// Event-tap side of the strip: the modifier-scroll gesture and mouse-up notifications. Strip hotkeys
/// are matched by `ShortcutRouter` (see `ShortcutTable`). All window work is handed to `StripController`
/// on the main thread.
final class StripModule: EventConsumer {

    // Written on the main thread (update), read on the tap thread (handle).
    private let lock = NSLock()
    private var config: StripConfig
    /// What the tap needs from `config`, kept apart so an event never copies the whole configuration.
    private var enabled = false
    private var scrollRequired: CGEventFlags = []     // empty: modifier-scroll is off
    private weak var controller: StripController?
    /// Scroll not yet applied on the main thread (guarded by `lock`). Trackpad scroll arrives at
    /// 60–120 events a second and each applied step moves every visible window through Accessibility,
    /// so events that arrive while the main thread is busy are summed into one step.
    private var pendingScroll: (dx: Double, location: CGPoint)?

    init(config: StripConfig, controller: StripController) {
        self.config = config
        self.controller = controller
        rebuildSettings()
    }

    func update(config: StripConfig) {
        lock.withLock { self.config = config }
        rebuildSettings()
    }

    private func rebuildSettings() {
        let current = lock.withLock { config }
        let scrollRequired = current.scrollModifierEnabled
            ? CGEventFlags(modifierStrings: [current.scrollModifier]).intersection(.standardModifiers)
            : []
        lock.withLock {
            enabled = current.enabled
            self.scrollRequired = scrollRequired
        }
    }

    // MARK: - EventConsumer

    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .leftMouseUp, .scrollWheel: break
        default: return Unmanaged.passUnretained(event)
        }
        let enabled = lock.withLock { self.enabled }
        guard enabled else { return Unmanaged.passUnretained(event) }
        let target = controller

        switch type {
        case .leftMouseUp:
            // Let the window settle after the button goes up, then see whether it was dragged.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak target] in
                target?.userInteractionEnded()
            }
            return Unmanaged.passUnretained(event)

        case .scrollWheel:
            return handleScroll(event, target: target)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// Two-finger trackpad scroll with the scroll modifier held moves the strip sideways.
    private func handleScroll(_ event: CGEvent, target: StripController?) -> Unmanaged<CGEvent>? {
        let passThrough = Unmanaged.passUnretained(event)
        let required = lock.withLock { scrollRequired }
        guard !required.isEmpty else { return passThrough }
        // Only trackpad (continuous) scrolling; a physical wheel keeps its normal behaviour.
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 else { return passThrough }

        guard event.flags.intersection(.standardModifiers) == required else { return passThrough }

        let horizontal = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
        let vertical = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
        let delta = abs(horizontal) >= abs(vertical) ? horizontal : vertical
        let location = event.location

        let needsDrain: Bool = lock.withLock {
            if let pending = pendingScroll {
                pendingScroll = (pending.dx + delta, location)
                return false
            }
            pendingScroll = (delta, location)
            return true
        }
        if needsDrain {
            DispatchQueue.main.async { [weak self, weak target] in
                guard let self else { return }
                let step = self.lock.withLock { () -> (dx: Double, location: CGPoint)? in
                    defer { self.pendingScroll = nil }
                    return self.pendingScroll
                }
                guard let step else { return }
                target?.scroll(byPixels: CGFloat(step.dx), at: step.location)
            }
        }
        return nil
    }
}

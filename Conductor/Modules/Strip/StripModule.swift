import CoreGraphics
import Foundation

/// Event-tap side of the strip: hotkeys, the modifier-scroll gesture, and mouse-up notifications.
/// All window work is handed to `StripController` on the main thread.
final class StripModule: EventConsumer {

    // Written on the main thread (update), read on the tap thread (handle).
    private let lock = NSLock()
    private var config: StripConfig
    private var shortcuts: [HotkeyParser.Combo: StripAction] = [:]
    private weak var controller: StripController?

    /// Tap-thread only: keys whose key-down we swallowed, so their key-up is swallowed too.
    private var suppressedKeyUps: Set<CGKeyCode> = []

    init(config: StripConfig, controller: StripController) {
        self.config = config
        self.controller = controller
        rebuildShortcuts()
    }

    func update(config: StripConfig) {
        lock.withLock { self.config = config }
        rebuildShortcuts()
    }

    private func rebuildShortcuts() {
        var map: [HotkeyParser.Combo: StripAction] = [:]
        let current = lock.withLock { config }
        for shortcut in current.shortcuts {
            if let combo = shortcut.combo { map[combo] = shortcut.action }
        }
        lock.withLock { shortcuts = map }
    }

    // MARK: - EventConsumer

    func inputSuspended() {
        suppressedKeyUps.removeAll()
    }

    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .keyDown, .keyUp, .leftMouseUp, .scrollWheel: break
        default: return Unmanaged.passUnretained(event)
        }
        let (config, shortcuts) = lock.withLock { (self.config, self.shortcuts) }
        guard config.enabled else { return Unmanaged.passUnretained(event) }
        let target = controller

        switch type {
        case .keyDown:
            let combo = HotkeyParser.Combo(event: event)
            guard let action = shortcuts[combo] else { return Unmanaged.passUnretained(event) }
            suppressedKeyUps.insert(combo.keyCode)
            // Holding the key repeats key-downs: only moving along the strip repeats.
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 && !action.repeatsWhenHeld {
                return nil
            }
            DispatchQueue.main.async { [weak target] in target?.perform(action) }
            return nil

        case .keyUp:
            let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            if suppressedKeyUps.remove(code) != nil { return nil }
            return Unmanaged.passUnretained(event)

        case .leftMouseUp:
            // Let the window settle after the button goes up, then see whether it was dragged.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak target] in
                target?.userInteractionEnded()
            }
            return Unmanaged.passUnretained(event)

        case .scrollWheel:
            return handleScroll(event, config: config, target: target)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// Two-finger trackpad scroll with the scroll modifier held moves the strip sideways.
    private func handleScroll(_ event: CGEvent, config: StripConfig, target: StripController?) -> Unmanaged<CGEvent>? {
        let passThrough = Unmanaged.passUnretained(event)
        guard config.scrollModifierEnabled else { return passThrough }
        // Only trackpad (continuous) scrolling; a physical wheel keeps its normal behaviour.
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 else { return passThrough }

        let required = CGEventFlags(modifierStrings: [config.scrollModifier]).intersection(.standardModifiers)
        guard !required.isEmpty,
              event.flags.intersection(.standardModifiers) == required
        else { return passThrough }

        let horizontal = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
        let vertical = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
        let delta = abs(horizontal) >= abs(vertical) ? horizontal : vertical
        let location = event.location

        DispatchQueue.main.async { [weak target] in
            target?.scroll(byPixels: CGFloat(delta), at: location)
        }
        return nil
    }
}

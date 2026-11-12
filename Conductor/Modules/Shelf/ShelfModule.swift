import CoreGraphics
import Foundation

/// Event-tap side of the shelf: only its keyboard shortcut. Everything else (drags, clicks, hover) is watched by
/// `ShelfController` with ordinary mouse monitors, so ordinary mouse events pay nothing for the shelf.
final class ShelfModule: EventConsumer {

    // Written on the main thread (update), read on the tap thread (handle).
    private let lock = NSLock()
    private var enabled: Bool
    private var combo: HotkeyParser.Combo?

    /// Tap-thread only: keys whose key-down we swallowed, so their key-up is swallowed too.
    private var suppressedKeyUps: Set<CGKeyCode> = []

    init(config: ShelfConfig) {
        enabled = config.enabled
        combo = config.shortcut.map(HotkeyParser.Combo.init(keySpec:))
    }

    func update(config: ShelfConfig) {
        lock.withLock {
            enabled = config.enabled
            combo = config.shortcut.map(HotkeyParser.Combo.init(keySpec:))
        }
    }

    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let (enabled, combo) = lock.withLock { (self.enabled, self.combo) }
        switch type {
        case .keyDown:
            guard enabled, let combo, HotkeyParser.Combo(event: event) == combo else {
                return Unmanaged.passUnretained(event)
            }
            suppressedKeyUps.insert(combo.keyCode)
            // Auto-repeat would toggle the tray over and over; only the first press counts.
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                Task { @MainActor in ShelfController.current?.toggle() }
            }
            return nil
        case .keyUp:
            let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            if suppressedKeyUps.remove(code) != nil { return nil }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    func inputSuspended() {
        suppressedKeyUps.removeAll()
    }
}

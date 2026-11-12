import CoreGraphics
import Foundation

/// Handles stateless one-to-one key substitutions.
final class KeyRemapper {

    // `remaps` is written from the main thread (update) and read from the tap thread;
    // `activeDownRemaps` is mutated from the tap thread and cleared from main. Both
    // are guarded by `lock`.
    private let lock = NSLock()

    /// A remap with its key codes and modifier flags worked out once, when the settings change,
    /// instead of by name on every keystroke.
    private struct Compiled {
        let fromCode: CGKeyCode
        let fromFlags: CGEventFlags
        let toCode: CGKeyCode
        let toFlags: CGEventFlags
    }
    private var remaps: [Compiled] = []

    /// Keys that are currently held down in remapped form, keyed by the ORIGINAL keycode.
    /// Needed so the key-up is remapped identically even if the user released the
    /// modifiers before the key itself — otherwise the substituted key gets stuck down
    /// (the app saw "to"-down but would receive "from"-up).
    private var activeDownRemaps: [CGKeyCode: Compiled] = [:]

    func update(remaps: [SimpleRemap]) {
        lock.withLock {
            self.remaps = remaps.filter { $0.enabled }.map {
                Compiled(fromCode: $0.from.keyCode,
                         fromFlags: $0.from.cgFlags.intersection(.standardModifiers),
                         toCode: $0.to.keyCode,
                         toFlags: $0.to.cgFlags.intersection(.standardModifiers))
            }
            activeDownRemaps = [:]
        }
    }

    /// Try to apply a remap. Returns the (modified) event, or nil if the event was not matched.
    func apply(event: CGEvent) -> CGEvent? {
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let type = event.type

        // Key-up of a key whose key-down we remapped: apply the SAME substitution
        // unconditionally, ignoring current modifier state.
        if type == .keyUp, let remap = lock.withLock({ activeDownRemaps.removeValue(forKey: keyCode) }) {
            return substitute(remap, into: event, flags: flags)
        }

        let remapsSnapshot = lock.withLock { remaps }
        for remap in remapsSnapshot {
            guard keyCode == remap.fromCode else { continue }

            // Match on exact modifier flags (ignoring NumPad/device/non-modifier bits)
            guard flags.intersection(.standardModifiers) == remap.fromFlags else { continue }

            if type == .keyDown {
                lock.withLock { activeDownRemaps[keyCode] = remap }
            }
            return substitute(remap, into: event, flags: flags)
        }
        return nil  // no match
    }

    private func substitute(_ remap: Compiled, into event: CGEvent, flags: CGEventFlags) -> CGEvent {
        event.setIntegerValueField(.keyboardEventKeycode, value: Int64(remap.toCode))
        // Preserve non-modifier flags (e.g. NumPad bit), replace only modifier bits
        var newFlags = flags
        newFlags.remove(CGEventFlags.standardModifiers)
        newFlags.insert(remap.toFlags)
        event.flags = newFlags
        return event
    }
}

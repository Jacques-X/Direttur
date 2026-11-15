import CoreGraphics

extension CGEventFlags {
    /// The modifier bits Conductor matches on. Everything else (device-specific bits,
    /// numpad, non-coalesced, and fn — which the system sets implicitly on arrow/function
    /// keys — is ignored so that combos built from config compare equal to live events.
    static let standardModifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
}

/// Parses human-readable hotkey strings like "ctrl+option+left" into typed values,
/// and formats them back for display.
enum HotkeyParser {

    struct Combo: Equatable, Hashable {
        let keyCode: CGKeyCode
        /// Always normalized to `CGEventFlags.standardModifiers` so that synthesized
        /// Equatable/Hashable conformances (and therefore dictionary lookups) behave
        /// correctly when a Combo is built from a live CGEvent, whose raw flags carry
        /// device-dependent bits (NX_DEVICE*KEYMASK, non-coalesced, fn, …).
        let flags: CGEventFlags

        func hash(into hasher: inout Hasher) {
            hasher.combine(keyCode)
            hasher.combine(flags.rawValue)
        }

        init(keyCode: CGKeyCode, flags: CGEventFlags = []) {
            self.keyCode = keyCode
            self.flags = flags.intersection(.standardModifiers)
        }

        /// Parse from config strings, e.g. key: "left", modifiers: ["ctrl", "option"]
        init?(key: String, modifiers: [String]) {
            guard let code = KeyCodes.code(for: key) else { return nil }
            self.init(keyCode: code, flags: CGEventFlags(modifierStrings: modifiers))
        }

        init(keySpec: KeySpec) {
            self.init(keyCode: keySpec.keyCode, flags: keySpec.cgFlags)
        }

        /// Build a normalized Combo from a live event.
        init(event: CGEvent) {
            self.init(keyCode: event.keyCode, flags: event.flags)
        }

        /// Check if an event matches this combo.
        func matches(event: CGEvent) -> Bool {
            Combo(event: event) == self
        }

        var displayString: String {
            let modStr = flags.modifierStrings.compactMap { mod -> String? in
                switch mod {
                case "ctrl":   return "⌃"
                case "option": return "⌥"
                case "cmd":    return "⌘"
                case "shift":  return "⇧"
                default:       return nil
                }
            }.joined()
            return modStr + KeyCodes.displayName(for: keyCode)
        }
    }
}

extension CGEvent {
    /// The key a key event is for.
    var keyCode: CGKeyCode { CGKeyCode(getIntegerValueField(.keyboardEventKeycode)) }

    /// A key-down sent again because the key is being held.
    var isAutorepeat: Bool { getIntegerValueField(.keyboardEventAutorepeat) != 0 }
}

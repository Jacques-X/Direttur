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

// MARK: - Caps Lock

/// Caps Lock never sends a key press: the system only reports a change of its modifier state, so a
/// remap or tap-hold rule on it does nothing. Conductor therefore maps Caps Lock to F18 at the HID
/// level (`hidutil`, the same thing System Settings does for "Modifier Keys") while a rule needs it,
/// and the rules are written against F18 instead. F18 sends real key-down and key-up events.
///
/// The HID mapping lasts until it is removed (when no rule needs it, and on quit) or the Mac restarts.
enum CapsLockMapping {

    static let capsLockUsage: UInt64 = 0x7_0000_0039
    static let proxyUsage: UInt64 = 0x7_0000_006D       // F18
    static let proxyKeyName = "f18"

    static func isCapsLock(_ spec: KeySpec) -> Bool {
        spec.key == "caps_lock" && spec.modifiers.isEmpty
    }

    /// The key a rule listens for: F18 in place of a bare Caps Lock.
    static func proxied(_ spec: KeySpec) -> KeySpec {
        isCapsLock(spec) ? KeySpec(key: proxyKeyName, modifiers: []) : spec
    }

    /// True when an enabled remap or tap-hold rule starts from Caps Lock.
    static func needed(in profile: KeyboardProfile) -> Bool {
        profile.simpleRemaps.contains { $0.enabled && isCapsLock($0.from) }
            || profile.appSpecific.contains { $0.simpleRemaps.contains { $0.enabled && isCapsLock($0.from) } }
            || profile.complexModifications.contains { $0.enabled && $0.type == .tapHold && isCapsLock($0.from) }
    }

    /// The remaps and rules with Caps Lock replaced by F18, for the engines to match against.
    static func proxied(_ remaps: [SimpleRemap]) -> [SimpleRemap] {
        remaps.map { var copy = $0; copy.from = proxied(copy.from); return copy }
    }

    static func proxied(_ rules: [ComplexModification]) -> [ComplexModification] {
        rules.map { rule in
            guard rule.type == .tapHold else { return rule }
            var copy = rule
            copy.from = proxied(copy.from)
            return copy
        }
    }

    // MARK: hidutil

    private static let queue = DispatchQueue(label: "com.conductor.caps-lock-mapping")
    private static let mappingJSON =
        "{\"UserKeyMapping\":[{\"HIDKeyboardModifierMappingSrc\":\(capsLockUsage),\"HIDKeyboardModifierMappingDst\":\(proxyUsage)}]}"
    private static let clearJSON = "{\"UserKeyMapping\":[]}"

    /// Switches the mapping on or off to match what the rules need. Safe to call often; it only
    /// runs `hidutil` when something has to change, and never touches a mapping set by something else.
    static func setActive(_ active: Bool) {
        queue.async { update(active) }
    }

    /// Removes the mapping if Conductor set it, and waits. For quitting.
    static func clear() {
        queue.sync { update(false) }
    }

    private static func update(_ active: Bool) {
        guard let current = hidutil(["property", "--get", "UserKeyMapping"]) else { return }
        let ours = current.contains(String(capsLockUsage)) && current.contains(String(proxyUsage))
        let foreign = current.contains("HIDKeyboardModifierMappingSrc") && !ours
        if foreign {
            Log.input.notice("Another key mapping is set on this Mac; Caps Lock rules are left as they are.")
            return
        }
        if active == ours { return }
        _ = hidutil(["property", "--set", active ? mappingJSON : clearJSON])
        Log.input.info("Caps Lock \(active ? "is now" : "is no longer", privacy: .public) mapped to F18.")
    }

    @discardableResult
    private static func hidutil(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}

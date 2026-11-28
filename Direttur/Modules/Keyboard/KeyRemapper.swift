import CoreGraphics
import Foundation

/// Handles stateless one-to-one key substitutions.
///
/// Rule: a key-up (and an autorepeat) always follows what its key-down did, whatever the front app,
/// modifiers or settings are by then. A key-up whose down was not remapped is never remapped.
final class KeyRemapper {

    /// Sends a synthetic key event to the system (posted to the HID tap; safe from any thread).
    typealias KeyPoster = (_ keyCode: CGKeyCode, _ flags: CGEventFlags, _ isDown: Bool) -> Void

    static let defaultPoster: KeyPoster = { keyCode, flags, isDown in
        EventBus.inject(keyCode: keyCode, flags: flags, isDown: isDown)
    }

    // `remaps` is written from the main thread (update) and read from the tap thread;
    // `activeDownRemaps` is mutated from the tap thread and taken from main (update) or the
    // input thread (releaseHeldKeys). All are guarded by `lock`; key-ups for released keys are
    // posted after the lock is dropped.
    private let lock = NSLock()
    private let post: KeyPoster

    init(post: @escaping KeyPoster = KeyRemapper.defaultPoster) {
        self.post = post
    }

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
    /// modifiers before the key itself, or the front app changed (so a different per-app
    /// remapper is consulted) — otherwise the substituted key gets stuck down
    /// (the app saw "to"-down but would receive "from"-up).
    private var activeDownRemaps: [CGKeyCode: Compiled] = [:]

    func update(remaps: [SimpleRemap]) {
        let held = lock.withLock { () -> [Compiled] in
            self.remaps = remaps.filter { $0.enabled }.map {
                Compiled(fromCode: $0.from.keyCode,
                         fromFlags: $0.from.cgFlags.intersection(.standardModifiers),
                         toCode: $0.to.keyCode,
                         toFlags: $0.to.cgFlags.intersection(.standardModifiers))
            }
            return takeActive()
        }
        // Keys still down in remapped form are let go, not forgotten.
        release(held)
    }

    /// Posts the key-up of every remapped key that is still down and forgets them. For when input
    /// is suspended or the settings are replaced. Thread-safe.
    func releaseHeldKeys() {
        release(lock.withLock { takeActive() })
    }

    /// Caller holds `lock`.
    private func takeActive() -> [Compiled] {
        let held = Array(activeDownRemaps.values)
        activeDownRemaps = [:]
        return held
    }

    private func release(_ held: [Compiled]) {
        for remap in held { post(remap.toCode, remap.toFlags, false) }
    }

    /// Only the "follow the key-down" part of `apply`: a key-up, or an autorepeat, of a key this
    /// remapper turned into another key. nil if this remapper is not holding that key. Called for
    /// every remapper before any matching, so the front app does not matter.
    func applyHeld(event: CGEvent) -> CGEvent? {
        let keyCode = event.keyCode
        switch event.type {
        case .keyUp:
            guard let remap = lock.withLock({ activeDownRemaps.removeValue(forKey: keyCode) }) else { return nil }
            return substitute(remap, into: event, flags: event.flags)
        case .keyDown where event.isAutorepeat:
            guard let remap = lock.withLock({ activeDownRemaps[keyCode] }) else { return nil }
            return substitute(remap, into: event, flags: event.flags)
        default:
            return nil
        }
    }

    /// Try to apply a remap. Returns the (modified) event, or nil if the event was not matched.
    func apply(event: CGEvent) -> CGEvent? {
        let keyCode = event.keyCode
        let flags = event.flags
        let type = event.type

        // Key-up (or repeat) of a key whose key-down we remapped: the SAME substitution,
        // ignoring current modifier state.
        if let followed = applyHeld(event: event) { return followed }
        // A key-up, or an autorepeat, of a key whose down was NOT remapped is never remapped now
        // (the down may have happened in another app, or before the rule existed).
        if type == .keyUp || (type == .keyDown && event.isAutorepeat) { return nil }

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
/// remap or tap-hold rule on it does nothing. Direttur therefore maps Caps Lock to F18 at the HID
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

    private static let queue = DispatchQueue(label: "com.jacquesx.direttur.caps-lock-mapping")
    private static let mappingJSON =
        "{\"UserKeyMapping\":[{\"HIDKeyboardModifierMappingSrc\":\(capsLockUsage),\"HIDKeyboardModifierMappingDst\":\(proxyUsage)}]}"
    private static let clearJSON = "{\"UserKeyMapping\":[]}"

    /// Switches the mapping on or off to match what the rules need. Safe to call often; it only
    /// runs `hidutil` when something has to change, and never touches a mapping set by something else.
    static func setActive(_ active: Bool) {
        queue.async { update(active) }
    }

    /// Removes the mapping if Direttur set it, and waits. For quitting.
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

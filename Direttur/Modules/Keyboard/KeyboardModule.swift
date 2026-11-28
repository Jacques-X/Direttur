import CoreGraphics
import AppKit

/// Keyboard remapping module. Registered with EventBus as an EventConsumer.
/// Processes events in this priority order:
///   1. App-specific simple remaps (for the currently focused app)
///   2. Complex modifications (stateful tap-vs-hold)
///   3. Global simple remaps
final class KeyboardModule: EventConsumer {

    // `config` and `appSpecificRemappers` are written on the main thread (update) and
    // read on the input thread (handle). Guarded by `lock`; handle() snapshots both.
    private let lock = NSLock()
    private var config: KeyboardConfig
    private let remapper = KeyRemapper()
    private let complexEngine = ComplexModificationEngine()
    private var appSpecificRemappers: [String: KeyRemapper] = [:]

    init(config: KeyboardConfig) {
        self.config = config
        applyConfig()
    }

    func update(config: KeyboardConfig) {
        lock.withLock { self.config = config }
        applyConfig()
    }

    // MARK: - EventConsumer

    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Only keyboard events matter here; everything else leaves before any lock is taken.
        guard type == .keyDown || type == .keyUp || type == .flagsChanged else {
            return Unmanaged.passUnretained(event)
        }
        let (config, appSpecificRemappers) = lock.withLock { (self.config, self.appSpecificRemappers) }
        guard config.enabled else { return Unmanaged.passUnretained(event) }
        guard let profile = config.currentProfile else { return Unmanaged.passUnretained(event) }

        // 0. A key-up or repeat follows what its key-down did, whichever app is in front now:
        //    ask every per-app remapper first (the front app may have changed since the down).
        if type == .keyUp || (type == .keyDown && event.isAutorepeat) {
            for remapper in appSpecificRemappers.values {
                if let followed = remapper.applyHeld(event: event) {
                    return Unmanaged.passUnretained(followed)
                }
            }
        }

        // 1. App-specific remaps
        if let bundleId = AppFilter.frontmostBundleID() {
            for rules in profile.appSpecific where AppFilter.matches(bundleId: bundleId, pattern: rules.appBundleId) {
                if let remapper = appSpecificRemappers[rules.id],
                   let modified = remapper.apply(event: event) {
                    return Unmanaged.passUnretained(modified)
                }
            }
        }

        // 2. Complex modifications
        let complexResult = complexEngine.handle(proxy: proxy, type: type, event: event)
        if complexResult == nil {
            return nil  // suppressed by complex modification
        }

        // 3. Global simple remaps
        if let remapped = remapper.apply(event: event) {
            return Unmanaged.passUnretained(remapped)
        }

        return Unmanaged.passUnretained(event)
    }

    func inputSuspended() {
        complexEngine.releaseActiveHolds()
        // Remapped keys still down get their key-up now, rather than staying stuck down.
        remapper.releaseHeldKeys()
        let remappers = lock.withLock { Array(appSpecificRemappers.values) }
        for remapper in remappers { remapper.releaseHeldKeys() }
    }

    // MARK: - Private

    private func applyConfig() {
        guard let (profile, enabled) = lock.withLock({ config.currentProfile.map { ($0, config.enabled) } }) else {
            CapsLockMapping.setActive(false)
            return
        }

        // Rules on Caps Lock work through the F18 key it is mapped to (see `CapsLockMapping`).
        let capsLock = enabled && CapsLockMapping.needed(in: profile)
        CapsLockMapping.setActive(capsLock)
        func prepared(_ remaps: [SimpleRemap]) -> [SimpleRemap] { capsLock ? CapsLockMapping.proxied(remaps) : remaps }

        remapper.update(remaps: prepared(profile.simpleRemaps))
        complexEngine.update(rules: capsLock ? CapsLockMapping.proxied(profile.complexModifications) : profile.complexModifications)

        var newRemappers: [String: KeyRemapper] = [:]
        for rules in profile.appSpecific {
            let r = KeyRemapper()
            r.update(remaps: prepared(rules.simpleRemaps))
            newRemappers[rules.id] = r
        }
        // The replaced remappers may still hold keys down: release them, don't forget them.
        let replaced = lock.withLock { () -> [KeyRemapper] in
            let old = Array(appSpecificRemappers.values)
            appSpecificRemappers = newRemappers
            return old
        }
        for old in replaced { old.releaseHeldKeys() }
    }
}

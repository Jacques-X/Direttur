import CoreGraphics
import Foundation

/// Handles stateful complex modifications: tap-vs-hold and key sequences.
///
/// Threading: `handle` runs on the input thread, and so do the hold timers and state resets
/// (they go through `scheduler`), so the tap-hold state machine is only ever touched from one
/// thread. Only `update(rules:)` is called from the main thread.
final class ComplexModificationEngine {

    /// Sends a synthetic key event. With a proxy (inside the tap callback) it is delivered right
    /// after the current event; without one it is posted to the HID tap.
    typealias KeyInjector = (_ keyCode: CGKeyCode, _ flags: CGEventFlags, _ isDown: Bool, _ proxy: CGEventTapProxy?) -> Void

    static let defaultInjector: KeyInjector = { keyCode, flags, isDown, proxy in
        if let proxy {
            EventBus.inject(keyCode: keyCode, flags: flags, isDown: isDown, proxy: proxy)
        } else {
            EventBus.inject(keyCode: keyCode, flags: flags, isDown: isDown)
        }
    }

    // `rules` is written from the main thread (update(rules:)) and read from the
    // input thread (handle(...)). Guarded by `rulesLock`; handle() takes a snapshot.
    private let rulesLock = NSLock()
    private var _rules: [ComplexModification] = []

    private let stateStore = ModificationStateStore()
    // Input-thread only.
    /// Key-downs held back because they could be the start of a configured sequence.
    private struct HeldKey {
        let keyCode: CGKeyCode
        let flags: CGEventFlags
        let combo: HotkeyParser.Combo
        let at: TimeInterval
        /// The physical key-up has already arrived (and was swallowed with the key-down).
        var released: Bool
    }
    private var heldKeys: [HeldKey] = []
    /// Keys whose key-down was swallowed for good (a completed sequence): their key-up and
    /// autorepeats are swallowed too, so the app never sees an unmatched key-up.
    private var suppressedKeys: Set<CGKeyCode> = []
    /// Changes whenever `heldKeys` changes, so a sequence timeout left over from an earlier state does nothing.
    private var sequenceGeneration: UInt64 = 0
    /// Hands out a new number for every tap-hold press (see `TapHoldState.generation`).
    private var holdGeneration: UInt64 = 0

    private let scheduler: InputScheduling
    private let inject: KeyInjector
    /// Monotonic seconds (not wall-clock: unaffected by clock changes). Replaced in tests.
    private let now: () -> TimeInterval

    init(scheduler: InputScheduling = InputThread.shared,
         inject: @escaping KeyInjector = ComplexModificationEngine.defaultInjector,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.scheduler = scheduler
        self.inject = inject
        self.now = now
    }

    func update(rules: [ComplexModification]) {
        let previous = rulesLock.withLock { () -> [ComplexModification] in
            let old = _rules
            _rules = rules.filter { $0.enabled }
            return old
        }
        // A rule that was removed or changed must not leave its hold modifier stuck down.
        scheduler.perform { [weak self] in
            self?.releaseActiveHolds(rules: previous)
        }
    }

    /// Releases every hold modifier that is currently down and forgets pending decisions.
    /// Input thread. Used when rules change and when input processing is paused or stopped.
    func releaseActiveHolds() {
        releaseActiveHolds(rules: rulesLock.withLock { _rules })
    }

    private func releaseActiveHolds(rules: [ComplexModification]) {
        // Typed keys held back for a sequence are not lost: send them on.
        flushHeldKeys(proxy: nil)
        suppressedKeys.removeAll()
        for rule in rules where rule.type == .tapHold {
            if case .holdActive = stateStore.state(for: rule.id).phase, let hold = rule.hold {
                inject(hold.keyCode, [], false, nil)
            }
        }
        stateStore.resetAll()
    }

    // MARK: - Main entry point

    /// Returns nil to suppress the event, or a (possibly modified) event to pass on.
    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> CGEvent? {
        let rules = rulesLock.withLock { _rules }
        switch type {
        case .keyDown:
            return handleKeyDown(proxy: proxy, event: event, rules: rules)
        case .keyUp:
            return handleKeyUp(proxy: proxy, event: event, rules: rules)
        case .flagsChanged:
            return handleFlagsChanged(proxy: proxy, event: event, rules: rules)
        default:
            return event
        }
    }

    // MARK: - Key Down

    private func handleKeyDown(proxy: CGEventTapProxy, event: CGEvent, rules: [ComplexModification]) -> CGEvent? {
        let keyCode = event.keyCode

        // Autorepeat: must not re-enter the tap-hold state machine (it would keep
        // resetting pendingDecision so a hold never commits, and pile up timers),
        // and must not pollute sequence detection. Suppress repeats of a key whose
        // original down we swallowed; pass everything else through (with hold flags).
        if event.isAutorepeat {
            // Repeat of a key held back for a sequence: the key is being held down, so it is not
            // a sequence. Send the held keys on (the key's own down is among them) and drop this
            // repeat; later repeats find no held key and pass through.
            if heldKeys.contains(where: { $0.keyCode == keyCode && !$0.released }) {
                flushHeldKeys(proxy: proxy)
                return nil
            }
            // Repeat of a key whose down was swallowed by a completed sequence.
            if suppressedKeys.contains(keyCode) { return nil }
            for rule in rules where rule.type == .tapHold && rule.from.keyCode == keyCode {
                switch stateStore.state(for: rule.id).phase {
                case .pendingDecision, .holdActive:
                    return nil
                case .idle:
                    break
                }
            }
            return applyingActiveHoldFlags(to: event, rules: rules)
        }

        switch handleSequence(proxy: proxy, event: event, rules: rules) {
        case .swallowed:
            return nil
        case .passThrough:
            break
        case .passThroughAfterReplay:
            // Held keys were just sent on, but injected events are delivered AFTER the event being
            // handled, so passing this key through would type it before them. A plain typing key
            // is sent again behind them instead. Shortcuts and tap-hold keys pass through as they
            // are (they would break if re-sent); there the order can invert, which only matters
            // for the sequence key typed a moment earlier.
            let typing = !event.flags.contains(.maskCommand) && !event.flags.contains(.maskControl)
                && !event.flags.contains(.maskAlternate)
            if typing && !involvesTapHold(keyCode: keyCode, rules: rules) {
                let flags = applyingActiveHoldFlags(to: event, rules: rules).flags
                inject(keyCode, flags, true, proxy)
                return nil
            }
        }

        // Check if any pending tap-hold is in progress; if so, a second key means "hold".
        for rule in rules where rule.type == .tapHold {
            var state = stateStore.state(for: rule.id)
            if case .pendingDecision = state.phase, rule.from.keyCode != keyCode {
                // Another key pressed while we're deciding → commit to hold
                state.otherKeyPressedWhilePending = true
                state.phase = .holdActive
                stateStore.setState(state, for: rule.id)
                // Inject the hold key's down so system-level modifier state (menus,
                // mouse clicks) follows along. The flags of THIS key event are fixed
                // up below — injected events are delivered AFTER the current one, so
                // injection alone would leave the deciding keystroke unmodified.
                if let hold = rule.hold {
                    inject(hold.keyCode, hold.cgFlags, true, proxy)
                }
            }
        }

        // Now check if THIS key starts a new tap-hold rule
        for rule in rules where rule.type == .tapHold {
            let combo = HotkeyParser.Combo(keySpec: rule.from)
            guard combo.matches(event: event) else { continue }

            var state = stateStore.state(for: rule.id)
            holdGeneration &+= 1
            state.phase = .pendingDecision(downAt: now())
            state.otherKeyPressedWhilePending = false
            state.generation = holdGeneration
            stateStore.setState(state, for: rule.id)

            // Suppress the original key-down; we'll decide what to emit on key-up or timeout
            scheduleHoldTimer(for: rule, generation: holdGeneration)
            return nil
        }

        // Apply the flags of any active holds directly to the event. Synthetic modifier
        // presses do not reliably alter the flags macOS stamps on later PHYSICAL events
        // (those come from HID state), so we rewrite them ourselves at the tap. This also
        // fixes the deciding keystroke above, which commits the hold and must itself
        // carry the hold modifier.
        return applyingActiveHoldFlags(to: event, rules: rules)
    }

    // MARK: - Key Up

    private func handleKeyUp(proxy: CGEventTapProxy, event: CGEvent, rules: [ComplexModification]) -> CGEvent? {
        let keyCode = event.keyCode

        // A key held back for a sequence: remember that it was released (it is sent as down + up
        // if the sequence fails). A key dropped by a completed sequence: its up goes with it.
        if let index = heldKeys.lastIndex(where: { $0.keyCode == keyCode && !$0.released }) {
            heldKeys[index].released = true
            return nil
        }
        if suppressedKeys.remove(keyCode) != nil { return nil }

        for rule in rules where rule.type == .tapHold {
            guard rule.from.keyCode == keyCode else { continue }
            var state = stateStore.state(for: rule.id)

            switch state.phase {
            case .pendingDecision(let downAt):
                // Key released before timer fired and no other key was pressed → TAP
                let elapsed = (now() - downAt) * 1000
                let threshold = Double(rule.tapThresholdMs)

                if elapsed < threshold && !state.otherKeyPressedWhilePending {
                    // Emit tap action (proxy still valid — we're inside the callback)
                    if let tap = rule.tap {
                        inject(tap.keyCode, tap.cgFlags, true, proxy)
                        inject(tap.keyCode, tap.cgFlags, false, proxy)
                    }
                } else {
                    // Tap threshold exceeded — emit hold key-up
                    if let hold = rule.hold {
                        inject(hold.keyCode, [], false, proxy)
                    }
                }
                state.phase = .idle
                stateStore.setState(state, for: rule.id)
                return nil  // suppress original key-up

            case .holdActive:
                // Was acting as a hold modifier — emit key-up for hold key
                if let hold = rule.hold {
                    inject(hold.keyCode, [], false, proxy)
                }
                state.phase = .idle
                stateStore.setState(state, for: rule.id)
                return nil

            case .idle:
                break
            }
        }

        return applyingActiveHoldFlags(to: event, rules: rules)
    }

    // MARK: - Flags Changed (for modifier-key remaps like Caps Lock)

    private func handleFlagsChanged(proxy: CGEventTapProxy, event: CGEvent, rules: [ComplexModification]) -> CGEvent? {
        let keyCode = event.keyCode
        for rule in rules where rule.type == .tapHold && rule.from.keyCode == keyCode {
            guard let flag = Self.modifierFlag(for: keyCode) else { continue }
            let isDown = event.flags.contains(flag)
            var state = stateStore.state(for: rule.id)
            if isDown, case .idle = state.phase {
                holdGeneration &+= 1
                state.phase = .pendingDecision(downAt: now())
                state.otherKeyPressedWhilePending = false
                state.generation = holdGeneration
                stateStore.setState(state, for: rule.id)
                scheduleHoldTimer(for: rule, generation: holdGeneration)
                return nil
            }
            if !isDown {
                return finishTapHold(rule: rule, state: state, proxy: proxy)
            }
        }
        return event
    }

    private func finishTapHold(rule: ComplexModification, state initialState: TapHoldState, proxy: CGEventTapProxy) -> CGEvent? {
        var state = initialState
        switch state.phase {
        case .pendingDecision(let downAt):
            let elapsed = (now() - downAt) * 1000
            if elapsed < Double(rule.tapThresholdMs), !state.otherKeyPressedWhilePending, let tap = rule.tap {
                // Still inside the callback — proxy is valid
                inject(tap.keyCode, tap.cgFlags, true, proxy)
                inject(tap.keyCode, tap.cgFlags, false, proxy)
            } else if let hold = rule.hold {
                inject(hold.keyCode, [], false, proxy)
            }
        case .holdActive:
            if let hold = rule.hold {
                inject(hold.keyCode, [], false, proxy)
            }
        case .idle:
            return nil
        }
        state.phase = .idle
        stateStore.setState(state, for: rule.id)
        return nil
    }

    // MARK: - Key sequences

    private enum SequenceOutcome {
        /// Not part of any sequence, nothing was held back.
        case passThrough
        /// Held back (could still start a sequence) or completed a sequence: do not deliver it.
        case swallowed
        /// Not part of a sequence, and keys held back earlier were just sent on.
        case passThroughAfterReplay
    }

    private enum SequenceMatch {
        case complete(ComplexModification)
        /// Could still become a sequence; the longest time left for any rule that could.
        case prefix(remaining: TimeInterval)
        case none
    }

    /// Sequences hold keys back instead of erasing them afterwards (Backspace does other things
    /// outside a text field, or with modifiers). A key that could start or continue a sequence is
    /// swallowed and remembered. When the sequence completes, its output runs and the held keys
    /// are dropped. When the next key cannot continue any sequence, or the window runs out, the
    /// held keys are sent on in order (down, plus up if the key was already released).
    /// Input thread.
    private func handleSequence(proxy: CGEventTapProxy, event: CGEvent, rules: [ComplexModification]) -> SequenceOutcome {
        let sequenceRules = rules.filter { $0.type == .sequence && !($0.sequence ?? []).isEmpty }
        if sequenceRules.isEmpty {
            // Rules were removed while keys were held: update(rules:) flushes, this is only a guard.
            if !heldKeys.isEmpty { flushHeldKeys(proxy: proxy) }
            return .passThrough
        }

        let keyCode = event.keyCode
        let flags = event.flags
        let combo = HotkeyParser.Combo(event: event)
        let time = now()
        suppressedKeys.remove(keyCode)   // a fresh press: any older suppression is stale
        var replayed = false

        while true {
            switch matchSequence(adding: combo, at: time, rules: sequenceRules) {
            case .complete(let rule):
                // Keys of the sequence that are still physically down must have their key-ups
                // swallowed too: the app never saw their key-downs.
                for held in heldKeys where !held.released { suppressedKeys.insert(held.keyCode) }
                suppressedKeys.insert(keyCode)
                heldKeys.removeAll()
                sequenceGeneration &+= 1
                if let action = rule.action {
                    // Any action: a window move, the strip overview, Grab Text…
                    ActionRunner.run(action)
                } else if let output = rule.tap {
                    inject(output.keyCode, output.cgFlags, true, proxy)
                    inject(output.keyCode, output.cgFlags, false, proxy)
                }
                return .swallowed
            case .prefix(let remaining):
                heldKeys.append(HeldKey(keyCode: keyCode, flags: flags, combo: combo, at: time, released: false))
                scheduleSequenceTimeout(after: remaining)
                return .swallowed
            case .none:
                if heldKeys.isEmpty {
                    return replayed ? .passThroughAfterReplay : .passThrough
                }
                // This key breaks every sequence in progress. Send the held keys on, then look at
                // this key again on its own: it may start a new sequence.
                flushHeldKeys(proxy: proxy)
                replayed = true
            }
        }
    }

    /// Checks the held keys plus `combo` against every sequence rule. A rule only counts while the
    /// time since the first held key is within its own window. If a shorter sequence is complete,
    /// it wins over a longer one that it is the start of.
    private func matchSequence(adding combo: HotkeyParser.Combo, at time: TimeInterval,
                               rules: [ComplexModification]) -> SequenceMatch {
        let candidate = heldKeys.map(\.combo) + [combo]
        let first = heldKeys.first?.at ?? time
        let elapsed = time - first
        var remaining: TimeInterval?
        for rule in rules {
            guard let sequence = rule.sequence, sequence.count >= candidate.count else { continue }
            let window = Double(rule.sequenceWindowMs ?? 750) / 1000
            guard elapsed <= window else { continue }
            guard zip(candidate, sequence).allSatisfy({ $0 == HotkeyParser.Combo(keySpec: $1) }) else { continue }
            if sequence.count == candidate.count { return .complete(rule) }
            remaining = max(remaining ?? 0, window - elapsed)
        }
        if let remaining { return .prefix(remaining: remaining) }
        return .none
    }

    /// Sends the held keys on, in order, as synthetic events carrying their original flags (the
    /// injectors mark them with `EventBus.syntheticMarkerField`). A key still physically down is
    /// sent as a down only; its real key-up passes through later.
    private func flushHeldKeys(proxy: CGEventTapProxy?) {
        guard !heldKeys.isEmpty else { return }
        let keys = heldKeys
        heldKeys.removeAll()
        sequenceGeneration &+= 1
        for key in keys {
            inject(key.keyCode, key.flags, true, proxy)
            if key.released { inject(key.keyCode, key.flags, false, proxy) }
        }
    }

    /// Runs on the input thread (through `scheduler`), like `handle`.
    private func scheduleSequenceTimeout(after delay: TimeInterval) {
        sequenceGeneration &+= 1
        let generation = sequenceGeneration
        scheduler.schedule(after: delay) { [weak self] in
            guard let self, self.sequenceGeneration == generation, !self.heldKeys.isEmpty else { return }
            self.flushHeldKeys(proxy: nil)
        }
    }

    /// True if this key starts a tap-hold rule, or a tap-hold decision is in progress.
    private func involvesTapHold(keyCode: CGKeyCode, rules: [ComplexModification]) -> Bool {
        for rule in rules where rule.type == .tapHold {
            if rule.from.keyCode == keyCode { return true }
            if case .pendingDecision = stateStore.state(for: rule.id).phase { return true }
        }
        return false
    }

    // MARK: - Hold flag application

    /// Union of the modifier flags contributed by all currently hold-active rules.
    private func activeHoldFlags(rules: [ComplexModification]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for rule in rules where rule.type == .tapHold {
            guard let hold = rule.hold else { continue }
            if case .holdActive = stateStore.state(for: rule.id).phase {
                if let f = Self.modifierFlag(for: hold.keyCode) {
                    flags.insert(f)
                }
                flags.formUnion(hold.cgFlags)
            }
        }
        return flags
    }

    /// Rewrites the event's flags to include active hold modifiers, if any.
    private func applyingActiveHoldFlags(to event: CGEvent, rules: [ComplexModification]) -> CGEvent {
        let extra = activeHoldFlags(rules: rules)
        if !extra.isEmpty {
            event.flags = event.flags.union(extra)
        }
        return event
    }

    static func modifierFlag(for keyCode: CGKeyCode) -> CGEventFlags? {
        switch keyCode {
        case 55, 54: return .maskCommand
        case 56, 60: return .maskShift
        case 58, 61: return .maskAlternate
        case 59, 62: return .maskControl
        case 63: return .maskSecondaryFn
        default: return nil
        }
    }

    // MARK: - Hold Timer

    private func scheduleHoldTimer(for rule: ComplexModification, generation: UInt64) {
        let threshold = Double(rule.tapThresholdMs) / 1000.0
        let ruleId = rule.id
        let holdKey = rule.hold

        // NOTE: We must NOT capture `proxy` here — it is only valid for the duration of the
        // tap callback that is currently executing. After this function returns the proxy is
        // invalid, so the timer injects without one (posted to .cghidEventTap).
        // The timer runs on the input thread, like handle(), so the two never race.
        scheduler.schedule(after: threshold) { [weak self] in
            guard let self else { return }
            var state = self.stateStore.state(for: ruleId)
            // `generation` identifies the press this timer belongs to. A timer left over from an
            // earlier press (the key was released and pressed again) sees a different number and
            // does nothing, however much time has passed.
            if case .pendingDecision = state.phase,
               state.generation == generation,
               !state.otherKeyPressedWhilePending {
                // Timer fired before key-up and no other key pressed → transition to hold.
                state.phase = .holdActive
                self.stateStore.setState(state, for: ruleId)
                // Emit hold key-down via the proxy-free path.
                if let hold = holdKey {
                    self.inject(hold.keyCode, hold.cgFlags, true, nil)
                }
            }
        }
    }
}

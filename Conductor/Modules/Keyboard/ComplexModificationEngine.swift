import CoreGraphics
import Foundation

/// Handles stateful complex modifications: tap-vs-hold and key sequences.
final class ComplexModificationEngine {

    // `rules` is written from the main thread (update(rules:)) and read from the
    // event-tap thread (handle(...)). Guarded by `rulesLock`; handle() takes a snapshot.
    private let rulesLock = NSLock()
    private var _rules: [ComplexModification] = []

    private var stateStore = ModificationStateStore()
    // Tap-thread only.
    private var recentKeys: [(combo: HotkeyParser.Combo, at: Date)] = []

    func update(rules: [ComplexModification]) {
        rulesLock.withLock {
            _rules = rules.filter { $0.enabled }
        }
        // Reset state for rules that were removed
        stateStore = ModificationStateStore()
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
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))

        // Autorepeat: must not re-enter the tap-hold state machine (it would keep
        // resetting pendingDecision so a hold never commits, and pile up timers),
        // and must not pollute sequence detection. Suppress repeats of a key whose
        // original down we swallowed; pass everything else through (with hold flags).
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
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

        if handleSequence(proxy: proxy, event: event, rules: rules) {
            return nil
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
                    EventBus.inject(keyCode: hold.keyCode, flags: hold.cgFlags, isDown: true, proxy: proxy)
                }
            }
        }

        // Now check if THIS key starts a new tap-hold rule
        for rule in rules where rule.type == .tapHold {
            let combo = HotkeyParser.Combo(keySpec: rule.from)
            guard combo.matches(event: event) else { continue }

            var state = stateStore.state(for: rule.id)
            state.phase = .pendingDecision(downAt: Date())
            state.otherKeyPressedWhilePending = false
            stateStore.setState(state, for: rule.id)

            // Suppress the original key-down; we'll decide what to emit on key-up or timeout
            scheduleHoldTimer(for: rule)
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
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))

        for rule in rules where rule.type == .tapHold {
            guard rule.from.keyCode == keyCode else { continue }
            var state = stateStore.state(for: rule.id)

            switch state.phase {
            case .pendingDecision(let downAt):
                // Key released before timer fired and no other key was pressed → TAP
                let elapsed = Date().timeIntervalSince(downAt) * 1000
                let threshold = Double(rule.tapThresholdMs)

                if elapsed < threshold && !state.otherKeyPressedWhilePending {
                    // Emit tap action (proxy still valid — we're inside the callback)
                    if let tap = rule.tap {
                        EventBus.inject(keyCode: tap.keyCode, flags: tap.cgFlags, isDown: true, proxy: proxy)
                        EventBus.inject(keyCode: tap.keyCode, flags: tap.cgFlags, isDown: false, proxy: proxy)
                    }
                } else {
                    // Tap threshold exceeded — emit hold key-up
                    if let hold = rule.hold {
                        EventBus.inject(keyCode: hold.keyCode, flags: [], isDown: false, proxy: proxy)
                    }
                }
                state.phase = .idle
                stateStore.setState(state, for: rule.id)
                return nil  // suppress original key-up

            case .holdActive:
                // Was acting as a hold modifier — emit key-up for hold key
                if let hold = rule.hold {
                    EventBus.inject(keyCode: hold.keyCode, flags: [], isDown: false, proxy: proxy)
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
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        for rule in rules where rule.type == .tapHold && rule.from.keyCode == keyCode {
            guard let flag = Self.modifierFlag(for: keyCode) else { continue }
            let isDown = event.flags.contains(flag)
            var state = stateStore.state(for: rule.id)
            if isDown, case .idle = state.phase {
                state.phase = .pendingDecision(downAt: Date())
                state.otherKeyPressedWhilePending = false
                stateStore.setState(state, for: rule.id)
                scheduleHoldTimer(for: rule)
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
            let elapsed = Date().timeIntervalSince(downAt) * 1000
            if elapsed < Double(rule.tapThresholdMs), !state.otherKeyPressedWhilePending, let tap = rule.tap {
                // Still inside the callback — proxy is valid
                EventBus.inject(keyCode: tap.keyCode, flags: tap.cgFlags, isDown: true, proxy: proxy)
                EventBus.inject(keyCode: tap.keyCode, flags: tap.cgFlags, isDown: false, proxy: proxy)
            } else if let hold = rule.hold {
                EventBus.inject(keyCode: hold.keyCode, flags: [], isDown: false, proxy: proxy)
            }
        case .holdActive:
            if let hold = rule.hold {
                EventBus.inject(keyCode: hold.keyCode, flags: [], isDown: false, proxy: proxy)
            }
        case .idle:
            return nil
        }
        state.phase = .idle
        stateStore.setState(state, for: rule.id)
        return nil
    }

    private func handleSequence(proxy: CGEventTapProxy, event: CGEvent, rules: [ComplexModification]) -> Bool {
        let now = Date()
        let longestWindow = Double(rules.compactMap(\.sequenceWindowMs).max() ?? 750) / 1000
        recentKeys = recentKeys.filter { now.timeIntervalSince($0.at) <= longestWindow }
        recentKeys.append((HotkeyParser.Combo(event: event), now))

        for rule in rules where rule.type == .sequence {
            guard let sequence = rule.sequence, !sequence.isEmpty else { continue }
            let window = Double(rule.sequenceWindowMs ?? 750) / 1000
            let candidate = recentKeys.suffix(sequence.count)
            guard candidate.count == sequence.count,
                  now.timeIntervalSince(candidate.first!.at) <= window,
                  zip(candidate, sequence).allSatisfy({ item, spec in item.combo == HotkeyParser.Combo(keySpec: spec) })
            else { continue }
            // The prefix keys of the sequence already reached the app (we don't hold
            // events back with a delay queue), so erase them with backspaces before
            // emitting the output. E.g. "j,k → esc": the "j" was typed; remove it.
            let backspace = KeyCodes.code(for: "delete_or_backspace") ?? 51
            for _ in 0..<(sequence.count - 1) {
                EventBus.inject(keyCode: backspace, flags: [], isDown: true, proxy: proxy)
                EventBus.inject(keyCode: backspace, flags: [], isDown: false, proxy: proxy)
            }
            if let output = rule.tap {
                EventBus.inject(keyCode: output.keyCode, flags: output.cgFlags, isDown: true, proxy: proxy)
                EventBus.inject(keyCode: output.keyCode, flags: output.cgFlags, isDown: false, proxy: proxy)
            }
            recentKeys.removeAll()
            return true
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

    private func scheduleHoldTimer(for rule: ComplexModification) {
        let threshold = Double(rule.tapThresholdMs) / 1000.0
        let ruleId = rule.id
        let holdKey = rule.hold

        // NOTE: We must NOT capture `proxy` here — it is only valid for the duration of the
        // tap callback that is currently executing. After this function returns the proxy is
        // invalid. Use the proxy-free EventBus.inject overload (posts to .cghidEventTap) instead.
        DispatchQueue.main.asyncAfter(deadline: .now() + threshold) { [weak self] in
            guard let self else { return }
            var state = self.stateStore.state(for: ruleId)
            if case .pendingDecision(let downAt) = state.phase,
               !state.otherKeyPressedWhilePending,
               Date().timeIntervalSince(downAt) >= threshold {
                // Timer fired before key-up and no other key pressed → transition to hold.
                // The downAt re-check guards against this being a stale timer from an
                // earlier press of the same key (state was reset to idle and re-entered).
                state.phase = .holdActive
                self.stateStore.setState(state, for: ruleId)
                // Emit hold key-down via the proxy-free path (safe from main queue)
                if let hold = holdKey {
                    EventBus.inject(keyCode: hold.keyCode, flags: hold.cgFlags, isDown: true)
                }
            }
        }
    }
}

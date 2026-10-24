import AppKit
import CoreGraphics

/// Maps extra mouse buttons (button 3+) to system actions.
final class ButtonMapper {

    // `mappings`/`keyboardMappings` are replaced wholesale on the main thread (update)
    // and read on the tap thread; guarded by `lock`. The remaining state is tap-thread only.
    private let lock = NSLock()
    private var mappings: [Int: MouseGestureMapping] = [:]
    private var keyboardMappings: [HotkeyParser.Combo: MouseGestureMapping] = [:]
    // Keyed by keycode only: modifiers are frequently released before the key itself,
    // so a combo-keyed set would fail to match the corresponding key-up.
    private var suppressedKeyUps: Set<CGKeyCode> = []
    private var activeGesture: ActiveGesture?

    private struct ActiveGesture {
        let mapping: MouseGestureMapping
        let start: CGPoint
        let downAt: Date
        var claimedDirection = false
        var directionAction: MouseButtonAction?
    }

    func update(mappings: [MouseGestureMapping], legacyMappings: [ButtonMapping] = []) {
        let effective = mappings.isEmpty
            ? legacyMappings.map { MouseGestureMapping(button: $0.button, clickAction: $0.action) }
            : mappings
        let newMappings = Dictionary(
            effective
                .filter { !$0.isKeyboardTrigger }
                .map { ($0.button, $0) },
            uniquingKeysWith: { _, newer in newer }
        )
        let newKeyboardMappings = Dictionary(
            effective.compactMap { mapping -> (HotkeyParser.Combo, MouseGestureMapping)? in
                guard let combo = mapping.triggerCombo else { return nil }
                return (combo, mapping)
            },
            uniquingKeysWith: { _, newer in newer }
        )
        lock.withLock {
            self.mappings = newMappings
            self.keyboardMappings = newKeyboardMappings
        }
    }

    /// Returns nil to suppress the original button event when an action was fired,
    /// otherwise returns the event unchanged.
    func handle(event: CGEvent) -> CGEvent? {
        switch event.type {
        case .keyDown:
            return handleKeyboardTrigger(event: event, isDown: true)

        case .keyUp:
            return handleKeyboardTrigger(event: event, isDown: false)

        case .otherMouseDown:
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            guard let mapping = lock.withLock({ mappings[button] }) else { return event }
            activeGesture = ActiveGesture(mapping: mapping, start: event.location, downAt: Date())
            return nil

        case .otherMouseDragged:
            guard var activeGesture else { return event }
            if let action = activeGesture.directionAction {
                if action.isContinuousScroll { executeAction(action) }
                return nil
            }
            let dx = event.location.x - activeGesture.start.x
            let dy = event.location.y - activeGesture.start.y
            guard hypot(dx, dy) >= activeGesture.mapping.dragThresholdPx else { return nil }
            let action: MouseButtonAction
            if abs(dx) >= abs(dy) {
                action = dx < 0 ? activeGesture.mapping.leftAction : activeGesture.mapping.rightAction
            } else {
                action = dy < 0 ? activeGesture.mapping.downAction : activeGesture.mapping.upAction
            }
            executeAction(action)
            activeGesture.claimedDirection = true
            activeGesture.directionAction = action
            self.activeGesture = activeGesture
            return nil

        case .otherMouseUp:
            guard let activeGesture else { return event }
            self.activeGesture = nil
            guard !activeGesture.claimedDirection else { return nil }
            let held = Date().timeIntervalSince(activeGesture.downAt) >= 0.35
            let action = held && activeGesture.mapping.holdAction != .none
                ? activeGesture.mapping.holdAction
                : activeGesture.mapping.clickAction
            executeAction(action)
            return nil

        default:
            return event
        }
    }

    // MARK: - Actions

    private func handleKeyboardTrigger(event: CGEvent, isDown: Bool) -> CGEvent? {
        let keyboardMappings = lock.withLock { self.keyboardMappings }
        guard !keyboardMappings.isEmpty || !suppressedKeyUps.isEmpty else { return event }

        // Combo(event:) normalizes flags, so the dictionary lookup works even though
        // live events carry device-dependent flag bits.
        let combo = HotkeyParser.Combo(event: event)

        if isDown, let mapping = keyboardMappings[combo] {
            // Ignore autorepeat so a held trigger doesn't re-fire the action.
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                executeAction(mapping.clickAction)
            }
            suppressedKeyUps.insert(combo.keyCode)
            return nil
        }

        if !isDown, suppressedKeyUps.remove(combo.keyCode) != nil {
            return nil
        }

        return event
    }

    private func executeAction(_ action: MouseButtonAction) {
        switch action {
        case .none:
            break
        case .back:
            injectKeyCombo(keyCode: 33, flags: .maskCommand)   // Cmd + [
        case .forward:
            injectKeyCombo(keyCode: 30, flags: .maskCommand)   // Cmd + ]
        case .missionControl:
            injectKeyCombo(keyCode: 160, flags: [])             // F3 / Mission Control key
        case .appExpose:
            injectKeyCombo(keyCode: 160, flags: .maskAlternate) // Option+F3
        case .launchpad:
            injectKeyCombo(keyCode: 131, flags: [])             // Launchpad key
        case .showDesktop:
            injectKeyCombo(keyCode: 103, flags: .maskCommand)   // Cmd+F3
        case .nextTab:
            injectKeyCombo(keyCode: 30, flags: [.maskCommand, .maskShift])  // Cmd+Shift+]
        case .prevTab:
            injectKeyCombo(keyCode: 33, flags: [.maskCommand, .maskShift])  // Cmd+Shift+[
        case .middleClick:
            injectMiddleClick(isDown: true)
            injectMiddleClick(isDown: false)
        case .copy:
            injectKeyCombo(keyCode: 8, flags: .maskCommand)    // Cmd+C
        case .paste:
            injectKeyCombo(keyCode: 9, flags: .maskCommand)    // Cmd+V
        case .previousSpace:
            injectKeyCombo(keyCode: 123, flags: .maskControl) // Ctrl+Left
        case .nextSpace:
            injectKeyCombo(keyCode: 124, flags: .maskControl) // Ctrl+Right
        case .scrollUp:
            injectScroll(vertical: 20, horizontal: 0)
        case .scrollDown:
            injectScroll(vertical: -20, horizontal: 0)
        case .scrollLeft:
            injectScroll(vertical: 0, horizontal: 20)
        case .scrollRight:
            injectScroll(vertical: 0, horizontal: -20)
        }
    }

    private func injectScroll(vertical: Int32, horizontal: Int32) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: vertical, wheel2: horizontal, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(EventBus.syntheticMarkerField, value: 1)
        event.post(tap: .cghidEventTap)
    }

    private func injectKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up   = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else { return }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(EventBus.syntheticMarkerField, value: 1)
        up.setIntegerValueField(EventBus.syntheticMarkerField, value: 1)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func injectMiddleClick(isDown: Bool) {
        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: isDown ? .otherMouseDown : .otherMouseUp,
            // CGEvent locations use global top-left coordinates. NSEvent.mouseLocation is bottom-left,
            // which put the click (and the pointer) at a mirrored height on the screen.
            mouseCursorPosition: CGEvent(source: nil)?.location ?? .zero,
            mouseButton: .center
        ) else { return }
        event.setIntegerValueField(EventBus.syntheticMarkerField, value: 1)
        event.post(tap: .cghidEventTap)
    }
}

private extension MouseButtonAction {
    var isContinuousScroll: Bool {
        switch self {
        case .scrollUp, .scrollDown, .scrollLeft, .scrollRight: return true
        default: return false
        }
    }
}

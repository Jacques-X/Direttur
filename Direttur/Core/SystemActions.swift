import CoreGraphics
import Foundation

/// The built-in system actions (Mission Control, Back, Next Space, scrolling…) and typing a key, done by
/// posting synthetic events. Safe on any thread, including the input thread. Every event is marked so the
/// event tap passes it straight through.
enum SystemActions {

    static func run(_ action: MouseButtonAction) {
        switch action {
        case .none:
            break
        case .back:
            press(keyCode: 33, flags: .maskCommand)                   // ⌘[
        case .forward:
            press(keyCode: 30, flags: .maskCommand)                   // ⌘]
        case .missionControl:
            press(keyCode: 160, flags: [])                            // Mission Control key
        case .appExpose:
            press(keyCode: 160, flags: .maskAlternate)                // ⌥ Mission Control
        case .launchpad:
            press(keyCode: 131, flags: [])                            // Launchpad key
        case .showDesktop:
            press(keyCode: 103, flags: .maskCommand)                  // ⌘F11
        case .nextTab:
            press(keyCode: 30, flags: [.maskCommand, .maskShift])     // ⇧⌘]
        case .prevTab:
            press(keyCode: 33, flags: [.maskCommand, .maskShift])     // ⇧⌘[
        case .middleClick:
            middleClick(isDown: true)
            middleClick(isDown: false)
        case .copy:
            press(keyCode: 8, flags: .maskCommand)                    // ⌘C
        case .paste:
            press(keyCode: 9, flags: .maskCommand)                    // ⌘V
        case .previousSpace:
            press(keyCode: 123, flags: .maskControl)                  // ⌃←
        case .nextSpace:
            press(keyCode: 124, flags: .maskControl)                  // ⌃→
        case .scrollUp:
            scroll(vertical: 20, horizontal: 0)
        case .scrollDown:
            scroll(vertical: -20, horizontal: 0)
        case .scrollLeft:
            scroll(vertical: 0, horizontal: 20)
        case .scrollRight:
            scroll(vertical: 0, horizontal: -20)
        }
    }

    /// Presses and releases a key with its modifiers.
    static func type(_ spec: KeySpec) {
        guard KeyCodes.code(for: spec.key) != nil else { return }
        press(keyCode: spec.keyCode, flags: spec.cgFlags)
    }

    static func press(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else { return }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(EventBus.syntheticMarkerField, value: 1)
        up.setIntegerValueField(EventBus.syntheticMarkerField, value: 1)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    static func scroll(vertical: Int32, horizontal: Int32) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: vertical, wheel2: horizontal, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(EventBus.syntheticMarkerField, value: 1)
        event.post(tap: .cghidEventTap)
    }

    static func middleClick(isDown: Bool) {
        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: isDown ? .otherMouseDown : .otherMouseUp,
            // CGEvent locations use global top-left coordinates (NSEvent.mouseLocation is bottom-left).
            mouseCursorPosition: CGEvent(source: nil)?.location ?? .zero,
            mouseButton: .center
        ) else { return }
        event.setIntegerValueField(EventBus.syntheticMarkerField, value: 1)
        event.post(tap: .cghidEventTap)
    }
}

extension MouseButtonAction {
    /// Scroll actions repeat for as long as the drag goes on.
    var isContinuousScroll: Bool {
        switch self {
        case .scrollUp, .scrollDown, .scrollLeft, .scrollRight: return true
        default: return false
        }
    }
}

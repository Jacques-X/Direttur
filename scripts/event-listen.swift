// Prints the input events macOS delivers to apps (what Conductor's event tap sees), so you can tell
// whether a mouse button arrives as a mouse button, a key, or a media key.
//
//   swift scripts/event-listen.swift
//
// Press the button, read the line, Control-C to stop. Terminal needs Input Monitoring for this.
import Cocoa

let names: [UInt32: String] = [
    CGEventType.otherMouseDown.rawValue: "otherMouseDown",
    CGEventType.otherMouseUp.rawValue: "otherMouseUp",
    CGEventType.keyDown.rawValue: "keyDown",
    CGEventType.keyUp.rawValue: "keyUp",
    CGEventType.flagsChanged.rawValue: "flagsChanged",
    14: "systemDefined (media/consumer key)",
]

var mask: CGEventMask = 0
for type in names.keys { mask |= CGEventMask(1) << CGEventMask(type) }

let callback: CGEventTapCallBack = { _, type, event, _ in
    let name = names[type.rawValue] ?? "type \(type.rawValue)"
    switch type {
    case .otherMouseDown, .otherMouseUp:
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        print("\(name)  button number \(button)  (Conductor's number)")
    case .keyDown, .keyUp:
        print("\(name)  key code \(event.getIntegerValueField(.keyboardEventKeycode))")
    case .flagsChanged:
        print("\(name)  flags \(event.flags.rawValue)")
    default:
        if type.rawValue == 14, let ns = NSEvent(cgEvent: event) {
            print("\(name)  subtype \(ns.subtype.rawValue)  data1 \(ns.data1)")
        } else {
            print(name)
        }
    }
    return Unmanaged.passUnretained(event)
}

guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
                                  eventsOfInterest: mask, callback: callback, userInfo: nil) else {
    print("Could not listen. Allow Terminal under System Settings → Privacy & Security → Input Monitoring, then run this again.")
    exit(1)
}
CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
CGEvent.tapEnable(tap: tap, enable: true)
print("Listening. Press the side buttons now; Control-C stops.\n")
CFRunLoopRun()

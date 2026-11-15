// Prints the raw input every connected device sends, so you can see what a mouse button really is.
//
//   swift scripts/hid-listen.swift          all devices
//   swift scripts/hid-listen.swift IWM      only devices whose name contains "IWM"
//
// Press the buttons you care about and read the lines. Pointer movement and scrolling are left out.
// Terminal needs Input Monitoring (System Settings → Privacy & Security) for this to see anything.
import Foundation
import IOKit.hid

let filter = CommandLine.arguments.dropFirst().first?.lowercased()

func property(_ device: IOHIDDevice, _ key: String) -> Any? {
    IOHIDDeviceGetProperty(device, key as CFString)
}

func name(of device: IOHIDDevice) -> String {
    property(device, kIOHIDProductKey) as? String ?? "Unknown device"
}

func wanted(_ device: IOHIDDevice) -> Bool {
    guard let filter else { return true }
    return name(of: device).lowercased().contains(filter)
}

func pageName(_ page: UInt32) -> String {
    switch page {
    case 0x01: return "Generic Desktop"
    case 0x07: return "Keyboard/Keypad"
    case 0x09: return "Button"
    case 0x0C: return "Consumer"
    case 0xFF00...0xFFFF: return "Vendor-defined"
    default: return "Other"
    }
}

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(manager, nil)

let onMatch: IOHIDDeviceCallback = { _, _, _, device in
    guard wanted(device) else { return }
    let vendor = property(device, kIOHIDVendorIDKey) as? Int ?? 0
    let product = property(device, kIOHIDProductIDKey) as? Int ?? 0
    let page = property(device, kIOHIDPrimaryUsagePageKey) as? Int ?? 0
    let usage = property(device, kIOHIDPrimaryUsageKey) as? Int ?? 0
    print(String(format: "DEVICE  %@  vendor 0x%04X  product 0x%04X  primary usage page 0x%02X usage 0x%02X",
                 name(of: device), vendor, product, page, usage))
}

let onValue: IOHIDValueCallback = { _, _, _, value in
    let element = IOHIDValueGetElement(value)
    let page = IOHIDElementGetUsagePage(element)
    let usage = IOHIDElementGetUsage(element)
    // Skip pointer movement and scrolling (X, Y, Z, wheel) and "no event" filler.
    if page == 0x01 && [0x30, 0x31, 0x32, 0x38].contains(usage) { return }
    if page == 0xFF { return }
    if page == 0x07 && usage == 0xFFFFFFFF { return }
    let device = IOHIDElementGetDevice(element)
    guard wanted(device) else { return }
    let state = IOHIDValueGetIntegerValue(value)
    print(String(format: "%@  |  page 0x%02X (%@)  usage 0x%02X  value %ld",
                 name(of: device), page, pageName(page), usage, state))
}

IOHIDManagerRegisterDeviceMatchingCallback(manager, onMatch, nil)
IOHIDManagerRegisterInputValueCallback(manager, onValue, nil)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)

let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
if result != kIOReturnSuccess {
    print("Could not open the HID manager (\(result)). Allow Terminal under System Settings → Privacy & Security → Input Monitoring, then run this again.")
    exit(1)
}
print("Listening\(filter.map { " to devices matching \"\($0)\"" } ?? ""). Press the buttons now; Control-C stops.\n")
CFRunLoopRun()

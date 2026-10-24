import AppKit

/// Reads the system trackpad gesture settings so Conductor can warn when macOS would also react
/// to the same swipe (macOS does not let apps cancel its own gestures).
enum TrackpadSettings {

    private static let domains = [
        "com.apple.AppleMultitouchTrackpad",
        "com.apple.driver.AppleBluetoothMultitouch.trackpad",
    ]

    private static func isOn(_ key: String) -> Bool {
        for domain in domains {
            if let value = CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? Int, value != 0 {
                return true
            }
        }
        return false
    }

    /// Human-readable list of system gestures that clash with an N-finger horizontal swipe.
    static func conflicts(fingerCount: Int, vertical: Bool = false) -> [String] {
        var found: [String] = []
        if vertical {
            let key = fingerCount == 3 ? "TrackpadThreeFingerVertSwipeGesture" : "TrackpadFourFingerVertSwipeGesture"
            if isOn(key) {
                let word = fingerCount == 3 ? "three" : "four"
                found.append("macOS uses a \(word)-finger swipe up for Mission Control, so it would open as well.")
            }
        }
        if fingerCount == 3 {
            if isOn("TrackpadThreeFingerHorizSwipeGesture") {
                found.append("macOS uses a three-finger swipe to switch pages or full-screen apps.")
            }
            if isOn("TrackpadThreeFingerDrag") {
                found.append("Three-finger drag is turned on.")
            }
        } else {
            if isOn("TrackpadFourFingerHorizSwipeGesture") {
                found.append("macOS uses a four-finger swipe to switch full-screen apps.")
            }
        }
        return found
    }

    static func openTrackpadSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Trackpad-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.trackpad",
        ]
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) { return }
        }
    }
}

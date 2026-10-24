import AppKit
import ApplicationServices

/// Finds windows that are off every display and brings them back.
///
/// The strip parks windows that are scrolled out of view just below the lowest display. Turning
/// the strip off or quitting normally brings them back, but a crash, a force quit or stopping the
/// app from Xcode does not. While the strip runs it keeps a marker file; if the marker is still
/// there at the next launch, the previous session ended uncleanly and Conductor gathers windows.
enum WindowRescue {

    static var markerURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/conductor/strip-running")
    }

    /// True when the strip was running and Conductor did not get to shut it down.
    static var previousSessionEndedUncleanly: Bool {
        FileManager.default.fileExists(atPath: markerURL.path)
    }

    static func markRunning(at url: URL = markerURL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.createFile(atPath: url.path, contents: Data()) {
            Log.strip.error("Could not write the strip-running marker.")
        }
    }

    static func clearMarker(at url: URL = markerURL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// A window counts as off-screen when less than 40 × 40 points of it overlap any display.
    /// All rectangles are in AX space (top-left origin).
    static func isOffscreen(_ frame: CGRect, displays: [CGRect]) -> Bool {
        !displays.contains { display in
            let overlap = display.intersection(frame)
            return !overlap.isNull && overlap.width >= 40 && overlap.height >= 40
        }
    }

    /// Where the `index`-th rescued window goes: cascaded from the top-left of `area`, never
    /// larger than `area`. AX space.
    static func rescueFrame(for size: CGSize, index: Int, in area: CGRect) -> CGRect {
        let step = CGFloat(index % 10) * 30
        let width = min(size.width, area.width - 40)
        let height = min(size.height, area.height - 40)
        return CGRect(x: area.minX + 20 + step, y: area.minY + 20 + step,
                      width: max(width, 100), height: max(height, 100))
    }

    /// Moves every standard window that is off all displays onto the main display.
    /// `skip` returns true for windows to leave alone (the strip's own parked windows).
    /// Main thread. Returns how many windows were moved.
    @discardableResult
    static func gatherOffscreenWindows(skip: (String) -> Bool = { _ in false }) -> Int {
        let screens = NSScreen.screens
        guard let main = screens.first else { return 0 }
        let displays = screens.map { ScreenHelper.quartzToAX(rect: $0.frame) }
        let target = ScreenHelper.quartzToAX(rect: main.visibleFrame)
        let ownPID = ProcessInfo.processInfo.processIdentifier

        var moved = 0
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && app.processIdentifier != ownPID && !app.isTerminated {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &ref) == .success,
                  let list = ref as? [AXUIElement] else { continue }
            for element in list {
                guard let window = AXManagedWindow(element: element),
                      window.isStandardWindow,
                      !skip(window.key),
                      let frame = window.frame,
                      isOffscreen(frame, displays: displays)
                else { continue }
                let destination = rescueFrame(for: frame.size, index: moved, in: target)
                if destination.size == frame.size {
                    window.setPosition(destination.origin)
                } else {
                    window.setFrame(destination)
                }
                moved += 1
            }
        }
        if moved > 0 { Log.strip.notice("Brought \(moved) off-screen window(s) back.") }
        return moved
    }
}

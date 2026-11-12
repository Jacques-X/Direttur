import AppKit

/// The window the shelf draws in: borderless, above the menu bar, and it never takes focus from the app you are using.
final class ShelfPanel: NSPanel {

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 150),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        // Menu bar items live one level above the menu bar itself; sit above them.
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
    }

    /// Only while the Terminal tab is showing, so you can type into it. The panel is non-activating:
    /// it takes the keyboard without making Conductor the active app, and the app you were using
    /// gets the keyboard back when the tray closes.
    var acceptsKeyboard = false

    override var canBecomeKey: Bool { acceptsKeyboard }
    override var canBecomeMain: Bool { false }
}

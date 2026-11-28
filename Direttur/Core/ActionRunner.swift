import Foundation

/// Runs any action, whatever triggered it: a key, a key sequence, a mouse button gesture, a link.
///
/// Callable from any thread. Key presses and system actions are posted straight away (they are only
/// synthetic events); everything that moves windows or touches the UI goes to the main thread.
enum ActionRunner {

    static func run(_ action: BindingAction) {
        switch action {
        case .system(let system):
            SystemActions.run(system)
        case .keystroke(let spec), .remap(let spec):
            // Outside the keyboard module a remap can only press its key.
            SystemActions.type(spec)
        case .tapHold(let tap, _, _):
            SystemActions.type(tap)
        case .window(let window):
            // The main queue, not a Task: held shortcuts send many in a row, and they must run in order.
            DispatchQueue.main.async { WindowModule.current?.run(window) }
        case .strip(let strip):
            DispatchQueue.main.async { StripController.current?.perform(strip) }
        case .pause, .toggleShelf, .grabText:
            Task { @MainActor in runOnMain(action) }
        }
    }

    @MainActor
    static func runOnMain(_ action: BindingAction) {
        switch action {
        case .window(let window):
            WindowModule.current?.run(window)
        case .strip(let strip):
            StripController.current?.perform(strip)
        case .pause:
            EventBus.shared.togglePaused()
        case .toggleShelf:
            ShelfController.current?.toggle()
        case .grabText:
            TextGrabber.grabFromScreen()
        case .system, .keystroke, .remap, .tapHold:
            run(action)
        }
    }
}

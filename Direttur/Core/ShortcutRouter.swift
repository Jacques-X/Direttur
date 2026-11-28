import CoreGraphics
import Foundation

/// Input-thread consumer for plain key shortcuts: looks the key-down up once in the `ShortcutTable`,
/// swallows it (and its key-up, and repeats unless the entry repeats), and hands the action to
/// `ActionRunner`, which moves window and UI work to the main thread.
///
/// It sits after the keyboard module (so a remapped key is what it sees, as it was for the window and
/// strip modules) and after the mouse module. The pause shortcut is not here: `EventBus` handles it
/// before any consumer so it works while paused.
final class ShortcutRouter: EventConsumer {

    // Written on the main thread (update), read on the input thread (handle). One lock, one read per key-down.
    private let lock = NSLock()
    private var _table: ShortcutTable

    /// Input-thread only: keys whose key-down was swallowed, so their key-up is swallowed too.
    /// By key code only: modifiers are often released before the key itself.
    private var suppressedKeyUps: Set<CGKeyCode> = []

    private let run: (BindingAction) -> Void
    private let frontmostApp: () -> String?

    /// `run` and `frontmostApp` are replaced in tests.
    init(table: ShortcutTable = .empty,
         run: @escaping (BindingAction) -> Void = { ActionRunner.run($0) },
         frontmostApp: @escaping () -> String? = { AppFilter.frontmostBundleID() }) {
        self._table = table
        self.run = run
        self.frontmostApp = frontmostApp
    }

    /// The table in use. Any thread.
    var table: ShortcutTable { lock.withLock { _table } }

    /// Swaps the whole table at once. Any thread.
    func update(table: ShortcutTable) {
        lock.withLock { _table = table }
    }

    func inputSuspended() {
        suppressedKeyUps.removeAll()
    }

    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .keyDown:
            let table = self.table
            guard !table.isEmpty else { return Unmanaged.passUnretained(event) }
            // Combo(event:) normalises the flags, so a dictionary lookup matches live events.
            let combo = HotkeyParser.Combo(event: event)
            guard let entry = table.entries[combo], entry.applies(toApp: frontmostApp()) else {
                return Unmanaged.passUnretained(event)
            }
            suppressedKeyUps.insert(combo.keyCode)
            // Holding the key repeats key-downs: only entries that allow it run again.
            if event.isAutorepeat && entry.repeatPolicy == .once { return nil }
            run(entry.action)
            return nil

        case .keyUp:
            // The key-down was swallowed, so the app must not see a key-up for it either.
            if suppressedKeyUps.remove(event.keyCode) != nil { return nil }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }
}

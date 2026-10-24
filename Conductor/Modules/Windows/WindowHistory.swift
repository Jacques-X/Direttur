import CoreGraphics

/// Per-window undo stack. Keyed by a window identifier string.
final class WindowHistory {

    private var stacks: [String: [CGRect]] = [:]
    /// Insertion-ordered window IDs for least-recently-used eviction: closed windows
    /// never notify us, so without a cap the dictionary grows for the app's lifetime.
    private var lruOrder: [String] = []
    private var maxDepth: Int
    private let maxWindows: Int

    init(maxDepth: Int = 10, maxWindows: Int = 128) {
        self.maxDepth = maxDepth
        self.maxWindows = maxWindows
    }

    func updateMaxDepth(_ depth: Int) {
        maxDepth = depth
    }

    func push(windowId: String, frame: CGRect) {
        var stack = stacks[windowId] ?? []
        // Don't push a duplicate of the top
        if stack.last == frame { return }
        stack.append(frame)
        if stack.count > maxDepth { stack.removeFirst() }
        stacks[windowId] = stack
        touch(windowId)
    }

    func pop(windowId: String) -> CGRect? {
        guard var stack = stacks[windowId], !stack.isEmpty else { return nil }
        let frame = stack.removeLast()
        stacks[windowId] = stack
        return frame
    }

    func clear(windowId: String) {
        stacks.removeValue(forKey: windowId)
        lruOrder.removeAll { $0 == windowId }
    }

    // MARK: - LRU eviction

    private func touch(_ windowId: String) {
        lruOrder.removeAll { $0 == windowId }
        lruOrder.append(windowId)
        while lruOrder.count > maxWindows {
            let evicted = lruOrder.removeFirst()
            stacks.removeValue(forKey: evicted)
        }
    }
}

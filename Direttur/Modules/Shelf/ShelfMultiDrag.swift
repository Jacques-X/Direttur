import AppKit

/// The source of a drag that carries several shelf items at once. SwiftUI's `onDrag` can only carry one,
/// so `ShelfController` starts an AppKit dragging session with one `NSDraggingItem` per item and this
/// object reports how it ended. Not main-actor isolated: AppKit calls it on the main thread, and the
/// callback hops to the main actor itself.
final class ShelfMultiDragSource: NSObject, NSDraggingSource {

    /// Called on the main actor when the drop is over, with what the destination did and where (screen
    /// coordinates). An empty operation means nobody took the items.
    var onEnd: (@MainActor (NSDragOperation, NSPoint) -> Void)?

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .link, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let handler = onEnd
        onEnd = nil
        Task { @MainActor in handler?(operation, screenPoint) }
    }
}

extension ShelfSelection {
    /// The items a drag of `grabbed` carries, in tray order: the whole selection when `grabbed` is part of
    /// a selection of two or more, otherwise just `grabbed`. Pure, so it can be tested.
    static func dragSet(grabbed: UUID, selection: Set<UUID>, order: [UUID]) -> [UUID] {
        guard selection.count > 1, selection.contains(grabbed) else { return [grabbed] }
        return order.filter { selection.contains($0) }
    }
}

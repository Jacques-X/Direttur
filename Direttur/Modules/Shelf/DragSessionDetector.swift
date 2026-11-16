import Foundation

/// Decides whether the mouse is dragging *something* (a file, link, text or image) as opposed to moving a window
/// or selecting text. When a drag starts in another app, the drag pasteboard's change count moves; that is what
/// tells the shelf a droppable drag is under way.
struct DragSessionDetector {

    private(set) var isActive = false
    private var baseline: Int?

    /// The left mouse button went down. `changeCount` is the drag pasteboard's current change count.
    mutating func mouseDown(changeCount: Int) {
        baseline = changeCount
        isActive = false
    }

    /// The mouse moved with the button held. Returns true the moment a droppable drag is recognised.
    @discardableResult
    mutating func mouseDragged(changeCount: Int, hasDroppableContent: Bool) -> Bool {
        guard let baseline, !isActive else { return false }
        if changeCount != baseline && hasDroppableContent {
            isActive = true
            return true
        }
        return false
    }

    /// The button went up. Returns true if a droppable drag was in progress.
    @discardableResult
    mutating func mouseUp() -> Bool {
        let wasActive = isActive
        baseline = nil
        isActive = false
        return wasActive
    }
}

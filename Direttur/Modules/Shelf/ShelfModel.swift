import SwiftUI

/// What the shelf's view needs to know to draw itself. The controller sets it; the view only reads it.
@MainActor
final class ShelfModel: ObservableObject {

    enum Phase {
        /// Nothing is on screen.
        case hidden
        /// Only the small tab is showing, with the item count.
        case tab
        /// The tray is open.
        case tray
    }

    @Published var phase: Phase = .hidden
    @Published var tabSize = CGSize(width: NotchGeometry.virtualWidth, height: 24)
    @Published var trayWidth: CGFloat = ShelfLayout.minTrayWidth
    @Published var trayHeight: CGFloat = ShelfLayout.trayHeight(tabHeight: 24)
    /// How far the centre of what is showing (tab or tray) sits from the centre of the window. Usually 0;
    /// not 0 when the tray is pushed in from the edge of a display, or while the window is larger than
    /// the tray during a resize.
    @Published var offsetX: CGFloat = 0
    /// Whether the tab shows the item count. Off while the tab is only a step on the way to opening
    /// or closing the tray.
    @Published var showsCount = true
    /// Whether the live terminal is in the Terminal tab. It is an AppKit view, which SwiftUI cannot clip
    /// to the growing tray, so it goes in once the tray has (nearly) finished growing.
    @Published var terminalReady = false
    /// Liquid Glass instead of black. Black stays where the tab has to blend into a hardware notch, and
    /// where Liquid Glass is not available.
    @Published var usesGlass = false
    /// Space above the header row (see `ShelfLayout.headerTopInset`).
    @Published var headerInset: CGFloat = 0
    /// Items picked with click, ⌘-click and Shift-click, for converting or removing several at once.
    @Published var selection: Set<UUID> = []
    /// Where a Shift-click range starts.
    var selectionAnchor: UUID?
    /// True while a drag is hovering over the tray.
    @Published var dropTargeted = false

    /// Which tab of the tray is showing.
    enum Mode: String { case files, clipboard, terminal }
    @Published var mode: Mode = .files
    /// Whether the Terminal and Clipboard tabs are offered (Shelf settings).
    @Published var terminalEnabled = true
    @Published var clipboardEnabled = true
    /// The title the shell or the program running in it set, shown in the header.
    @Published var terminalTitle = ""
    /// The folders on the Terminal tab's bookmarks bar.
    @Published var terminalBookmarks: [TerminalBookmark] = []
}

/// How clicks change the shelf's selection, like in Finder. Pure, so it can be tested.
enum ShelfSelection {
    struct Result: Equatable {
        var selection: Set<UUID>
        var anchor: UUID?
    }

    /// - Parameters:
    ///   - order: the items as shown, left to right.
    static func click(_ id: UUID, command: Bool, shift: Bool,
                      selection: Set<UUID>, anchor: UUID?, order: [UUID]) -> Result {
        if command {
            var changed = selection
            if changed.contains(id) { changed.remove(id) } else { changed.insert(id) }
            return Result(selection: changed, anchor: id)
        }
        if shift, let anchor, let start = order.firstIndex(of: anchor), let end = order.firstIndex(of: id) {
            return Result(selection: Set(order[min(start, end)...max(start, end)]), anchor: anchor)
        }
        return Result(selection: [id], anchor: id)
    }

    /// A box dragged across the items, like on the desktop: everything it touches is selected,
    /// added to `base` (the selection when ⌘ or Shift was held as the drag began, otherwise empty).
    /// The first touched item becomes the anchor, so a Shift-click afterwards extends from there.
    static func box(touching hit: Set<UUID>, base: Set<UUID>, anchor: UUID?, order: [UUID]) -> Result {
        Result(selection: base.union(hit), anchor: order.first { hit.contains($0) } ?? anchor)
    }
}


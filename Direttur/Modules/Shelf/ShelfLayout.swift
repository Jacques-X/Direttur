import CoreGraphics

/// Frames and hit areas for the shelf's tab and tray. Pure geometry in screen coordinates (bottom-left origin).
enum ShelfLayout {

    static let itemWidth: CGFloat = 86
    static let minTrayWidth: CGFloat = 360
    static let maxTrayWidth: CGFloat = 760
    static let screenMargin: CGFloat = 20
    /// Height of the item area under the title row.
    static let itemAreaHeight: CGFloat = 126

    /// Space above the header row (tab icons and buttons) when the tray does not hang from a hardware
    /// notch. With a notch the row stays level with it, in the menu bar line.
    static let headerTopInset: CGFloat = 10

    static func trayHeight(tabHeight: CGFloat, headerInset: CGFloat = 0) -> CGFloat {
        tabHeight + headerInset + itemAreaHeight
    }

    /// The Terminal tab needs a wider, taller tray than the files.
    static let terminalTrayWidth: CGFloat = 780
    /// Includes the bookmarks bar (`terminalBarHeight`) above the terminal.
    static let terminalBarHeight: CGFloat = 30
    static let terminalAreaHeight: CGFloat = 360 + terminalBarHeight

    /// The tray for the Terminal tab: as wide as fits (up to `terminalTrayWidth`), hanging from the top edge.
    static func terminalTrayFrame(tab: CGRect, screenFrame: CGRect, headerInset: CGFloat = 0) -> CGRect {
        let width = min(terminalTrayWidth, screenFrame.width - 2 * screenMargin)
        let height = min(tab.height + headerInset + terminalAreaHeight, screenFrame.height - 2 * screenMargin)
        var x = tab.midX - width / 2
        x = max(screenFrame.minX + screenMargin, min(x, screenFrame.maxX - screenMargin - width))
        return CGRect(x: x, y: screenFrame.maxY - height, width: width, height: height)
    }

    /// The tray hangs from the top edge, centred on the tab, and grows with the number of items.
    /// Room the header needs on each side of the notch (tab icons on the left, buttons on the right),
    /// including the tray's side padding.
    static let headerSideWidth: CGFloat = 132

    /// The narrowest tray whose header clears the notch on both sides.
    static func minimumWidth(tab: CGRect) -> CGFloat {
        max(minTrayWidth, tab.width + 2 * headerSideWidth)
    }

    static func trayFrame(tab: CGRect, screenFrame: CGRect, itemCount: Int, headerInset: CGFloat = 0) -> CGRect {
        // Never wider than the screen allows, even if the header then has to squeeze.
        let room = max(1, screenFrame.width - 2 * screenMargin)
        let narrowest = min(minimumWidth(tab: tab), room)
        let widest = min(max(maxTrayWidth, narrowest), room)
        let wanted = CGFloat(itemCount) * itemWidth + 80
        let width = min(max(wanted, narrowest), widest)
        let height = trayHeight(tabHeight: tab.height, headerInset: headerInset)
        var x = tab.midX - width / 2
        x = max(screenFrame.minX + screenMargin, min(x, screenFrame.maxX - screenMargin - width))
        return CGRect(x: x, y: screenFrame.maxY - height, width: width, height: height)
    }

    /// True while a drag is close enough to the tab that the tray should open.
    static func isNearTab(_ point: CGPoint, tab: CGRect, screenFrame: CGRect) -> Bool {
        guard containsInclusive(screenFrame, point) else { return false }
        return point.y >= screenFrame.maxY - 80 && abs(point.x - tab.midX) <= tab.width / 2 + 120
    }

    /// True if the point is on the tab itself (for click and hover). The pointer can sit exactly on the top
    /// edge of the screen, so the top is treated as part of the tab.
    static func isOnTab(_ point: CGPoint, tab: CGRect) -> Bool {
        point.y >= tab.minY && point.y <= tab.maxY + 4 && abs(point.x - tab.midX) <= tab.width / 2 + 4
    }

    /// Like `CGRect.contains`, but the right and top edges count as inside, because the pointer can rest on them.
    static func containsInclusive(_ frame: CGRect, _ point: CGPoint) -> Bool {
        point.x >= frame.minX && point.x <= frame.maxX && point.y >= frame.minY && point.y <= frame.maxY
    }

    /// The slack around the open tray before the pointer counts as having left it.
    static let trayMargin: CGFloat = 12

    /// True while the pointer is in the tray, with a little slack so it doesn't close at the edge.
    static func isInsideTray(_ point: CGPoint, tray: CGRect, margin: CGFloat = ShelfLayout.trayMargin) -> Bool {
        containsInclusive(tray.insetBy(dx: -margin, dy: -margin), point)
    }
}

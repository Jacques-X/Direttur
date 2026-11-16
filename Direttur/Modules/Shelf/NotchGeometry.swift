import AppKit

/// Where the shelf's tab sits on a display. A notched display gets the notch itself; any other display gets a
/// virtual notch, a tab of similar size hanging from the top edge. Rectangles are in screen coordinates
/// (bottom-left origin), like `NSScreen.frame`.
enum NotchGeometry {

    /// Width of the virtual notch on displays that have no real one.
    static let virtualWidth: CGFloat = 200

    static func tab(screenFrame: CGRect,
                    safeAreaTop: CGFloat,
                    auxiliaryLeft: CGRect?,
                    auxiliaryRight: CGRect?,
                    menuBarHeight: CGFloat) -> CGRect {
        if safeAreaTop > 0, let left = auxiliaryLeft, let right = auxiliaryRight, right.minX > left.maxX {
            let width = right.minX - left.maxX
            return CGRect(x: left.maxX, y: screenFrame.maxY - safeAreaTop, width: width, height: safeAreaTop)
        }
        let height = max(menuBarHeight, 22)
        return CGRect(x: screenFrame.midX - virtualWidth / 2, y: screenFrame.maxY - height,
                      width: virtualWidth, height: height)
    }

    static func tab(for screen: NSScreen) -> CGRect {
        tab(screenFrame: screen.frame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryLeft: screen.auxiliaryTopLeftArea,
            auxiliaryRight: screen.auxiliaryTopRightArea,
            menuBarHeight: NSStatusBar.system.thickness)
    }

    /// The display the pointer is on, or the main display.
    static func screenContaining(_ point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { ShelfLayout.containsInclusive($0.frame, point) } ?? NSScreen.main
    }
}

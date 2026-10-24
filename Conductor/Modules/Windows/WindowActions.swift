import AppKit

/// Calculates target frames for each WindowAction on a given screen.
/// All returned frames are in Quartz/NS coordinates (bottom-left origin).
/// They must be converted to AX space before being passed to WindowMover.
enum WindowActions {

    /// - Parameter currentFrame: the window's current frame in Quartz coords (for relative actions)
    static func targetFrame(
        for action: WindowAction,
        screen: NSScreen,
        currentFrame: CGRect? = nil
    ) -> CGRect? {
        targetFrame(for: action, visibleFrame: screen.visibleFrame, currentFrame: currentFrame)
    }

    /// The same, from a screen's visible frame (menu bar and Dock excluded, bottom-left origin).
    static func targetFrame(
        for action: WindowAction,
        visibleFrame f: CGRect,
        currentFrame: CGRect? = nil
    ) -> CGRect? {

        switch action {
        // Halves
        case .leftHalf:
            return CGRect(x: f.minX, y: f.minY, width: f.width / 2, height: f.height)
        case .rightHalf:
            return CGRect(x: f.midX, y: f.minY, width: f.width / 2, height: f.height)
        case .topHalf:
            return CGRect(x: f.minX, y: f.midY, width: f.width, height: f.height / 2)
        case .bottomHalf:
            return CGRect(x: f.minX, y: f.minY, width: f.width, height: f.height / 2)

        // Thirds
        case .leftThird:
            return CGRect(x: f.minX, y: f.minY, width: f.width / 3, height: f.height)
        case .centerThird:
            return CGRect(x: f.minX + f.width / 3, y: f.minY, width: f.width / 3, height: f.height)
        case .rightThird:
            return CGRect(x: f.minX + 2 * f.width / 3, y: f.minY, width: f.width / 3, height: f.height)

        // Two-thirds
        case .leftTwoThirds:
            return CGRect(x: f.minX, y: f.minY, width: 2 * f.width / 3, height: f.height)
        case .centerTwoThirds:
            return CGRect(x: f.minX + f.width / 6, y: f.minY, width: 2 * f.width / 3, height: f.height)
        case .rightTwoThirds:
            return CGRect(x: f.minX + f.width / 3, y: f.minY, width: 2 * f.width / 3, height: f.height)

        // Fourths
        case .leftFourth:
            return horizontalSlice(in: f, start: 0, span: 1, columns: 4)
        case .centerLeftFourth:
            return horizontalSlice(in: f, start: 1, span: 1, columns: 4)
        case .centerRightFourth:
            return horizontalSlice(in: f, start: 2, span: 1, columns: 4)
        case .rightFourth:
            return horizontalSlice(in: f, start: 3, span: 1, columns: 4)
        case .leftThreeFourths:
            return horizontalSlice(in: f, start: 0, span: 3, columns: 4)
        case .centerThreeFourths:
            return CGRect(x: f.minX + f.width / 8, y: f.minY, width: 3 * f.width / 4, height: f.height)
        case .rightThreeFourths:
            return horizontalSlice(in: f, start: 1, span: 3, columns: 4)

        // Corners
        case .topLeft:
            return CGRect(x: f.minX, y: f.midY, width: f.width / 2, height: f.height / 2)
        case .topRight:
            return CGRect(x: f.midX, y: f.midY, width: f.width / 2, height: f.height / 2)
        case .bottomLeft:
            return CGRect(x: f.minX, y: f.minY, width: f.width / 2, height: f.height / 2)
        case .bottomRight:
            return CGRect(x: f.midX, y: f.minY, width: f.width / 2, height: f.height / 2)

        // Full
        case .maximize:
            return f
        case .almostMaximize:
            // 2 % of the smaller screen dimension so the inset scales with the display.
            let inset = floor(min(f.width, f.height) * 0.02)
            return f.insetBy(dx: inset, dy: inset)
        case .maximizeHeight:
            guard let cur = currentFrame else { return f }
            return CGRect(x: cur.minX, y: f.minY, width: cur.width, height: f.height)

        // Center
        case .center:
            let w = f.width * 0.75
            let h = f.height * 0.75
            return CGRect(x: f.midX - w / 2, y: f.midY - h / 2, width: w, height: h)
        case .centerHalf:
            return CGRect(x: f.minX + f.width / 4, y: f.minY, width: f.width / 2, height: f.height)

        // Relative resize — grow/shrink by ~10% each press
        case .makeLarger:
            guard let cur = currentFrame else { return nil }
            let dw = cur.width * 0.1
            let dh = cur.height * 0.1
            let expanded = cur.insetBy(dx: -dw / 2, dy: -dh / 2)
            // Clamp to screen bounds
            return expanded.intersection(f).isEmpty ? cur : clamp(expanded, to: f)

        case .makeSmaller:
            guard let cur = currentFrame else { return nil }
            let dw = cur.width * 0.1
            let dh = cur.height * 0.1
            let shrunk = cur.insetBy(dx: dw / 2, dy: dh / 2)
            let minSize: CGFloat = 200
            guard shrunk.width >= minSize && shrunk.height >= minSize else { return nil }
            return shrunk
        case .makeWider:
            return resize(currentFrame, in: f, widthFactor: 1.1, heightFactor: 1)
        case .makeNarrower:
            return resize(currentFrame, in: f, widthFactor: 0.9, heightFactor: 1)
        case .makeTaller:
            return resize(currentFrame, in: f, widthFactor: 1, heightFactor: 1.1)
        case .makeShorter:
            return resize(currentFrame, in: f, widthFactor: 1, heightFactor: 0.9)
        case .moveLeft:
            return move(currentFrame, dx: -0.1, dy: 0, in: f)
        case .moveRight:
            return move(currentFrame, dx: 0.1, dy: 0, in: f)
        case .moveUp:
            return move(currentFrame, dx: 0, dy: 0.1, in: f)
        case .moveDown:
            return move(currentFrame, dx: 0, dy: -0.1, in: f)

        // Multi-display & undo are handled by WindowModule directly
        case .moveToNextDisplay, .moveToPrevDisplay, .undo:
            return nil
        }
    }

    // MARK: - Helpers

    private static func clamp(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        let x = max(bounds.minX, min(rect.minX, bounds.maxX - rect.width))
        let y = max(bounds.minY, min(rect.minY, bounds.maxY - rect.height))
        let w = min(rect.width, bounds.width)
        let h = min(rect.height, bounds.height)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private static func horizontalSlice(in frame: CGRect, start: CGFloat, span: CGFloat, columns: CGFloat) -> CGRect {
        CGRect(x: frame.minX + frame.width * start / columns, y: frame.minY,
               width: frame.width * span / columns, height: frame.height)
    }

    private static func resize(_ current: CGRect?, in screen: CGRect, widthFactor: CGFloat, heightFactor: CGFloat) -> CGRect? {
        guard let current else { return nil }
        let width = max(200, min(screen.width, current.width * widthFactor))
        let height = max(200, min(screen.height, current.height * heightFactor))
        return clamp(CGRect(x: current.midX - width / 2, y: current.midY - height / 2,
                            width: width, height: height), to: screen)
    }

    private static func move(_ current: CGRect?, dx: CGFloat, dy: CGFloat, in screen: CGRect) -> CGRect? {
        guard let current else { return nil }
        return clamp(current.offsetBy(dx: screen.width * dx, dy: screen.height * dy), to: screen)
    }
}

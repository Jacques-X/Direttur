import AppKit
import ApplicationServices
import QuartzCore

/// Rectangle-style window shortcuts (halves, thirds, corners, maximise, centre, undo) applied to
/// windows that sit on a strip: they leave the strip, or resize their slot, instead of fighting the layout.
/// Part of `StripController` (main thread only); the stored properties live in StripController.swift.
extension StripController {

    // MARK: - Window shortcuts (Rectangle-style) on strip windows

    /// What a Rectangle-style shortcut does to a window on the strip.
    enum WindowActionEffect: Equatable {
        /// The strip applies it and the window stays on the strip.
        case handled
        /// The shortcut places the window somewhere fixed on the screen (halves, thirds, corners…),
        /// which the strip can't keep, so the window leaves the strip and is tiled normally.
        case leavesStrip
    }

    /// How every window action treats a strip window. Kept in one place so tests can check that
    /// no shortcut is forgotten.
    static func effect(of action: WindowAction) -> WindowActionEffect {
        switch action {
        case .maximize, .almostMaximize, .maximizeHeight,
             .center, .centerHalf, .centerThird, .centerTwoThirds, .centerThreeFourths,
             .makeLarger, .makeSmaller, .makeWider, .makeNarrower, .makeTaller, .makeShorter,
             .moveLeft, .moveRight, .moveUp, .moveDown,
             .moveToNextDisplay, .moveToPrevDisplay, .undo:
            return .handled
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf,
             .leftThird, .rightThird, .leftTwoThirds, .rightTwoThirds,
             .leftFourth, .centerLeftFourth, .centerRightFourth, .rightFourth,
             .leftThreeFourths, .rightThreeFourths,
             .topLeft, .topRight, .bottomLeft, .bottomRight:
            return .leavesStrip
        }
    }

    /// Apps that get a fixed size from Center (⌃⌥C) instead of 75 % of the screen, on and off the
    /// strip. Finder's matches what it opens new windows at; Terminal gets the same.
    static let centerSizes: [String: CGSize] = [
        "com.apple.finder": CGSize(width: 940, height: 430),
        "com.apple.Terminal": CGSize(width: 940, height: 430),
    ]
    private static let undoDepth = 20

    /// Applies a Rectangle-style shortcut to a strip window so it gets the same result as off the
    /// strip, while staying on the strip:
    /// - Maximize / Almost Maximize: a screen of its own (press again to go back).
    /// - Center: 75 % of the screen, centered (Finder: its usual window size), like off the strip.
    /// - Center Half / Third / Two-Thirds / Three-Fourths: that width, full height, centered.
    /// - Larger / Smaller, Wider / Narrower, Taller / Shorter, Maximize Height: resize in place.
    /// - Move Left / Right: swap with the neighbour on the strip. Move Up / Down: nothing to do.
    /// - Next / Previous Display: join that display's strip (or leave the strip if it's off there).
    /// - Undo: reverts the last size change made with these shortcuts.
    /// Returns false when the window should leave the strip (see `effect(of:)`) or is not on it.
    func handleWindowAction(_ action: WindowAction, windowKey key: String) -> Bool {
        guard isRunning, tracked[key] != nil, let hit = stripContaining(key),
              let i = hit.strip.index(of: key), let g = geometry(hit.id),
              Self.effect(of: action) == .handled
        else { return false }

        var item = hit.strip.items[i]
        let before = item
        var centerOnScreen = false

        switch action {
        case .maximize, .almostMaximize:
            return toggleOwnScreen(windowKey: key, fill: action == .maximize)

        case .maximizeHeight:
            item.height = nil

        case .center:
            let size = Self.centerSizes[item.bundleId]
                ?? CGSize(width: g.viewport.width * 0.75, height: g.usableHeight * 0.75)
            item.widthFraction = Self.clampedFraction(StripLayout.fraction(forWidth: size.width, in: g))
            item.height = Self.height(Double(size.height), in: g)
            item.anchorX = nil
            item.anchorY = nil
            centerOnScreen = true

        case .centerHalf, .centerThird, .centerTwoThirds, .centerThreeFourths:
            let fractions: [WindowAction: Double] = [.centerHalf: 0.5, .centerThird: 1.0 / 3,
                                                     .centerTwoThirds: 2.0 / 3, .centerThreeFourths: 0.75]
            item.widthFraction = Self.clampedFraction(fractions[action] ?? 0.5)
            item.height = nil
            item.anchorX = nil
            item.anchorY = nil
            centerOnScreen = true

        case .makeLarger, .makeSmaller:
            let grow = action == .makeLarger
            item.widthFraction = Self.clampedFraction(item.widthFraction + (grow ? 0.1 : -0.1))
            let current = item.height ?? Double(g.usableHeight)
            item.height = Self.height(current * (grow ? 1.1 : 0.9), in: g)

        case .makeWider, .makeNarrower:
            item.widthFraction = Self.clampedFraction(item.widthFraction + (action == .makeWider ? 0.1 : -0.1))

        case .makeTaller, .makeShorter:
            let current = item.height ?? Double(g.usableHeight)
            item.height = Self.height(current + (action == .makeTaller ? 1 : -1) * 0.1 * Double(g.usableHeight), in: g)

        case .moveLeft, .moveRight:
            var strip = hit.strip
            strip.focusedKey = key
            strip.moveFocusedWindow(by: action == .moveLeft ? -1 : 1)
            strips[hit.id] = strip
            lastFocusedKey = key
            reveal(hit.id)
            render(hit.id, animated: true)
            persistSoon()
            return true

        case .moveUp, .moveDown:
            return true

        case .moveToNextDisplay, .moveToPrevDisplay:
            return moveToAdjacentDisplay(key, forward: action == .moveToNextDisplay)

        case .undo:
            guard let previous = tracked[key]?.undo.popLast() else { return true }
            item = previous

        default:
            return false
        }

        if action != .undo {
            pushUndo(before, for: key)
            item.maximized = false
        }
        var strip = hit.strip
        strip.items[i] = item
        strip.focusedKey = key
        strips[hit.id] = strip
        lastFocusedKey = key
        reveal(hit.id, center: centerOnScreen ? true : nil)
        render(hit.id, animated: true)
        persistSoon()
        return true
    }

    private static func clampedFraction(_ fraction: Double) -> Double {
        min(1, max(StripLayout.minFraction, fraction))
    }

    /// The space one item has on the strip at a scroll offset.
    static func slot(at index: Int, of strip: Strip, offset: CGFloat, in g: StripLayout.Geometry) -> CGRect? {
        let slots = StripLayout.frames(fractions: strip.fractions, offset: offset, in: g)
        return slots.indices.contains(index) ? slots[index] : nil
    }

    /// Where `frame` sits in the free space of `slot` (see `StripItem.anchorX`). Nil on an axis with no
    /// room to move, or when it is (near enough) centred.
    static func anchors(of frame: CGRect, in slot: CGRect) -> (x: Double?, y: Double?) {
        func anchor(_ position: CGFloat, _ free: CGFloat) -> Double? {
            guard free > 2 else { return nil }
            let value = Double(min(max(position / free, 0), 1))
            return abs(value - 0.5) < 0.02 ? nil : value
        }
        return (anchor(frame.minX - slot.minX, slot.width - frame.width),
                anchor(frame.minY - slot.minY, slot.height - frame.height))
    }

    /// A window height for the strip: nil (full height) when it would fill the screen.
    private static func height(_ height: Double, in g: StripLayout.Geometry) -> Double? {
        height >= Double(g.usableHeight) - 1 ? nil : max(120, height)
    }

    private func pushUndo(_ item: StripItem, for key: String) {
        tracked[key]?.undo.append(item)
        if let count = tracked[key]?.undo.count, count > Self.undoDepth {
            tracked[key]?.undo.removeFirst(count - Self.undoDepth)
        }
    }

    /// The display next to `id` (at `index` in `ids`) in the direction of travel: Next is to the right
    /// (or below), Previous to the left (or above). nil when there is no display that way.
    /// Without display frames (a minimal environment) displays are taken in list order.
    private func adjacentDisplay(of id: String, at index: Int, in ids: [String], forward: Bool) -> String? {
        let frames = ids.map { environment.displayFrame(for: $0) }
        guard frames.allSatisfy({ $0 != nil }), let current = frames[index] else {
            return ids[(index + (forward ? 1 : ids.count - 1)) % ids.count]
        }
        guard let found = SnapCycle.displayNeighbourIndex(of: current, forward: forward,
                                                           among: frames.compactMap { $0 }, yUp: false)
        else { return nil }
        return ids[found]
    }

    /// True when the strip is switched on for a display that is connected right now.
    func hasEnabledStrip(onDisplay displayID: String) -> Bool {
        isRunning && isEnabled(display: displayID) && geometry(displayID) != nil
    }

    /// A shortcut moved a window that is not on a strip onto a display that has one: the window joins
    /// it there, even if it had been floating or an earlier move off a strip had released it.
    func displayMoveFinished(windowKey key: String, onDisplay displayID: String) {
        guard isRunning, tracked[key] == nil, pinned[key] == nil, hasEnabledStrip(onDisplay: displayID),
              let window = windowSource.window(forKey: key), window.isEligible else { return }
        floating.remove(key)
        ejected[key] = nil
        adopt(window, on: displayID)
    }

    /// Moves a strip window to the next or previous display's strip. Returns false when the strip
    /// is switched off on that display, so the window leaves the strip and is moved normally.
    private func moveToAdjacentDisplay(_ key: String, forward: Bool) -> Bool {
        guard let hit = stripContaining(key), let item = hit.strip.items.first(where: { $0.key == key }) else { return false }
        let ids = environment.displayIDs
        guard ids.count > 1, let index = ids.firstIndex(of: hit.id) else { return true }   // one display: nothing to do
        guard let target = adjacentDisplay(of: hit.id, at: index, in: ids, forward: forward) else { return true }
        guard isEnabled(display: target), geometry(target) != nil else { return false }

        var from = hit.strip
        from.remove(key: key)
        strips[hit.id] = from
        var to = strips[target] ?? Strip()
        to.insert(item, at: nil, focus: true)       // beside that display's focused window
        strips[target] = to
        tracked[key]?.appliedSize = nil
        lastFocusedKey = key
        for id in [hit.id, target] {
            reveal(id)
            render(id, animated: true)
        }
        raiseWindow(key)
        persistSoon()
        return true
    }

    /// Maximize (`fill`) or Almost Maximize for a strip window. It gets a screen-wide slot and stays
    /// on the strip: Maximize fills the whole visible screen like it does off the strip, Almost
    /// Maximize keeps the strip's edge padding. Pressing the same shortcut again returns the window
    /// to the size it had before. Returns false when the window is not on a strip, so the normal
    /// maximize runs instead.
    func toggleOwnScreen(windowKey key: String, fill: Bool = true) -> Bool {
        guard isRunning, let state = tracked[key], let hit = stripContaining(key),
              let i = hit.strip.index(of: key) else { return false }
        var strip = hit.strip
        var item = strip.items[i]
        pushUndo(item, for: key)
        let screenWide = item.ownScreen && item.widthFraction > 0.98 && item.height == nil
        if screenWide && item.maximized == fill {
            // Already in that state: back to how it was.
            item.ownScreen = state.preOwnScreenOwnScreen ?? false
            item.widthFraction = state.preOwnScreenFraction ?? (config.screenPerWindow ? 0.6 : config.newWindowWidth)
            item.height = state.preOwnScreenHeight
            item.maximized = false
            tracked[key]?.preOwnScreenFraction = nil
            tracked[key]?.preOwnScreenHeight = nil
            tracked[key]?.preOwnScreenOwnScreen = nil
        } else {
            // Remember the size to go back to, unless it is just switching between the two
            // screen-wide states (then the size from before the first one is kept).
            if !screenWide || state.preOwnScreenFraction == nil {
                tracked[key]?.preOwnScreenFraction = item.widthFraction
                tracked[key]?.preOwnScreenHeight = item.height
                tracked[key]?.preOwnScreenOwnScreen = item.ownScreen
            }
            item.height = nil
            item.ownScreen = true
            item.widthFraction = 1
            item.maximized = fill
        }
        strip.items[i] = item
        strip.focusedKey = key
        strips[hit.id] = strip
        lastFocusedKey = key
        reveal(hit.id)
        render(hit.id, animated: true)
        persistSoon()
        return true
    }

    /// Takes a window off the strip because a tiling shortcut (halves, thirds, corners…) is about
    /// to place it. Undo puts it back where it was. Pinned and floating windows are left as they are.
    func release(windowKey key: String) {
        guard tracked[key] != nil, let hit = stripContaining(key), let i = hit.strip.index(of: key) else { return }
        ejected[key] = Ejected(displayID: hit.id, item: hit.strip.items[i], index: i)
        detachToFloating(key)
    }

    /// Undo after a tiling shortcut took the window off the strip: put it back where it was.
    /// Returns false when there is nothing to restore (then the normal undo runs).
    func restoreEjected(windowKey key: String) -> Bool {
        guard isRunning, tracked[key] == nil, let saved = ejected.removeValue(forKey: key),
              let window = windowSource.window(forKey: key), window.isEligible,
              geometry(saved.displayID) != nil
        else { return false }
        floating.remove(key)
        tracked[key] = Tracked(window)
        var strip = strips[saved.displayID] ?? Strip()
        strip.insert(saved.item, at: min(saved.index, strip.items.count), focus: true)
        strips[saved.displayID] = strip
        lastFocusedKey = key
        reveal(saved.displayID)
        render(saved.displayID, animated: true)
        raiseWindow(window)
        persistSoon()
        return true
    }
}

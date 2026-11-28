import AppKit
import ApplicationServices
import QuartzCore

/// Telling the user's own drags and resizes from the strip's moves, and adopting the result.
/// Part of `StripController` (main thread only); the stored properties live in StripController.swift.
extension StripController {

    // MARK: - User drags and resizes

    /// How far (points) a window may be from where the strip put it before it counts as dragged.
    private static let dragTolerance: CGFloat = 6

    /// The window the user just dragged or resized, if any. When the mouse button is released the
    /// focused strip window is compared with where the strip put it; a click (on the Dock, in a
    /// window, on the menu bar) leaves it where it was, so it is not mistaken for a drag, and no
    /// notification per animation frame is needed.
    private func userMovedWindowKeys() -> [String] {
        guard !animators.values.contains(where: { $0.isRunning }),
              CACurrentMediaTime() >= dragQuietUntil,
              let key = environment.focusedWindowKey(), let state = tracked[key], !state.parked,
              let settled = state.settledFrame, let frame = state.window.frame
        else { return [] }
        let tolerance = Self.dragTolerance
        let moved = abs(frame.minX - settled.minX) > tolerance || abs(frame.minY - settled.minY) > tolerance
        let resized = abs(frame.width - settled.width) > tolerance || abs(frame.height - settled.height) > tolerance
        return moved || resized ? [key] : []
    }

    /// Called when the mouse button is released. If the user moved or resized a strip window,
    /// reorder it, move it to another display's strip, or adopt its new width.
    func userInteractionEnded() {
        guard isRunning else { return }
        let keys = userMovedWindowKeys()
        guard !keys.isEmpty else { return }
        var dirty: Set<String> = []

        for key in keys {
            guard let state = tracked[key], !state.parked else { continue }
            let window = state.window
            guard window.isEligible, let frame = window.frame else {
                remove(key)
                continue
            }
            guard let hit = stripContaining(key) else { continue }

            let targetID = environment.displayID(containing: frame)
            // It is wherever the user dropped it; glide from there into its new place.
            tracked[key]?.lastPlaced = nil
            tracked[key]?.layoutOrigin = nil

            if targetID != hit.id, isEnabled(display: targetID), let g = geometry(targetID) {
                // Dropped on another display: join that display's strip at the matching position.
                var from = hit.strip
                guard let item = from.items.first(where: { $0.key == key }) else { continue }
                from.remove(key: key)
                strips[hit.id] = from

                var to = strips[targetID] ?? Strip()
                let frames = StripLayout.frames(fractions: to.fractions, offset: rendered[targetID] ?? to.offset, in: g)
                let index = frames.filter { $0.midX < frame.midX }.count
                to.insert(item, at: index)
                strips[targetID] = to
                tracked[key]?.appliedSize = nil
                dirty.insert(hit.id)
                dirty.insert(targetID)
                continue
            }

            guard let g = geometry(hit.id) else { continue }
            var strip = hit.strip
            let base = state.settledFrame?.size ?? state.appliedSize
            let widthChanged = base.map { abs(frame.width - $0.width) > 6 } ?? false
            let heightChanged = base.map { abs(frame.height - $0.height) > 6 } ?? false
            if widthChanged || heightChanged {
                // The user resized it: remember the new size.
                if let i = strip.index(of: key) { strip.items[i].maximized = false }
                if widthChanged {
                    strip.setFraction(StripLayout.fraction(forWidth: frame.width, in: g), for: key)
                }
                if heightChanged, let i = strip.index(of: key) {
                    strip.items[i].height = frame.height >= g.usableHeight - 6 ? nil : Double(frame.height)
                }
                // Resizing from an edge moves the window too: keep it where it ended up in its space.
                if let i = strip.index(of: key),
                   let slot = Self.slot(at: i, of: strip, offset: rendered[hit.id] ?? strip.offset, in: g),
                   slot.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                    (strip.items[i].anchorX, strip.items[i].anchorY) = Self.anchors(of: frame, in: slot)
                }
            } else if let i = strip.index(of: key), !strip.items[i].maximized,
                      let slot = Self.slot(at: i, of: strip, offset: rendered[hit.id] ?? strip.offset, in: g),
                      slot.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                // Moved within its own space on the strip: it stays exactly where it was put.
                (strip.items[i].anchorX, strip.items[i].anchorY) = Self.anchors(of: frame, in: slot)
            } else {
                // The user dragged it into another window's space: reorder by where it was dropped.
                let others = strip.items.filter { $0.key != key }
                let frames = StripLayout.frames(fractions: others.map(\.slotFraction),
                                                offset: rendered[hit.id] ?? strip.offset, in: g)
                strip.move(key: key, to: frames.filter { $0.midX < frame.midX }.count)
            }
            strip.focusedKey = key
            strips[hit.id] = strip
            dirty.insert(hit.id)
        }

        for id in dirty {
            reveal(id)
            render(id, animated: true)
        }
        if !dirty.isEmpty { persistSoon() }
    }
}

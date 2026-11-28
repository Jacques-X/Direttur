import AppKit
import ApplicationServices
import QuartzCore

/// Pinning: windows that leave the strip, stay put and are raised again as you move around it.
/// Part of `StripController` (main thread only); the stored properties live in StripController.swift.
extension StripController {

    // MARK: - Pinning

    /// Pins the focused window above the strip, or unpins it if it is already pinned. A pinned window
    /// keeps its size and position and stays on top while you scroll the strip beneath it.
    func togglePin() {
        syncFocusFromSystem()
        guard let key = environment.focusedWindowKey() ?? lastFocusedKey else { return }
        if pinned[key] != nil {
            unpin(key)
            return
        }
        guard let window = tracked[key]?.window ?? windowSource.window(forKey: key), window.isEligible else { return }
        pinned[key] = window
        pinOrder.append(key)
        if tracked[key] != nil {
            detachToFloating(key)     // leaves the strip without being moved or resized
        } else {
            floating.insert(key)
        }
        window.raiseKeepingFocus()
        showMessage("Window pinned", "pin.fill")
    }

    /// Returns a pinned window to the strip.
    private func unpin(_ key: String) {
        guard let window = pinned[key] else { return }
        forgetPin(key)
        floating.remove(key)
        adopt(window)
        showMessage("Window unpinned", "pin.slash")
    }

    func forgetPin(_ key: String) {
        pinned[key] = nil
        pinOrder.removeAll { $0 == key }
        if pinned.isEmpty { recallReturnKey = nil }
    }

    /// "Show Pinned Window". macOS keeps the active app's windows above all others, so a pinned
    /// window ends up behind the strip window you move to. This brings the newest pinned window
    /// properly to the front by activating it (with any other pinned windows just behind it).
    /// Pressed while a pinned window is in front, it goes back to the strip window you were on.
    func recallPinned() {
        guard let newest = pinOrder.last, let window = pinned[newest] else { return }
        let focused = environment.focusedWindowKey()

        if let focused, pinned[focused] != nil {
            let back = recallReturnKey.flatMap { tracked[$0] != nil ? $0 : nil }
                ?? activeDisplayID().flatMap { strips[$0]?.focusedKey }
            recallReturnKey = nil
            guard let back, let hit = stripContaining(back) else { return }
            lastFocusedKey = back
            strips[hit.id]?.focusedKey = back
            reveal(hit.id)
            render(hit.id, animated: true)
            raiseWindow(back)
            return
        }

        if let focused, tracked[focused] != nil { recallReturnKey = focused }
        for key in pinOrder.dropLast() { pinned[key]?.raiseKeepingFocus() }
        raiseWindow(window)
    }

    /// Raises every pinned window above whatever was just brought forward. Debounced, and it does
    /// not activate the pinned window's app, so keyboard focus stays where it is.
    func keepPinnedOnTop() {
        guard !pinned.isEmpty else { return }
        keepOnTopWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pinned.values.forEach { $0.raiseKeepingFocus() }
        }
        keepOnTopWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    func toggleFloating() {
        guard let key = lastFocusedKey else { return }
        if tracked[key] != nil {
            detachToFloating(key)
        } else if let window = windowSource.window(forKey: key) {
            floating.remove(key)
            adopt(window)
        }
    }

    func detachToFloating(_ key: String) {
        guard let window = tracked[key]?.window else { return }
        floating.insert(key)
        // A window that was peeking in from the side should not stay half off-screen.
        if let hit = stripContaining(key), let g = geometry(hit.id), let frame = window.frame,
           !g.viewport.contains(frame) {
            let x = min(max(frame.minX, g.viewport.minX), max(g.viewport.minX, g.viewport.maxX - frame.width))
            let y = min(max(frame.minY, g.viewport.minY), max(g.viewport.minY, g.viewport.maxY - frame.height))
            window.setPosition(CGPoint(x: x, y: y))
        }
        remove(key)
    }
}

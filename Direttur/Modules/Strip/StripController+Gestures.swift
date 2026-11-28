import AppKit
import ApplicationServices
import QuartzCore

/// Scroll modifier, trackpad and mouse-button swipes that scroll the strip.
/// Part of `StripController` (main thread only); the stored properties live in StripController.swift.
extension StripController {

    // MARK: - Scroll modifier and swipe

    /// Two-finger scroll with the scroll modifier held. `location` is in global (AX) coordinates.
    func scroll(byPixels dx: CGFloat, at location: CGPoint) {
        guard isRunning else { return }
        if interactiveDisplay == nil {
            guard let id = gestureDisplayID(at: location) else { return }
            interactiveDisplay = id
            animators[id]?.cancel()
        }
        guard let id = interactiveDisplay, var strip = strips[id], let g = geometry(id) else { return }

        let sign: CGFloat = config.swipe.invertDirection ? 1 : -1
        let total = StripLayout.extents(fractions: strip.fractions, in: g).total
        strip.offset = StripLayout.clamp(offset: strip.offset + sign * dx, total: total, in: g)
        strips[id] = strip
        place(id, offset: strip.offset)

        // Scrolling has no explicit end, so settle shortly after the last event.
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.interactiveDisplay == id else { return }
            self.interactiveDisplay = nil
            self.settle(id, velocity: 0)
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    func updateSwipe() {
        guard isRunning, config.swipe.enabled || config.overviewGesture else {
            swipe.stop()
            return
        }
        swipe.configure(fingerCount: config.swipe.fingerCount)
        swipe.onEvent = { [weak self] event in self?.handleSwipe(event) }
        swipe.start()
    }

    private func handleSwipe(_ event: SwipeEvent, fromMouse: Bool = false) {
        // Swipes come from the trackpad directly, not through the event tap, so check the pause here.
        guard isRunning, !EventBus.shared.isPausedNow else { return }
        let sign: CGFloat = config.swipe.invertDirection ? -1 : 1

        // While the overview is open the swipe moves along its row instead of scrolling the strip.
        if overview.isOpen {
            switch event {
            case .moved(let dx): overview.swipeMoved(dx: config.swipe.invertDirection ? -dx : dx)
            case .ended(let velocity): overview.swipeEnded(velocity: config.swipe.invertDirection ? -velocity : velocity)
            case .vertical(let up): if !up { overview.close(exit: .dismiss) }
            case .began: break
            }
            return
        }

        switch event {
        case .vertical(let up):
            // Swipe up opens the overview. Any strip scrolling that began is settled where it is.
            if let id = interactiveDisplay {
                interactiveDisplay = nil
                settle(id, velocity: 0)
            }
            if up && (config.overviewGesture || fromMouse) { toggleOverview(onPointerDisplay: true) }

        case .began:
            guard config.swipe.enabled || fromMouse else { return }
            guard let id = gestureDisplayID(at: environment.mouseLocation) else { return }
            settleWork?.cancel()
            interactiveDisplay = id
            animators[id]?.cancel()

        case .moved(let dx):
            guard config.swipe.enabled || fromMouse else { return }
            guard let id = interactiveDisplay, var strip = strips[id], let g = geometry(id) else { return }
            // The strip follows the fingers: fingers right, content right, so the offset shrinks.
            let delta = CGFloat(dx) * g.viewport.width * CGFloat(config.swipe.sensitivity) * Self.swipeGain * sign
            let total = StripLayout.extents(fractions: strip.fractions, in: g).total
            strip.offset = StripLayout.clamp(offset: strip.offset - delta, total: total, in: g)
            strips[id] = strip
            place(id, offset: strip.offset)

        case .ended(let velocity):
            guard let id = interactiveDisplay, let g = geometry(id) else { return }
            interactiveDisplay = nil
            let pixelsPerSecond = CGFloat(velocity) * g.viewport.width * CGFloat(config.swipe.sensitivity) * Self.swipeGain * sign
            settle(id, velocity: pixelsPerSecond)
        }
    }

    /// A mouse button held and dragged (the Swipe the Strip action). The strip follows the pointer one to
    /// one, then settles with momentum on release, exactly like a trackpad swipe. Main thread.
    func mouseSwipe(_ event: MouseSwipeEvent) {
        guard isRunning else { return }
        let id = interactiveDisplay ?? gestureDisplayID(at: environment.mouseLocation)
        // Pixels to the trackpad's 0...1 scale, so the same code handles both.
        let scale = id.flatMap { self.geometry($0) }.map { $0.viewport.width * CGFloat(config.swipe.sensitivity) * Self.swipeGain }
        switch event {
        case .began: handleSwipe(.began, fromMouse: true)
        case .moved(let pixels):
            guard let scale else { return }
            handleSwipe(.moved(dx: Double(pixels / scale)), fromMouse: true)
        case .ended(let velocity):
            guard let scale else { handleSwipe(.ended(velocity: 0), fromMouse: true); return }
            handleSwipe(.ended(velocity: Double(velocity / scale)), fromMouse: true)
        case .vertical(let up): handleSwipe(.vertical(up: up), fromMouse: true)
        }
    }

    /// A swipe across the full trackpad scrolls this many screen widths.
    private static let swipeGain: CGFloat = 1.6

    /// Finishes a swipe or scroll: apply momentum, align to a window edge, and focus the window
    /// that now fills most of the screen. `velocity` is in pixels per second in finger direction.
    func settle(_ displayID: String, velocity: CGFloat) {
        guard var strip = strips[displayID], let g = geometry(displayID) else { return }

        let projected = strip.offset - (config.swipe.momentum ? velocity * 0.18 : 0)
        strip.offset = StripLayout.snappedOffset(near: projected, fractions: strip.fractions, in: g)

        let frames = StripLayout.frames(fractions: strip.fractions, offset: strip.offset, in: g)
        var best: (key: String, visible: CGFloat)?
        for (item, frame) in zip(strip.items, frames) {
            let overlap = frame.intersection(g.viewport)
            let visible = overlap.isNull ? 0 : overlap.width
            if visible > (best?.visible ?? 0) { best = (item.key, visible) }
        }

        var focusChanged: String?
        if let key = best?.key, key != strip.focusedKey {
            strip.focusedKey = key
            focusChanged = key
        }
        strips[displayID] = strip
        render(displayID, animated: true)

        if let key = focusChanged {
            lastFocusedKey = key
            // The focus notification this causes must not scroll the strip away from the snapped spot.
            ignoreFocusRevealUntil = CACurrentMediaTime() + 0.8
            raiseWindow(key)
        }
        persistSoon()
    }
}


/// What a held and dragged mouse button tells the strip (pixels and pixels per second, finger direction).
enum MouseSwipeEvent {
    case began
    case moved(pixels: CGFloat)
    case ended(velocity: CGFloat)
    case vertical(up: Bool)
}

import AppKit
import ApplicationServices
import QuartzCore

/// The overview: the zoomed-out strip, its previews, refresh timer and the actions it asks for.
/// Part of `StripController` (main thread only); the stored properties live in StripController.swift.
extension StripController {

    // MARK: - Overview

    /// Opens the overview on every display that has a strip: each shows its strip zoomed out, and windows
    /// can be dragged from one display's row to another's. The keyboard goes to the display you are
    /// working on.
    /// `onPointerDisplay`: a trackpad swipe, which (like sideways swipes and modifier-scrolling) means the
    /// display under the pointer, not wherever a window was last focused.
    func toggleOverview(onPointerDisplay: Bool = false) {
        if overview.isOpen {
            overview.close(exit: .dismiss)
            return
        }
        syncFocusFromSystem()
        let pointerID = onPointerDisplay ? gestureDisplayID(at: environment.mouseLocation) : nil
        let keyID = pointerID ?? activeDisplayID()

        var displays: [OverviewController.Display] = []
        for (id, strip) in strips.sorted(by: { $0.key < $1.key }) {
            guard isEnabled(display: id), let screen = environment.screen(for: id), let g = geometry(id) else { continue }
            let total = StripLayout.extents(fractions: strip.fractions, in: g).total
            let visibleOffset = StripLayout.clamp(offset: rendered[id] ?? strip.offset, total: total, in: g)
            // The strip unscrolled, where it is on screen now, and where it will be once each window is selected.
            let slots = StripLayout.frames(fractions: strip.fractions, offset: 0, in: g)
            let unscrolled = windowFrames(strip, offset: 0, in: g)
            let live = windowFrames(strip, offset: visibleOffset, in: g)
            func relative(_ frame: CGRect) -> CGRect { frame.offsetBy(dx: -g.viewport.minX, dy: -g.viewport.minY) }

            var items: [OverviewController.Item] = []
            var selected: Int?
            for (index, item) in strip.items.enumerated() {
                guard let window = tracked[item.key]?.window else { continue }
                // The same reveal as `reveal(_:)` does once this window is the focused one.
                let revealOffset = StripLayout.offsetToReveal(
                    index: index, fractions: strip.fractions, current: strip.offset,
                    center: config.centerFocused, in: g)
                if item.key == strip.focusedKey { selected = items.count }
                items.append(OverviewController.Item(
                    key: item.key,
                    title: window.title.isEmpty ? item.title : window.title,
                    appName: NSRunningApplication(processIdentifier: window.pid)?.localizedName ?? "",
                    icon: NSRunningApplication(processIdentifier: window.pid)?.icon,
                    stripFrame: relative(unscrolled[index]),
                    slotFrame: relative(slots[index]),
                    liveFrame: live[index],
                    revealedFrame: windowFrames(strip, offset: revealOffset, in: g)[index]))
            }
            displays.append(OverviewController.Display(
                id: id, screen: screen, items: items, selected: selected ?? 0,
                viewport: g.viewport, stripOffset: visibleOffset, edgeInset: g.edgeInset,
                slotGap: g.slotGap, centerFocused: config.centerFocused,
                glideDuration: animationDuration))
        }
        guard displays.contains(where: { !$0.items.isEmpty }) else { return }

        overview.show(displays: displays, keyDisplayID: keyID, thumbnails: thumbnails.cache)
        refreshOverviewThumbnails()
        // Previews stay live while the overview is open.
        overviewRefreshTimer?.invalidate()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.refreshOverviewThumbnails() }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        overviewRefreshTimer = timer
    }

    /// Captures a fresh picture of every window in an enabled strip and hands it to the overview.
    private func refreshOverviewThumbnails() {
        guard overview.isOpen else { return }
        var targets: [(key: String, id: CGWindowID)] = []
        for (id, strip) in strips where isEnabled(display: id) {
            for item in strip.items where tracked[item.key]?.window != nil {
                if let number = OverviewThumbnails.windowNumber(forKey: item.key) {
                    targets.append((item.key, number))
                }
            }
        }
        thumbnails.refresh(targets) { [weak self] key, image in self?.overview.setThumbnail(image, for: key) }
    }

    func stopOverviewRefresh() {
        overviewRefreshTimer?.invalidate()
        overviewRefreshTimer = nil
    }

    /// The user picked a window in the overview: bring the strip to it.
    func overviewSelected(_ key: String) {
        guard let hit = stripContaining(key) else { return }
        lastFocusedKey = key
        strips[hit.id]?.focusedKey = key
        reveal(hit.id)
        render(hit.id, animated: true)
        raiseWindow(key)
        keepPinnedOnTop()
        persistSoon()
    }

    /// The user closed a window from the overview (× button or ⌘W): press its close button. The strip
    /// reacts to the window going away through `windowGone`, as for any other close.
    func overviewCloseWindow(_ key: String) {
        guard let window = tracked[key]?.window else { return }
        overviewClosingKeys.insert(key)
        window.requestClose()
        // A window that stays open (it asked to save) must not leave the key behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.overviewClosingKeys.remove(key)
        }
    }

    /// The user dragged windows into a new order in the overview.
    func overviewReordered(_ id: String, _ keys: [String]) {
        guard var strip = strips[id] else { return }
        let byKey = Dictionary(strip.items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var items = keys.compactMap { byKey[$0] }
        // Windows that appeared while the overview was open keep their place at the end.
        items.append(contentsOf: strip.items.filter { !keys.contains($0.key) })
        strip.items = items
        strips[id] = strip
        reveal(id)
        render(id, animated: false)
        persistSoon()
    }

    /// A window was dragged from one display's row to another's: it joins that display's strip at the
    /// dropped position. Returns false when it cannot (the strip is off there, or the window is gone).
    func overviewMoved(_ key: String, to target: String, at index: Int) -> Bool {
        guard let hit = stripContaining(key), hit.id != target,
              let item = hit.strip.items.first(where: { $0.key == key }),
              isEnabled(display: target), geometry(target) != nil else { return false }
        var from = hit.strip
        from.remove(key: key)
        strips[hit.id] = from
        var to = strips[target] ?? Strip()
        to.insert(item, at: index, focus: true)
        strips[target] = to
        tracked[key]?.appliedSize = nil
        lastFocusedKey = key
        for id in [hit.id, target] {
            reveal(id)
            render(id, animated: true)
        }
        persistSoon()
        return true
    }
}

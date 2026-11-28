import AppKit
import ApplicationServices
import QuartzCore

/// Reacting to display changes and Space switches: per-display strips, setups and parking.
/// Part of `StripController` (main thread only); the stored properties live in StripController.swift.
extension StripController {

    // MARK: - Displays and Spaces

    /// Called when displays are added, removed or rearranged (internal for tests).
    /// `followUp`: the second pass a moment later (see below).
    func screensChanged(followUp: Bool = false) {
        guard isRunning else { return }
        environment.refreshDisplays()

        // Nothing changed (macOS posts this for many reasons): leave everything alone. When only the
        // usable area of a display changed (Dock or menu bar shown or hidden, a resolution change that
        // keeps the layout), the windows glide to their new sizes instead of a full re-layout.
        if !followUp {
            let signature = currentDisplaySignature()
            if signature == displaySignature { return }
            let before = displaySignature.map { $0.split(separator: "|", maxSplits: 2).prefix(2).joined(separator: "|") }
            let after = signature.map { $0.split(separator: "|", maxSplits: 2).prefix(2).joined(separator: "|") }
            displaySignature = signature
            if before == after {
                for id in strips.keys {
                    reveal(id)
                    render(id, animated: true)
                }
                return
            }
        }
        displaySignature = currentDisplaySignature()

        let connected = environment.displayIDs
        let valid = Set(connected)

        // A different set of displays: remember the layout of the setup we are leaving, and if the
        // new one was seen before, put every window back where it was on it.
        // A setup saved with old display ids is found under its current ids once its displays are back.
        let legacy = environment.legacyDisplayIDs
        if !legacy.isEmpty, !savedSetups.isEmpty {
            savedSetups = StripSnapshot(displays: [:], setups: savedSetups).migratingDisplayIDs(legacy).setups
        }
        let newSetup = StripSetups.key(for: connected)
        if newSetup != currentSetupKey {
            if !currentSetupKey.isEmpty { savedSetups[currentSetupKey] = currentLayout() }
            currentSetupKey = newSetup
            if let saved = savedSetups[newSetup] {
                restoreLayout(saved, connected: connected)
            }
        }

        // Windows of a display that was unplugged move to the main display's strip.
        if let primary = connected.first {
            for (id, strip) in strips where !valid.contains(id) {
                var target = strips[primary] ?? Strip()
                for item in strip.items { target.insert(item, at: target.items.count, focus: false) }
                strips[primary] = target
                strips[id] = nil
                rendered[id] = nil
                animators[id]?.cancel()
                animators[id] = nil
            }
        }

        ensureStripsForConnectedDisplays()

        forgetPlacements(includingParked: true)
        // Moves macOS makes while rearranging displays are not the user's: until things have settled,
        // a mouse-up is not read as a drag.
        dragQuietUntil = CACurrentMediaTime() + 1.5
        for id in strips.keys {
            reveal(id)
            render(id, animated: false)
        }
        persistSoon()

        // macOS keeps shuffling windows for a moment after the notification (restoring windows to
        // the display they were last on), so lay everything out once more when that has settled.
        if !followUp {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.screensChanged(followUp: true)
            }
        }
    }

    /// Display changes arrive in bursts (unplugging one monitor can post several notifications), so
    /// the reaction waits until they stop.
    func scheduleScreensChanged() {
        screensWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.screensChanged() }
        screensWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// One line per display: "id|frame|usable area".
    func currentDisplaySignature() -> [String] {
        environment.displayIDs.map { id in
            let frame = environment.displayFrame(for: id).map { "\($0)" } ?? "?"
            let usable = geometry(id).map { "\($0.viewport)" } ?? "?"
            return "\(id)|\(frame)|\(usable)"
        }
    }

    /// Takes a display's windows off the strip and makes sure they are on screen.
    func releaseDisplay(_ displayID: String) {
        guard let strip = strips[displayID], let g = geometry(displayID) else { return }
        animators[displayID]?.cancel()
        var cascade: CGFloat = 0
        for item in strip.items {
            guard let window = tracked[item.key]?.window else { continue }
            rescue(window, in: g, cascade: cascade)
            cascade += 1
            floating.insert(item.key)
            tracked[item.key] = nil
        }
        strips[displayID] = nil
        rendered[displayID] = nil
    }

    func rescueAllWindows() {
        for (id, strip) in strips {
            guard let g = geometry(id) else { continue }
            var cascade: CGFloat = 0
            for item in strip.items {
                guard let state = tracked[item.key] else { continue }
                let visible = state.window.frame.map { StripLayout.isVisible($0, in: g.viewport) } ?? false
                if state.parked || !visible {
                    rescue(state.window, in: g, cascade: cascade)
                    cascade += 1
                }
            }
        }
    }

    private func rescue(_ window: ManagedWindow, in g: StripLayout.Geometry, cascade: CGFloat) {
        let size = window.frame?.size ?? CGSize(width: 800, height: 600)
        let width = min(size.width, g.usableWidth)
        let height = min(size.height, g.usableHeight)
        let origin = CGPoint(x: g.viewport.minX + g.padding + 30 * cascade,
                             y: g.viewport.minY + g.padding + 30 * cascade)
        window.setFrame(CGRect(origin: origin, size: CGSize(width: width, height: height)))
    }
}

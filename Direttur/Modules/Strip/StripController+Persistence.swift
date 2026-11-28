import AppKit
import ApplicationServices
import QuartzCore

/// Snapshots of the layout: building them, saving them and restoring a saved layout.
/// Part of `StripController` (main thread only); the stored properties live in StripController.swift.
extension StripController {

    // MARK: - Persistence

    /// The layout to save. Saved windows whose apps have not reopened yet keep their place, so
    /// rearranging the strip right after launch no longer loses (or skips saving) the rest.
    func snapshot() -> StripSnapshot {
        let layout = currentLayout()
        var setups = savedSetups
        if !currentSetupKey.isEmpty { setups[currentSetupKey] = layout }
        return StripSnapshot(displays: layout, setup: currentSetupKey.isEmpty ? nil : currentSetupKey, setups: setups)
    }

    /// Puts strip windows where a saved layout for this display setup had them (see `StripSetups.arrange`).
    func restoreLayout(_ saved: [String: StripSnapshot.DisplayState], connected: [String]) {
        let current = strips.mapValues(\.items)
        let arranged = StripSetups.arrange(current: current, saved: saved.mapValues(\.items),
                                           connected: connected.filter { isEnabled(display: $0) })
        for id in strips.keys where arranged[id] == nil {
            strips[id] = nil
            rendered[id] = nil
            animators[id]?.cancel()
            animators[id] = nil
        }
        for (id, items) in arranged {
            var strip = strips[id] ?? Strip()
            let focused = strip.focusedKey
            strip.items = items
            strip.focusedKey = items.contains { $0.key == focused } ? focused : items.first?.key
            strip.offset = CGFloat(saved[id]?.offset ?? Double(strip.offset))
            strips[id] = strip
            // The saved widths and heights need applying.
            for item in items { tracked[item.key]?.appliedSize = nil }
        }
    }

    /// The layout of every strip now, including saved windows whose apps haven't reopened yet.
    func currentLayout() -> [String: StripSnapshot.DisplayState] {
        var layout: [String: StripSnapshot.DisplayState] = [:]
        let pending = restorePlan?.unclaimed ?? [:]
        for id in Set(strips.keys).union(pending.keys) {
            var items: [StripItem] = (strips[id]?.items ?? []).map { item in
                var copy = item
                if let title = tracked[item.key]?.window.title, !title.isEmpty { copy.title = title }
                return copy
            }
            var ranks: [Int?] = items.map { tracked[$0.key]?.restoreRank }
            for entry in pending[id] ?? [] {
                let index = RestorePlan.insertionIndex(forRank: entry.rank, among: ranks) ?? items.count
                items.insert(entry.item, at: index)
                ranks.insert(entry.rank, at: index)
            }
            guard !items.isEmpty else { continue }
            layout[id] = StripSnapshot.DisplayState(items: items, offset: Double(strips[id]?.offset ?? 0))
        }
        return layout
    }

    func persistSoon() {
        persistence.saveSoon { [weak self] in self?.snapshot() }
    }

    func saveNow() {
        persistence.saveNow(snapshot())
    }
}

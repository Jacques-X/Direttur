import Foundation

/// What gets saved to `~/.config/conductor/strip-state.json`.
struct StripSnapshot: Codable, Equatable {
    struct DisplayState: Codable, Equatable {
        var items: [StripItem]
        var offset: Double
    }
    var version = 1
    var displays: [String: DisplayState] = [:]
}

/// Remembers the saved order and widths until the matching windows reappear after a restart.
/// A window is matched by its window id (same session), then by app + title, then by app alone.
struct RestorePlan {

    struct Entry {
        let item: StripItem
        let rank: Int
        var consumed = false
    }

    struct Claim: Equatable {
        let displayID: String
        let rank: Int
        let fraction: Double
        var ownScreen = false
        var height: Double?
    }

    private var byDisplay: [String: [Entry]]

    init(snapshot: StripSnapshot) {
        byDisplay = snapshot.displays.mapValues { state in
            state.items.enumerated().map { Entry(item: $1, rank: $0) }
        }
    }

    /// True while saved windows are still waiting to reappear.
    var hasUnclaimed: Bool {
        byDisplay.values.contains { $0.contains { !$0.consumed } }
    }

    /// Saved windows still waiting for their apps, per display, in saved order.
    var unclaimed: [String: [(rank: Int, item: StripItem)]] {
        byDisplay
            .mapValues { entries in entries.filter { !$0.consumed }.map { (rank: $0.rank, item: $0.item) } }
            .filter { !$0.value.isEmpty }
    }

    /// Where an entry with `rank` belongs in a list whose entries have the given ranks (nil = not
    /// from the saved layout): after the last lower rank, else before the first higher rank.
    /// nil when no entry has a rank to compare with.
    static func insertionIndex(forRank rank: Int, among ranks: [Int?]) -> Int? {
        if let lastLower = ranks.lastIndex(where: { ($0 ?? Int.max) < rank }) {
            return lastLower + 1
        }
        if let firstHigher = ranks.firstIndex(where: { ($0 ?? -1) > rank }) {
            return firstHigher
        }
        return nil
    }

    private func find(_ matches: (StripItem) -> Bool) -> (display: String, index: Int)? {
        for display in byDisplay.keys.sorted() {
            for (index, entry) in (byDisplay[display] ?? []).enumerated() where !entry.consumed && matches(entry.item) {
                return (display, index)
            }
        }
        return nil
    }

    mutating func claim(key: String, bundleId: String, title: String) -> Claim? {
        let byKey = find { $0.key == key }
        let byTitle = find { $0.bundleId == bundleId && $0.title == title }
        let byApp = find { $0.bundleId == bundleId }
        guard let hit = byKey ?? byTitle ?? byApp else { return nil }
        byDisplay[hit.display]?[hit.index].consumed = true
        guard let entry = byDisplay[hit.display]?[hit.index] else { return nil }
        return Claim(displayID: hit.display, rank: entry.rank, fraction: entry.item.widthFraction,
                     ownScreen: entry.item.ownScreen, height: entry.item.height)
    }
}

final class StripPersistence {

    private let url: URL
    private var pending: DispatchWorkItem?

    init(url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/conductor/strip-state.json")) {
        self.url = url
    }

    func load() -> StripSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let snapshot = try? JSONDecoder().decode(StripSnapshot.self, from: data),
              snapshot.version == 1
        else { return nil }
        return snapshot
    }

    /// Saves shortly after the last change so rapid edits (animations, drags) write once.
    func saveSoon(_ makeSnapshot: @escaping () -> StripSnapshot?) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let snapshot = makeSnapshot() else { return }
            self?.write(snapshot)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func saveNow(_ snapshot: StripSnapshot) {
        pending?.cancel()
        pending = nil
        write(snapshot)
    }

    private func write(_ snapshot: StripSnapshot) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(snapshot).write(to: url, options: .atomic)
        } catch {
            // Losing the saved layout is not worth interrupting the user.
            Log.strip.error("Could not save the strip layout: \(error.localizedDescription, privacy: .public)")
        }
    }
}

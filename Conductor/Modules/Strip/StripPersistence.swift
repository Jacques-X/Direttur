import Foundation

/// What gets saved to `~/.config/conductor/strip-state.json`.
struct StripSnapshot: Codable, Equatable {
    struct DisplayState: Codable, Equatable {
        var items: [StripItem]
        var offset: Double
    }
    var version = 2
    /// The layout of the displays that were connected when this was saved.
    var displays: [String: DisplayState] = [:]
    /// Which display setup `displays` belongs to (see `StripSetups.key`). nil in version 1 files.
    var setup: String?
    /// The last layout of every display setup seen, such as "laptop only" and "laptop + external",
    /// so docking and undocking put windows back where they were on that setup.
    var setups: [String: [String: DisplayState]] = [:]

    enum CodingKeys: String, CodingKey { case version, displays, setup, setups }

    init(displays: [String: DisplayState] = [:], setup: String? = nil, setups: [String: [String: DisplayState]] = [:]) {
        self.displays = displays
        self.setup = setup
        self.setups = setups
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        displays = try c.decodeIfPresent([String: DisplayState].self, forKey: .displays) ?? [:]
        // Added in version 2; version 1 files simply don't have them.
        setup = try c.decodeIfPresent(String.self, forKey: .setup)
        setups = try c.decodeIfPresent([String: [String: DisplayState]].self, forKey: .setups) ?? [:]
    }

    /// The same layout with old display ids (vendor-model-serial) replaced by their current ones, in the
    /// display keys, the setup keys and the setup names. Ids that are not in `map` are kept as they are.
    func migratingDisplayIDs(_ map: [String: String]) -> StripSnapshot {
        guard !map.isEmpty else { return self }
        func states(_ old: [String: DisplayState]) -> [String: DisplayState] {
            Dictionary(old.map { (map[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        }
        var copy = self
        copy.displays = states(displays)
        copy.setup = setup.map { StripSetups.migratedKey($0, using: map) }
        copy.setups = Dictionary(setups.map { (StripSetups.migratedKey($0.key, using: map), states($0.value)) },
                                 uniquingKeysWith: { first, _ in first })
        return copy
    }

    /// The saved layout for a display setup: the main layout when it was saved on that setup (or
    /// in a version 1 file, which only ever had one), else that setup's entry in `setups`.
    func layout(forSetup key: String) -> [String: DisplayState]? {
        if setup == nil || setup == key { return displays.isEmpty ? setups[key] : displays }
        return setups[key]
    }
}

/// Strip layouts per display setup.
enum StripSetups {

    /// A display setup is identified by which displays are connected.
    static func key(for displayIDs: [String]) -> String {
        displayIDs.sorted().joined(separator: "+")
    }

    /// A setup key with old display ids replaced by their current ones (and sorted again).
    static func migratedKey(_ key: String, using map: [String: String]) -> String {
        guard !key.isEmpty else { return key }
        return Self.key(for: key.split(separator: "+").map { map[String($0)] ?? String($0) })
    }

    /// Rearranges the strips for a display setup that has a saved layout.
    ///
    /// Each saved entry takes the matching window (same window, else same app and title, else same
    /// app), in saved order and with its saved width and height. Windows the saved layout doesn't
    /// mention stay on their display if it is still connected, else go to `connected.first` (the
    /// main display), after the restored ones. Only connected displays appear in the result.
    static func arrange(current: [String: [StripItem]], saved: [String: [StripItem]],
                        connected: [String]) -> [String: [StripItem]] {
        let valid = Set(connected)
        // Every window on a strip now, with its display, in a stable order.
        var pool: [(display: String, item: StripItem)] = current.keys.sorted().flatMap { id in
            (current[id] ?? []).map { (display: id, item: $0) }
        }
        let targets = saved.keys.sorted().filter(valid.contains)

        // Three passes, strictest match first, so a loose match can't take a window an exact one needs.
        var chosen: [String: [Int: StripItem]] = [:]     // display → saved position → window
        let passes: [(StripItem, StripItem) -> Bool] = [
            { $0.key == $1.key },
            { $0.bundleId == $1.bundleId && $0.title == $1.title },
            { $0.bundleId == $1.bundleId },
        ]
        for matches in passes {
            for display in targets {
                for (position, entry) in (saved[display] ?? []).enumerated() where chosen[display]?[position] == nil {
                    guard let index = pool.firstIndex(where: { matches(entry, $0.item) }) else { continue }
                    var item = pool.remove(at: index).item
                    item.widthFraction = entry.widthFraction
                    item.ownScreen = entry.ownScreen
                    item.height = entry.height
                    item.maximized = entry.maximized
                    chosen[display, default: [:]][position] = item
                }
            }
        }

        var result: [String: [StripItem]] = [:]
        for display in targets {
            let picked = chosen[display] ?? [:]
            result[display] = picked.keys.sorted().compactMap { picked[$0] }
        }
        // Windows still on a connected display keep it; then the ones from displays that went away.
        for (display, item) in pool where valid.contains(display) {
            result[display, default: []].append(item)
        }
        for (display, item) in pool where !valid.contains(display) {
            result[connected.first ?? display, default: []].append(item)
        }
        return result
    }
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
              snapshot.version == 1 || snapshot.version == 2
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

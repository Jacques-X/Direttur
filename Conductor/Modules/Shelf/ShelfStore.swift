import AppKit
import Combine

/// The shelf's contents, kept in `shelf.json` next to a Content folder (for images that have no original file).
/// Files and folders are referenced by bookmark, so nothing is duplicated.
@MainActor
final class ShelfStore: ObservableObject {

    static let shared = ShelfStore(directory: ShelfStore.defaultDirectory)

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Conductor/Shelf", isDirectory: true)
    }

    static let maxTextLength = 100_000

    /// Newest first.
    @Published private(set) var items: [ShelfItem] = []

    private let directory: URL
    private let indexURL: URL
    let contentDirectory: URL

    init(directory: URL) {
        self.directory = directory
        self.indexURL = directory.appendingPathComponent("shelf.json")
        self.contentDirectory = directory.appendingPathComponent("Content", isDirectory: true)
        try? FileManager.default.createDirectory(at: contentDirectory, withIntermediateDirectories: true)
        load()
    }

    // MARK: - Adding

    /// Adds a file or folder by reference. Returns nil if it does not exist or is already on the shelf.
    @discardableResult
    func addFile(_ url: URL, now: Date = Date()) -> ShelfItem? {
        let standard = url.standardizedFileURL
        // Never take in the shelf's own saved images, for example when one is dragged out and back in.
        if standard.path.hasPrefix(contentDirectory.standardizedFileURL.path) { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standard.path, isDirectory: &isDirectory) else { return nil }
        if items.contains(where: { ($0.kind == .file || $0.kind == .folder) && $0.lastKnownPath == standard.path }) {
            return nil
        }
        let isPackage = (try? standard.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
        let kind: ShelfItem.Kind = (isDirectory.boolValue && !isPackage) ? .folder : .file
        let bookmark = try? standard.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let item = ShelfItem(id: UUID(), kind: kind, addedAt: now, title: standard.lastPathComponent,
                             bookmark: bookmark, lastKnownPath: standard.path,
                             urlString: nil, text: nil, contentFile: nil)
        insert(item)
        return item
    }

    /// Adds a web link. Returns nil if the same link is already on the shelf.
    @discardableResult
    func addURL(_ url: URL, now: Date = Date()) -> ShelfItem? {
        let string = url.absoluteString
        if items.contains(where: { $0.kind == .url && $0.urlString == string }) { return nil }
        let title = url.host ?? string
        let item = ShelfItem(id: UUID(), kind: .url, addedAt: now, title: title,
                             bookmark: nil, lastKnownPath: nil,
                             urlString: string, text: nil, contentFile: nil)
        insert(item)
        return item
    }

    /// Adds a text snippet, trimmed and capped. Returns nil for empty text or text already on the shelf.
    @discardableResult
    func addText(_ text: String, now: Date = Date()) -> ShelfItem? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let capped = String(trimmed.prefix(Self.maxTextLength))
        if items.contains(where: { $0.kind == .text && $0.text == capped }) { return nil }
        let firstLine = capped.split(whereSeparator: \.isNewline).first.map(String.init) ?? capped
        let item = ShelfItem(id: UUID(), kind: .text, addedAt: now, title: String(firstLine.prefix(60)),
                             bookmark: nil, lastKnownPath: nil,
                             urlString: nil, text: capped, contentFile: nil)
        insert(item)
        return item
    }

    /// Adds an image that has no original file (dragged from a browser, say). The PNG is saved once in the
    /// shelf's Content folder, the only content Conductor writes, because there is no original to point to.
    @discardableResult
    func addImage(pngData: Data, title: String = "Image", now: Date = Date()) -> ShelfItem? {
        let id = UUID()
        let name = "\(id.uuidString).png"
        do {
            try pngData.write(to: contentDirectory.appendingPathComponent(name), options: .atomic)
        } catch {
            return nil
        }
        let item = ShelfItem(id: id, kind: .image, addedAt: now, title: title,
                             bookmark: nil, lastKnownPath: nil,
                             urlString: nil, text: nil, contentFile: name)
        insert(item)
        return item
    }

    /// Adds a file right after another item, such as a converted copy next to its source. Without that
    /// item it goes first, like any new item. Returns nil if the file is missing or already on the shelf.
    @discardableResult
    func addFile(_ url: URL, after anchor: UUID?, now: Date = Date()) -> ShelfItem? {
        guard let item = addFile(url, now: now) else { return nil }
        guard let anchor, items.contains(where: { $0.id == anchor }),
              let index = items.firstIndex(where: { $0.id == item.id }) else { return item }
        let moved = items.remove(at: index)
        let target = (items.firstIndex(where: { $0.id == anchor }) ?? -1) + 1
        items.insert(moved, at: target)
        save()
        return item
    }

    /// The file or folder item for a path, if it is on the shelf.
    func itemID(forFile url: URL) -> UUID? {
        let path = url.standardizedFileURL.path
        return items.first { ($0.kind == .file || $0.kind == .folder) && $0.lastKnownPath == path }?.id
    }

    // MARK: - Removing

    func remove(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        deleteContent(of: items[index])
        items.remove(at: index)
        save()
    }

    func removeAll() {
        items.forEach(deleteContent(of:))
        items = []
        save()
    }

    /// Applies the retention setting. `.session` clears everything, so call it with `atLaunch` only at startup.
    func applyRetention(_ retention: ShelfRetention, atLaunch: Bool, now: Date = Date()) {
        switch retention {
        case .session:
            if atLaunch && !items.isEmpty { removeAll() }
        case .day:
            let cutoff = now.addingTimeInterval(-24 * 60 * 60)
            let expired = items.filter { $0.addedAt < cutoff }
            guard !expired.isEmpty else { return }
            expired.forEach(deleteContent(of:))
            items.removeAll { $0.addedAt < cutoff }
            save()
        case .forever:
            break
        }
    }

    // MARK: - Resolving

    struct Resolved: Equatable {
        /// Where the item is now: the original for files and folders, the saved PNG for images, nil otherwise.
        var url: URL?
        /// True when a file or folder can no longer be found.
        var isMissing: Bool
    }

    /// Finds where an item is now. A moved or renamed original is followed through its bookmark, and a stale
    /// bookmark is refreshed.
    func resolve(_ id: UUID) -> Resolved {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return Resolved(url: nil, isMissing: true) }
        let item = items[index]
        switch item.kind {
        case .url, .text:
            return Resolved(url: nil, isMissing: false)
        case .image:
            guard let name = item.contentFile else { return Resolved(url: nil, isMissing: true) }
            let url = contentDirectory.appendingPathComponent(name)
            return Resolved(url: url, isMissing: !FileManager.default.fileExists(atPath: url.path))
        case .file, .folder:
            if let data = item.bookmark {
                var stale = false
                if let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                                      relativeTo: nil, bookmarkDataIsStale: &stale),
                   FileManager.default.fileExists(atPath: url.path) {
                    let standard = url.standardizedFileURL
                    var updated = item
                    if stale, let fresh = try? standard.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                        updated.bookmark = fresh
                    }
                    if updated.lastKnownPath != standard.path {
                        updated.lastKnownPath = standard.path
                        updated.title = standard.lastPathComponent
                    }
                    if updated != item {
                        items[index] = updated
                        save()
                    }
                    return Resolved(url: standard, isMissing: false)
                }
            }
            if let path = item.lastKnownPath, FileManager.default.fileExists(atPath: path) {
                return Resolved(url: URL(fileURLWithPath: path), isMissing: false)
            }
            return Resolved(url: nil, isMissing: true)
        }
    }

    // MARK: - Persistence

    private func insert(_ item: ShelfItem) {
        items.insert(item, at: 0)
        save()
    }

    private func deleteContent(of item: ShelfItem) {
        guard let name = item.contentFile else { return }
        try? FileManager.default.removeItem(at: contentDirectory.appendingPathComponent(name))
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([ShelfItem].self, from: data) {
            items = decoded
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: indexURL, options: .atomic)
    }
}

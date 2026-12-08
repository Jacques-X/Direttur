import Foundation
import Combine

extension Notification.Name {
    static let configChanged = Notification.Name("com.jacquesx.direttur.configChanged")
    static let eventTapFailed = Notification.Name("com.jacquesx.direttur.eventTapFailed")
}

@MainActor
final class PreferencesStore: ObservableObject {
    static let shared = PreferencesStore()
    @Published var config = DiretturConfig()
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusMessage: String?
    private let configURL: URL
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    private var backupURL: URL { configURL.appendingPathExtension("backup") }
    /// The file contents Direttur last read or wrote, so its own saves don't look like outside edits.
    private var lastKnownData: Data?
    private var directorySource: DispatchSourceFileSystemObject?
    /// Last seen inode/size/mtime of config.json, so writes to other files in the directory are ignored.
    private var lastConfigSignature: [Int]?
    private var fileSource: DispatchSourceFileSystemObject?
    private var reloadWork: DispatchWorkItem?
    var configFilePath: String { configURL.path }
    var hasBackup: Bool { FileManager.default.fileExists(atPath: backupURL.path) }

    // An explicit URL isolates recovery tests from the user's configuration.
    init(configURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/direttur/config.json")) {
        self.configURL = configURL
        load(recoverFromBackup: true)
    }

    @discardableResult
    func load(recoverFromBackup: Bool = false) -> Bool {
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            loadDefaults()
            return save()
        }
        do {
            let data = try Data(contentsOf: configURL)
            let candidate = try Self.decode(data)
            // Only a file that decoded counts as checked: `save` re-checks anything else before
            // overwriting it (an invalid file, or one from a newer Direttur).
            lastKnownData = data
            config = candidate
            errorMessage = nil
            return true
        } catch {
            // Keep the current in-memory settings and the original file untouched.
            // On startup, use the last known good version if one is available.
            if recoverFromBackup, let data = try? Data(contentsOf: backupURL), let backup = try? Self.decode(data) {
                config = backup
            }
            errorMessage = "Could not load settings: \(error.localizedDescription). The original file is unchanged. Repair it and reload, or restore the backup."
            return false
        }
    }

    static func decode(_ data: Data) throws -> DiretturConfig {
        var config = try JSONDecoder().decode(DiretturConfig.self, from: data)
        if config.version < 2 {
            if config.windows.shortcuts.isEmpty { config.windows.shortcuts = WindowShortcut.defaults }
            if config.mouse.gestureMappings.isEmpty {
                config.mouse.gestureMappings = config.mouse.buttonMappings.map {
                    MouseGestureMapping(button: $0.button, clickAction: $0.action)
                }
            }
            config.version = 2
        }
        // Version 3 added the window strip. Older files just gain its default (disabled) settings.
        if config.version < 3 { config.version = 3 }
        // Version 4 added the shelf. Older files just gain its default (disabled) settings.
        if config.version < 4 { config.version = 4 }
        // Version 5 trimmed the defaults to the few shortcuts that get used.
        if config.version < 5 {
            config.slimDownShortcuts()
            config.version = 5
        }
        // Version 6 moved every shortcut, remap and mouse mapping into one `bindings` list. The decoder
        // has already read the old per-module fields, so older files only need the new version number.
        if config.version < 6 { config.version = 6 }
        // Version 7: ⌃⌥⌘ ←/→ move the window to the previous / next display (Rectangle's keys). A binding
        // the user already has is left alone, and a key that is already taken is not overwritten.
        if config.version < 7 {
            config.addDisplayMoveShortcuts()
            config.version = 7
        }
        let supported = DiretturConfig().version
        if config.version > supported {
            throw ConfigurationError(message: "This settings file is from a newer version of Direttur (version \(config.version); this one reads up to \(supported)).")
        }
        try config.validate()
        return config
    }

    @discardableResult
    func save() -> Bool {
        do {
            try config.validate()
            try FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: configURL.path) {
                let previous = try Data(contentsOf: configURL)
                // Never silently overwrite an invalid or newer configuration. A file Direttur wrote or
                // read itself has been checked already, so it isn't decoded again on every save.
                if previous != lastKnownData { _ = try Self.decode(previous) }
                try previous.write(to: backupURL, options: .atomic)
            }
            let data = try encoder.encode(config)
            if !FileManager.default.fileExists(atPath: backupURL.path) {
                try data.write(to: backupURL, options: .atomic)
            }
            try data.write(to: configURL, options: .atomic)
            lastKnownData = data
            errorMessage = nil
            return true
        } catch {
            errorMessage = "Settings were not saved: \(error.localizedDescription). The existing file is unchanged."
            return false
        }
    }

    func persist() {
        pendingPersist?.cancel()
        pendingPersist = nil
        if save() { broadcast() }
    }

    private var pendingPersist: DispatchWorkItem?

    /// For controls that change many times in a row (sliders, steppers): the new value is already in
    /// `config`, and it is applied and written once the changes stop.
    func persistSoon() {
        pendingPersist?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.persist() }
        }
        pendingPersist = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    /// Writes a change that is still waiting (on quit).
    func flushPendingPersist() {
        guard pendingPersist != nil else { return }
        persist()
    }

    func reload() {
        if load() {
            statusMessage = "Settings validated and reloaded."
            broadcast()
        }
    }

    func restoreBackup() {
        do {
            let data = try Data(contentsOf: backupURL)
            let restored = try Self.decode(data)
            var restoredMessage = "Backup restored."
            if FileManager.default.fileExists(atPath: configURL.path) {
                let preserved = configURL.deletingLastPathComponent()
                    .appendingPathComponent("config-before-restore-\(UUID().uuidString).json")
                try FileManager.default.copyItem(at: configURL, to: preserved)
                restoredMessage = "Backup restored. Previous file preserved as \(preserved.lastPathComponent)."
            }
            try data.write(to: configURL, options: .atomic)
            lastKnownData = data
            config = restored
            statusMessage = restoredMessage
            errorMessage = nil
            broadcast()
        } catch {
            errorMessage = "Could not restore backup: \(error.localizedDescription)"
        }
    }

    func export(to url: URL) {
        do {
            try config.validate()
            try encoder.encode(config).write(to: url, options: .atomic)
            statusMessage = "Settings exported."
        } catch {
            errorMessage = "Could not export settings: \(error.localizedDescription)"
        }
    }

    // MARK: - Watching the file

    /// Reloads automatically when config.json is edited outside Direttur. Invalid edits are
    /// reported the same way as "Validate and Reload" and leave the running settings alone.
    func startWatchingFile() {
        guard directorySource == nil else { return }
        let directory = configURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        lastConfigSignature = Self.fileSignature(configURL)
        // The directory catches editors that save by replacing the file; the file itself
        // catches editors that write in place.
        directorySource = Self.watch(directory, events: .write) { [weak self] in
            Task { @MainActor in self?.directoryTouched() }
        }
        rearmFileSource()
    }

    private func rearmFileSource() {
        fileSource?.cancel()
        fileSource = Self.watch(configURL, events: [.write, .extend, .delete, .rename]) { [weak self] in
            Task { @MainActor in self?.configFileTouched() }
        }
    }

    /// The directory also holds `strip-state.json` and `strip-running`, which the strip rewrites
    /// after focus changes and scrolls. Only react when config.json itself is a different file or
    /// has a different size or modification date.
    private func directoryTouched() {
        let signature = Self.fileSignature(configURL)
        guard signature != lastConfigSignature else { return }
        lastConfigSignature = signature
        configFileTouched()
    }

    /// Inode, size and modification time of a file, or nil when it does not exist.
    nonisolated static func fileSignature(_ url: URL) -> [Int]? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return [Int(info.st_ino), Int(info.st_size),
                Int(info.st_mtimespec.tv_sec), Int(info.st_mtimespec.tv_nsec)]
    }

    private func configFileTouched() {
        // A replaced file is a new inode, so watch the current one again.
        rearmFileSource()
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.reloadIfChangedOnDisk() }
        }
        reloadWork = work
        // Editors often write in several steps; wait for them to finish.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func reloadIfChangedOnDisk() {
        guard let data = try? Data(contentsOf: configURL), data != lastKnownData else { return }
        Log.config.info("config.json changed on disk; reloading.")
        reload()
        lastKnownData = data
    }

    private static func watch(_ url: URL, events: DispatchSource.FileSystemEvent,
                              handler: @escaping () -> Void) -> DispatchSourceFileSystemObject? {
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: .main)
        source.setEventHandler(handler: handler)
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    private func broadcast() {
        NotificationCenter.default.post(name: .configChanged, object: config)
    }

    private func loadDefaults() {
        if let url = Bundle.main.url(forResource: "DefaultConfig", withExtension: "json"),
           let data = try? Data(contentsOf: url), let defaults = try? Self.decode(data) {
            config = defaults
        } else { config = DiretturConfig() }
    }
}

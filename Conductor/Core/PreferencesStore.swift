import Foundation
import Combine

extension Notification.Name {
    static let configChanged = Notification.Name("com.conductor.configChanged")
    static let eventTapFailed = Notification.Name("com.conductor.eventTapFailed")
}

@MainActor
final class PreferencesStore: ObservableObject {
    static let shared = PreferencesStore()
    @Published var config = ConductorConfig()
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusMessage: String?
    private let configURL: URL
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    private var backupURL: URL { configURL.appendingPathExtension("backup") }
    var configFilePath: String { configURL.path }
    var hasBackup: Bool { FileManager.default.fileExists(atPath: backupURL.path) }

    // An explicit URL isolates recovery tests from the user's configuration.
    init(configURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/conductor/config.json")) {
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
            let candidate = try Self.decode(Data(contentsOf: configURL))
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

    static func decode(_ data: Data) throws -> ConductorConfig {
        var config = try JSONDecoder().decode(ConductorConfig.self, from: data)
        if config.version < 2 {
            if config.windows.shortcuts.isEmpty { config.windows.shortcuts = WindowShortcut.rectangleDefaults }
            if config.mouse.gestureMappings.isEmpty {
                config.mouse.gestureMappings = config.mouse.buttonMappings.map {
                    MouseGestureMapping(button: $0.button, clickAction: $0.action)
                }
            }
            config.version = 2
        }
        // Version 3 added the window strip. Older files just gain its default (disabled) settings.
        if config.version < 3 { config.version = 3 }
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
                // Never silently overwrite an invalid or newer configuration.
                _ = try Self.decode(previous)
                try previous.write(to: backupURL, options: .atomic)
            }
            let data = try encoder.encode(config)
            if !FileManager.default.fileExists(atPath: backupURL.path) {
                try data.write(to: backupURL, options: .atomic)
            }
            try data.write(to: configURL, options: .atomic)
            errorMessage = nil
            return true
        } catch {
            errorMessage = "Settings were not saved: \(error.localizedDescription). The existing file is unchanged."
            return false
        }
    }

    func persist() {
        if save() { broadcast() }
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

    private func broadcast() {
        NotificationCenter.default.post(name: .configChanged, object: config)
    }

    private func loadDefaults() {
        if let url = Bundle.main.url(forResource: "DefaultConfig", withExtension: "json"),
           let data = try? Data(contentsOf: url), let defaults = try? Self.decode(data) {
            config = defaults
        } else { config = ConductorConfig() }
    }
}

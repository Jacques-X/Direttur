import Foundation

/// Carries an app's data over from the name it had before XTools, once.
///
/// Call `run(_:)` early at launch, before anything reads settings or files. Every step is safe to
/// repeat: a folder is moved only when the new place does not exist yet, and a setting is copied
/// only when the app has no value of its own for it. Nothing old is deleted, apart from folders
/// that are moved (a move leaves nothing behind).
public enum LegacyMigration {
    public enum Step: Sendable {
        /// Moves a folder or file to its new place when the old one exists and the new one doesn't.
        case move(from: URL, to: URL)
        /// Copies the settings saved under an old bundle identifier into this app's settings.
        case defaults(fromDomain: String)
    }

    public struct Report: Sendable {
        public var moved: [(from: URL, to: URL)] = []
        public var copiedSettings = 0
        public var problems: [String] = []
        public var didAnything: Bool { !moved.isEmpty || copiedSettings > 0 }
    }

    /// The key that records a finished migration in the app's own settings.
    public static let doneKey = "XToolsLegacyMigrationVersion"

    /// Runs the steps once per `version`. Raise `version` when you add steps.
    @discardableResult
    public static func run(
        _ steps: [Step],
        version: Int = 1,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> Report {
        var report = Report()
        guard defaults.integer(forKey: doneKey) < version else { return report }

        for step in steps {
            switch step {
            case let .move(from, to):
                guard fileManager.fileExists(atPath: from.path), !fileManager.fileExists(atPath: to.path) else { continue }
                do {
                    try fileManager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fileManager.moveItem(at: from, to: to)
                    report.moved.append((from, to))
                } catch {
                    report.problems.append("Couldn't move \(from.path) to \(to.path): \(error.localizedDescription)")
                }
            case let .defaults(domain):
                guard let old = defaults.persistentDomain(forName: domain) else { continue }
                let ownDomain = Bundle.main.bundleIdentifier ?? ""
                let own = defaults.persistentDomain(forName: ownDomain) ?? [:]
                for (key, value) in old where own[key] == nil && key != doneKey {
                    defaults.set(value, forKey: key)
                    report.copiedSettings += 1
                }
            }
        }

        // Only mark the migration done when every move worked, so a failure is retried next launch.
        if report.problems.isEmpty {
            defaults.set(version, forKey: doneKey)
        }
        return report
    }

    // MARK: Common places

    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    public static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// `~/.config/<name>`
    public static func config(_ name: String) -> URL {
        home.appendingPathComponent(".config", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }
}

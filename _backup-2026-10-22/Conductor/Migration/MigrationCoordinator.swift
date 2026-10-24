import Foundation

enum MigrationSource: Identifiable {
    case karabiner(URL)
    case rectangle(URL)
    case macMouseFix(URL)

    var id: String {
        switch self {
        case .karabiner:  return "karabiner"
        case .rectangle:  return "rectangle"
        case .macMouseFix: return "macmousefix"
        }
    }

    var displayName: String {
        switch self {
        case .karabiner:  return "Karabiner-Elements"
        case .rectangle:  return "Rectangle"
        case .macMouseFix: return "Mac Mouse Fix"
        }
    }

    var url: URL {
        switch self {
        case .karabiner(let u):  return u
        case .rectangle(let u):  return u
        case .macMouseFix(let u): return u
        }
    }
}

enum MigrationCoordinator {

    static func detectAvailableImports() -> [MigrationSource] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var sources: [MigrationSource] = []

        let karabinerURL = home.appending(path: ".config/karabiner/karabiner.json")
        if FileManager.default.fileExists(atPath: karabinerURL.path) {
            sources.append(.karabiner(karabinerURL))
        }

        let rectURL = home.appending(path: "Library/Application Support/Rectangle/RectangleConfig.json")
        if FileManager.default.fileExists(atPath: rectURL.path) {
            sources.append(.rectangle(rectURL))
        }

        let mmfURL = home.appending(path: "Library/Application Support/MacMouseFix/config.plist")
        if FileManager.default.fileExists(atPath: mmfURL.path) {
            sources.append(.macMouseFix(mmfURL))
        }

        return sources
    }

    /// Import the selected sources and merge into the given config.
    static func importSources(_ sources: [MigrationSource], into config: inout ConductorConfig) -> [String] {
        var warnings: [String] = []
        for source in sources {
            switch source {
            case .karabiner(let url):
                warnings.append(contentsOf: KarabinerImporter.run(from: url, into: &config))
            case .rectangle(let url):
                RectangleImporter.run(from: url, into: &config)
            case .macMouseFix(let url):
                MacMouseFixImporter.run(from: url, into: &config)
            }
        }
        return warnings
    }
}

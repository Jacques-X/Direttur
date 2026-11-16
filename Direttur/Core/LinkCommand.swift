import Foundation

/// What a `direttur://` link asks for. Parsing is pure, so every route can be tested; `LinkRouter`
/// runs the result.
///
/// Routes (action names are the config names with `-` for `_`):
///
///     direttur://window/left-half            any window action
///     direttur://strip/overview               any strip action (overview, pin, float are short names)
///     direttur://system/mission-control       any system action
///     direttur://pause | resume | toggle-pause
///     direttur://shelf/toggle | open | close
///     direttur://shelf/add?text=… | ?url=… | ?file=/path (repeat file= for several)
///     direttur://grab-text
///     direttur://convert?to=png&file=/path    (repeat file=)
///     direttur://merge?file=/a.pdf&file=/b.png
///     direttur://settings[/pane]
///     direttur://module/<input|keyboard|windows|strip|shelf|mouse|convert>/<on|off|toggle>
enum LinkCommand: Equatable {
    case action(BindingAction)
    case pause
    case resume
    case shelfOpen
    case shelfClose
    case shelfAddText(String)
    case shelfAddURL(URL)
    case shelfAddFiles([URL])
    case convert(files: [URL], target: ConvertTarget)
    case merge([URL])
    case settings(pane: String?)
    case module(String, Switch)

    enum Switch: String, Equatable { case on, off, toggle }

    enum Safety: Equatable {
        /// Runs straight away: moves windows, shows things, adds text.
        case harmless
        /// Reads or writes files: asks first unless allowed in General settings.
        case touchesFiles
        /// Switches modules on or off, or pauses Direttur: asks first unless allowed in General settings.
        case changesSettings
        /// Presses keys or clicks in the app in front (copy, paste, middle click, back, tabs): asks first
        /// unless allowed in General settings.
        case sendsInput
    }

    enum ParseError: Error, Equatable {
        case notDirettur, unknownRoute(String), unknownName(String), missingParameter(String)
    }

    static let modules = ["input", "keyboard", "windows", "strip", "shelf", "mouse", "convert"]

    var safety: Safety {
        switch self {
        case .shelfAddFiles, .convert, .merge: return .touchesFiles
        case .pause, .resume, .module, .action(.pause): return .changesSettings
        case .action(.system(let system)):
            switch system {
            case .copy, .paste, .middleClick, .back, .forward, .nextTab, .prevTab: return .sendsInput
            default: return .harmless
            }
        default: return .harmless
        }
    }

    /// The link as it should appear in the log: the route only. Values after "?" (text for the shelf,
    /// file paths) can be private and are left out.
    static func loggableRoute(of url: URL) -> String {
        var route = (url.scheme ?? "") + "://" + (url.host ?? "") + url.path
        if url.query != nil { route += "?…" }
        return route
    }

    // MARK: - Parsing

    static func parse(_ url: URL) throws -> LinkCommand {
        // conductor:// is the scheme from before the rename; old links in notes and scripts keep working.
        guard let scheme = url.scheme?.lowercased(), scheme == "direttur" || scheme == "conductor",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw ParseError.notDirettur
        }
        let parts = ([components.host ?? ""] + components.path.split(separator: "/").map(String.init))
            .map { $0.lowercased() }
            .filter { !$0.isEmpty }
        let query = components.queryItems ?? []
        func values(_ name: String) -> [String] {
            query.filter { $0.name == name }.compactMap { $0.value }.filter { !$0.isEmpty }
        }
        func files() throws -> [URL] {
            let paths = values("file")
            guard !paths.isEmpty else { throw ParseError.missingParameter("file") }
            return paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL }
        }

        guard let route = parts.first else { throw ParseError.unknownRoute("") }
        let rest = Array(parts.dropFirst())

        switch route {
        case "window":
            guard let name = rest.first else { throw ParseError.missingParameter("window action") }
            let raw = configName(name)
            let aliases = ["next_display": "move_to_next_display", "previous_display": "move_to_prev_display",
                           "prev_display": "move_to_prev_display"]
            guard let action = WindowAction(rawValue: aliases[raw] ?? raw) else { throw ParseError.unknownName(name) }
            return .action(.window(action))

        case "strip":
            guard let name = rest.first else { throw ParseError.missingParameter("strip action") }
            let raw = configName(name)
            let aliases = ["overview": "toggle_overview", "pin": "toggle_pin", "float": "toggle_floating",
                           "show_pinned": "recall_pinned"]
            guard let action = StripAction(rawValue: aliases[raw] ?? raw) else { throw ParseError.unknownName(name) }
            return .action(.strip(action))

        case "system":
            guard let name = rest.first else { throw ParseError.missingParameter("system action") }
            guard let action = MouseButtonAction(rawValue: configName(name)), action != .none else {
                throw ParseError.unknownName(name)
            }
            return .action(.system(action))

        case "pause": return .pause
        case "resume": return .resume
        case "toggle-pause": return .action(.pause)
        case "grab-text": return .action(.grabText)

        case "shelf":
            switch rest.first {
            case "toggle"?: return .action(.toggleShelf)
            case "open"?: return .shelfOpen
            case "close"?: return .shelfClose
            case "add"?:
                if let text = values("text").first { return .shelfAddText(text) }
                if let string = values("url").first {
                    guard let link = URL(string: string), link.scheme != nil else { throw ParseError.unknownName(string) }
                    return .shelfAddURL(link)
                }
                return .shelfAddFiles(try files())
            default:
                throw ParseError.unknownRoute("shelf/" + (rest.first ?? ""))
            }

        case "convert":
            guard let name = values("to").first else { throw ParseError.missingParameter("to") }
            let raw = name.lowercased() == "jpeg" ? "jpg" : name.lowercased()
            guard let target = ConvertTarget(rawValue: raw) else { throw ParseError.unknownName(name) }
            return .convert(files: try files(), target: target)

        case "merge":
            let list = try files()
            guard list.count >= 2 else { throw ParseError.missingParameter("a second file") }
            return .merge(list)

        case "settings":
            return .settings(pane: rest.first)

        case "module":
            guard rest.count >= 2 else { throw ParseError.missingParameter("module and on, off or toggle") }
            guard modules.contains(rest[0]) else { throw ParseError.unknownName(rest[0]) }
            guard let change = Switch(rawValue: rest[1]) else { throw ParseError.unknownName(rest[1]) }
            return .module(rest[0], change)

        default:
            throw ParseError.unknownRoute(route)
        }
    }

    /// "left-half" → "left_half".
    private static func configName(_ name: String) -> String {
        name.replacingOccurrences(of: "-", with: "_")
    }

    // MARK: - Making links

    /// The link that runs an action, or nil for actions only a key can do (remaps, tap-or-hold,
    /// pressing a key).
    static func link(for action: BindingAction) -> URL? {
        func linkName(_ raw: String) -> String { raw.replacingOccurrences(of: "_", with: "-") }
        let path: String
        switch action {
        case .window(let window): path = "window/" + linkName(window.rawValue)
        case .strip(let strip): path = "strip/" + linkName(strip.rawValue)
        case .system(let system): path = "system/" + linkName(system.rawValue)
        case .pause: path = "toggle-pause"
        case .toggleShelf: path = "shelf/toggle"
        case .grabText: path = "grab-text"
        case .remap, .keystroke, .tapHold: return nil
        }
        return URL(string: "direttur://" + path)
    }
}

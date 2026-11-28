import AppKit

/// Runs `direttur://` links: from a Terminal (`open "direttur://window/left-half"`), Raycast or Alfred,
/// a Stream Deck, the Shortcuts app's Open URL, or a link in a note.
///
/// Links that only move windows or show things run straight away. Links that read or write files, switch
/// modules, pause Direttur or press keys in the front app ask first, unless that is allowed in General
/// settings (any web page can open a link). No link can run a shell command.
@MainActor
enum LinkRouter {

    static func handle(_ url: URL) {
        let general = PreferencesStore.shared.config.general
        guard general.linksEnabled else {
            Log.links.notice("Ignored a link because links are switched off: \(LinkCommand.loggableRoute(of: url), privacy: .public)")
            return
        }
        // Only the route is logged: the values after "?" can be text or file paths.
        Log.links.notice("Link: \(LinkCommand.loggableRoute(of: url), privacy: .public)")

        let command: LinkCommand
        do {
            command = try LinkCommand.parse(url)
        } catch {
            Log.links.error("Unrecognised link: \(String(describing: error), privacy: .public)")
            Toast.shared.show("Direttur doesn't recognise this link", symbol: "questionmark.circle")
            return
        }
        switch command.safety {
        case .harmless: break
        case .touchesFiles:
            if !general.linksMayUseFiles, !confirm(command) { return }
        case .changesSettings, .sendsInput:
            if !general.linksMayChangeSettings, !confirmChange(command) { return }
        }
        run(command)
    }

    /// Runs a parsed command with no questions asked. Links ask first through `handle`; the Shortcuts actions
    /// (`Direttur/App/Intents`) call this directly, because running a shortcut is the user's own request.
    static func run(_ command: LinkCommand) {
        switch command {
        case .action(let action):
            ActionRunner.runOnMain(action)

        case .pause:
            EventBus.shared.setPaused(true)
        case .resume:
            EventBus.shared.setPaused(false)

        case .shelfOpen:
            if let shelf = ShelfController.current, shelf.model.phase != .tray { shelf.toggle() }
        case .shelfClose:
            ShelfController.current?.close()
        case .shelfAddText(let text):
            if ShelfStore.shared.addText(text) != nil { Toast.shared.show("Added to the shelf", symbol: "tray.and.arrow.down") }
        case .shelfAddURL(let link):
            if ShelfStore.shared.addURL(link) != nil { Toast.shared.show("Added to the shelf", symbol: "tray.and.arrow.down") }
        case .shelfAddFiles(let files):
            let added = files.compactMap { ShelfStore.shared.addFile($0) }.count
            Toast.shared.show(added == 0 ? "Nothing new to add" : (added == 1 ? "Added 1 file to the shelf" : "Added \(added) files to the shelf"),
                              symbol: "tray.and.arrow.down")

        case .convert(let files, let target):
            let existing = files.filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !existing.isEmpty, ConvertTarget.targets(for: existing).contains(target) else {
                Toast.shared.show("These files can't be converted to \(target.label)", symbol: "exclamationmark.triangle.fill")
                return
            }
            ConvertController.current?.run(.convert(target), on: existing)
        case .merge(let files):
            let existing = files.filter { FileManager.default.fileExists(atPath: $0.path) }
            guard FileAction.canMerge(existing) else {
                Toast.shared.show("Merging needs two or more PDFs or images", symbol: "exclamationmark.triangle.fill")
                return
            }
            ConvertController.current?.run(.action(.merge), on: existing)

        case .settings(let pane):
            if let pane { SettingsRouter.shared.open(pane: pane) }
            SettingsWindowController.shared.show()

        case .module(let name, let change):
            // `input` is Keyboard, Mouse and Windows together, like its tile in the menu bar.
            let keyPaths = name == "input"
                ? SettingsView.Tab.input.modules.map(\.enabledKeyPath)
                : moduleSwitch(name).map { [$0] } ?? []
            guard !keyPaths.isEmpty else { return }
            let store = PreferencesStore.shared
            let isOn = keyPaths.contains { store.config[keyPath: $0] }
            let wanted: Bool
            switch change {
            case .on: wanted = true
            case .off: wanted = false
            case .toggle: wanted = !isOn
            }
            guard keyPaths.contains(where: { store.config[keyPath: $0] != wanted }) else { return }
            for keyPath in keyPaths { store.config[keyPath: keyPath] = wanted }
            store.persist()
            Toast.shared.show("\(name.capitalized) \(wanted ? "on" : "off")", symbol: wanted ? "checkmark.circle" : "circle.slash")
        }
    }

    private static func moduleSwitch(_ name: String) -> WritableKeyPath<DiretturConfig, Bool>? {
        switch name {
        case "keyboard": return \DiretturConfig.keyboard.enabled
        case "windows": return \DiretturConfig.windows.enabled
        case "strip": return \DiretturConfig.strip.enabled
        case "shelf": return \DiretturConfig.shelf.enabled
        case "mouse": return \DiretturConfig.mouse.enabled
        case "convert": return \DiretturConfig.convert.enabled
        default: return nil
        }
    }

    /// Asks before a link changes settings or sends input, saying what it would do.
    private static func confirmChange(_ command: LinkCommand) -> Bool {
        let what: String
        switch command {
        case .pause: what = "pause Direttur"
        case .resume: what = "resume Direttur"
        case .action(.pause): what = "pause or resume Direttur"
        case .module(let name, let change):
            what = change == .toggle ? "switch \(name) on or off" : "switch \(name) \(change.rawValue)"
        case .action(.system(let system)): what = "press \(system.displayName) in the app in front"
        default: return true
        }
        let alert = NSAlert()
        alert.messageText = "A link wants to \(what)"
        alert.informativeText = "Allow it only if you started it. Links from Raycast, Stream Deck and scripts can be allowed for good in General settings."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Asks before a link uses files, naming them.
    private static func confirm(_ command: LinkCommand) -> Bool {
        let files: [URL]
        let what: String
        switch command {
        case .shelfAddFiles(let list): files = list; what = "add to the shelf"
        case .convert(let list, let target): files = list; what = "convert to \(target.label)"
        case .merge(let list): files = list; what = "merge into a PDF"
        default: return true
        }
        let names = files.prefix(8).map { $0.path }.joined(separator: "\n")
        let more = files.count > 8 ? "\n…and \(files.count - 8) more" : ""
        let alert = NSAlert()
        alert.messageText = "A link wants to \(what) these files"
        alert.informativeText = names + more + "\n\nAllow it only if you started it."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}

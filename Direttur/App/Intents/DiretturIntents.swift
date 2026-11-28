import AppIntents
import AppKit
import UniformTypeIdentifiers

// App Intents: Direttur's actions in the Shortcuts app and Spotlight.
//
// Every intent runs through the code the shortcuts and `direttur://` links use (`ActionRunner`,
// `LinkRouter.run`, `TextGrabber`, `FileConverter`). They are separate from links: running a shortcut is the
// user's own request, so they never ask for the confirmations links do, and they run whether or not
// "Respond to direttur:// links" is on. Like links, they log the route only, never file paths or text.
// None opens the app (`openAppWhenRun = false`); Direttur is a menu-bar app that is already running, or
// is launched in the background when a shortcut needs it.

// MARK: - Shared pieces

/// What an intent can fail with. Shortcuts shows the message.
enum DiretturIntentError: Error, CustomLocalizedStringResourceConvertible {
    case windowsOff, stripOff, shelfOff
    case nothingToConvert, cannotConvert, cannotMerge, convertFailed
    case grabCancelled, grabNoText, grabNoPermission, grabFailed, grabBusy
    case unreadableFile, emptyInput

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .windowsOff: return "Window shortcuts are switched off in Direttur."
        case .stripOff: return "The strip is switched off in Direttur."
        case .shelfOff: return "The shelf is switched off in Direttur."
        case .nothingToConvert: return "There were no files to work on."
        case .cannotConvert: return "These files can't be converted to that format."
        case .cannotMerge: return "Merging needs two or more PDFs or images."
        case .convertFailed: return "Nothing could be converted."
        case .grabCancelled: return "The screen selection was cancelled."
        case .grabNoText: return "No text was found in the selection."
        case .grabNoPermission: return "Allow Screen Recording for Direttur to read the screen."
        case .grabFailed: return "The screen selection couldn't be read."
        case .grabBusy: return "Direttur is already grabbing text."
        case .unreadableFile: return "A file couldn't be read."
        case .emptyInput: return "There was nothing to add."
        }
    }
}

/// Logging and file helpers shared by the intents.
enum IntentSupport {

    /// Logs the route only (like `LinkCommand.loggableRoute`): never text, URLs or paths.
    static func log(_ route: String) {
        Log.intents.notice("Shortcut: \(route, privacy: .public)")
    }

    /// Local file URLs for the files a shortcut passed in. A file that has only data (no location on disk) is
    /// written to a temporary folder first.
    static func urls(for files: [IntentFile]) throws -> [URL] {
        try files.map { file in
            if let url = file.fileURL { return url }
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("direttur-shortcut-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(file.filename.isEmpty ? "File" : file.filename)
            try file.data.write(to: url)
            return url
        }
    }
}

// MARK: - Actions

struct RunWindowActionIntent: AppIntent {
    static var title: LocalizedStringResource = "Run Window Action"
    static var description = IntentDescription("Moves or resizes the window in front, like a Direttur window shortcut.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Action")
    var action: WindowActionOption

    init() {}
    /// For `DiretturShortcuts`: the synthesized initialiser takes the parameter wrapper, not the value.
    init(action: WindowActionOption) { self.action = action }

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$action) on the front window")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard WindowModule.current != nil else { throw DiretturIntentError.windowsOff }
        IntentSupport.log("window/\(action.rawValue)")
        guard let window = WindowAction(rawValue: action.rawValue) else { return .result() }
        ActionRunner.runOnMain(.window(window))
        return .result()
    }
}

struct RunStripActionIntent: AppIntent {
    static var title: LocalizedStringResource = "Run Strip Action"
    static var description = IntentDescription("Moves along the window strip, or opens the window overview, like a Direttur strip shortcut.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Action")
    var action: StripActionOption

    init() {}
    init(action: StripActionOption) { self.action = action }

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$action) on the strip")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard StripController.current != nil else { throw DiretturIntentError.stripOff }
        IntentSupport.log("strip/\(action.rawValue)")
        guard let strip = StripAction(rawValue: action.rawValue), strip != .swipe else { return .result() }
        ActionRunner.runOnMain(.strip(strip))
        return .result()
    }
}

struct RunSystemActionIntent: AppIntent {
    static var title: LocalizedStringResource = "Run System Action"
    static var description = IntentDescription("Does a built-in action such as Mission Control, Back or Next Space. Copy, Paste, tabs and Back press keys in the app in front.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Action")
    var action: SystemActionOption

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$action)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentSupport.log("system/\(action.rawValue)")
        guard let system = MouseButtonAction(rawValue: action.rawValue), system != .none else { return .result() }
        ActionRunner.runOnMain(.system(system))
        return .result()
    }
}

// MARK: - Pause and modules

enum PauseChoice: String, AppEnum {
    case pause, resume, toggle

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Pause")
    static var caseDisplayRepresentations: [PauseChoice: DisplayRepresentation] = [
        .pause: DisplayRepresentation(title: "Pause"),
        .resume: DisplayRepresentation(title: "Resume"),
        .toggle: DisplayRepresentation(title: "Toggle"),
    ]
}

struct TogglePauseIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause Direttur"
    static var description = IntentDescription("Pauses or resumes all of Direttur's shortcuts, remaps and mouse actions.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Change", default: .toggle)
    var change: PauseChoice

    init() {}
    init(change: PauseChoice) { self.change = change }

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$change) Direttur")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentSupport.log("pause/\(change.rawValue)")
        switch change {
        case .pause: EventBus.shared.setPaused(true)
        case .resume: EventBus.shared.setPaused(false)
        case .toggle: EventBus.shared.togglePaused()
        }
        return .result()
    }
}

/// The modules `direttur://module/...` can switch (`LinkCommand.modules`).
enum ModuleChoice: String, AppEnum {
    case input, keyboard, windows, strip, shelf, mouse, convert

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Module")
    static var caseDisplayRepresentations: [ModuleChoice: DisplayRepresentation] = [
        .input: DisplayRepresentation(title: "Input (Keyboard, Mouse and Windows)"),
        .keyboard: DisplayRepresentation(title: "Keyboard"),
        .windows: DisplayRepresentation(title: "Windows"),
        .strip: DisplayRepresentation(title: "Strip"),
        .shelf: DisplayRepresentation(title: "Shelf"),
        .mouse: DisplayRepresentation(title: "Mouse"),
        .convert: DisplayRepresentation(title: "Convert"),
    ]
}

enum SwitchChoice: String, AppEnum {
    case on, off, toggle

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "State")
    static var caseDisplayRepresentations: [SwitchChoice: DisplayRepresentation] = [
        .on: DisplayRepresentation(title: "On"),
        .off: DisplayRepresentation(title: "Off"),
        .toggle: DisplayRepresentation(title: "Toggle"),
    ]
}

struct SetModuleIntent: AppIntent {
    static var title: LocalizedStringResource = "Switch Module On or Off"
    static var description = IntentDescription("Switches one of Direttur's modules on or off, like direttur://module/…")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Module")
    var module: ModuleChoice

    @Parameter(title: "State", default: .toggle)
    var state: SwitchChoice

    static var parameterSummary: some ParameterSummary {
        Summary("Switch \(\.$module) \(\.$state)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentSupport.log("module/\(module.rawValue)/\(state.rawValue)")
        if let change = LinkCommand.Switch(rawValue: state.rawValue) {
            LinkRouter.run(.module(module.rawValue, change))
        }
        return .result()
    }
}

// MARK: - Grab Text

struct GrabTextIntent: AppIntent {
    static var title: LocalizedStringResource = "Grab Text from Screen"
    static var description = IntentDescription("Shows the crosshair; select part of the screen and get its text (or the contents of a QR code) back. Nothing is copied unless a later step does it.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        IntentSupport.log("grab-text")
        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<TextGrabber.GrabOutcome, Never>) in
            TextGrabber.grabFromScreen(delivering: false) { continuation.resume(returning: $0) }
        }
        switch outcome {
        case .found(.text(let text)), .found(.code(let text)): return .result(value: text)
        case .cancelled: throw DiretturIntentError.grabCancelled
        case .noText: throw DiretturIntentError.grabNoText
        case .noPermission: throw DiretturIntentError.grabNoPermission
        case .failed: throw DiretturIntentError.grabFailed
        case .busy: throw DiretturIntentError.grabBusy
        }
    }
}

// MARK: - Shelf

struct AddToShelfIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Files to Shelf"
    static var description = IntentDescription("Puts files or folders on Direttur's shelf.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Files")
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$files) to the shelf")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentSupport.log("shelf/add (files)")
        guard ShelfController.current != nil else { throw DiretturIntentError.shelfOff }
        let urls = try IntentSupport.urls(for: files)
        guard !urls.isEmpty else { throw DiretturIntentError.emptyInput }
        LinkRouter.run(.shelfAddFiles(urls))
        return .result()
    }
}

struct AddTextToShelfIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Text or Link to Shelf"
    static var description = IntentDescription("Puts text, or a link, on Direttur's shelf.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Text")
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$text) to the shelf")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentSupport.log("shelf/add (text)")
        guard ShelfController.current != nil else { throw DiretturIntentError.shelfOff }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DiretturIntentError.emptyInput }
        // A single web address becomes a link item, anything else is kept as text.
        if !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil {
            LinkRouter.run(.shelfAddURL(url))
        } else {
            LinkRouter.run(.shelfAddText(trimmed))
        }
        return .result()
    }
}

// MARK: - Convert and merge

struct ConvertFilesIntent: AppIntent {
    static var title: LocalizedStringResource = "Convert Files"
    static var description = IntentDescription("Converts images, PDFs, documents, video or audio to another format on this Mac, and returns the new files. Nothing is uploaded.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Files")
    var files: [IntentFile]

    @Parameter(title: "Format")
    var format: ConvertTargetOption

    static var parameterSummary: some ParameterSummary {
        Summary("Convert \(\.$files) to \(\.$format)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        IntentSupport.log("convert/\(format.rawValue)")
        let urls = try IntentSupport.urls(for: files)
        guard !urls.isEmpty else { throw DiretturIntentError.nothingToConvert }
        guard let target = ConvertTarget(rawValue: format.rawValue),
              ConvertTarget.targets(for: urls).contains(target) else { throw DiretturIntentError.cannotConvert }

        var written: [URL] = []
        for url in urls {
            // A file that fails is skipped; the shortcut only fails when nothing came out.
            if let result = try? await FileConverter.convert(url, to: target) { written += result }
        }
        guard !written.isEmpty else { throw DiretturIntentError.convertFailed }
        return .result(value: written.map { IntentFile(fileURL: $0) })
    }
}

struct MergePDFsIntent: AppIntent {
    static var title: LocalizedStringResource = "Merge into PDF"
    static var description = IntentDescription("Joins PDFs and images, in the order given, into one PDF and returns it.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Files")
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Merge \(\.$files) into one PDF")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        IntentSupport.log("merge")
        let urls = try IntentSupport.urls(for: files)
        guard FileAction.canMerge(urls) else { throw DiretturIntentError.cannotMerge }
        let merged = try await Task.detached(priority: .userInitiated) {
            try FileConverter.mergePDF(urls).url
        }.value
        return .result(value: IntentFile(fileURL: merged))
    }
}

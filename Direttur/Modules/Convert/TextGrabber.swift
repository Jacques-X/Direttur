import AppKit
import PDFKit
import Vision

/// Reads text, QR codes and barcodes from the screen or from files, on this Mac, and copies what it
/// finds. A code wins over text: grabbing a QR code copies its contents, such as a link.
enum TextGrabber {

    struct Options: Equatable {
        /// BCP 47 codes ("en-US"). Empty means automatic.
        var languages: [String] = []
        var keepLineBreaks = true

        @MainActor
        static var current: Options {
            let convert = PreferencesStore.shared.config.convert
            return Options(languages: convert.ocrLanguages, keepLineBreaks: convert.ocrKeepLineBreaks)
        }
    }

    enum Found: Equatable {
        case text(String)
        case code(String)
    }

    // MARK: - Reading

    /// What is in the image: the contents of a QR code or barcode if there is one, otherwise the text.
    static func read(_ image: CGImage, options: Options = Options()) throws -> Found? {
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = true
        if options.languages.isEmpty {
            text.automaticallyDetectsLanguage = true
        } else {
            text.recognitionLanguages = options.languages
        }
        let codes = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([codes, text])

        if let payload = (codes.results ?? []).compactMap({ $0.payloadStringValue }).first(where: { !$0.isEmpty }) {
            return .code(payload)
        }
        let lines = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        guard !lines.isEmpty else { return nil }
        return .text(joined(lines, keepLineBreaks: options.keepLineBreaks))
    }

    /// The text of an image or PDF file. A PDF with real text uses it; a scanned one is read page by page.
    static func read(fileAt url: URL, options: Options = Options()) throws -> Found? {
        switch FileFamily.of(url) {
        case .image:
            return try read(try FileConverter.loadImage(url), options: options)
        case .pdf:
            guard let document = PDFDocument(url: url) else { throw ConvertError.unreadable }
            if let string = document.string?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty {
                return .text(string)
            }
            var parts: [String] = []
            for index in 0..<min(document.pageCount, 50) {
                guard let page = document.page(at: index), let image = FileConverter.render(page) else { continue }
                switch try read(image, options: options) {
                case .text(let text)?: parts.append(text)
                case .code(let code)?: parts.append(code)
                case nil: break
                }
            }
            return parts.isEmpty ? nil : .text(parts.joined(separator: "\n\n"))
        default:
            throw ConvertError.unsupported
        }
    }

    /// Lines as they are, or joined into paragraphs: a line ending in a hyphen joins the next without it.
    static func joined(_ lines: [String], keepLineBreaks: Bool) -> String {
        guard !keepLineBreaks else { return lines.joined(separator: "\n") }
        var result = ""
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if result.isEmpty {
                result = trimmed
            } else if result.hasSuffix("-") {
                result.removeLast()
                result += trimmed
            } else {
                result += " " + trimmed
            }
        }
        return result
    }

    // MARK: - From the screen

    @MainActor private static var isGrabbing = false

    /// How a screen grab ended, for callers that want the text itself (the Shortcuts action).
    enum GrabOutcome: Equatable {
        case found(Found)
        /// The crosshair was dismissed without a selection.
        case cancelled
        /// Something was selected but it holds no text or code.
        case noText
        /// Nothing was read and Screen Recording is not allowed, so the capture was only the desktop.
        case noPermission
        /// The capture could not start or the picture could not be read.
        case failed
        /// A grab is already under way.
        case busy
    }

    /// Shows the system's crosshair (as with ⇧⌘4; Space picks a window, Esc cancels) and copies the text
    /// or code in what you select.
    @MainActor
    static func grabFromScreen() {
        grabFromScreen(delivering: true) { _ in }
    }

    /// The same grab, reporting how it ended. With `delivering` the text is also copied and a message is shown, as
    /// for the menu-bar action; without it nothing is copied or shown and the caller decides what to do.
    @MainActor
    static func grabFromScreen(delivering: Bool, completion: @escaping @MainActor (GrabOutcome) -> Void) {
        guard !isGrabbing else {
            completion(.busy)
            return
        }
        // Without Screen Recording the capture only shows the desktop background. Asking is a no-op
        // once it has been answered.
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }

        isGrabbing = true
        let options = Options.current
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("direttur-grab-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", "-t", "png", file.path]
        process.terminationHandler = { _ in
            Task { @MainActor in
                isGrabbing = false
                finishGrab(file, options: options, delivering: delivering, completion: completion)
            }
        }
        do {
            try process.run()
        } catch {
            isGrabbing = false
            if delivering { Toast.shared.show("The screen selection couldn't start", symbol: "exclamationmark.triangle.fill") }
            completion(.failed)
        }
    }

    @MainActor
    private static func finishGrab(_ file: URL, options: Options, delivering: Bool,
                                   completion: @escaping @MainActor (GrabOutcome) -> Void) {
        // No file: the selection was cancelled.
        guard FileManager.default.fileExists(atPath: file.path) else {
            completion(.cancelled)
            return
        }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let image = try? FileConverter.loadImage(file) else {
            if delivering { Toast.shared.show("The selection couldn't be read", symbol: "exclamationmark.triangle.fill") }
            completion(.failed)
            return
        }
        let permitted = CGPreflightScreenCaptureAccess()
        Task.detached(priority: .userInitiated) {
            let found = try? read(image, options: options)
            await MainActor.run {
                if delivering { deliver(found, missingPermission: !permitted) }
                if let found {
                    completion(.found(found))
                } else {
                    completion(permitted ? .noText : .noPermission)
                }
            }
        }
    }

    // MARK: - From files

    /// Copies the text of images and PDFs (the Copy Text action).
    @MainActor
    static func copyText(from urls: [URL]) {
        let options = Options.current
        Toast.shared.show("Reading text…", symbol: "text.viewfinder")
        Task.detached(priority: .userInitiated) {
            var results: [Found] = []
            for url in urls {
                if let found = try? read(fileAt: url, options: options) { results.append(found) }
            }
            let combined: Found?
            if results.count <= 1 {
                combined = results.first
            } else {
                combined = .text(results.map { found -> String in
                    switch found {
                    case .text(let text), .code(let text): return text
                    }
                }.joined(separator: "\n\n"))
            }
            await MainActor.run { deliver(combined) }
        }
    }

    /// Copies the text of an image that has no file (a clipboard history entry).
    @MainActor
    static func copyText(from image: NSImage) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let options = Options.current
        Task.detached(priority: .userInitiated) {
            let found = try? read(cgImage, options: options)
            await MainActor.run { deliver(found) }
        }
    }

    // MARK: - Result

    @MainActor
    static func deliver(_ found: Found?, missingPermission: Bool = false) {
        switch found {
        case .code(let payload)?:
            copy(payload)
            let isLink = URL(string: payload)?.scheme.map { ["http", "https"].contains($0.lowercased()) } ?? false
            Toast.shared.show(isLink ? "Copied the link from the code" : "Copied the code's contents",
                              symbol: "qrcode.viewfinder")
        case .text(let text)?:
            copy(text)
            let words = text.split(whereSeparator: { $0.isWhitespace }).count
            Toast.shared.show(words == 1 ? "Copied 1 word" : "Copied \(words) words", symbol: "text.viewfinder")
        case nil:
            if missingPermission {
                Toast.shared.show("Allow Screen Recording for Direttur to read the screen",
                                  symbol: "exclamationmark.triangle.fill")
            } else {
                Toast.shared.show("No text found", symbol: "text.magnifyingglass")
            }
        }
    }

    private static func copy(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}

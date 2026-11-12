import AppKit
import SwiftUI

/// Settings for drag-to-convert.
struct ConvertConfig: Codable, Equatable {
    /// Holding the modifier while dragging files shows the ring.
    var enabled: Bool = true
    /// "shift" or "control". Option and Command already mean copy and move while dragging in Finder.
    var modifier: String = "shift"
    /// Languages for reading text, as BCP 47 codes ("en-US", "it-IT"). Empty means automatic.
    var ocrLanguages: [String] = []
    /// Keep the lines of recognised text as they are; off joins them into paragraphs.
    var ocrKeepLineBreaks: Bool = true
    /// Put converted and merged files on the shelf too (always, when the conversion started on the shelf).
    var addResultsToShelf: Bool = true

    enum CodingKeys: String, CodingKey {
        case enabled, modifier
        case ocrLanguages = "ocr_languages"
        case ocrKeepLineBreaks = "ocr_keep_line_breaks"
        case addResultsToShelf = "add_results_to_shelf"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        modifier = try c.decodeIfPresent(String.self, forKey: .modifier) ?? "shift"
        ocrLanguages = try c.decodeIfPresent([String].self, forKey: .ocrLanguages) ?? []
        ocrKeepLineBreaks = try c.decodeIfPresent(Bool.self, forKey: .ocrKeepLineBreaks) ?? true
        addResultsToShelf = try c.decodeIfPresent(Bool.self, forKey: .addResultsToShelf) ?? true
    }

    var modifierFlag: NSEvent.ModifierFlags { modifier == "control" ? .control : .shift }
}

/// Drag-to-convert: while you drag files anywhere, pressing Shift brings up a ring of formats around the
/// pointer; drop on one and the converted copy is saved next to the original. Pressing Shift again
/// switches to a ring of actions (compress, strip metadata, and editors for crop, background, redact,
/// annotate and edit).
///
/// It only watches the mouse and modifier keys with global monitors; the event pipeline is not involved.
@MainActor
final class ConvertController {

    static var current: ConvertController?

    private(set) var config: ConvertConfig
    private let model = ConvertRingModel()
    private var panel: ConvertRingPanel?
    private var monitors: [Any] = []
    private var changeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
    private var modifierWasDown = false
    /// While a file drag is under way: polls the modifier (in case the key event isn't delivered
    /// during the drag) and notices the button going up.
    private var dragWatcher: Timer?
    private var hideWork: DispatchWorkItem?
    private var orderOutWork: DispatchWorkItem?
    private var draggedURLs: [URL] = []

    init(config: ConvertConfig) {
        self.config = config
    }

    // MARK: - Lifecycle

    func start() {
        guard config.enabled, monitors.isEmpty else { return }
        func add(_ mask: NSEvent.EventTypeMask, _ handler: @escaping @MainActor () -> Void) {
            if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { _ in
                Task { @MainActor in handler() }
            }) {
                monitors.append(monitor)
            }
        }
        add(.leftMouseDown) { [weak self] in self?.mouseDown() }
        add(.leftMouseDragged) { [weak self] in self?.mouseDragged() }
        add(.flagsChanged) { [weak self] in self?.checkModifier() }
    }

    func stop() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        dragWatcher?.invalidate()
        dragWatcher = nil
        hide()
    }

    func update(config: ConvertConfig) {
        guard config != self.config else { return }
        self.config = config
        stop()
        start()
    }

    // MARK: - Watching drags

    private var isFileDrag: Bool {
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return false }
        let pasteboard = NSPasteboard(name: .drag)
        return pasteboard.changeCount != changeCountAtMouseDown
            && (pasteboard.types ?? []).contains(.fileURL)
    }

    private func mouseDown() {
        changeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
        modifierWasDown = NSEvent.modifierFlags.contains(config.modifierFlag)
    }

    private func mouseDragged() {
        guard dragWatcher == nil, isFileDrag else {
            checkModifier()
            return
        }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.watchDrag() }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragWatcher = timer
        checkModifier()
    }

    private func watchDrag() {
        if NSEvent.pressedMouseButtons & 1 == 0 {
            dragWatcher?.invalidate()
            dragWatcher = nil
            // Give a drop on the ring a moment to arrive before the ring goes away.
            hideSoon()
            return
        }
        checkModifier()
    }

    /// Acts on the modifier going down: shows the ring during a file drag, or switches its page.
    private func checkModifier() {
        let down = NSEvent.modifierFlags.contains(config.modifierFlag)
        defer { modifierWasDown = down }
        guard down, !modifierWasDown else { return }
        if panel?.isVisible == true {
            model.togglePage()
            return
        }
        guard !EventBus.shared.isPaused, isFileDrag else { return }
        let urls = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return }
        show(for: urls)
    }

    // MARK: - The ring

    private func show(for urls: [URL]) {
        let targets = ConvertTarget.targets(for: urls)
        let actions = FileAction.actions(for: urls)
        guard !targets.isEmpty || !actions.isEmpty else {
            Toast.shared.show("Nothing to convert this into", symbol: "questionmark.circle")
            return
        }
        draggedURLs = urls
        model.convertItems = targets.map { .init(id: $0.rawValue, title: $0.label, symbol: nil, choice: .convert($0)) }
        model.actionItems = actions.map { .init(id: $0.rawValue, title: $0.label, symbol: $0.symbol, choice: .action($0)) }
        model.page = targets.isEmpty ? .actions : .convert
        model.hovered = nil
        model.sizeText = ConvertOutput.sizeText(for: urls)

        let panel = ensurePanel()
        let mouse = NSEvent.mouseLocation
        let size = RingGeometry.size
        var frame = CGRect(x: mouse.x - size / 2, y: mouse.y - size / 2, width: size, height: size)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            let area = screen.visibleFrame
            frame.origin.x = min(max(frame.minX, area.minX), area.maxX - size)
            frame.origin.y = min(max(frame.minY, area.minY), area.maxY - size)
        }
        hideWork?.cancel()
        orderOutWork?.cancel()
        orderOutWork = nil
        // Starts small and turned back, then blooms open. Showing it again while it is still on screen
        // (pressing the key again) carries on from where it is.
        if !panel.isVisible { Motion.instantly { model.presented = false } }
        panel.setFrame(frame, display: false)
        panel.alphaValue = 1
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
        // One frame later, so the closed state is drawn before it opens.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self, self.orderOutWork == nil, self.panel?.isVisible == true else { return }
            withAnimation(Motion.open) { self.model.presented = true }
        }
    }

    private func ensurePanel() -> ConvertRingPanel {
        if let panel { return panel }
        let panel = ConvertRingPanel(model: model)
        panel.dropView.onHover = { [weak self] point in
            guard let self else { return false }
            guard let point else {
                self.model.hovered = nil
                return false
            }
            let center = CGPoint(x: RingGeometry.size / 2, y: RingGeometry.size / 2)
            let index = RingGeometry.index(at: point, center: center, count: self.model.items.count)
            self.model.hovered = index
            return index != nil
        }
        panel.dropView.onDrop = { [weak self] urls, point in
            guard let self else { return false }
            let center = CGPoint(x: RingGeometry.size / 2, y: RingGeometry.size / 2)
            let items = self.model.items
            guard let index = RingGeometry.index(at: point, center: center, count: items.count) else { return false }
            let choice = items[index].choice
            let files = urls.isEmpty ? self.draggedURLs : urls
            self.hide()
            self.run(choice, on: files)
            return true
        }
        self.panel = panel
        return panel
    }

    private func hideSoon() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func hide() {
        hideWork?.cancel()
        hideWork = nil
        model.hovered = nil
        guard let panel, panel.isVisible, orderOutWork == nil else { return }
        // It stops taking drops at once and shrinks back to the pointer.
        panel.ignoresMouseEvents = true
        withAnimation(Motion.close) { model.presented = false }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.orderOutWork = nil
            if !self.model.presented { self.panel?.orderOut(nil) }
        }
        orderOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    // MARK: - Doing it

    /// Runs a ring choice on files. The files it saves go to `onWritten` (main thread) when given;
    /// otherwise they are added to the shelf if the setting is on.
    func run(_ choice: ConvertRingModel.Choice, on urls: [URL], onWritten: (@MainActor ([URL]) -> Void)? = nil) {
        let addToShelf = config.addResultsToShelf
        let delivered: @MainActor ([URL]) -> Void = { files in
            guard !files.isEmpty else { return }
            if let onWritten {
                onWritten(files)
            } else if addToShelf {
                ShelfController.current?.addResults(files, after: urls)
            }
        }
        switch choice {
        case .convert(let target):
            Toast.shared.show("Converting to \(target.label)…", symbol: "arrow.triangle.2.circlepath")
            Task.detached(priority: .userInitiated) {
                let files = await Self.perform(on: urls) { try await FileConverter.convert($0, to: target) }
                await MainActor.run { delivered(files) }
            }
        case .action(.merge):
            MergeWindow.open(urls) { merged in delivered([merged]) }
        case .action(.copyText):
            TextGrabber.copyText(from: urls)
        case .action(let action) where action.opensEditor:
            guard let url = urls.first else { return }
            ImageEditorWindow.open(action, for: url)
        case .action(let action):
            Toast.shared.show(action == .compress ? "Compressing…" : "Removing metadata…", symbol: action.symbol)
            Task.detached(priority: .userInitiated) {
                let files = await Self.perform(on: urls) { url in
                    if action == .compress { return [try await FileConverter.compress(url)] }
                    return [try await FileConverter.stripMetadata(url)]
                }
                await MainActor.run { delivered(files) }
            }
        }
    }

    /// Runs `work` on each file and reports the result in a brief message.
    @discardableResult
    nonisolated private static func perform(on urls: [URL], _ work: (URL) async throws -> [URL]) async -> [URL] {
        var written: [URL] = []
        var failure: String?
        for url in urls {
            do {
                written += try await work(url)
            } catch {
                failure = error.localizedDescription
                Log.windows.error("Convert failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        if written.count == 1, failure == nil {
            Toast.shared.show("Saved \(written[0].lastPathComponent)", symbol: "checkmark.circle.fill")
        } else if !written.isEmpty {
            Toast.shared.show("Saved \(written.count) files" + (failure == nil ? "" : " (some failed)"), symbol: "checkmark.circle.fill")
        } else {
            Toast.shared.show(failure ?? "Nothing was converted", symbol: "exclamationmark.triangle.fill")
        }
        return written
    }
}

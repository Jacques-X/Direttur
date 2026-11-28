import AppKit
import Combine
import Quartz
import SwiftTerm
import SwiftUI
import UniformTypeIdentifiers

/// Supplies the file for Quick Look. A plain object so the Quick Look panel can call it from any isolation.
final class ShelfPreviewSource: NSObject, QLPreviewPanelDataSource {
    var urls: [URL] = []

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        urls[index] as NSURL
    }
}

/// Owns the shelf's window and watches the mouse. It opens the tray when a droppable drag nears the top-centre of a
/// display, or when the tab is clicked or hovered, or from the shortcut and the menu bar popover.
@MainActor
final class ShelfController {

    static var current: ShelfController?

    enum Trigger { case drag, hover, click, shortcut }

    let store: ShelfStore
    let model = ShelfModel()
    private(set) var config: ShelfConfig

    private var panel: ShelfPanel?
    private var monitors: [Any] = []
    private var detector = DragSessionDetector()
    private var storeObserver: AnyCancellable?
    private var screenObserver: NSObjectProtocol?
    private var pauseObserver: NSObjectProtocol?
    /// Watches for the pointer entering or leaving the tab (tray closed) or leaving the tray (opened by hover),
    /// on the input thread, so pointer moves elsewhere don't wake the main thread.
    private lazy var hoverWatcher = ShelfHoverWatcher { [weak self] in
        Task { @MainActor in self?.handleMouseMoved() }
    }
    private var hoverTimer: Timer?
    private var closeTimer: Timer?
    private var buttonWatcher: Timer?
    private var dragOutID: UUID?
    /// Dragging several selected items: the item pressed (while the button is down), where, the monitor
    /// that watches for the drag to start, and the source of the running session.
    private var multiDragPressID: UUID?
    private var multiDragStart: CGPoint = .zero
    private var multiDragMonitor: Any?
    private var multiDragSource: ShelfMultiDragSource?
    private var openedBy: Trigger?
    private var activeScreen: NSScreen?
    private var layoutGeneration = 0
    private var resizeGeneration = 0
    /// True while the tray folds back into the notch. The window keeps the tray's size until it is done.
    private var isClosing = false
    /// A click outside the open tray: close it when the button comes up, unless a drag starts.
    private var closeOnRelease = false
    private var isRunning = false
    private var didApplyLaunchRetention = false
    private let previewSource = ShelfPreviewSource()
    /// The shell behind the Terminal tab (started the first time the tab is shown).
    let terminal = ShelfTerminal()
    /// The tab the tray opened on last time; hover, click and the shortcut reopen it.
    private var lastMode: ShelfModel.Mode = .files
    /// The last things copied (the Clipboard tab), and new screenshots coming onto the shelf.
    let clipboard = ClipboardHistory()
    private let screenshots = ScreenshotWatcher()
    private var clipboardObserver: AnyCancellable?

    init(store: ShelfStore? = nil, config: ShelfConfig) {
        self.store = store ?? .shared
        self.config = config
    }

    // MARK: - Lifecycle

    func start() {
        guard config.enabled, !isRunning else { return }
        isRunning = true
        model.terminalEnabled = config.terminalEnabled
        model.terminalBookmarks = config.terminalBookmarks
        terminal.onTitleChange = { [weak self] title in self?.model.terminalTitle = title }
        screenshots.onScreenshot = { [weak self] url in self?.screenshotTaken(url) }
        clipboardObserver = clipboard.$entries
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.model.mode == .clipboard else { return }
                self.relayout()
            }
        applyBackgroundFeatures()
        store.applyRetention(config.retention, atLaunch: !didApplyLaunchRetention)
        didApplyLaunchRetention = true
        installMonitors()
        pauseObserver = NotificationCenter.default.addObserver(
            forName: .inputPauseChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshHoverZones() }
        }
        refreshHoverZones()
        storeObserver = store.$items
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.itemsChanged() }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.relayout() }
        }
        refreshTab()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        removeMonitors()
        hoverWatcher.apply(nil)
        if let pauseObserver { NotificationCenter.default.removeObserver(pauseObserver) }
        pauseObserver = nil
        storeObserver = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        hoverTimer?.invalidate(); hoverTimer = nil
        closeTimer?.invalidate(); closeTimer = nil
        buttonWatcher?.invalidate(); buttonWatcher = nil
        layoutGeneration += 1
        openedBy = nil
        isClosing = false
        model.phase = .hidden
        panel?.acceptsKeyboard = false
        panel?.orderOut(nil)
        terminal.terminate()
        clipboard.stop()
        screenshots.stop()
        clipboardObserver = nil
    }

    /// Clipboard history and screenshot watching run whenever the shelf is on, not only while it is open.
    private func applyBackgroundFeatures() {
        model.clipboardEnabled = config.clipboardHistory
        clipboard.limit = max(5, config.clipboardHistoryLimit)
        if config.clipboardHistory {
            clipboard.start()
        } else {
            clipboard.stop()
            clipboard.clear()
        }
        if config.screenshotsToShelf { screenshots.start() } else { screenshots.stop() }
    }

    private func screenshotTaken(_ url: URL) {
        guard store.addFile(url) != nil else { return }
        Toast.shared.show("Screenshot added to the shelf", symbol: "camera.viewfinder")
    }

    func update(config: ShelfConfig) {
        self.config = config
        guard config.enabled else {
            stop()
            return
        }
        if !isRunning {
            start()
            return
        }
        store.applyRetention(config.retention, atLaunch: false)
        model.terminalEnabled = config.terminalEnabled
        model.terminalBookmarks = config.terminalBookmarks
        if !config.terminalEnabled {
            if model.mode == .terminal { setMode(.files) }
            if lastMode == .terminal { lastMode = .files }
            terminal.terminate()
        }
        applyBackgroundFeatures()
        if !config.clipboardHistory {
            if model.mode == .clipboard { setMode(.files) }
            if lastMode == .clipboard { lastMode = .files }
        }
        removeMonitors()
        installMonitors()
        refreshHoverZones()
        if model.phase == .tray { relayout() } else { refreshTab() }
    }

    // MARK: - Mouse monitoring

    private func installMonitors() {
        func add(_ mask: NSEvent.EventTypeMask, _ handler: @escaping (NSEvent) -> Void) {
            if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) {
                monitors.append(monitor)
            }
        }
        add(.leftMouseDown) { [weak self] _ in self?.handleMouseDown() }
        add(.leftMouseUp) { [weak self] _ in self?.handleMouseUp() }
        // Drags are always watched (only while the button is down, so it costs nothing otherwise): a
        // drag that starts outside the open tray must not close it, so a file can be dropped into it.
        add(.leftMouseDragged) { [weak self] _ in self?.handleMouseDragged() }
        // Pointer moves are not watched here: `hoverWatcher` does that on the input thread.
    }

    /// Hot rectangles for the hover watcher, in CG global coordinates (top-left origin), or nil when hovering
    /// is not wanted (trigger off, shelf off, paused, no display enabled).
    ///
    /// Tray closed: the tab of every enabled display (the area `ShelfLayout.isOnTab` accepts). Tray open and
    /// opened by hover (not the terminal): the tray with its exit margin. Otherwise the tray stays open
    /// until clicked away, but any pointer move still cancels a pending close, so no rectangles: the watcher
    /// reports the first move only.
    private func currentHoverZones() -> ShelfHoverZones? {
        guard isRunning, config.enabled, config.hoverTrigger, !isPaused else { return nil }
        if model.phase == .tray {
            guard openedBy == .hover, model.mode != .terminal, let tray = currentTrayFrame else {
                return ShelfHoverZones(rects: [])
            }
            let area = tray.insetBy(dx: -ShelfLayout.trayMargin, dy: -ShelfLayout.trayMargin)
            return ShelfHoverZones(rects: [ScreenHelper.quartzToAX(rect: area)])
        }
        let rects = NSScreen.screens.filter(isEnabled).map { screen -> CGRect in
            let tab = NotchGeometry.tab(for: screen)
            // The same area as `ShelfLayout.isOnTab`: 4 points of slack at the sides and above.
            let area = CGRect(x: tab.minX - 4, y: tab.minY, width: tab.width + 8, height: tab.height + 4)
            return ScreenHelper.quartzToAX(rect: area)
        }
        return rects.isEmpty ? nil : ShelfHoverZones(rects: rects)
    }

    /// Publishes the current hover zones. Call whenever the tray opens, closes or resizes, or the displays,
    /// settings or pause state change.
    private func refreshHoverZones() {
        hoverWatcher.apply(currentHoverZones())
    }

    private func removeMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
    }

    private var isPaused: Bool { EventBus.shared.isPaused }

    private func handleMouseDown() {
        detector.mouseDown(changeCount: NSPasteboard(name: .drag).changeCount)
        guard !isPaused else { return }
        // Global monitors never see clicks inside the shelf's own window, so this is a click elsewhere.
        // It closes the tray when the button comes up, unless it turns into a drag of something the
        // tray can take (a file on its way to the terminal or the shelf).
        if model.phase == .tray {
            closeOnRelease = true
            return
        }
        let point = NSEvent.mouseLocation
        if config.clickTrigger, let screen = enabledScreen(containing: point),
           ShelfLayout.isOnTab(point, tab: NotchGeometry.tab(for: screen)) {
            open(on: screen, by: .click)
        }
    }

    private func handleMouseUp() {
        detector.mouseUp()
        if closeOnRelease {
            closeOnRelease = false
            close()
        }
    }

    private func handleMouseDragged() {
        guard !isPaused else { return }
        let drag = DragPasteboard.current()
        detector.mouseDragged(changeCount: drag.changeCount, hasDroppableContent: drag.hasDroppableContent)
        guard detector.isActive else { return }
        // Dragging something droppable: the click that started it doesn't close the open tray.
        closeOnRelease = false
        // While the terminal is showing, a drag is headed for it; the tray stays put.
        guard config.dragTrigger, model.mode != .terminal || model.phase != .tray else { return }
        let point = NSEvent.mouseLocation
        if let screen = enabledScreen(containing: point),
           ShelfLayout.isNearTab(point, tab: NotchGeometry.tab(for: screen), screenFrame: screen.frame) {
            if model.phase != .tray { open(on: screen, by: .drag) }
            closeTimer?.invalidate(); closeTimer = nil
        } else if openedBy == .drag, model.phase == .tray, let tray = currentTrayFrame,
                  !ShelfLayout.isInsideTray(point, tray: tray, margin: 30) {
            close()
        }
    }

    /// Runs when the pointer entered or left a hover zone (see `currentHoverZones`), not on every move.
    private func handleMouseMoved() {
        guard !isPaused else { return }
        let point = NSEvent.mouseLocation
        // This runs on every pointer movement anywhere, so leave as early as possible: with the tray
        // closed, only the top strip of a display (where the notch is) matters.
        if model.phase != .tray, hoverTimer == nil, !Self.isNearTopEdge(point) { return }
        if model.phase == .tray {
            // The terminal stays open while you type elsewhere on screen; a click outside closes it.
            if openedBy == .hover, model.mode != .terminal, let tray = currentTrayFrame,
               !ShelfLayout.isInsideTray(point, tray: tray) {
                scheduleClose(after: 0.35)
            } else {
                closeTimer?.invalidate(); closeTimer = nil
            }
            return
        }
        if let screen = enabledScreen(containing: point),
           ShelfLayout.isOnTab(point, tab: NotchGeometry.tab(for: screen)) {
            if hoverTimer == nil {
                let delay = Double(config.hoverDelayMs) / 1000
                hoverTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                    Task { @MainActor in self?.hoverElapsed() }
                }
            }
        } else {
            hoverTimer?.invalidate()
            hoverTimer = nil
        }
    }

    /// Cheap check: is the pointer within the top 40 points of whichever display it is on?
    private static func isNearTopEdge(_ point: CGPoint) -> Bool {
        for screen in NSScreen.screens where ShelfLayout.containsInclusive(screen.frame, point) {
            return point.y >= screen.frame.maxY - 40
        }
        return false
    }

    private func hoverElapsed() {
        hoverTimer = nil
        let point = NSEvent.mouseLocation
        guard model.phase != .tray, !isPaused, let screen = enabledScreen(containing: point),
              ShelfLayout.isOnTab(point, tab: NotchGeometry.tab(for: screen)) else { return }
        open(on: screen, by: .hover)
    }

    // MARK: - Screens

    private func isEnabled(_ screen: NSScreen) -> Bool {
        !config.disabledDisplays.contains(StripDisplays.id(for: screen))
    }

    private func enabledScreen(containing point: CGPoint) -> NSScreen? {
        guard let screen = NotchGeometry.screenContaining(point), isEnabled(screen) else { return nil }
        return screen
    }

    private func primaryEnabledScreen() -> NSScreen? {
        if let main = NSScreen.main, isEnabled(main) { return main }
        return NSScreen.screens.first(where: isEnabled)
    }

    private var currentTrayFrame: CGRect? {
        guard let screen = activeScreen else { return nil }
        return trayFrame(on: screen)
    }

    /// The open tray on a display, sized for the tab that is showing.
    private func trayFrame(on screen: NSScreen) -> CGRect {
        let tab = NotchGeometry.tab(for: screen)
        let inset = Self.headerInset(on: screen)
        switch model.mode {
        case .terminal:
            return ShelfLayout.terminalTrayFrame(tab: tab, screenFrame: screen.frame, headerInset: inset)
        case .clipboard:
            return ShelfLayout.trayFrame(tab: tab, screenFrame: screen.frame, itemCount: clipboard.entries.count,
                                         headerInset: inset)
        case .files:
            return ShelfLayout.trayFrame(tab: tab, screenFrame: screen.frame, itemCount: store.items.count,
                                         headerInset: inset)
        }
    }

    /// Room above the header, except where it sits level with a hardware notch.
    private static func headerInset(on screen: NSScreen) -> CGFloat {
        screen.safeAreaInsets.top > 0 ? 0 : ShelfLayout.headerTopInset
    }

    // MARK: - Files and Terminal tabs

    /// Switches the open tray between Files and Terminal.
    func setMode(_ mode: ShelfModel.Mode) {
        let mode = available(mode)
        guard model.mode != mode else { return }
        lastMode = mode
        model.selection = []
        // The tray grows or shrinks out from the notch, like when it opens, while the tabs crossfade.
        withAnimation(Motion.resize) { model.mode = mode }
        relayout()
        if mode == .terminal {
            revealTerminal(after: Motion.settleTime + 0.08)
        } else {
            hideTerminal()
            releaseKeyboard()
        }
    }

    /// `mode`, or Files if that tab is switched off.
    private func available(_ mode: ShelfModel.Mode) -> ShelfModel.Mode {
        switch mode {
        case .terminal where !config.terminalEnabled, .clipboard where !config.clipboardHistory: return .files
        default: return mode
        }
    }

    /// Something dropped on the Terminal tab: files and folders become their paths at the prompt
    /// (a folder on its own becomes `cd` into it), text is typed in as is.
    func dropIntoTerminal(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        if fileProviders.isEmpty {
            guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return false }
            _ = provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
                guard let text = (object as? NSString).map({ $0 as String }) else { return }
                Task { @MainActor in self?.terminal.insert(text: text) }
            }
            return true
        }
        Task { @MainActor [weak self] in
            var urls: [URL] = []
            for provider in fileProviders {
                if let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil),
                   let url = ShelfIngest.url(from: item) {
                    urls.append(url)
                }
            }
            self?.terminal.insert(urls)
            self?.focusTerminal()
        }
        return true
    }

    // MARK: - Terminal bookmarks

    /// A click on a bookmark: the shell goes to that folder.
    func openBookmark(_ bookmark: TerminalBookmark) {
        switch terminal.changeDirectory(to: bookmark.path) {
        case .changed: focusTerminal()
        case .busy: Toast.shared.show("A program is running in the terminal", symbol: "terminal")
        case .missing: Toast.shared.show("\(bookmark.name) is no longer there", symbol: "questionmark.folder")
        }
    }

    /// The + button: saves the folder the shell is in.
    func bookmarkCurrentDirectory() {
        guard let path = terminal.currentDirectory else {
            Toast.shared.show("Couldn't tell which folder the terminal is in", symbol: "questionmark.folder")
            return
        }
        addBookmark(path: path)
    }

    func addBookmark(path: String) {
        let standard = (path as NSString).standardizingPath
        let prefs = PreferencesStore.shared
        guard !prefs.config.shelf.terminalBookmarks.contains(where: { $0.path == standard }) else {
            Toast.shared.show("Already saved", symbol: "bookmark")
            return
        }
        prefs.config.shelf.terminalBookmarks.append(
            TerminalBookmark(name: TerminalBookmark.defaultName(for: standard), path: standard))
        prefs.persist()
        Toast.shared.show("Saved \(TerminalBookmark.defaultName(for: standard))", symbol: "bookmark.fill")
    }

    func removeBookmark(_ bookmark: TerminalBookmark) {
        let prefs = PreferencesStore.shared
        prefs.config.shelf.terminalBookmarks.removeAll { $0.id == bookmark.id }
        prefs.persist()
    }

    func revealBookmark(_ bookmark: TerminalBookmark) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: bookmark.path)])
    }

    /// The restart button on the Terminal tab.
    func restartTerminal() {
        terminal.restart()
        focusTerminal()
    }

    // MARK: - Clipboard tab

    func copyFromHistory(_ entry: ClipboardEntry) {
        clipboard.copy(entry)
        Toast.shared.show("Copied", symbol: "doc.on.doc")
    }

    func addToShelf(_ entry: ClipboardEntry) {
        switch entry.kind {
        case .text: store.addText(entry.text ?? "")
        case .url: if let url = entry.url { store.addURL(url) }
        case .files: for url in entry.fileURLs { store.addFile(url) }
        case .image: if let png = entry.imageData { store.addImage(pngData: png) }
        }
    }

    private var terminalRevealGeneration = 0

    /// Puts the live terminal into the Terminal tab once the tray has (nearly) finished growing, and
    /// fades it in. It is an AppKit view: shown straight away it appeared at full size in the middle
    /// of the animation, because SwiftUI cannot clip it to the growing tray. It also has to wait for
    /// the tray to stop sliding sideways (and for `relayout` to snap the window to its final frame):
    /// an AppKit view doesn't follow SwiftUI's animated offset, so showing it earlier made it jump left.
    private func revealTerminal(after delay: TimeInterval) {
        terminal.startIfNeeded()
        terminalRevealGeneration += 1
        let generation = terminalRevealGeneration
        Motion.instantly { model.terminalReady = false }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((Motion.reduceMotion ? 0.02 : delay) * 1_000_000_000))
            guard let self, self.terminalRevealGeneration == generation,
                  self.model.phase == .tray, self.model.mode == .terminal else { return }
            let view = self.terminal.view
            view.alphaValue = 0
            Motion.instantly { self.model.terminalReady = true }
            // One frame later, once SwiftUI has put the view in place.
            try? await Task.sleep(nanoseconds: 20_000_000)
            guard self.terminalRevealGeneration == generation else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = Motion.reduceMotion ? 0.08 : 0.18
                context.timingFunction = Motion.easeOutCurve
                view.animator().alphaValue = 1
            }, completionHandler: nil)
            self.focusTerminal()
        }
    }

    /// Takes the live terminal out of the tab at once, before the tray shrinks.
    private func hideTerminal() {
        terminalRevealGeneration += 1
        Motion.instantly { model.terminalReady = false }
        terminal.view.alphaValue = 1
    }

    /// Starts the shell if needed and gives it the keyboard, once SwiftUI has put it on screen.
    private func focusTerminal() {
        terminal.startIfNeeded()
        let generation = layoutGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard let self, self.layoutGeneration == generation, self.model.phase == .tray,
                  self.model.mode == .terminal, let panel = self.panel else { return }
            panel.acceptsKeyboard = true
            panel.makeKey()
            panel.makeFirstResponder(self.terminal.view)
        }
    }

    /// Gives the keyboard back to the app you were using.
    private func releaseKeyboard() {
        guard let panel else { return }
        let hadKeyboard = panel.isKeyWindow
        panel.acceptsKeyboard = false
        guard hadKeyboard else { return }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            front.activate(options: [])
        }
    }

    // MARK: - Opening and closing

    /// Opens or closes the tray on the display the pointer is on.
    func toggle() {
        guard config.enabled else { return }
        if model.phase == .tray {
            close()
            return
        }
        if let screen = enabledScreen(containing: NSEvent.mouseLocation) ?? primaryEnabledScreen() {
            open(on: screen, by: .shortcut)
        }
    }

    func open(on screen: NSScreen, by trigger: Trigger) {
        guard config.enabled else { return }
        closeTimer?.invalidate(); closeTimer = nil
        hoverTimer?.invalidate(); hoverTimer = nil
        store.applyRetention(config.retention, atLaunch: false)

        activeScreen = screen
        openedBy = trigger
        isClosing = false
        // A drag always opens Files (to drop into); otherwise the tab you used last.
        model.mode = trigger == .drag ? .files : available(lastMode)
        let tab = NotchGeometry.tab(for: screen)
        let tray = trayFrame(on: screen)
        let window = tray.union(tab)
        resizeGeneration += 1

        // Size everything for the tray before anything moves, with the tab still drawn where it is.
        let panel = ensurePanel()
        Motion.instantly {
            model.tabSize = tab.size
            model.trayWidth = tray.width
            model.trayHeight = tray.height
            model.offsetX = tab.midX - window.midX
            model.dropTargeted = false
            if model.phase == .hidden { model.showsCount = false }
            model.usesGlass = Self.usesGlass(on: screen)
            model.headerInset = Self.headerInset(on: screen)
        }
        Self.resize(panel, to: window)
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()

        layoutGeneration += 1
        let generation = layoutGeneration
        // Draw the tab first, then grow it, so the tray opens out of the notch.
        let needsDelay = model.phase == .hidden
        if needsDelay { withAnimation(Motion.quick) { model.phase = .tab } }
        Task { @MainActor [weak self] in
            if needsDelay { try? await Task.sleep(nanoseconds: 30_000_000) }
            guard let self, self.layoutGeneration == generation else { return }
            withAnimation(Motion.open) {
                self.model.phase = .tray
                self.model.offsetX = tray.midX - window.midX
            }
            self.refreshHoverZones()
            if self.model.mode == .terminal { self.revealTerminal(after: Motion.settleTime) }
        }

        if trigger == .drag { watchForButtonRelease() }
        refreshHoverZones()
    }

    func close() {
        guard model.phase == .tray else { return }
        closeTimer?.invalidate(); closeTimer = nil
        buttonWatcher?.invalidate(); buttonWatcher = nil
        openedBy = nil
        layoutGeneration += 1
        let generation = layoutGeneration
        releaseKeyboard()
        // The live terminal can't be clipped to the folding tray, so it leaves first.
        hideTerminal()
        panel?.ignoresMouseEvents = true
        resizeGeneration += 1
        isClosing = true
        model.selection = []
        let keepsTab = config.showCountBadge && !store.items.isEmpty
        let tabCenter = activeScreen.map { NotchGeometry.tab(for: $0).midX }
        // The reverse of opening: the content fades, the tray folds back into the notch, and then the
        // tab goes too unless it shows the item count.
        withAnimation(Motion.close) {
            model.phase = .tab
            model.showsCount = keepsTab
            if let tabCenter, let panel { model.offsetX = tabCenter - panel.frame.midX }
            model.dropTargeted = false
        }
        refreshHoverZones()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, self.layoutGeneration == generation else { return }
            if !keepsTab {
                withAnimation(Motion.quick) { self.model.phase = .hidden }
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard self.layoutGeneration == generation else { return }
            }
            self.settleAfterClose()
        }
    }

    private func scheduleClose(after seconds: TimeInterval) {
        closeTimer?.invalidate()
        closeTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
    }

    /// Once a drag that opened the tray ends, give the drop a moment to land, then tuck the tray away.
    private func watchForButtonRelease() {
        buttonWatcher?.invalidate()
        buttonWatcher = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                if NSEvent.pressedMouseButtons & 1 == 0 {
                    timer.invalidate()
                    self.buttonWatcher = nil
                    if self.openedBy == .drag {
                        self.scheduleClose(after: 1.2)
                        self.hoverWatcher.rearm()   // a pointer move cancels this close
                    }
                }
            }
        }
    }

    // MARK: - Layout

    /// After the tray has closed: shrink the window to the tab, or take it off screen.
    private func settleAfterClose() {
        isClosing = false
        defer { refreshTab() }   // items may have come or gone while it was closing
        guard model.phase != .tray, let panel else { return }
        if panel.isKeyWindow {
            // Still holding the keyboard (the terminal had it): hand it back by re-showing the panel.
            panel.acceptsKeyboard = false
            panel.orderOut(nil)
            if model.phase == .tab { panel.orderFrontRegardless() }
        }
        if model.phase == .tab, let screen = activeScreen ?? primaryEnabledScreen() {
            let tab = NotchGeometry.tab(for: screen)
            Motion.instantly {
                model.tabSize = tab.size
                model.offsetX = 0
            }
            Self.resize(panel, to: tab)
            panel.ignoresMouseEvents = true
        } else {
            panel.orderOut(nil)
        }
    }

    private func itemsChanged() {
        if model.phase == .tray { relayout() } else { refreshTab() }
    }

    /// Re-measures the open tray (items were added or removed, or the displays changed).
    private func relayout() {
        refreshHoverZones()
        guard model.phase == .tray, let screen = activeScreen, NSScreen.screens.contains(screen) else {
            refreshTab()
            return
        }
        let tab = NotchGeometry.tab(for: screen)
        let tray = trayFrame(on: screen)
        guard let panel else { return }
        // The tray grows and shrinks with a spring, out from the notch like when it opens. The window
        // must stay big enough for the whole animation: grow it now (without redrawing in the middle of
        // the change), and shrink it once the spring has settled.
        let window = panel.frame.union(tray)
        resizeGeneration += 1
        let generation = resizeGeneration
        Self.resize(panel, to: window)
        withAnimation(Motion.resize) {
            model.tabSize = tab.size
            model.trayWidth = tray.width
            model.trayHeight = tray.height
            model.offsetX = tray.midX - window.midX
            model.headerInset = Self.headerInset(on: screen)
        }
        guard window != tray else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Motion.settleTime * 1_000_000_000))
            guard let self, self.resizeGeneration == generation, self.model.phase == .tray,
                  let panel = self.panel else { return }
            Motion.instantly { self.model.offsetX = 0 }
            Self.resize(panel, to: tray)
        }
    }

    /// Shows or hides the small count tab while the tray is closed.
    private func refreshTab() {
        refreshHoverZones()
        guard isRunning, model.phase != .tray, !isClosing else { return }
        if let activeScreen, !NSScreen.screens.contains(activeScreen) { self.activeScreen = nil }
        let wanted = config.showCountBadge && !store.items.isEmpty
        if wanted, let screen = activeScreen ?? primaryEnabledScreen() {
            activeScreen = screen
            let tab = NotchGeometry.tab(for: screen)
            let panel = ensurePanel()
            Motion.instantly {
                model.tabSize = tab.size
                model.offsetX = 0
                model.usesGlass = Self.usesGlass(on: screen)
            }
            Self.resize(panel, to: tab)
            panel.ignoresMouseEvents = true
            panel.orderFrontRegardless()
            if !model.showsCount { withAnimation(Motion.quick) { model.showsCount = true } }
            if model.phase != .tab { withAnimation(Motion.quick) { model.phase = .tab } }
        } else if model.phase == .tab {
            withAnimation(Motion.close) { model.phase = .hidden }
            layoutGeneration += 1
            let generation = layoutGeneration
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Motion.settleTime * 1_000_000_000))
                guard let self, self.layoutGeneration == generation, self.model.phase == .hidden else { return }
                self.panel?.orderOut(nil)
            }
        }
    }

    /// Changes the window's size and redraws its content in the same step. Resizing first and letting
    /// SwiftUI catch up a frame later drew the old content against the new window's corner for a moment,
    /// so the tray jumped sideways whenever the window grew or shrank (most of all to and from the
    /// Terminal tab, the largest).
    private static func resize(_ panel: ShelfPanel, to target: CGRect) {
        // Whole points only: a window left on a half point makes SwiftUI's idea of where it sits
        // round differently from AppKit's, which kept re-triggering layout.
        let frame = NSIntegralRectWithOptions(target, .alignAllEdgesNearest)
        guard panel.frame != frame else { return }
        guard panel.isVisible else {
            panel.setFrame(frame, display: false)
            return
        }
        panel.setFrame(frame, display: true)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
    }

    /// Glass, unless the shelf hangs from a hardware notch, which only black can blend into.
    private static func usesGlass(on screen: NSScreen) -> Bool {
        LiquidGlass.isAvailable && screen.safeAreaInsets.top == 0
    }

    private func ensurePanel() -> ShelfPanel {
        if let panel { return panel }
        let panel = ShelfPanel()
        let host = StableHostingView(rootView: ShelfView(model: model, store: store, clipboard: clipboard, controller: self))
        host.sizingOptions = []
        // The hosting view sits inside a plain container rather than being the window's content view.
        // As the content view it keeps working out the window's size limits while AppKit lays the
        // window out, and with the window resizing as the tray opens that turned into a layout loop
        // that AppKit stops by throwing (the shelf crashed on opening).
        let container = NSView(frame: CGRect(origin: .zero, size: panel.frame.size))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container
        self.panel = panel
        return panel
    }

    // MARK: - Drop in

    @discardableResult
    func ingest(_ providers: [NSItemProvider]) -> Bool {
        let accepted = ShelfIngest.ingest(providers, into: store)
        if accepted, openedBy == .drag {
            scheduleClose(after: 1.4)
            hoverWatcher.rearm()   // a pointer move cancels this close
        }
        return accepted
    }

    // MARK: - Drag out

    func dragProvider(for item: ShelfItem) -> NSItemProvider {
        dragOutID = item.id
        watchDragOut()
        let resolved = store.resolve(item.id)
        switch item.kind {
        case .file, .folder, .image:
            if let url = resolved.url, let provider = NSItemProvider(contentsOf: url) { return provider }
            return NSItemProvider()
        case .url:
            if let string = item.urlString, let url = URL(string: string) {
                return NSItemProvider(object: url as NSURL)
            }
            return NSItemProvider()
        case .text:
            return NSItemProvider(object: (item.text ?? "") as NSString)
        }
    }

    /// SwiftUI doesn't say how a drag ended, so once the button is released, an item dropped outside the tray is
    /// taken to have gone somewhere, and (if the setting is on) leaves the shelf.
    private func watchDragOut() {
        Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
                timer.invalidate()
                defer { self.dragOutID = nil }
                guard self.config.removeAfterDragOut, let id = self.dragOutID else { return }
                let point = NSEvent.mouseLocation
                if let tray = self.currentTrayFrame, ShelfLayout.isInsideTray(point, tray: tray, margin: 0) { return }
                self.store.remove(id)
            }
        }
    }

    // MARK: - Dragging several items out

    /// The button went down on `item` (ShelfItemView's gesture, which also fires while it moves). When the item is
    /// part of a selection of two or more, a local monitor waits for the drag to pass 3 points and then starts an
    /// AppKit dragging session carrying every selected item, swallowing the drag so SwiftUI's single-item
    /// `onDrag` does not start. Clicks, double-clicks and the context menu are untouched: until the drag starts
    /// the monitor lets every event through.
    func multiDragPress(_ item: ShelfItem) {
        guard multiDragPressID != item.id else { return }
        cancelMultiDragPress()
        guard model.selection.count > 1, model.selection.contains(item.id) else { return }
        multiDragPressID = item.id
        multiDragStart = NSEvent.mouseLocation
        multiDragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.multiDragEvent(event)
        }
    }

    /// The button came up (or the press turned out not to be a drag).
    func multiDragRelease() {
        cancelMultiDragPress()
    }

    private func cancelMultiDragPress() {
        if let monitor = multiDragMonitor { NSEvent.removeMonitor(monitor) }
        multiDragMonitor = nil
        multiDragPressID = nil
    }

    private func multiDragEvent(_ event: NSEvent) -> NSEvent? {
        guard event.type == .leftMouseDragged, let grabbed = multiDragPressID else {
            if event.type == .leftMouseUp { cancelMultiDragPress() }
            return event
        }
        let point = NSEvent.mouseLocation
        guard hypot(point.x - multiDragStart.x, point.y - multiDragStart.y) >= 3 else { return event }
        cancelMultiDragPress()
        // nil swallows this event; when the session cannot start, SwiftUI's own drag carries on.
        return beginMultiDrag(grabbed: grabbed, event: event) ? nil : event
    }

    /// What one item puts on the drag pasteboard and the picture it drags with. Files, folders and images go
    /// as file URLs (an image with no original is its saved PNG), links as URLs, text as a string.
    /// nil for an item that cannot be dragged (a file that has gone).
    private func dragContents(for item: ShelfItem) -> (writer: NSPasteboardWriting, image: NSImage)? {
        func symbol(_ name: String) -> NSImage {
            NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage(size: NSSize(width: 48, height: 48))
        }
        let resolved = store.resolve(item.id)
        switch item.kind {
        case .file, .folder, .image:
            guard let url = resolved.url, !resolved.isMissing else { return nil }
            let image = ShelfThumbnails.shared.cachedImage(for: item, resolved: url, side: 56)
                ?? NSWorkspace.shared.icon(forFile: url.path)
            return (url as NSURL, image)
        case .url:
            guard let string = item.urlString, let url = URL(string: string) else { return nil }
            return (url as NSURL, symbol("link"))
        case .text:
            guard let text = item.text, !text.isEmpty else { return nil }
            return (text as NSString, symbol("text.alignleft"))
        }
    }

    private func beginMultiDrag(grabbed: UUID, event: NSEvent) -> Bool {
        guard let view = event.window?.contentView ?? panel?.contentView else { return false }
        let order = store.items.map(\.id)
        let ids = ShelfSelection.dragSet(grabbed: grabbed, selection: model.selection, order: order)
        let byID = Dictionary(store.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let side: CGFloat = 48
        let origin = view.convert(event.locationInWindow, from: nil)
        let down: CGFloat = view.isFlipped ? 1 : -1
        var dragged: [NSDraggingItem] = []
        var draggedIDs: [UUID] = []
        for id in ids {
            guard let item = byID[id], let contents = dragContents(for: item) else { continue }
            // A small stack: each picture sits a little right of and below the one before (at most five steps).
            let step = CGFloat(min(dragged.count, 4)) * 7
            let frame = CGRect(x: origin.x - side / 2 + step, y: origin.y - side / 2 + step * down,
                               width: side, height: side)
            let draggingItem = NSDraggingItem(pasteboardWriter: contents.writer)
            draggingItem.setDraggingFrame(frame, contents: contents.image)
            dragged.append(draggingItem)
            draggedIDs.append(id)
        }
        // One item (or none) can be dragged: the single-item path does that.
        guard dragged.count > 1 else { return false }

        let source = ShelfMultiDragSource()
        let finalIDs = draggedIDs
        source.onEnd = { [weak self] operation, point in
            self?.multiDragEnded(ids: finalIDs, operation: operation, at: point)
        }
        multiDragSource = source
        let session = view.beginDraggingSession(with: dragged, event: event, source: source)
        session.animatesToStartingPositionsOnCancelOrFail = true
        return true
    }

    /// The session is over. With "Take an item off the shelf after I drag it out" on, every dragged item
    /// leaves the shelf when something took them and they were dropped outside the tray.
    private func multiDragEnded(ids: [UUID], operation: NSDragOperation, at point: NSPoint) {
        multiDragSource = nil
        guard config.removeAfterDragOut, !operation.isEmpty else { return }
        if let tray = currentTrayFrame, ShelfLayout.isInsideTray(point, tray: tray, margin: 0) { return }
        for id in ids { store.remove(id) }
        model.selection.subtract(ids)
    }

    // MARK: - Selection

    /// A click on an item: select it, ⌘ adds or removes it, Shift selects the range from the last click.
    func click(_ item: ShelfItem) {
        let flags = NSEvent.modifierFlags
        let result = ShelfSelection.click(item.id, command: flags.contains(.command), shift: flags.contains(.shift),
                                          selection: model.selection, anchor: model.selectionAnchor,
                                          order: store.items.map(\.id))
        withAnimation(Motion.quick) { model.selection = result.selection }
        model.selectionAnchor = result.anchor
    }

    /// A box being dragged over the items (ShelfView): select what it touches.
    func selectInBox(_ hit: Set<UUID>, base: Set<UUID>) {
        let result = ShelfSelection.box(touching: hit, base: base, anchor: model.selectionAnchor,
                                        order: store.items.map(\.id))
        if result.selection != model.selection { model.selection = result.selection }
        model.selectionAnchor = result.anchor
    }

    /// What a selection box adds to: the current selection while ⌘ or Shift is held, else nothing.
    var selectionBoxBase: Set<UUID> {
        let flags = NSEvent.modifierFlags
        return flags.contains(.command) || flags.contains(.shift) ? model.selection : []
    }

    var selectionCount: Int { model.selection.count }

    /// Removes the item, or every selected item when it is part of the selection.
    func remove(around item: ShelfItem) {
        for target in targetItems(around: item) { store.remove(target.id) }
        model.selection = []
    }

    func clearSelection() {
        guard !model.selection.isEmpty else { return }
        withAnimation(Motion.quick) { model.selection = [] }
    }

    /// The items a menu acts on: the selection when the item is part of it, otherwise just the item.
    private func targetItems(around item: ShelfItem) -> [ShelfItem] {
        guard model.selection.contains(item.id) else { return [item] }
        return store.items.filter { model.selection.contains($0.id) }
    }

    // MARK: - Converting

    /// The files the Convert and Actions menus work on (files and images; folders, text and links are
    /// left out, and so are files that have gone).
    func convertibleURLs(around item: ShelfItem) -> [URL] {
        targetItems(around: item).compactMap { target in
            guard target.kind == .file || target.kind == .image else { return nil }
            let resolved = store.resolve(target.id)
            return resolved.isMissing ? nil : resolved.url
        }
    }

    /// Converts or runs an action on the item (or the selection). The results go on the shelf right
    /// after the item.
    func convert(_ choice: ConvertRingModel.Choice, around item: ShelfItem) {
        let targets = targetItems(around: item).filter { $0.kind == .file || $0.kind == .image }
        var urls: [URL] = []
        for target in targets {
            let resolved = store.resolve(target.id)
            guard !resolved.isMissing, let url = resolved.url else { continue }
            if target.kind == .image, let copy = exportedCopy(of: target, at: url) {
                // An image with no original file lives in the shelf's own folder; work on a copy in
                // Downloads so the results end up somewhere you can find them.
                urls.append(copy)
            } else {
                urls.append(url)
            }
        }
        guard !urls.isEmpty, let converter = ConvertController.current else { return }
        let anchor = targets.last?.id
        converter.run(choice, on: urls) { [weak self] written in
            self?.addResults(written, afterItem: anchor)
        }
    }

    /// Converted or merged files from drag-and-convert: next to their source if it is on the shelf.
    func addResults(_ files: [URL], after sources: [URL]) {
        addResults(files, afterItem: sources.lazy.compactMap { self.store.itemID(forFile: $0) }.first)
    }

    func addResults(_ files: [URL], afterItem anchor: UUID?) {
        guard config.enabled, !files.isEmpty else { return }
        var after = anchor
        var added: Set<UUID> = []
        withAnimation(Motion.resize) {
            for file in files {
                if let item = store.addFile(file, after: after) {
                    after = item.id
                    added.insert(item.id)
                }
            }
        }
        // The new files are selected, ready to drag or convert again.
        if !added.isEmpty, model.phase == .tray { model.selection = added }
    }

    private func exportedCopy(of item: ShelfItem, at url: URL) -> URL? {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let name = item.title.isEmpty ? "Image" : item.title.replacingOccurrences(of: "/", with: "-")
        let destination = ConvertOutput.url(nextTo: downloads.appendingPathComponent(name),
                                            fileExtension: url.pathExtension.isEmpty ? "png" : url.pathExtension)
        do {
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    // MARK: - Item actions

    func open(_ item: ShelfItem) {
        let resolved = store.resolve(item.id)
        switch item.kind {
        case .file, .folder, .image:
            if let url = resolved.url { NSWorkspace.shared.open(url) }
        case .url:
            if let string = item.urlString, let url = URL(string: string) { NSWorkspace.shared.open(url) }
        case .text:
            copy(item)
        }
    }

    func reveal(_ item: ShelfItem) {
        if let url = store.resolve(item.id).url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func copy(_ item: ShelfItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        switch item.kind {
        case .file, .folder, .image:
            if let url = store.resolve(item.id).url { pasteboard.writeObjects([url as NSURL]) }
        case .url:
            if let string = item.urlString {
                if let url = URL(string: string) { pasteboard.writeObjects([url as NSURL]) }
                pasteboard.setString(string, forType: .string)
            }
        case .text:
            pasteboard.setString(item.text ?? "", forType: .string)
        }
    }

    func share(_ item: ShelfItem) {
        var items: [Any] = []
        switch item.kind {
        case .file, .folder, .image:
            if let url = store.resolve(item.id).url { items = [url] }
        case .url:
            if let string = item.urlString, let url = URL(string: string) { items = [url] }
        case .text:
            items = [item.text ?? ""]
        }
        guard !items.isEmpty, let view = panel?.contentView else { return }
        let anchor = NSRect(x: view.bounds.midX, y: view.bounds.maxY - 30, width: 1, height: 1)
        NSSharingServicePicker(items: items).show(relativeTo: anchor, of: view, preferredEdge: .minY)
    }

    func quickLook(_ item: ShelfItem) {
        guard let url = store.resolve(item.id).url, let preview = QLPreviewPanel.shared() else { return }
        previewSource.urls = [url]
        preview.dataSource = previewSource
        preview.reloadData()
        preview.makeKeyAndOrderFront(nil)
    }

    func remove(_ item: ShelfItem) {
        store.remove(item.id)
    }

    func clearAll() {
        // Files and folders are only references, but text and saved images exist nowhere else.
        let unique = store.items.filter { $0.kind == .text || $0.kind == .image }.count
        if unique > 0 {
            let alert = NSAlert()
            alert.messageText = "Clear the shelf?"
            alert.informativeText = "\(unique) text or image item\(unique == 1 ? "" : "s") exist only on the shelf and will be lost. Files and folders are only references and are not touched."
            alert.addButton(withTitle: "Clear Shelf")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        store.removeAll()
    }

    func openSettings() {
        close()
        SettingsWindowController.shared.show(tab: .shelf)
    }
}

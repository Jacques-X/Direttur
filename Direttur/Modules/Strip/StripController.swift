import AppKit
import ApplicationServices
import QuartzCore

/// Owns the strips (one per display) and keeps real windows in step with them.
/// Main thread only, like `WindowModule`'s Accessibility work.
///
/// Windows, displays and focus come from `WindowSource` and `StripEnvironment`, so the controller
/// can be driven by fakes in tests.
final class StripController: WindowWatcherDelegate {

    /// The running controller, so `WindowModule` can hand windows over to / take them from the strip.
    static var current: StripController?

    private(set) var config: StripConfig

    let windowSource: WindowSource
    let environment: StripEnvironment
    let persistence: StripPersistence
    /// Marker file kept while running (see `WindowRescue`); nil disables it (tests).
    private let runMarker: URL?
    let animationDuration: TimeInterval
    private let restoreTimeout: TimeInterval
    private let focusRevealDelay: TimeInterval
    let swipe = SwipeReader()
    var animators: [String: StripAnimator] = [:]

    private(set) var isRunning = false
    var strips: [String: Strip] = [:]
    /// Scroll offset currently on screen (can lag behind `Strip.offset` during animation).
    var rendered: [String: CGFloat] = [:]

    /// Everything the controller tracks about one window on a strip. Taking a window off the strip
    /// is a single `tracked[key] = nil`, so no per-window cache can be left behind.
    struct Tracked {
        let window: ManagedWindow
        /// Size last applied; layout passes only resize when the target differs.
        var appliedSize: CGSize?
        /// Origin last applied; avoids redundant moves during animations.
        var lastPlaced: CGPoint?
        /// Where the window last was on the strip, even while parked (then it is off-screen to the
        /// side). Animations start from here so every window glides from where it was. nil for a
        /// window that has not been placed yet: it glides from wherever its app opened it.
        var layoutOrigin: CGPoint?
        /// Scrolled out of view and parked below the lowest display.
        var parked = false
        /// Where the window really was once the strip had put it there. When the mouse button is
        /// released, a focused window that is somewhere else was dragged or resized by the user.
        /// nil until the layout has settled (and again after displays change).
        var settledFrame: CGRect?
        /// Position in the saved layout this window was restored into.
        var restoreRank: Int?
        /// Width and height before "maximize" gave it a screen of its own.
        var preOwnScreenFraction: Double?
        var preOwnScreenHeight: Double?
        var preOwnScreenOwnScreen: Bool?
        /// Earlier sizes, for Undo (⌃⌥⌫) on the strip.
        var undo: [StripItem] = []

        init(_ window: ManagedWindow) { self.window = window }
    }
    var tracked: [String: Tracked] = [:]

    /// Windows the user took off the strip (float, tiling shortcuts). They are not adopted again.
    var floating: Set<String> = []
    /// Windows a tiling shortcut took off the strip, and where they were, so Undo can put them back.
    struct Ejected {
        let displayID: String
        let item: StripItem
        let index: Int
    }
    var ejected: [String: Ejected] = [:]
    /// Windows the user pinned: they leave the strip, stay exactly where they are (same size and
    /// position), and are raised again whenever you move around the strip, so they stay on top.
    var pinned: [String: ManagedWindow] = [:]
    /// Pinned window keys, oldest first; "Show Pinned Window" brings up the newest.
    var pinOrder: [String] = []
    /// The strip window to go back to when "Show Pinned Window" is pressed again.
    var recallReturnKey: String?
    var keepOnTopWork: DispatchWorkItem?

    var lastFocusedKey: String?
    /// The focus before the latest change, and when that change happened. Closing a window often
    /// makes its app focus another window a moment before the close is reported.
    private var previousFocusedKey: String?
    private var lastFocusChangeAt: CFTimeInterval = 0
    /// Focus changes scroll the strip a moment later, so a close can cancel the scroll that the
    /// app's own choice of next window would cause.
    private var focusRevealWork: DispatchWorkItem?
    var ignoreFocusRevealUntil: CFTimeInterval = 0
    /// Until this time a mouse-up is not read as a drag (displays were just rearranged).
    var dragQuietUntil: CFTimeInterval = 0
    /// When Direttur last raised a window of each app (by pid), and the pending app-activation handler.
    private var ownRaiseAt: [pid_t: CFTimeInterval] = [:]
    private var activationWork: DispatchWorkItem?
    let overview = OverviewController()
    let thumbnails = OverviewThumbnails()
    /// Refreshes the overview's previews while it is open.
    var overviewRefreshTimer: Timer?
    /// Windows the overview just asked to close: their disappearing must not close the overview.
    var overviewClosingKeys: Set<String> = []

    var restorePlan: RestorePlan?
    /// The last layout of each display setup (see `StripSetups`), and the setup connected now.
    var savedSetups: [String: [String: StripSnapshot.DisplayState]] = [:]
    var currentSetupKey = ""
    /// What the displays looked like at the last layout (ids, frames, visible areas), and the pending
    /// debounced reaction to a change of screen parameters.
    var displaySignature: [String] = []
    var screensWork: DispatchWorkItem?

    var interactiveDisplay: String?
    var settleWork: DispatchWorkItem?
    /// Brief on-screen messages (text, SF Symbol). Tests replace it to see what would be shown.
    var showMessage: (String, String?) -> Void = { Toast.shared.show($0, symbol: $1) }
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    init(config: StripConfig,
         persistence: StripPersistence = StripPersistence(),
         windowSource: WindowSource = WindowWatcher(),
         environment: StripEnvironment = SystemStripEnvironment(),
         runMarker: URL? = WindowRescue.markerURL,
         animationDuration: TimeInterval = 0.3,
         restoreTimeout: TimeInterval = 120,
         focusRevealDelay: TimeInterval = 0.08) {
        self.config = config
        self.persistence = persistence
        self.windowSource = windowSource
        self.environment = environment
        self.runMarker = runMarker
        self.animationDuration = animationDuration
        self.restoreTimeout = restoreTimeout
        self.focusRevealDelay = focusRevealDelay
    }

    // MARK: - Status (for the settings screen and other modules)

    var swipeFailure: String? { swipe.failureReason }

    func isManaged(windowKey key: String) -> Bool {
        tracked[key] != nil
    }

    /// Keys of the windows on a display's strip, in order (tests and debugging).
    func windowKeys(onDisplay displayID: String) -> [String] {
        strips[displayID]?.items.map(\.key) ?? []
    }

    /// True when the display has a strip, even an empty one (tests and debugging).
    func hasStrip(onDisplay displayID: String) -> Bool {
        strips[displayID] != nil
    }

    func focusedKey(onDisplay displayID: String) -> String? {
        strips[displayID]?.focusedKey
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        // If Direttur dies while windows are parked off-screen, the next launch sees this and rescues them.
        if let runMarker { WindowRescue.markRunning(at: runMarker) }
        windowSource.excludedBundleIds = Set(config.excludedBundleIds)
        windowSource.delegate = self
        // Restore the layout saved for the displays connected now (falling back to the last one saved).
        currentSetupKey = StripSetups.key(for: environment.displayIDs)
        // Layouts saved with the old display ids (before UUIDs) are moved over to the current ids.
        let saved = persistence.load().map { $0.migratingDisplayIDs(environment.legacyDisplayIDs) }
        savedSetups = saved?.setups ?? [:]
        restorePlan = saved.map { RestorePlan(snapshot: StripSnapshot(displays: $0.layout(forSetup: currentSetupKey) ?? $0.displays)) }

        displaySignature = currentDisplaySignature()
        adoptInitial(windowSource.start())
        ensureStripsForConnectedDisplays()

        // Saved windows whose apps never reappear are forgotten after a while.
        DispatchQueue.main.asyncAfter(deadline: .now() + restoreTimeout) { [weak self] in
            self?.restorePlan = nil
        }

        observers.append((NotificationCenter.default, NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.scheduleScreensChanged() }))
        observers.append((NSWorkspace.shared.notificationCenter, NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.rescan() }
        }))

        // Clicking an app in the Dock (or Cmd-Tab) brings the strip to that app's window.
        observers.append((NSWorkspace.shared.notificationCenter, NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.runningApplication else { return }
            self?.scheduleActivation(app)
        }))

        overview.onSelect = { [weak self] key in self?.overviewSelected(key) }
        overview.onReorder = { [weak self] id, keys in self?.overviewReordered(id, keys) }
        overview.onMove = { [weak self] key, target, index in self?.overviewMoved(key, to: target, at: index) ?? false }
        overview.onClose = { [weak self] in
            self?.stopOverviewRefresh()
            self?.overviewClosingKeys.removeAll()
        }
        overview.onCloseWindow = { [weak self] key in self?.overviewCloseWindow(key) }
        overview.isWindowOpen = { [weak self] key in self?.tracked[key] != nil }

        updateSwipe()
    }

    /// How long after Direttur raises one of an app's windows an activation of that app is taken as
    /// the echo of that raise (and ignored).
    private static let ownRaiseEcho: CFTimeInterval = 0.7

    /// Raises a window and remembers it, so the activation this causes is not mistaken for the user
    /// clicking the app in the Dock.
    func raiseWindow(_ window: ManagedWindow) {
        ownRaiseAt[window.pid] = CACurrentMediaTime()
        window.raise()
    }

    func raiseWindow(_ key: String) {
        if let window = tracked[key]?.window { raiseWindow(window) }
    }

    /// An app became active (Dock click, Cmd-Tab, a window opening). Several can follow each other,
    /// so only the last one counts, and it waits a moment for the app to settle on its focused window.
    private func scheduleActivation(_ app: NSRunningApplication) {
        activationWork?.cancel()
        let pid = app.processIdentifier
        let bundle = app.bundleIdentifier
        let work = DispatchWorkItem { [weak self] in self?.appActivated(pid: pid, bundleId: bundle) }
        activationWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// Internal for tests.
    func appActivated(pid: pid_t, bundleId: String?) {
        guard isRunning, interactiveDisplay == nil else { return }
        keepPinnedOnTop()
        let now = CACurrentMediaTime()
        // Activations Direttur caused itself (a swipe, a focus shortcut) already put the strip where
        // it should be; reacting again can scroll it back.
        if let at = ownRaiseAt[pid], now - at < Self.ownRaiseEcho { return }
        guard now >= ignoreFocusRevealUntil else { return }

        if let focused = environment.focusedWindowKey(pid: pid) {
            // The app knows which window is focused: follow that one, and only if it is on the strip.
            // A window not adopted yet, a dialog, a pinned or floating window: leave the strip alone.
            guard tracked[focused] != nil, let hit = stripContaining(focused) else { return }
            lastFocusedKey = focused
            strips[hit.id]?.focusedKey = focused
            scheduleFocusReveal(focused)
            return
        }

        // No focused window at all (its window may be parked off-screen): use the app's last or
        // first strip window, and bring it forward.
        guard let bundle = bundleId else { return }
        let mine = strips.values.flatMap(\.items).filter { $0.bundleId == bundle && tracked[$0.key] != nil }
        guard let key = mine.first(where: { $0.key == lastFocusedKey })?.key ?? mine.first?.key,
              let hit = stripContaining(key) else { return }
        lastFocusedKey = key
        strips[hit.id]?.focusedKey = key
        reveal(hit.id)
        render(hit.id, animated: true)
        raiseWindow(key)
    }

    func stop() {
        guard isRunning else { return }
        saveNow()
        isRunning = false
        settleWork?.cancel()
        focusRevealWork?.cancel()
        activationWork?.cancel()
        activationWork = nil
        screensWork?.cancel()
        screensWork = nil
        ownRaiseAt.removeAll()
        animators.values.forEach { $0.cancel() }
        animators.removeAll()
        swipe.stop()
        swipe.onEvent = nil
        overview.onSelect = nil
        overview.onReorder = nil
        overview.onClose = nil
        overview.onCloseWindow = nil
        overview.isWindowOpen = nil
        overview.close(animated: false)
        stopOverviewRefresh()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()

        // Windows parked off-screen would otherwise be lost, so bring everything back.
        rescueAllWindows()
        if let runMarker { WindowRescue.clearMarker(at: runMarker) }

        windowSource.stop()
        windowSource.delegate = nil
        strips.removeAll()
        rendered.removeAll()
        tracked.removeAll()
        floating.removeAll()
        ejected.removeAll()
        pinned.removeAll()
        pinOrder.removeAll()
        recallReturnKey = nil
        keepOnTopWork?.cancel()
        restorePlan = nil
        interactiveDisplay = nil
    }

    func update(config new: StripConfig) {
        let old = config
        config = new

        if new.enabled && !isRunning { start(); return }
        if !new.enabled && isRunning { stop(); return }
        guard isRunning else { return }

        windowSource.excludedBundleIds = Set(new.excludedBundleIds)

        if old.gap != new.gap || old.outerPadding != new.outerPadding || old.screenPerWindow != new.screenPerWindow {
            forgetPlacements()
        }

        // Displays that were just switched off give their windows back; newly enabled ones pick them up.
        let newlyDisabled = Set(new.disabledDisplays).subtracting(old.disabledDisplays)
        for id in newlyDisabled {
            releaseDisplay(id)
        }
        if !Set(old.disabledDisplays).subtracting(new.disabledDisplays).isEmpty {
            ensureStripsForConnectedDisplays()
            rescan()
        }

        for id in strips.keys {
            reveal(id)
            render(id, animated: true)
        }
        updateSwipe()
    }

    // MARK: - Per-window state helpers

    /// Makes the next layout pass size and move every window again.
    func forgetPlacements(includingParked: Bool = false) {
        for key in tracked.keys {
            tracked[key]?.appliedSize = nil
            tracked[key]?.lastPlaced = nil
            tracked[key]?.settledFrame = nil
            if includingParked { tracked[key]?.parked = false }
        }
    }

    // MARK: - Geometry helpers

    func geometry(_ displayID: String) -> StripLayout.Geometry? {
        environment.geometry(for: displayID, config: config)
    }

    func isEnabled(display id: String) -> Bool {
        !config.disabledDisplays.contains(id)
    }

    /// For keyboard actions: the strip under the pointer, else the first one that has windows.
    private func displayIDUnderMouse() -> String? {
        if let id = environment.displayID(at: environment.mouseLocation), strips[id] != nil { return id }
        return strips.filter { !$0.value.items.isEmpty }.keys.sorted().first ?? strips.keys.sorted().first
    }

    /// For swipes and modifier-scrolls: only the strip under `point`, and only if it has windows.
    /// Scrolling over an empty or switched-off display must not move a strip on another display.
    func gestureDisplayID(at point: CGPoint) -> String? {
        guard let id = environment.displayID(at: point), let strip = strips[id], !strip.items.isEmpty else {
            return nil
        }
        return id
    }

    /// Every connected display where the strip is on gets a strip, even with no windows yet,
    /// so a display that was just plugged in is ready for windows dragged or opened there.
    func ensureStripsForConnectedDisplays() {
        for id in environment.displayIDs where strips[id] == nil && isEnabled(display: id) && geometry(id) != nil {
            strips[id] = Strip()
        }
    }

    func stripContaining(_ key: String) -> (id: String, strip: Strip)? {
        for (id, strip) in strips where strip.index(of: key) != nil {
            return (id, strip)
        }
        return nil
    }

    // MARK: - Adopting windows

    private struct Placement {
        var displayID: String
        var fraction: Double
        var rank: Int?
        var ownScreen = false
        var height: Double?
    }

    private func placement(for window: ManagedWindow, frame: CGRect) -> Placement? {
        if let claim = restorePlan?.claim(key: window.key, bundleId: window.bundleId, title: window.title),
           environment.displayIDs.contains(claim.displayID),
           isEnabled(display: claim.displayID) {
            return Placement(displayID: claim.displayID, fraction: claim.fraction, rank: claim.rank,
                             ownScreen: claim.ownScreen, height: claim.height)
        }

        let id = environment.displayID(containing: frame)
        guard isEnabled(display: id), let g = geometry(id) else { return nil }

        // A window joining the strip keeps the size it already has.
        let fraction = StripLayout.fraction(forWidth: frame.width, in: g)
        let height: Double? = frame.height < g.usableHeight - 6 ? Double(frame.height) : nil
        return Placement(displayID: id, fraction: fraction, rank: nil, height: height)
    }

    private func adoptInitial(_ existing: [ManagedWindow]) {
        var entries: [(window: ManagedWindow, plan: Placement, sortKey: Double)] = []
        for window in existing {
            guard tracked[window.key] == nil, !floating.contains(window.key),
                  let frame = window.frame,
                  let plan = placement(for: window, frame: frame)
            else { continue }
            // Restored windows keep their saved order; the rest follow, left to right.
            let sortKey = plan.rank.map(Double.init) ?? (10_000 + Double(frame.minX))
            entries.append((window, plan, sortKey))
        }
        entries.sort { $0.sortKey < $1.sortKey }

        for entry in entries {
            let window = entry.window
            var state = Tracked(window)
            state.restoreRank = entry.plan.rank
            tracked[window.key] = state
            var strip = strips[entry.plan.displayID] ?? Strip()
            let item = StripItem(key: window.key, bundleId: window.bundleId,
                                 title: window.title, widthFraction: entry.plan.fraction,
                                 ownScreen: entry.plan.ownScreen, height: entry.plan.height)
            strip.insert(item, at: strip.items.count, focus: false)
            strips[entry.plan.displayID] = strip
        }

        let systemFocus = environment.focusedWindowKey()
        for id in strips.keys {
            guard var strip = strips[id] else { continue }
            if let key = systemFocus, strip.index(of: key) != nil {
                strip.focusedKey = key
            } else if strip.focusedKey == nil {
                strip.focusedKey = strip.items.first?.key
            }
            strips[id] = strip
            lastFocusedKey = strip.focusedKey ?? lastFocusedKey
            reveal(id)
            render(id, animated: false)
        }
    }

    /// `displayID` forces the display (a window just moved there by a shortcut, whose frame may
    /// still be on its way); otherwise it joins the display it is on.
    func adopt(_ window: ManagedWindow, on displayID: String? = nil) {
        guard isRunning, tracked[window.key] == nil, !floating.contains(window.key),
              let frame = window.frame
        else { return }
        let planned: Placement?
        if let displayID, let g = geometry(displayID) {
            // Keeps the size it has, like any window joining a strip.
            planned = Placement(displayID: displayID, fraction: StripLayout.fraction(forWidth: frame.width, in: g),
                                rank: nil, height: frame.height < g.usableHeight - 6 ? Double(frame.height) : nil)
        } else {
            planned = placement(for: window, frame: frame)
        }
        guard let plan = planned else { return }

        var state = Tracked(window)
        state.restoreRank = plan.rank
        tracked[window.key] = state
        ejected[window.key] = nil
        var strip = strips[plan.displayID] ?? Strip()
        let item = StripItem(key: window.key, bundleId: window.bundleId,
                             title: window.title, widthFraction: plan.fraction,
                             ownScreen: plan.ownScreen, height: plan.height)

        var position: Int?
        if let rank = plan.rank {
            position = RestorePlan.insertionIndex(forRank: rank, among: strip.items.map { tracked[$0.key]?.restoreRank })
        }
        // A window coming back from a saved layout should not steal focus.
        strip.insert(item, at: position, focus: plan.rank == nil)
        strips[plan.displayID] = strip

        if plan.rank == nil { lastFocusedKey = window.key }
        reveal(plan.displayID)
        render(plan.displayID, animated: true)
        persistSoon()
    }

    func remove(_ key: String, animated: Bool = true) {
        let hit = stripContaining(key)
        tracked[key] = nil
        guard let hit else { return }

        var strip = hit.strip
        strip.remove(key: key)
        strips[hit.id] = strip
        reveal(hit.id)
        render(hit.id, animated: animated)
        persistSoon()
    }

    private func rescan() {
        guard isRunning else { return }
        // Only windows on the current Space join: those of other Spaces would stay on the strip, and
        // focusing one would switch Spaces.
        for window in windowSource.rescan() where environment.isOnCurrentSpace(windowKey: window.key) {
            adopt(window)
        }
        for window in windowSource.allWindows
        where tracked[window.key] == nil && !floating.contains(window.key)
            && environment.isOnCurrentSpace(windowKey: window.key) {
            adopt(window)
        }
    }

    // MARK: - Rendering

    /// Moves the strip's windows to where the model says they belong, with an optional slide.
    func render(_ displayID: String, animated: Bool) {
        guard strips[displayID] != nil, let g = geometry(displayID) else { return }

        applySizes(displayID: displayID, geometry: g)

        guard var strip = strips[displayID] else { return }
        let extents = StripLayout.extents(fractions: strip.fractions, in: g)
        strip.offset = StripLayout.clamp(offset: strip.offset, total: extents.total, in: g)
        strips[displayID] = strip

        let from = rendered[displayID] ?? strip.offset
        let to = strip.offset
        let animator = animators[displayID] ?? StripAnimator()
        animators[displayID] = animator
        animator.screen = environment.screen(for: displayID)

        if animated && animationDuration > 0 {
            // Every window glides from where it is now to its new place. Animating only the scroll
            // position made the neighbours of an added or closed window jump.
            let keys = strip.items.map(\.key)
            let targets = windowFrames(strip, offset: to, in: g)
            var starts: [String: CGPoint] = [:]
            var moving = false
            // The longest horizontal move, so a glide that interrupts this one keeps its speed.
            var lead: CGFloat = 0
            for (key, target) in zip(keys, targets) {
                guard let state = tracked[key] else { continue }
                let start = state.layoutOrigin ?? state.window.frame?.origin ?? target.origin
                starts[key] = start
                if abs(start.x - target.minX) > 0.5 || abs(start.y - target.minY) > 0.5 { moving = true }
                let dx = target.minX - start.x
                if abs(dx) > abs(lead) { lead = dx }
            }
            if moving {
                animator.animate(duration: animationDuration, distance: Double(lead), frame: { [weak self] progress in
                    self?.placeTransition(displayID, keys: keys, starts: starts, targets: targets,
                                          offsets: (from, to), progress: CGFloat(progress))
                }, completion: { [weak self] in
                    self?.place(displayID, offset: to)
                    self?.repairSizes(displayID)
                })
                return
            }
        }
        animator.cancel()
        place(displayID, offset: to)
        repairSizes(displayID)
    }

    /// Moves `origin` as little as possible so a window of `size` fits inside `area`.
    static func origin(_ origin: CGPoint, fitting size: CGSize, in area: CGRect) -> CGPoint {
        CGPoint(x: max(area.minX, min(origin.x, area.maxX - size.width)),
                y: max(area.minY, min(origin.y, area.maxY - size.height)))
    }

    /// After windows reach their places: if one came out smaller than its slot asks for (macOS
    /// shrank it on the way), set the size again now that it is where it belongs.
    private func repairSizes(_ displayID: String) {
        guard let strip = strips[displayID] else { return }
        for item in strip.items {
            if let state = tracked[item.key], !state.parked {
                // Remember where the window ended up, so a later drag can be told from a click.
                tracked[item.key]?.settledFrame = state.window.frame
            }
            guard let state = tracked[item.key], !state.parked,
                  let target = state.appliedSize, let origin = state.lastPlaced,
                  let actual = state.window.frame,
                  // More than a few points: Terminal and similar apps round down to whole
                  // character cells, and retrying would never get the exact size.
                  actual.width < target.width - 24 || actual.height < target.height - 24
            else { continue }
            state.window.setFrame(CGRect(origin: origin, size: target))
            tracked[item.key]?.settledFrame = state.window.frame ?? CGRect(origin: origin, size: target)
        }
    }

    /// One frame of a transition: each window is part of the way from `starts` to `targets`.
    private func placeTransition(_ displayID: String, keys: [String], starts: [String: CGPoint],
                                 targets: [CGRect], offsets: (from: CGFloat, to: CGFloat), progress t: CGFloat) {
        guard let g = geometry(displayID) else { return }
        rendered[displayID] = offsets.from + (offsets.to - offsets.from) * t
        keepPinnedOnTop()
        let others = environment.otherDisplayFrames(excluding: displayID)
        for (key, target) in zip(keys, targets) {
            guard var state = tracked[key], let start = starts[key] else { continue }
            let origin = CGPoint(x: start.x + (target.minX - start.x) * t,
                                 y: start.y + (target.minY - start.y) * t)
            position(&state, at: CGRect(origin: origin, size: target.size), viewport: g.viewport,
                     otherDisplays: others, displayID: displayID)
            tracked[key] = state
        }
    }

    /// Where each window sits: its own width, centered inside its slot on the strip.
    func windowFrames(_ strip: Strip, offset: CGFloat, in g: StripLayout.Geometry) -> [CGRect] {
        let slots = StripLayout.frames(fractions: strip.fractions, offset: offset, in: g)
        return zip(strip.items, slots).map { item, slot in
            if item.maximized {
                // The whole visible screen, centered on its slot (the slot itself leaves edge padding).
                return CGRect(x: slot.midX - g.viewport.width / 2, y: g.viewport.minY,
                              width: g.viewport.width, height: g.viewport.height)
            }
            var frame = slot
            if item.ownScreen || g.screenSlots {
                let w = min(slot.width, StripLayout.width(forFraction: item.widthFraction, in: g))
                frame.origin.x = slot.minX + (slot.width - w) * CGFloat(item.anchorX ?? 0.5)
                frame.size.width = w
            }
            if let height = item.height {
                let h = min(slot.height, max(StripLayout.minWidth, CGFloat(height)))
                frame.origin.y = slot.minY + (slot.height - h) * CGFloat(item.anchorY ?? 0.5)
                frame.size.height = h
            }
            return frame
        }
    }

    /// Sets window sizes when they differ from the layout. Done once, not on every animation frame.
    private func applySizes(displayID: String, geometry g: StripLayout.Geometry) {
        guard var strip = strips[displayID] else { return }
        let frames = windowFrames(strip, offset: rendered[displayID] ?? strip.offset, in: g)
        var fractionsChanged = false

        for (index, item) in strip.items.enumerated() {
            guard var state = tracked[item.key] else { continue }
            let target = frames[index].size
            if let applied = state.appliedSize,
               abs(applied.width - target.width) < 1, abs(applied.height - target.height) < 1 {
                continue
            }

            // Resize near where the window is now (the move to its slot follows, animated or not),
            // but shifted so the new size fits on screen: macOS shrinks a window that would stick
            // out, and it would then arrive in its slot too small (padding around a maximized window).
            let current = state.lastPlaced ?? state.window.frame?.origin ?? frames[index].origin
            let origin = state.parked
                ? environment.parkingOrigin(on: displayID, windowSize: target)
                : Self.origin(current, fitting: target, in: g.viewport)
            state.window.setFrame(CGRect(origin: origin, size: target))
            state.lastPlaced = origin
            state.appliedSize = target
            // The window is physically here now, so a following glide must start from here.
            if !state.parked { state.layoutOrigin = origin }

            // Some apps enforce a minimum size. Honour what the app actually gave us.
            if let actual = state.window.frame, actual.width > target.width + 2 {
                strip.items[index].widthFraction = StripLayout.fraction(forWidth: actual.width, in: g)
                state.appliedSize = actual.size
                fractionsChanged = true
            }
            tracked[item.key] = state
        }
        if fractionsChanged { strips[displayID] = strip }
    }

    /// Positions every window for a given scroll offset. Windows fully off-screen are parked.
    func place(_ displayID: String, offset: CGFloat) {
        guard let strip = strips[displayID], let g = geometry(displayID) else { return }
        rendered[displayID] = offset
        keepPinnedOnTop()
        let frames = windowFrames(strip, offset: offset, in: g)
        let others = environment.otherDisplayFrames(excluding: displayID)

        for (item, frame) in zip(strip.items, frames) {
            guard var state = tracked[item.key] else { continue }
            position(&state, at: frame, viewport: g.viewport, otherDisplays: others, displayID: displayID)
            tracked[item.key] = state
        }
    }

    /// Puts a window at `frame`, its place on the strip, or parks it when that is off-screen.
    func position(_ state: inout Tracked, at frame: CGRect, viewport: CGRect, otherDisplays others: [CGRect],
                          displayID: String) {
        state.layoutOrigin = frame.origin
        if StripLayout.isVisible(frame, in: viewport),
           !StripLayout.isMostlyOnOtherDisplays(frame, viewport: viewport, otherDisplays: others) {
            state.parked = false
            if let last = state.lastPlaced, abs(last.x - frame.minX) < 0.5, abs(last.y - frame.minY) < 0.5 {
                return
            }
            state.lastPlaced = frame.origin
            state.window.setPosition(frame.origin)
        } else if !state.parked {
            state.parked = true
            let spot = environment.parkingOrigin(on: displayID, windowSize: frame.size)
            state.lastPlaced = spot
            state.window.setPosition(spot)
        }
    }

    /// Scrolls the strip's target offset so the focused window is visible.
    func reveal(_ displayID: String, center: Bool? = nil) {
        guard var strip = strips[displayID], let g = geometry(displayID), let index = strip.focusedIndex else { return }
        strip.offset = StripLayout.offsetToReveal(
            index: index, fractions: strip.fractions, current: strip.offset,
            center: center ?? config.centerFocused, in: g)
        strips[displayID] = strip
    }

    // MARK: - Actions

    func perform(_ action: StripAction) {
        guard isRunning else { return }
        if action == .toggleOverview {
            toggleOverview()
            return
        }
        if action == .togglePin {
            togglePin()
            return
        }
        if action == .recallPinned {
            recallPinned()
            return
        }
        // One accessibility lookup serves both the focus sync and the display choice (each costs a round
        // trip to the focused app).
        let focused = environment.focusedWindowKey()
        syncFocusFromSystem(focused: focused)
        // A window that isn't on any strip, on a display where the strip is switched off: say so,
        // instead of silently scrolling a strip on another display.
        if lastFocusedKey.flatMap(stripContaining) == nil,
           let id = environment.displayID(at: environment.mouseLocation), !isEnabled(display: id) {
            showMessage("The strip is off on this display", "rectangle.slash")
            return
        }
        guard let displayID = activeDisplayID(focused: focused), var strip = strips[displayID] else { return }

        // Raising a window waits on the app, so it comes after the strip has started to slide.
        var raiseAfter: String?

        switch action {
        case .focusLeft, .focusRight:
            guard let key = strip.moveFocus(by: action == .focusLeft ? -1 : 1) else { return }
            strips[displayID] = strip
            lastFocusedKey = key
            raiseAfter = key

        case .jumpToFirst, .jumpToLast:
            guard let key = (action == .jumpToFirst ? strip.focusFirst() : strip.focusLast()) else { return }
            strips[displayID] = strip
            lastFocusedKey = key
            raiseAfter = key

        case .moveLeft, .moveRight:
            guard strip.moveFocusedWindow(by: action == .moveLeft ? -1 : 1) else { return }
            strips[displayID] = strip

        case .cycleWidth, .cycleWidthBack:
            guard let index = strip.focusedIndex else { return }
            let next = StripLayout.nextPreset(
                after: strip.items[index].widthFraction,
                presets: config.widthPresets,
                forward: action == .cycleWidth)
            strip.items[index].widthFraction = next
            strip.items[index].maximized = false
            strips[displayID] = strip

        case .centerWindow:
            reveal(displayID, center: true)
            render(displayID, animated: true)
            return

        case .toggleFloating:
            toggleFloating()
            return

        case .toggleOverview, .togglePin, .recallPinned, .swipe:
            return
        }

        reveal(displayID)
        render(displayID, animated: true)
        if let raiseAfter { raiseWindow(raiseAfter) }
        persistSoon()
    }

    // MARK: - Focus

    func syncFocusFromSystem(focused: String?? = nil) {
        guard let key = focused ?? environment.focusedWindowKey() else { return }
        lastFocusedKey = key
        if let hit = stripContaining(key) {
            strips[hit.id]?.focusedKey = key
        }
    }

    /// The display keyboard actions apply to: where the focused window is, else the display under
    /// the pointer, else where the last strip window was focused (which can be out of date).
    func activeDisplayID(focused: String?? = nil) -> String? {
        if let key = focused ?? environment.focusedWindowKey(), let hit = stripContaining(key) { return hit.id }
        if let id = environment.displayID(at: environment.mouseLocation), strips[id] != nil { return id }
        if let key = lastFocusedKey, let hit = stripContaining(key) { return hit.id }
        return displayIDUnderMouse()
    }

    // MARK: - WindowWatcherDelegate

    func watcher(_ watcher: WindowSource, windowAppeared window: ManagedWindow) {
        overview.close()
        adopt(window)
    }

    func watcher(_ watcher: WindowSource, windowGone key: String) {
        // A window closed from the overview has already left its row; any other one closes the overview.
        if overviewClosingKeys.remove(key) == nil { overview.close() }
        floating.remove(key)
        forgetPin(key)
        ejected[key] = nil

        // Closing the window you were using: focus moves to the window that slides into its place,
        // instead of wherever the app or macOS decides (often a window far away on the strip).
        let now = CACurrentMediaTime()
        let wasInUse = lastFocusedKey == key || (previousFocusedKey == key && now - lastFocusChangeAt < 0.5)
        var neighbour: (displayID: String, key: String)?
        if wasInUse, let hit = stripContaining(key), let i = hit.strip.index(of: key) {
            let rest = hit.strip.items.filter { $0.key != key }
            if !rest.isEmpty { neighbour = (hit.id, rest[min(i, rest.count - 1)].key) }
        }
        if let neighbour {
            focusRevealWork?.cancel()
            strips[neighbour.displayID]?.focusedKey = neighbour.key
        }

        remove(key)

        if let neighbour {
            lastFocusedKey = neighbour.key
            // The focus change this causes must not scroll the strip anywhere else.
            ignoreFocusRevealUntil = now + 0.6
            raiseWindow(neighbour.key)
        }
    }

    func watcher(_ watcher: WindowSource, windowFocused key: String) {
        keepPinnedOnTop()
        if key != lastFocusedKey {
            previousFocusedKey = lastFocusedKey
            lastFocusChangeAt = CACurrentMediaTime()
        }
        lastFocusedKey = key
        guard let hit = stripContaining(key) else { return }
        guard interactiveDisplay == nil, CACurrentMediaTime() >= ignoreFocusRevealUntil else {
            strips[hit.id]?.focusedKey = key
            return
        }
        scheduleFocusReveal(key)
    }

    /// Scrolls the strip to a focused window a moment later, so a window close reported right after
    /// can cancel it. Focus notifications and app activations both end up here, so one change of
    /// focus scrolls and renders once.
    private func scheduleFocusReveal(_ key: String) {
        focusRevealWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning, self.lastFocusedKey == key,
                  let hit = self.stripContaining(key) else { return }
            self.strips[hit.id]?.focusedKey = key
            self.reveal(hit.id)
            self.render(hit.id, animated: true)
        }
        focusRevealWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + focusRevealDelay, execute: work)
    }

}

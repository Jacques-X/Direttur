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

    private let windowSource: WindowSource
    private let environment: StripEnvironment
    private let persistence: StripPersistence
    /// Marker file kept while running (see `WindowRescue`); nil disables it (tests).
    private let runMarker: URL?
    private let animationDuration: TimeInterval
    private let restoreTimeout: TimeInterval
    private let focusRevealDelay: TimeInterval
    private let swipe = SwipeReader()
    private var animators: [String: StripAnimator] = [:]

    private(set) var isRunning = false
    private var strips: [String: Strip] = [:]
    /// Scroll offset currently on screen (can lag behind `Strip.offset` during animation).
    private var rendered: [String: CGFloat] = [:]

    /// Everything the controller tracks about one window on a strip. Taking a window off the strip
    /// is a single `tracked[key] = nil`, so no per-window cache can be left behind.
    private struct Tracked {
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
    private var tracked: [String: Tracked] = [:]

    /// Windows the user took off the strip (float, tiling shortcuts). They are not adopted again.
    private var floating: Set<String> = []
    /// Windows a tiling shortcut took off the strip, and where they were, so Undo can put them back.
    private struct Ejected {
        let displayID: String
        let item: StripItem
        let index: Int
    }
    private var ejected: [String: Ejected] = [:]
    /// Windows the user pinned: they leave the strip, stay exactly where they are (same size and
    /// position), and are raised again whenever you move around the strip, so they stay on top.
    private var pinned: [String: ManagedWindow] = [:]
    /// Pinned window keys, oldest first; "Show Pinned Window" brings up the newest.
    private var pinOrder: [String] = []
    /// The strip window to go back to when "Show Pinned Window" is pressed again.
    private var recallReturnKey: String?
    private var keepOnTopWork: DispatchWorkItem?

    private var lastFocusedKey: String?
    /// The focus before the latest change, and when that change happened. Closing a window often
    /// makes its app focus another window a moment before the close is reported.
    private var previousFocusedKey: String?
    private var lastFocusChangeAt: CFTimeInterval = 0
    /// Focus changes scroll the strip a moment later, so a close can cancel the scroll that the
    /// app's own choice of next window would cause.
    private var focusRevealWork: DispatchWorkItem?
    private var ignoreFocusRevealUntil: CFTimeInterval = 0
    /// Until this time a mouse-up is not read as a drag (displays were just rearranged).
    private var dragQuietUntil: CFTimeInterval = 0
    /// When Direttur last raised a window of each app (by pid), and the pending app-activation handler.
    private var ownRaiseAt: [pid_t: CFTimeInterval] = [:]
    private var activationWork: DispatchWorkItem?
    private let overview = OverviewController()
    private let thumbnails = OverviewThumbnails()
    /// Refreshes the overview's previews while it is open.
    private var overviewRefreshTimer: Timer?
    /// Windows the overview just asked to close: their disappearing must not close the overview.
    private var overviewClosingKeys: Set<String> = []

    private var restorePlan: RestorePlan?
    /// The last layout of each display setup (see `StripSetups`), and the setup connected now.
    private var savedSetups: [String: [String: StripSnapshot.DisplayState]] = [:]
    private var currentSetupKey = ""
    /// What the displays looked like at the last layout (ids, frames, visible areas), and the pending
    /// debounced reaction to a change of screen parameters.
    private var displaySignature: [String] = []
    private var screensWork: DispatchWorkItem?

    private var interactiveDisplay: String?
    private var settleWork: DispatchWorkItem?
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
    private func raiseWindow(_ window: ManagedWindow) {
        ownRaiseAt[window.pid] = CACurrentMediaTime()
        window.raise()
    }

    private func raiseWindow(_ key: String) {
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
    private func forgetPlacements(includingParked: Bool = false) {
        for key in tracked.keys {
            tracked[key]?.appliedSize = nil
            tracked[key]?.lastPlaced = nil
            tracked[key]?.settledFrame = nil
            if includingParked { tracked[key]?.parked = false }
        }
    }

    // MARK: - Geometry helpers

    private func geometry(_ displayID: String) -> StripLayout.Geometry? {
        environment.geometry(for: displayID, config: config)
    }

    private func isEnabled(display id: String) -> Bool {
        !config.disabledDisplays.contains(id)
    }

    /// For keyboard actions: the strip under the pointer, else the first one that has windows.
    private func displayIDUnderMouse() -> String? {
        if let id = environment.displayID(at: environment.mouseLocation), strips[id] != nil { return id }
        return strips.filter { !$0.value.items.isEmpty }.keys.sorted().first ?? strips.keys.sorted().first
    }

    /// For swipes and modifier-scrolls: only the strip under `point`, and only if it has windows.
    /// Scrolling over an empty or switched-off display must not move a strip on another display.
    private func gestureDisplayID(at point: CGPoint) -> String? {
        guard let id = environment.displayID(at: point), let strip = strips[id], !strip.items.isEmpty else {
            return nil
        }
        return id
    }

    /// Every connected display where the strip is on gets a strip, even with no windows yet,
    /// so a display that was just plugged in is ready for windows dragged or opened there.
    private func ensureStripsForConnectedDisplays() {
        for id in environment.displayIDs where strips[id] == nil && isEnabled(display: id) && geometry(id) != nil {
            strips[id] = Strip()
        }
    }

    private func stripContaining(_ key: String) -> (id: String, strip: Strip)? {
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
    private func adopt(_ window: ManagedWindow, on displayID: String? = nil) {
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

    private func remove(_ key: String, animated: Bool = true) {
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
    private func render(_ displayID: String, animated: Bool) {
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
    private func windowFrames(_ strip: Strip, offset: CGFloat, in g: StripLayout.Geometry) -> [CGRect] {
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
    private func place(_ displayID: String, offset: CGFloat) {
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
    private func position(_ state: inout Tracked, at frame: CGRect, viewport: CGRect, otherDisplays others: [CGRect],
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
    private func reveal(_ displayID: String, center: Bool? = nil) {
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

    // MARK: - Window shortcuts (Rectangle-style) on strip windows

    /// What a Rectangle-style shortcut does to a window on the strip.
    enum WindowActionEffect: Equatable {
        /// The strip applies it and the window stays on the strip.
        case handled
        /// The shortcut places the window somewhere fixed on the screen (halves, thirds, corners…),
        /// which the strip can't keep, so the window leaves the strip and is tiled normally.
        case leavesStrip
    }

    /// How every window action treats a strip window. Kept in one place so tests can check that
    /// no shortcut is forgotten.
    static func effect(of action: WindowAction) -> WindowActionEffect {
        switch action {
        case .maximize, .almostMaximize, .maximizeHeight,
             .center, .centerHalf, .centerThird, .centerTwoThirds, .centerThreeFourths,
             .makeLarger, .makeSmaller, .makeWider, .makeNarrower, .makeTaller, .makeShorter,
             .moveLeft, .moveRight, .moveUp, .moveDown,
             .moveToNextDisplay, .moveToPrevDisplay, .undo:
            return .handled
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf,
             .leftThird, .rightThird, .leftTwoThirds, .rightTwoThirds,
             .leftFourth, .centerLeftFourth, .centerRightFourth, .rightFourth,
             .leftThreeFourths, .rightThreeFourths,
             .topLeft, .topRight, .bottomLeft, .bottomRight:
            return .leavesStrip
        }
    }

    /// Apps that get a fixed size from Center (⌃⌥C) instead of 75 % of the screen, on and off the
    /// strip. Finder's matches what it opens new windows at; Terminal gets the same.
    static let centerSizes: [String: CGSize] = [
        "com.apple.finder": CGSize(width: 940, height: 430),
        "com.apple.Terminal": CGSize(width: 940, height: 430),
    ]
    private static let undoDepth = 20

    /// Applies a Rectangle-style shortcut to a strip window so it gets the same result as off the
    /// strip, while staying on the strip:
    /// - Maximize / Almost Maximize: a screen of its own (press again to go back).
    /// - Center: 75 % of the screen, centered (Finder: its usual window size), like off the strip.
    /// - Center Half / Third / Two-Thirds / Three-Fourths: that width, full height, centered.
    /// - Larger / Smaller, Wider / Narrower, Taller / Shorter, Maximize Height: resize in place.
    /// - Move Left / Right: swap with the neighbour on the strip. Move Up / Down: nothing to do.
    /// - Next / Previous Display: join that display's strip (or leave the strip if it's off there).
    /// - Undo: reverts the last size change made with these shortcuts.
    /// Returns false when the window should leave the strip (see `effect(of:)`) or is not on it.
    func handleWindowAction(_ action: WindowAction, windowKey key: String) -> Bool {
        guard isRunning, tracked[key] != nil, let hit = stripContaining(key),
              let i = hit.strip.index(of: key), let g = geometry(hit.id),
              Self.effect(of: action) == .handled
        else { return false }

        var item = hit.strip.items[i]
        let before = item
        var centerOnScreen = false

        switch action {
        case .maximize, .almostMaximize:
            return toggleOwnScreen(windowKey: key, fill: action == .maximize)

        case .maximizeHeight:
            item.height = nil

        case .center:
            let size = Self.centerSizes[item.bundleId]
                ?? CGSize(width: g.viewport.width * 0.75, height: g.usableHeight * 0.75)
            item.widthFraction = Self.clampedFraction(StripLayout.fraction(forWidth: size.width, in: g))
            item.height = Self.height(Double(size.height), in: g)
            item.anchorX = nil
            item.anchorY = nil
            centerOnScreen = true

        case .centerHalf, .centerThird, .centerTwoThirds, .centerThreeFourths:
            let fractions: [WindowAction: Double] = [.centerHalf: 0.5, .centerThird: 1.0 / 3,
                                                     .centerTwoThirds: 2.0 / 3, .centerThreeFourths: 0.75]
            item.widthFraction = Self.clampedFraction(fractions[action] ?? 0.5)
            item.height = nil
            item.anchorX = nil
            item.anchorY = nil
            centerOnScreen = true

        case .makeLarger, .makeSmaller:
            let grow = action == .makeLarger
            item.widthFraction = Self.clampedFraction(item.widthFraction + (grow ? 0.1 : -0.1))
            let current = item.height ?? Double(g.usableHeight)
            item.height = Self.height(current * (grow ? 1.1 : 0.9), in: g)

        case .makeWider, .makeNarrower:
            item.widthFraction = Self.clampedFraction(item.widthFraction + (action == .makeWider ? 0.1 : -0.1))

        case .makeTaller, .makeShorter:
            let current = item.height ?? Double(g.usableHeight)
            item.height = Self.height(current + (action == .makeTaller ? 1 : -1) * 0.1 * Double(g.usableHeight), in: g)

        case .moveLeft, .moveRight:
            var strip = hit.strip
            strip.focusedKey = key
            strip.moveFocusedWindow(by: action == .moveLeft ? -1 : 1)
            strips[hit.id] = strip
            lastFocusedKey = key
            reveal(hit.id)
            render(hit.id, animated: true)
            persistSoon()
            return true

        case .moveUp, .moveDown:
            return true

        case .moveToNextDisplay, .moveToPrevDisplay:
            return moveToAdjacentDisplay(key, forward: action == .moveToNextDisplay)

        case .undo:
            guard let previous = tracked[key]?.undo.popLast() else { return true }
            item = previous

        default:
            return false
        }

        if action != .undo {
            pushUndo(before, for: key)
            item.maximized = false
        }
        var strip = hit.strip
        strip.items[i] = item
        strip.focusedKey = key
        strips[hit.id] = strip
        lastFocusedKey = key
        reveal(hit.id, center: centerOnScreen ? true : nil)
        render(hit.id, animated: true)
        persistSoon()
        return true
    }

    private static func clampedFraction(_ fraction: Double) -> Double {
        min(1, max(StripLayout.minFraction, fraction))
    }

    /// The space one item has on the strip at a scroll offset.
    static func slot(at index: Int, of strip: Strip, offset: CGFloat, in g: StripLayout.Geometry) -> CGRect? {
        let slots = StripLayout.frames(fractions: strip.fractions, offset: offset, in: g)
        return slots.indices.contains(index) ? slots[index] : nil
    }

    /// Where `frame` sits in the free space of `slot` (see `StripItem.anchorX`). Nil on an axis with no
    /// room to move, or when it is (near enough) centred.
    static func anchors(of frame: CGRect, in slot: CGRect) -> (x: Double?, y: Double?) {
        func anchor(_ position: CGFloat, _ free: CGFloat) -> Double? {
            guard free > 2 else { return nil }
            let value = Double(min(max(position / free, 0), 1))
            return abs(value - 0.5) < 0.02 ? nil : value
        }
        return (anchor(frame.minX - slot.minX, slot.width - frame.width),
                anchor(frame.minY - slot.minY, slot.height - frame.height))
    }

    /// A window height for the strip: nil (full height) when it would fill the screen.
    private static func height(_ height: Double, in g: StripLayout.Geometry) -> Double? {
        height >= Double(g.usableHeight) - 1 ? nil : max(120, height)
    }

    private func pushUndo(_ item: StripItem, for key: String) {
        tracked[key]?.undo.append(item)
        if let count = tracked[key]?.undo.count, count > Self.undoDepth {
            tracked[key]?.undo.removeFirst(count - Self.undoDepth)
        }
    }

    /// The display next to `id` (at `index` in `ids`) in the direction of travel: Next is to the right
    /// (or below), Previous to the left (or above). nil when there is no display that way.
    /// Without display frames (a minimal environment) displays are taken in list order.
    private func adjacentDisplay(of id: String, at index: Int, in ids: [String], forward: Bool) -> String? {
        let frames = ids.map { environment.displayFrame(for: $0) }
        guard frames.allSatisfy({ $0 != nil }), let current = frames[index] else {
            return ids[(index + (forward ? 1 : ids.count - 1)) % ids.count]
        }
        guard let found = SnapCycle.displayNeighbourIndex(of: current, forward: forward,
                                                           among: frames.compactMap { $0 }, yUp: false)
        else { return nil }
        return ids[found]
    }

    /// True when the strip is switched on for a display that is connected right now.
    func hasEnabledStrip(onDisplay displayID: String) -> Bool {
        isRunning && isEnabled(display: displayID) && geometry(displayID) != nil
    }

    /// A shortcut moved a window that is not on a strip onto a display that has one: the window joins
    /// it there, even if it had been floating or an earlier move off a strip had released it.
    func displayMoveFinished(windowKey key: String, onDisplay displayID: String) {
        guard isRunning, tracked[key] == nil, pinned[key] == nil, hasEnabledStrip(onDisplay: displayID),
              let window = windowSource.window(forKey: key), window.isEligible else { return }
        floating.remove(key)
        ejected[key] = nil
        adopt(window, on: displayID)
    }

    /// Moves a strip window to the next or previous display's strip. Returns false when the strip
    /// is switched off on that display, so the window leaves the strip and is moved normally.
    private func moveToAdjacentDisplay(_ key: String, forward: Bool) -> Bool {
        guard let hit = stripContaining(key), let item = hit.strip.items.first(where: { $0.key == key }) else { return false }
        let ids = environment.displayIDs
        guard ids.count > 1, let index = ids.firstIndex(of: hit.id) else { return true }   // one display: nothing to do
        guard let target = adjacentDisplay(of: hit.id, at: index, in: ids, forward: forward) else { return true }
        guard isEnabled(display: target), geometry(target) != nil else { return false }

        var from = hit.strip
        from.remove(key: key)
        strips[hit.id] = from
        var to = strips[target] ?? Strip()
        to.insert(item, at: nil, focus: true)       // beside that display's focused window
        strips[target] = to
        tracked[key]?.appliedSize = nil
        lastFocusedKey = key
        for id in [hit.id, target] {
            reveal(id)
            render(id, animated: true)
        }
        raiseWindow(key)
        persistSoon()
        return true
    }

    /// Maximize (`fill`) or Almost Maximize for a strip window. It gets a screen-wide slot and stays
    /// on the strip: Maximize fills the whole visible screen like it does off the strip, Almost
    /// Maximize keeps the strip's edge padding. Pressing the same shortcut again returns the window
    /// to the size it had before. Returns false when the window is not on a strip, so the normal
    /// maximize runs instead.
    func toggleOwnScreen(windowKey key: String, fill: Bool = true) -> Bool {
        guard isRunning, let state = tracked[key], let hit = stripContaining(key),
              let i = hit.strip.index(of: key) else { return false }
        var strip = hit.strip
        var item = strip.items[i]
        pushUndo(item, for: key)
        let screenWide = item.ownScreen && item.widthFraction > 0.98 && item.height == nil
        if screenWide && item.maximized == fill {
            // Already in that state: back to how it was.
            item.ownScreen = state.preOwnScreenOwnScreen ?? false
            item.widthFraction = state.preOwnScreenFraction ?? (config.screenPerWindow ? 0.6 : config.newWindowWidth)
            item.height = state.preOwnScreenHeight
            item.maximized = false
            tracked[key]?.preOwnScreenFraction = nil
            tracked[key]?.preOwnScreenHeight = nil
            tracked[key]?.preOwnScreenOwnScreen = nil
        } else {
            // Remember the size to go back to, unless it is just switching between the two
            // screen-wide states (then the size from before the first one is kept).
            if !screenWide || state.preOwnScreenFraction == nil {
                tracked[key]?.preOwnScreenFraction = item.widthFraction
                tracked[key]?.preOwnScreenHeight = item.height
                tracked[key]?.preOwnScreenOwnScreen = item.ownScreen
            }
            item.height = nil
            item.ownScreen = true
            item.widthFraction = 1
            item.maximized = fill
        }
        strip.items[i] = item
        strip.focusedKey = key
        strips[hit.id] = strip
        lastFocusedKey = key
        reveal(hit.id)
        render(hit.id, animated: true)
        persistSoon()
        return true
    }

    /// Takes a window off the strip because a tiling shortcut (halves, thirds, corners…) is about
    /// to place it. Undo puts it back where it was. Pinned and floating windows are left as they are.
    func release(windowKey key: String) {
        guard tracked[key] != nil, let hit = stripContaining(key), let i = hit.strip.index(of: key) else { return }
        ejected[key] = Ejected(displayID: hit.id, item: hit.strip.items[i], index: i)
        detachToFloating(key)
    }

    /// Undo after a tiling shortcut took the window off the strip: put it back where it was.
    /// Returns false when there is nothing to restore (then the normal undo runs).
    func restoreEjected(windowKey key: String) -> Bool {
        guard isRunning, tracked[key] == nil, let saved = ejected.removeValue(forKey: key),
              let window = windowSource.window(forKey: key), window.isEligible,
              geometry(saved.displayID) != nil
        else { return false }
        floating.remove(key)
        tracked[key] = Tracked(window)
        var strip = strips[saved.displayID] ?? Strip()
        strip.insert(saved.item, at: min(saved.index, strip.items.count), focus: true)
        strips[saved.displayID] = strip
        lastFocusedKey = key
        reveal(saved.displayID)
        render(saved.displayID, animated: true)
        raiseWindow(window)
        persistSoon()
        return true
    }

    // MARK: - Pinning

    /// Pins the focused window above the strip, or unpins it if it is already pinned. A pinned window
    /// keeps its size and position and stays on top while you scroll the strip beneath it.
    private func togglePin() {
        syncFocusFromSystem()
        guard let key = environment.focusedWindowKey() ?? lastFocusedKey else { return }
        if pinned[key] != nil {
            unpin(key)
            return
        }
        guard let window = tracked[key]?.window ?? windowSource.window(forKey: key), window.isEligible else { return }
        pinned[key] = window
        pinOrder.append(key)
        if tracked[key] != nil {
            detachToFloating(key)     // leaves the strip without being moved or resized
        } else {
            floating.insert(key)
        }
        window.raiseKeepingFocus()
        showMessage("Window pinned", "pin.fill")
    }

    /// Returns a pinned window to the strip.
    private func unpin(_ key: String) {
        guard let window = pinned[key] else { return }
        forgetPin(key)
        floating.remove(key)
        adopt(window)
        showMessage("Window unpinned", "pin.slash")
    }

    private func forgetPin(_ key: String) {
        pinned[key] = nil
        pinOrder.removeAll { $0 == key }
        if pinned.isEmpty { recallReturnKey = nil }
    }

    /// "Show Pinned Window". macOS keeps the active app's windows above all others, so a pinned
    /// window ends up behind the strip window you move to. This brings the newest pinned window
    /// properly to the front by activating it (with any other pinned windows just behind it).
    /// Pressed while a pinned window is in front, it goes back to the strip window you were on.
    private func recallPinned() {
        guard let newest = pinOrder.last, let window = pinned[newest] else { return }
        let focused = environment.focusedWindowKey()

        if let focused, pinned[focused] != nil {
            let back = recallReturnKey.flatMap { tracked[$0] != nil ? $0 : nil }
                ?? activeDisplayID().flatMap { strips[$0]?.focusedKey }
            recallReturnKey = nil
            guard let back, let hit = stripContaining(back) else { return }
            lastFocusedKey = back
            strips[hit.id]?.focusedKey = back
            reveal(hit.id)
            render(hit.id, animated: true)
            raiseWindow(back)
            return
        }

        if let focused, tracked[focused] != nil { recallReturnKey = focused }
        for key in pinOrder.dropLast() { pinned[key]?.raiseKeepingFocus() }
        raiseWindow(window)
    }

    /// Raises every pinned window above whatever was just brought forward. Debounced, and it does
    /// not activate the pinned window's app, so keyboard focus stays where it is.
    private func keepPinnedOnTop() {
        guard !pinned.isEmpty else { return }
        keepOnTopWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pinned.values.forEach { $0.raiseKeepingFocus() }
        }
        keepOnTopWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    private func toggleFloating() {
        guard let key = lastFocusedKey else { return }
        if tracked[key] != nil {
            detachToFloating(key)
        } else if let window = windowSource.window(forKey: key) {
            floating.remove(key)
            adopt(window)
        }
    }

    private func detachToFloating(_ key: String) {
        guard let window = tracked[key]?.window else { return }
        floating.insert(key)
        // A window that was peeking in from the side should not stay half off-screen.
        if let hit = stripContaining(key), let g = geometry(hit.id), let frame = window.frame,
           !g.viewport.contains(frame) {
            let x = min(max(frame.minX, g.viewport.minX), max(g.viewport.minX, g.viewport.maxX - frame.width))
            let y = min(max(frame.minY, g.viewport.minY), max(g.viewport.minY, g.viewport.maxY - frame.height))
            window.setPosition(CGPoint(x: x, y: y))
        }
        remove(key)
    }

    // MARK: - Focus

    private func syncFocusFromSystem(focused: String?? = nil) {
        guard let key = focused ?? environment.focusedWindowKey() else { return }
        lastFocusedKey = key
        if let hit = stripContaining(key) {
            strips[hit.id]?.focusedKey = key
        }
    }

    /// The display keyboard actions apply to: where the focused window is, else the display under
    /// the pointer, else where the last strip window was focused (which can be out of date).
    private func activeDisplayID(focused: String?? = nil) -> String? {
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

    // MARK: - User drags and resizes

    /// How far (points) a window may be from where the strip put it before it counts as dragged.
    private static let dragTolerance: CGFloat = 6

    /// The window the user just dragged or resized, if any. When the mouse button is released the
    /// focused strip window is compared with where the strip put it; a click (on the Dock, in a
    /// window, on the menu bar) leaves it where it was, so it is not mistaken for a drag, and no
    /// notification per animation frame is needed.
    private func userMovedWindowKeys() -> [String] {
        guard !animators.values.contains(where: { $0.isRunning }),
              CACurrentMediaTime() >= dragQuietUntil,
              let key = environment.focusedWindowKey(), let state = tracked[key], !state.parked,
              let settled = state.settledFrame, let frame = state.window.frame
        else { return [] }
        let tolerance = Self.dragTolerance
        let moved = abs(frame.minX - settled.minX) > tolerance || abs(frame.minY - settled.minY) > tolerance
        let resized = abs(frame.width - settled.width) > tolerance || abs(frame.height - settled.height) > tolerance
        return moved || resized ? [key] : []
    }

    /// Called when the mouse button is released. If the user moved or resized a strip window,
    /// reorder it, move it to another display's strip, or adopt its new width.
    func userInteractionEnded() {
        guard isRunning else { return }
        let keys = userMovedWindowKeys()
        guard !keys.isEmpty else { return }
        var dirty: Set<String> = []

        for key in keys {
            guard let state = tracked[key], !state.parked else { continue }
            let window = state.window
            guard window.isEligible, let frame = window.frame else {
                remove(key)
                continue
            }
            guard let hit = stripContaining(key) else { continue }

            let targetID = environment.displayID(containing: frame)
            // It is wherever the user dropped it; glide from there into its new place.
            tracked[key]?.lastPlaced = nil
            tracked[key]?.layoutOrigin = nil

            if targetID != hit.id, isEnabled(display: targetID), let g = geometry(targetID) {
                // Dropped on another display: join that display's strip at the matching position.
                var from = hit.strip
                guard let item = from.items.first(where: { $0.key == key }) else { continue }
                from.remove(key: key)
                strips[hit.id] = from

                var to = strips[targetID] ?? Strip()
                let frames = StripLayout.frames(fractions: to.fractions, offset: rendered[targetID] ?? to.offset, in: g)
                let index = frames.filter { $0.midX < frame.midX }.count
                to.insert(item, at: index)
                strips[targetID] = to
                tracked[key]?.appliedSize = nil
                dirty.insert(hit.id)
                dirty.insert(targetID)
                continue
            }

            guard let g = geometry(hit.id) else { continue }
            var strip = hit.strip
            let base = state.settledFrame?.size ?? state.appliedSize
            let widthChanged = base.map { abs(frame.width - $0.width) > 6 } ?? false
            let heightChanged = base.map { abs(frame.height - $0.height) > 6 } ?? false
            if widthChanged || heightChanged {
                // The user resized it: remember the new size.
                if let i = strip.index(of: key) { strip.items[i].maximized = false }
                if widthChanged {
                    strip.setFraction(StripLayout.fraction(forWidth: frame.width, in: g), for: key)
                }
                if heightChanged, let i = strip.index(of: key) {
                    strip.items[i].height = frame.height >= g.usableHeight - 6 ? nil : Double(frame.height)
                }
                // Resizing from an edge moves the window too: keep it where it ended up in its space.
                if let i = strip.index(of: key),
                   let slot = Self.slot(at: i, of: strip, offset: rendered[hit.id] ?? strip.offset, in: g),
                   slot.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                    (strip.items[i].anchorX, strip.items[i].anchorY) = Self.anchors(of: frame, in: slot)
                }
            } else if let i = strip.index(of: key), !strip.items[i].maximized,
                      let slot = Self.slot(at: i, of: strip, offset: rendered[hit.id] ?? strip.offset, in: g),
                      slot.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                // Moved within its own space on the strip: it stays exactly where it was put.
                (strip.items[i].anchorX, strip.items[i].anchorY) = Self.anchors(of: frame, in: slot)
            } else {
                // The user dragged it into another window's space: reorder by where it was dropped.
                let others = strip.items.filter { $0.key != key }
                let frames = StripLayout.frames(fractions: others.map(\.slotFraction),
                                                offset: rendered[hit.id] ?? strip.offset, in: g)
                strip.move(key: key, to: frames.filter { $0.midX < frame.midX }.count)
            }
            strip.focusedKey = key
            strips[hit.id] = strip
            dirty.insert(hit.id)
        }

        for id in dirty {
            reveal(id)
            render(id, animated: true)
        }
        if !dirty.isEmpty { persistSoon() }
    }

    // MARK: - Overview

    /// Opens the overview on every display that has a strip: each shows its strip zoomed out, and windows
    /// can be dragged from one display's row to another's. The keyboard goes to the display you are
    /// working on.
    /// `onPointerDisplay`: a trackpad swipe, which (like sideways swipes and modifier-scrolling) means the
    /// display under the pointer, not wherever a window was last focused.
    private func toggleOverview(onPointerDisplay: Bool = false) {
        if overview.isOpen {
            overview.close(exit: .dismiss)
            return
        }
        syncFocusFromSystem()
        let pointerID = onPointerDisplay ? gestureDisplayID(at: environment.mouseLocation) : nil
        let keyID = pointerID ?? activeDisplayID()

        var displays: [OverviewController.Display] = []
        for (id, strip) in strips.sorted(by: { $0.key < $1.key }) {
            guard isEnabled(display: id), let screen = environment.screen(for: id), let g = geometry(id) else { continue }
            let total = StripLayout.extents(fractions: strip.fractions, in: g).total
            let visibleOffset = StripLayout.clamp(offset: rendered[id] ?? strip.offset, total: total, in: g)
            // The strip unscrolled, where it is on screen now, and where it will be once each window is selected.
            let slots = StripLayout.frames(fractions: strip.fractions, offset: 0, in: g)
            let unscrolled = windowFrames(strip, offset: 0, in: g)
            let live = windowFrames(strip, offset: visibleOffset, in: g)
            func relative(_ frame: CGRect) -> CGRect { frame.offsetBy(dx: -g.viewport.minX, dy: -g.viewport.minY) }

            var items: [OverviewController.Item] = []
            var selected: Int?
            for (index, item) in strip.items.enumerated() {
                guard let window = tracked[item.key]?.window else { continue }
                // The same reveal as `reveal(_:)` does once this window is the focused one.
                let revealOffset = StripLayout.offsetToReveal(
                    index: index, fractions: strip.fractions, current: strip.offset,
                    center: config.centerFocused, in: g)
                if item.key == strip.focusedKey { selected = items.count }
                items.append(OverviewController.Item(
                    key: item.key,
                    title: window.title.isEmpty ? item.title : window.title,
                    appName: NSRunningApplication(processIdentifier: window.pid)?.localizedName ?? "",
                    icon: NSRunningApplication(processIdentifier: window.pid)?.icon,
                    stripFrame: relative(unscrolled[index]),
                    slotFrame: relative(slots[index]),
                    liveFrame: live[index],
                    revealedFrame: windowFrames(strip, offset: revealOffset, in: g)[index]))
            }
            displays.append(OverviewController.Display(
                id: id, screen: screen, items: items, selected: selected ?? 0,
                viewport: g.viewport, stripOffset: visibleOffset, edgeInset: g.edgeInset,
                slotGap: g.slotGap, centerFocused: config.centerFocused,
                glideDuration: animationDuration))
        }
        guard displays.contains(where: { !$0.items.isEmpty }) else { return }

        overview.show(displays: displays, keyDisplayID: keyID, thumbnails: thumbnails.cache)
        refreshOverviewThumbnails()
        // Previews stay live while the overview is open.
        overviewRefreshTimer?.invalidate()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.refreshOverviewThumbnails() }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        overviewRefreshTimer = timer
    }

    /// Captures a fresh picture of every window in an enabled strip and hands it to the overview.
    private func refreshOverviewThumbnails() {
        guard overview.isOpen else { return }
        var targets: [(key: String, id: CGWindowID)] = []
        for (id, strip) in strips where isEnabled(display: id) {
            for item in strip.items where tracked[item.key]?.window != nil {
                if let number = OverviewThumbnails.windowNumber(forKey: item.key) {
                    targets.append((item.key, number))
                }
            }
        }
        thumbnails.refresh(targets) { [weak self] key, image in self?.overview.setThumbnail(image, for: key) }
    }

    private func stopOverviewRefresh() {
        overviewRefreshTimer?.invalidate()
        overviewRefreshTimer = nil
    }

    /// The user picked a window in the overview: bring the strip to it.
    private func overviewSelected(_ key: String) {
        guard let hit = stripContaining(key) else { return }
        lastFocusedKey = key
        strips[hit.id]?.focusedKey = key
        reveal(hit.id)
        render(hit.id, animated: true)
        raiseWindow(key)
        keepPinnedOnTop()
        persistSoon()
    }

    /// The user closed a window from the overview (× button or ⌘W): press its close button. The strip
    /// reacts to the window going away through `windowGone`, as for any other close.
    private func overviewCloseWindow(_ key: String) {
        guard let window = tracked[key]?.window else { return }
        overviewClosingKeys.insert(key)
        window.requestClose()
        // A window that stays open (it asked to save) must not leave the key behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.overviewClosingKeys.remove(key)
        }
    }

    /// The user dragged windows into a new order in the overview.
    private func overviewReordered(_ id: String, _ keys: [String]) {
        guard var strip = strips[id] else { return }
        let byKey = Dictionary(strip.items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var items = keys.compactMap { byKey[$0] }
        // Windows that appeared while the overview was open keep their place at the end.
        items.append(contentsOf: strip.items.filter { !keys.contains($0.key) })
        strip.items = items
        strips[id] = strip
        reveal(id)
        render(id, animated: false)
        persistSoon()
    }

    /// A window was dragged from one display's row to another's: it joins that display's strip at the
    /// dropped position. Returns false when it cannot (the strip is off there, or the window is gone).
    private func overviewMoved(_ key: String, to target: String, at index: Int) -> Bool {
        guard let hit = stripContaining(key), hit.id != target,
              let item = hit.strip.items.first(where: { $0.key == key }),
              isEnabled(display: target), geometry(target) != nil else { return false }
        var from = hit.strip
        from.remove(key: key)
        strips[hit.id] = from
        var to = strips[target] ?? Strip()
        to.insert(item, at: index, focus: true)
        strips[target] = to
        tracked[key]?.appliedSize = nil
        lastFocusedKey = key
        for id in [hit.id, target] {
            reveal(id)
            render(id, animated: true)
        }
        persistSoon()
        return true
    }

    // MARK: - Scroll modifier and swipe

    /// Two-finger scroll with the scroll modifier held. `location` is in global (AX) coordinates.
    func scroll(byPixels dx: CGFloat, at location: CGPoint) {
        guard isRunning else { return }
        if interactiveDisplay == nil {
            guard let id = gestureDisplayID(at: location) else { return }
            interactiveDisplay = id
            animators[id]?.cancel()
        }
        guard let id = interactiveDisplay, var strip = strips[id], let g = geometry(id) else { return }

        let sign: CGFloat = config.swipe.invertDirection ? 1 : -1
        let total = StripLayout.extents(fractions: strip.fractions, in: g).total
        strip.offset = StripLayout.clamp(offset: strip.offset + sign * dx, total: total, in: g)
        strips[id] = strip
        place(id, offset: strip.offset)

        // Scrolling has no explicit end, so settle shortly after the last event.
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.interactiveDisplay == id else { return }
            self.interactiveDisplay = nil
            self.settle(id, velocity: 0)
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func updateSwipe() {
        guard isRunning, config.swipe.enabled || config.overviewGesture else {
            swipe.stop()
            return
        }
        swipe.configure(fingerCount: config.swipe.fingerCount)
        swipe.onEvent = { [weak self] event in self?.handleSwipe(event) }
        swipe.start()
    }

    private func handleSwipe(_ event: SwipeEvent, fromMouse: Bool = false) {
        // Swipes come from the trackpad directly, not through the event tap, so check the pause here.
        guard isRunning, !EventBus.shared.isPausedNow else { return }
        let sign: CGFloat = config.swipe.invertDirection ? -1 : 1

        // While the overview is open the swipe moves along its row instead of scrolling the strip.
        if overview.isOpen {
            switch event {
            case .moved(let dx): overview.swipeMoved(dx: config.swipe.invertDirection ? -dx : dx)
            case .ended(let velocity): overview.swipeEnded(velocity: config.swipe.invertDirection ? -velocity : velocity)
            case .vertical(let up): if !up { overview.close(exit: .dismiss) }
            case .began: break
            }
            return
        }

        switch event {
        case .vertical(let up):
            // Swipe up opens the overview. Any strip scrolling that began is settled where it is.
            if let id = interactiveDisplay {
                interactiveDisplay = nil
                settle(id, velocity: 0)
            }
            if up && (config.overviewGesture || fromMouse) { toggleOverview(onPointerDisplay: true) }

        case .began:
            guard config.swipe.enabled || fromMouse else { return }
            guard let id = gestureDisplayID(at: environment.mouseLocation) else { return }
            settleWork?.cancel()
            interactiveDisplay = id
            animators[id]?.cancel()

        case .moved(let dx):
            guard config.swipe.enabled || fromMouse else { return }
            guard let id = interactiveDisplay, var strip = strips[id], let g = geometry(id) else { return }
            // The strip follows the fingers: fingers right, content right, so the offset shrinks.
            let delta = CGFloat(dx) * g.viewport.width * CGFloat(config.swipe.sensitivity) * Self.swipeGain * sign
            let total = StripLayout.extents(fractions: strip.fractions, in: g).total
            strip.offset = StripLayout.clamp(offset: strip.offset - delta, total: total, in: g)
            strips[id] = strip
            place(id, offset: strip.offset)

        case .ended(let velocity):
            guard let id = interactiveDisplay, let g = geometry(id) else { return }
            interactiveDisplay = nil
            let pixelsPerSecond = CGFloat(velocity) * g.viewport.width * CGFloat(config.swipe.sensitivity) * Self.swipeGain * sign
            settle(id, velocity: pixelsPerSecond)
        }
    }

    /// A mouse button held and dragged (the Swipe the Strip action). The strip follows the pointer one to
    /// one, then settles with momentum on release, exactly like a trackpad swipe. Main thread.
    func mouseSwipe(_ event: MouseSwipeEvent) {
        guard isRunning else { return }
        let id = interactiveDisplay ?? gestureDisplayID(at: environment.mouseLocation)
        // Pixels to the trackpad's 0...1 scale, so the same code handles both.
        let scale = id.flatMap { self.geometry($0) }.map { $0.viewport.width * CGFloat(config.swipe.sensitivity) * Self.swipeGain }
        switch event {
        case .began: handleSwipe(.began, fromMouse: true)
        case .moved(let pixels):
            guard let scale else { return }
            handleSwipe(.moved(dx: Double(pixels / scale)), fromMouse: true)
        case .ended(let velocity):
            guard let scale else { handleSwipe(.ended(velocity: 0), fromMouse: true); return }
            handleSwipe(.ended(velocity: Double(velocity / scale)), fromMouse: true)
        case .vertical(let up): handleSwipe(.vertical(up: up), fromMouse: true)
        }
    }

    /// A swipe across the full trackpad scrolls this many screen widths.
    private static let swipeGain: CGFloat = 1.6

    /// Finishes a swipe or scroll: apply momentum, align to a window edge, and focus the window
    /// that now fills most of the screen. `velocity` is in pixels per second in finger direction.
    private func settle(_ displayID: String, velocity: CGFloat) {
        guard var strip = strips[displayID], let g = geometry(displayID) else { return }

        let projected = strip.offset - (config.swipe.momentum ? velocity * 0.18 : 0)
        strip.offset = StripLayout.snappedOffset(near: projected, fractions: strip.fractions, in: g)

        let frames = StripLayout.frames(fractions: strip.fractions, offset: strip.offset, in: g)
        var best: (key: String, visible: CGFloat)?
        for (item, frame) in zip(strip.items, frames) {
            let overlap = frame.intersection(g.viewport)
            let visible = overlap.isNull ? 0 : overlap.width
            if visible > (best?.visible ?? 0) { best = (item.key, visible) }
        }

        var focusChanged: String?
        if let key = best?.key, key != strip.focusedKey {
            strip.focusedKey = key
            focusChanged = key
        }
        strips[displayID] = strip
        render(displayID, animated: true)

        if let key = focusChanged {
            lastFocusedKey = key
            // The focus notification this causes must not scroll the strip away from the snapped spot.
            ignoreFocusRevealUntil = CACurrentMediaTime() + 0.8
            raiseWindow(key)
        }
        persistSoon()
    }

    // MARK: - Displays and Spaces

    /// Called when displays are added, removed or rearranged (internal for tests).
    /// `followUp`: the second pass a moment later (see below).
    func screensChanged(followUp: Bool = false) {
        guard isRunning else { return }
        environment.refreshDisplays()

        // Nothing changed (macOS posts this for many reasons): leave everything alone. When only the
        // usable area of a display changed (Dock or menu bar shown or hidden, a resolution change that
        // keeps the layout), the windows glide to their new sizes instead of a full re-layout.
        if !followUp {
            let signature = currentDisplaySignature()
            if signature == displaySignature { return }
            let before = displaySignature.map { $0.split(separator: "|", maxSplits: 2).prefix(2).joined(separator: "|") }
            let after = signature.map { $0.split(separator: "|", maxSplits: 2).prefix(2).joined(separator: "|") }
            displaySignature = signature
            if before == after {
                for id in strips.keys {
                    reveal(id)
                    render(id, animated: true)
                }
                return
            }
        }
        displaySignature = currentDisplaySignature()

        let connected = environment.displayIDs
        let valid = Set(connected)

        // A different set of displays: remember the layout of the setup we are leaving, and if the
        // new one was seen before, put every window back where it was on it.
        // A setup saved with old display ids is found under its current ids once its displays are back.
        let legacy = environment.legacyDisplayIDs
        if !legacy.isEmpty, !savedSetups.isEmpty {
            savedSetups = StripSnapshot(displays: [:], setups: savedSetups).migratingDisplayIDs(legacy).setups
        }
        let newSetup = StripSetups.key(for: connected)
        if newSetup != currentSetupKey {
            if !currentSetupKey.isEmpty { savedSetups[currentSetupKey] = currentLayout() }
            currentSetupKey = newSetup
            if let saved = savedSetups[newSetup] {
                restoreLayout(saved, connected: connected)
            }
        }

        // Windows of a display that was unplugged move to the main display's strip.
        if let primary = connected.first {
            for (id, strip) in strips where !valid.contains(id) {
                var target = strips[primary] ?? Strip()
                for item in strip.items { target.insert(item, at: target.items.count, focus: false) }
                strips[primary] = target
                strips[id] = nil
                rendered[id] = nil
                animators[id]?.cancel()
                animators[id] = nil
            }
        }

        ensureStripsForConnectedDisplays()

        forgetPlacements(includingParked: true)
        // Moves macOS makes while rearranging displays are not the user's: until things have settled,
        // a mouse-up is not read as a drag.
        dragQuietUntil = CACurrentMediaTime() + 1.5
        for id in strips.keys {
            reveal(id)
            render(id, animated: false)
        }
        persistSoon()

        // macOS keeps shuffling windows for a moment after the notification (restoring windows to
        // the display they were last on), so lay everything out once more when that has settled.
        if !followUp {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.screensChanged(followUp: true)
            }
        }
    }

    /// Display changes arrive in bursts (unplugging one monitor can post several notifications), so
    /// the reaction waits until they stop.
    private func scheduleScreensChanged() {
        screensWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.screensChanged() }
        screensWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// One line per display: "id|frame|usable area".
    private func currentDisplaySignature() -> [String] {
        environment.displayIDs.map { id in
            let frame = environment.displayFrame(for: id).map { "\($0)" } ?? "?"
            let usable = geometry(id).map { "\($0.viewport)" } ?? "?"
            return "\(id)|\(frame)|\(usable)"
        }
    }

    /// Takes a display's windows off the strip and makes sure they are on screen.
    private func releaseDisplay(_ displayID: String) {
        guard let strip = strips[displayID], let g = geometry(displayID) else { return }
        animators[displayID]?.cancel()
        var cascade: CGFloat = 0
        for item in strip.items {
            guard let window = tracked[item.key]?.window else { continue }
            rescue(window, in: g, cascade: cascade)
            cascade += 1
            floating.insert(item.key)
            tracked[item.key] = nil
        }
        strips[displayID] = nil
        rendered[displayID] = nil
    }

    private func rescueAllWindows() {
        for (id, strip) in strips {
            guard let g = geometry(id) else { continue }
            var cascade: CGFloat = 0
            for item in strip.items {
                guard let state = tracked[item.key] else { continue }
                let visible = state.window.frame.map { StripLayout.isVisible($0, in: g.viewport) } ?? false
                if state.parked || !visible {
                    rescue(state.window, in: g, cascade: cascade)
                    cascade += 1
                }
            }
        }
    }

    private func rescue(_ window: ManagedWindow, in g: StripLayout.Geometry, cascade: CGFloat) {
        let size = window.frame?.size ?? CGSize(width: 800, height: 600)
        let width = min(size.width, g.usableWidth)
        let height = min(size.height, g.usableHeight)
        let origin = CGPoint(x: g.viewport.minX + g.padding + 30 * cascade,
                             y: g.viewport.minY + g.padding + 30 * cascade)
        window.setFrame(CGRect(origin: origin, size: CGSize(width: width, height: height)))
    }

    // MARK: - Persistence

    /// The layout to save. Saved windows whose apps have not reopened yet keep their place, so
    /// rearranging the strip right after launch no longer loses (or skips saving) the rest.
    func snapshot() -> StripSnapshot {
        let layout = currentLayout()
        var setups = savedSetups
        if !currentSetupKey.isEmpty { setups[currentSetupKey] = layout }
        return StripSnapshot(displays: layout, setup: currentSetupKey.isEmpty ? nil : currentSetupKey, setups: setups)
    }

    /// Puts strip windows where a saved layout for this display setup had them (see `StripSetups.arrange`).
    private func restoreLayout(_ saved: [String: StripSnapshot.DisplayState], connected: [String]) {
        let current = strips.mapValues(\.items)
        let arranged = StripSetups.arrange(current: current, saved: saved.mapValues(\.items),
                                           connected: connected.filter { isEnabled(display: $0) })
        for id in strips.keys where arranged[id] == nil {
            strips[id] = nil
            rendered[id] = nil
            animators[id]?.cancel()
            animators[id] = nil
        }
        for (id, items) in arranged {
            var strip = strips[id] ?? Strip()
            let focused = strip.focusedKey
            strip.items = items
            strip.focusedKey = items.contains { $0.key == focused } ? focused : items.first?.key
            strip.offset = CGFloat(saved[id]?.offset ?? Double(strip.offset))
            strips[id] = strip
            // The saved widths and heights need applying.
            for item in items { tracked[item.key]?.appliedSize = nil }
        }
    }

    /// The layout of every strip now, including saved windows whose apps haven't reopened yet.
    private func currentLayout() -> [String: StripSnapshot.DisplayState] {
        var layout: [String: StripSnapshot.DisplayState] = [:]
        let pending = restorePlan?.unclaimed ?? [:]
        for id in Set(strips.keys).union(pending.keys) {
            var items: [StripItem] = (strips[id]?.items ?? []).map { item in
                var copy = item
                if let title = tracked[item.key]?.window.title, !title.isEmpty { copy.title = title }
                return copy
            }
            var ranks: [Int?] = items.map { tracked[$0.key]?.restoreRank }
            for entry in pending[id] ?? [] {
                let index = RestorePlan.insertionIndex(forRank: entry.rank, among: ranks) ?? items.count
                items.insert(entry.item, at: index)
                ranks.insert(entry.rank, at: index)
            }
            guard !items.isEmpty else { continue }
            layout[id] = StripSnapshot.DisplayState(items: items, offset: Double(strips[id]?.offset ?? 0))
        }
        return layout
    }

    private func persistSoon() {
        persistence.saveSoon { [weak self] in self?.snapshot() }
    }

    private func saveNow() {
        persistence.saveNow(snapshot())
    }
}

/// What a held and dragged mouse button tells the strip (pixels and pixels per second, finger direction).
enum MouseSwipeEvent {
    case began
    case moved(pixels: CGFloat)
    case ended(velocity: CGFloat)
    case vertical(up: Bool)
}

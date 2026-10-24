import AppKit
import ApplicationServices
import QuartzCore

/// Owns the strips (one per display) and keeps real windows in step with them.
/// Main thread only, like `WindowModule`'s Accessibility work.
final class StripController: WindowWatcherDelegate {

    /// The running controller, so `WindowModule` can hand windows over to / take them from the strip.
    static var current: StripController?

    private(set) var config: StripConfig

    private let windowWatcher = WindowWatcher()
    private let persistence: StripPersistence
    private let swipe = SwipeReader()
    private var animators: [String: StripAnimator] = [:]

    private var isRunning = false
    private var strips: [String: Strip] = [:]
    /// Scroll offset currently on screen (can lag behind `Strip.offset` during animation).
    private var rendered: [String: CGFloat] = [:]
    private var windows: [String: ManagedWindow] = [:]
    private var floating: Set<String> = []
    private var appliedSize: [String: CGSize] = [:]
    private var lastPlaced: [String: CGPoint] = [:]
    private var parked: Set<String> = []
    /// Moves we make ourselves also trigger Accessibility notifications; ignore them until this time.
    private var suppressUntil: [String: CFTimeInterval] = [:]
    /// Windows the user may have dragged or resized; resolved when the mouse button is released.
    private var touched: Set<String> = []
    private var lastFocusedKey: String?
    private var ignoreFocusRevealUntil: CFTimeInterval = 0
    private var preOwnScreenFraction: [String: Double] = [:]
    private let overview = OverviewController()
    private let thumbnails = OverviewThumbnails()
    private var overviewDisplay: String?
    /// Windows the user pinned: they leave the strip, stay exactly where they are (same size and
    /// position), and are raised again whenever you move around the strip, so they stay on top.
    private var pinned: [String: ManagedWindow] = [:]
    private var keepOnTopWork: DispatchWorkItem?
    private var preOwnScreenHeight: [String: Double?] = [:]

    private var restorePlan: RestorePlan?
    private var restoreRank: [String: Int] = [:]

    private var interactiveDisplay: String?
    private var settleWork: DispatchWorkItem?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    init(config: StripConfig, persistence: StripPersistence = StripPersistence()) {
        self.config = config
        self.persistence = persistence
    }

    // MARK: - Status (for the settings screen)

    var swipeFailure: String? { swipe.failureReason }

    func isManaged(windowKey key: String) -> Bool {
        windows[key] != nil
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        // If Conductor dies while windows are parked off-screen, the next launch sees this and rescues them.
        WindowRescue.markRunning()
        windowWatcher.excludedBundleIds = Set(config.excludedBundleIds)
        windowWatcher.delegate = self
        restorePlan = persistence.load().map { RestorePlan(snapshot: $0) }

        adoptInitial(windowWatcher.start())

        // Saved windows whose apps never reappear are forgotten after a while.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            self?.restorePlan = nil
        }

        observers.append((NotificationCenter.default, NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.screensChanged() }))
        observers.append((NSWorkspace.shared.notificationCenter, NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.rescan() }
        }))

        // Clicking an app in the Dock (or Cmd-Tab) brings the strip to that app's window.
        observers.append((NSWorkspace.shared.notificationCenter, NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self?.appActivated(app) }
        }))

        overview.onSelect = { [weak self] key in self?.overviewSelected(key) }
        overview.onReorder = { [weak self] keys in self?.overviewReordered(keys) }
        overview.onClose = { [weak self] in self?.overviewDisplay = nil }


        updateSwipe()
    }

    private func appActivated(_ app: NSRunningApplication) {
        guard isRunning, interactiveDisplay == nil else { return }
        keepPinnedOnTop()
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var ref: CFTypeRef?
        var key: String?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &ref) == .success,
           let value = ref, CFGetTypeID(value) == AXUIElementGetTypeID() {
            let candidate = WindowMover.shared.windowIdentifier(of: value as! AXUIElement)
            if windows[candidate] != nil { key = candidate }
        }
        if key == nil, let bundle = app.bundleIdentifier {
            // No usable focused window (it may be parked off-screen): use the app's last or first strip window.
            let mine = strips.values.flatMap(\.items).filter { $0.bundleId == bundle && windows[$0.key] != nil }
            key = mine.first(where: { $0.key == lastFocusedKey })?.key ?? mine.first?.key
        }
        guard let key, let hit = stripContaining(key) else { return }
        lastFocusedKey = key
        strips[hit.id]?.focusedKey = key
        reveal(hit.id)
        render(hit.id, animated: true)
        windows[key]?.raise()
    }

    func stop() {
        guard isRunning else { return }
        saveNow()
        isRunning = false
        settleWork?.cancel()
        animators.values.forEach { $0.cancel() }
        animators.removeAll()
        swipe.stop()
        swipe.onEvent = nil
        overview.onSelect = nil
        overview.onReorder = nil
        overview.onClose = nil
        overview.close(animated: false)
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()

        // Windows parked off-screen would otherwise be lost, so bring everything back.
        rescueAllWindows()
        WindowRescue.clearMarker()

        windowWatcher.stop()
        windowWatcher.delegate = nil
        strips.removeAll()
        rendered.removeAll()
        windows.removeAll()
        floating.removeAll()
        appliedSize.removeAll()
        lastPlaced.removeAll()
        parked.removeAll()
        suppressUntil.removeAll()
        preOwnScreenFraction.removeAll()
        preOwnScreenHeight.removeAll()
        pinned.removeAll()
        keepOnTopWork?.cancel()
        touched.removeAll()
        restorePlan = nil
        restoreRank.removeAll()
        interactiveDisplay = nil
    }

    func update(config new: StripConfig) {
        let old = config
        config = new

        if new.enabled && !isRunning { start(); return }
        if !new.enabled && isRunning { stop(); return }
        guard isRunning else { return }

        windowWatcher.excludedBundleIds = Set(new.excludedBundleIds)

        if old.gap != new.gap || old.outerPadding != new.outerPadding || old.screenPerWindow != new.screenPerWindow {
            appliedSize.removeAll()
            lastPlaced.removeAll()
        }

        // Displays that were just switched off give their windows back; newly enabled ones pick them up.
        let newlyDisabled = Set(new.disabledDisplays).subtracting(old.disabledDisplays)
        for id in newlyDisabled {
            releaseDisplay(id)
        }
        if !Set(old.disabledDisplays).subtracting(new.disabledDisplays).isEmpty { rescan() }

        for id in strips.keys {
            reveal(id)
            render(id, animated: true)
        }
        updateSwipe()
    }

    // MARK: - Geometry helpers

    private func geometry(_ displayID: String) -> StripLayout.Geometry? {
        guard let screen = StripDisplays.screen(withID: displayID) else { return nil }
        return StripDisplays.geometry(for: screen, config: config)
    }

    private func isEnabled(display id: String) -> Bool {
        !config.disabledDisplays.contains(id)
    }

    private func displayIDUnderMouse() -> String? {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            let id = StripDisplays.id(for: screen)
            if strips[id] != nil { return id }
        }
        return strips.keys.sorted().first
    }

    private func displayID(atAXPoint point: CGPoint) -> String? {
        for screen in NSScreen.screens where ScreenHelper.quartzToAX(rect: screen.frame).contains(point) {
            let id = StripDisplays.id(for: screen)
            if strips[id] != nil { return id }
        }
        return displayIDUnderMouse()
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

    private func placement(for window: ManagedWindow, frame: CGRect, initial: Bool) -> Placement? {
        if let claim = restorePlan?.claim(key: window.key, bundleId: window.bundleId, title: window.title),
           StripDisplays.screen(withID: claim.displayID) != nil,
           isEnabled(display: claim.displayID) {
            return Placement(displayID: claim.displayID, fraction: claim.fraction, rank: claim.rank,
                             ownScreen: claim.ownScreen, height: claim.height)
        }

        let screen = ScreenHelper.screen(containingAXRect: frame)
        let id = StripDisplays.id(for: screen)
        guard isEnabled(display: id) else { return nil }

        // A window joining the strip keeps the size it already has.
        let g = geometry(id) ?? StripDisplays.geometry(for: screen, config: config)
        let fraction = StripLayout.fraction(forWidth: frame.width, in: g)
        let height: Double? = frame.height < g.usableHeight - 6 ? Double(frame.height) : nil
        return Placement(displayID: id, fraction: fraction, rank: nil, height: height)
    }

    private func adoptInitial(_ existing: [ManagedWindow]) {
        var entries: [(window: ManagedWindow, plan: Placement, sortKey: Double)] = []
        for window in existing {
            guard windows[window.key] == nil, !floating.contains(window.key),
                  let frame = window.frame,
                  let plan = placement(for: window, frame: frame, initial: true)
            else { continue }
            // Restored windows keep their saved order; the rest follow, left to right.
            let sortKey = plan.rank.map(Double.init) ?? (10_000 + Double(frame.minX))
            entries.append((window, plan, sortKey))
        }
        entries.sort { $0.sortKey < $1.sortKey }

        for entry in entries {
            let window = entry.window
            windows[window.key] = window
            var strip = strips[entry.plan.displayID] ?? Strip()
            let item = StripItem(key: window.key, bundleId: window.bundleId,
                                 title: window.title, widthFraction: entry.plan.fraction,
                                 ownScreen: entry.plan.ownScreen, height: entry.plan.height)
            strip.insert(item, at: strip.items.count, focus: false)
            strips[entry.plan.displayID] = strip
            if let rank = entry.plan.rank { restoreRank[window.key] = rank }
        }

        let systemFocus = currentSystemFocusKey()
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

    private func adopt(_ window: ManagedWindow) {
        guard isRunning, windows[window.key] == nil, !floating.contains(window.key),
              let frame = window.frame,
              let plan = placement(for: window, frame: frame, initial: false)
        else { return }

        windows[window.key] = window
        var strip = strips[plan.displayID] ?? Strip()
        let item = StripItem(key: window.key, bundleId: window.bundleId,
                             title: window.title, widthFraction: plan.fraction,
                             ownScreen: plan.ownScreen, height: plan.height)

        var position: Int?
        if let rank = plan.rank {
            position = rankedPosition(in: strip, rank: rank)
            restoreRank[window.key] = rank
        }
        // A window coming back from a saved layout should not steal focus.
        strip.insert(item, at: position, focus: plan.rank == nil)
        strips[plan.displayID] = strip

        if plan.rank == nil { lastFocusedKey = window.key }
        reveal(plan.displayID)
        render(plan.displayID, animated: true)
        persistSoon()
    }

    /// Where a restored window belongs among windows that were also restored.
    private func rankedPosition(in strip: Strip, rank: Int) -> Int? {
        if let lastLower = strip.items.lastIndex(where: { (restoreRank[$0.key] ?? Int.max) < rank }) {
            return lastLower + 1
        }
        if let firstHigher = strip.items.firstIndex(where: { (restoreRank[$0.key] ?? -1) > rank }) {
            return firstHigher
        }
        return nil
    }

    private func remove(_ key: String, animated: Bool = true) {
        let hit = stripContaining(key)
        windows[key] = nil
        appliedSize[key] = nil
        lastPlaced[key] = nil
        parked.remove(key)
        touched.remove(key)
        suppressUntil[key] = nil
        restoreRank[key] = nil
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
        for window in windowWatcher.rescan() { adopt(window) }
        for window in windowWatcher.allWindows where windows[window.key] == nil && !floating.contains(window.key) {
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

        if animated && abs(from - to) > 0.5 {
            animator.animate(duration: 0.28, frame: { [weak self] progress in
                self?.place(displayID, offset: from + (to - from) * CGFloat(progress))
            }, completion: { [weak self] in
                self?.place(displayID, offset: to)
            })
        } else {
            animator.cancel()
            place(displayID, offset: to)
        }
    }

    /// Where each window sits: its own width, centered inside its slot on the strip.
    private func windowFrames(_ strip: Strip, offset: CGFloat, in g: StripLayout.Geometry) -> [CGRect] {
        let slots = StripLayout.frames(fractions: strip.fractions, offset: offset, in: g)
        return zip(strip.items, slots).map { item, slot in
            var frame = slot
            if item.ownScreen || g.screenSlots {
                let w = min(slot.width, StripLayout.width(forFraction: item.widthFraction, in: g))
                frame.origin.x = slot.minX + (slot.width - w) / 2
                frame.size.width = w
            }
            if let height = item.height {
                let h = min(slot.height, max(StripLayout.minWidth, CGFloat(height)))
                frame.origin.y = slot.minY + (slot.height - h) / 2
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
        let now = CACurrentMediaTime()

        for (index, item) in strip.items.enumerated() {
            guard let window = windows[item.key] else { continue }
            let target = frames[index].size
            if let applied = appliedSize[item.key],
               abs(applied.width - target.width) < 1, abs(applied.height - target.height) < 1 {
                continue
            }

            let origin = parked.contains(item.key)
                ? CGPoint(x: frames[index].minX, y: StripDisplays.parkingY)
                : frames[index].origin
            suppressUntil[item.key] = now + 0.5
            window.setFrame(CGRect(origin: origin, size: target))
            lastPlaced[item.key] = origin
            appliedSize[item.key] = target

            // Some apps enforce a minimum size. Honour what the app actually gave us.
            if let actual = window.frame, actual.width > target.width + 2 {
                strip.items[index].widthFraction = StripLayout.fraction(forWidth: actual.width, in: g)
                appliedSize[item.key] = actual.size
                fractionsChanged = true
            }
        }
        if fractionsChanged { strips[displayID] = strip }
    }

    /// Positions every window for a given scroll offset. Windows fully off-screen are parked.
    private func place(_ displayID: String, offset: CGFloat) {
        guard let strip = strips[displayID], let g = geometry(displayID) else { return }
        rendered[displayID] = offset
        keepPinnedOnTop()
        let frames = windowFrames(strip, offset: offset, in: g)
        let now = CACurrentMediaTime()

        for (item, frame) in zip(strip.items, frames) {
            guard let window = windows[item.key] else { continue }
            suppressUntil[item.key] = now + 0.35

            if StripLayout.isVisible(frame, in: g.viewport) {
                parked.remove(item.key)
                if let last = lastPlaced[item.key], abs(last.x - frame.minX) < 0.5, abs(last.y - frame.minY) < 0.5 {
                    continue
                }
                lastPlaced[item.key] = frame.origin
                window.setPosition(frame.origin)
            } else if !parked.contains(item.key) {
                parked.insert(item.key)
                let spot = CGPoint(x: frame.minX, y: StripDisplays.parkingY)
                lastPlaced[item.key] = spot
                window.setPosition(spot)
            }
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
        syncFocusFromSystem()
        guard let displayID = activeDisplayID(), var strip = strips[displayID] else { return }

        switch action {
        case .focusLeft, .focusRight:
            guard let key = strip.moveFocus(by: action == .focusLeft ? -1 : 1) else { return }
            strips[displayID] = strip
            lastFocusedKey = key
            windows[key]?.raise()

        case .jumpToFirst, .jumpToLast:
            guard let key = (action == .jumpToFirst ? strip.focusFirst() : strip.focusLast()) else { return }
            strips[displayID] = strip
            lastFocusedKey = key
            windows[key]?.raise()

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
            strips[displayID] = strip

        case .centerWindow:
            reveal(displayID, center: true)
            render(displayID, animated: true)
            return

        case .toggleFloating:
            toggleFloating()
            return

        case .toggleOverview, .togglePin:
            return
        }

        reveal(displayID)
        render(displayID, animated: true)
        persistSoon()
    }

    /// Resize and nudge shortcuts on a strip window. Width changes stay on the strip (the window
    /// is re-centered in its slot); height is fixed, and moving or centering is already handled by the
    /// strip, so those do nothing. Returns false for everything else (halves, thirds, ...), which
    /// still hands the window back to the desktop.
    func handleWindowAction(_ action: WindowAction, windowKey key: String) -> Bool {
        guard isRunning, windows[key] != nil, let hit = stripContaining(key),
              let i = hit.strip.index(of: key) else { return false }
        let step = 0.1
        var delta: Double?
        switch action {
        case .makeLarger, .makeWider: delta = step
        case .makeSmaller, .makeNarrower: delta = -step
        case .makeTaller, .makeShorter:
            guard let g = geometry(hit.id) else { return true }
            var strip = hit.strip
            let current = strip.items[i].height ?? Double(g.usableHeight)
            let next = current + (action == .makeTaller ? 1 : -1) * 0.1 * Double(g.usableHeight)
            strip.items[i].height = next >= Double(g.usableHeight) - 1 ? nil : max(120, next)
            strips[hit.id] = strip
            render(hit.id, animated: true)
            persistSoon()
            return true
        case .center:
            // Snap the window back to the middle of its slot (and scroll the strip so it is centered).
            lastPlaced[key] = nil
            appliedSize[key] = nil
            strips[hit.id]?.focusedKey = key
            lastFocusedKey = key
            reveal(hit.id, center: true)
            render(hit.id, animated: true)
            return true
        case .moveLeft, .moveRight, .moveUp, .moveDown:
            return true
        default:
            return false
        }
        guard let delta else { return false }
        var strip = hit.strip
        strip.items[i].widthFraction = min(1, max(StripLayout.minFraction, strip.items[i].widthFraction + delta))
        strip.focusedKey = key
        strips[hit.id] = strip
        lastFocusedKey = key
        reveal(hit.id)
        render(hit.id, animated: true)
        persistSoon()
        return true
    }

    /// "Maximize" for a strip window: it gets a screen-wide slot and stays on the strip.
    /// Pressing it again returns the window to its previous width. Returns false when the
    /// window is not on a strip, so the normal maximize runs instead.
    func toggleOwnScreen(windowKey key: String) -> Bool {
        guard isRunning, windows[key] != nil, let hit = stripContaining(key),
              let i = hit.strip.index(of: key) else { return false }
        var strip = hit.strip
        var item = strip.items[i]
        let isFull = item.widthFraction > 0.98 && (item.ownScreen || config.screenPerWindow)
        if isFull {
            item.ownScreen = false
            item.widthFraction = preOwnScreenFraction[key] ?? (config.screenPerWindow ? 0.6 : config.newWindowWidth)
            item.height = preOwnScreenHeight[key] ?? nil
        } else {
            preOwnScreenFraction[key] = item.widthFraction
            preOwnScreenHeight[key] = item.height
            item.height = nil
            item.ownScreen = true
            item.widthFraction = 1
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

    /// Hands a window back to normal desktop behaviour (used by tiling shortcuts and drag-to-snap).
    func release(windowKey key: String) {
        if pinned[key] != nil {
            // About to be tiled by hand: it is no longer pinned.
            pinned[key] = nil
            return
        }
        detachToFloating(key)
    }

    // MARK: - Pinning

    /// Pins the focused window above the strip, or unpins it if it is already pinned. A pinned window
    /// keeps its size and position and stays on top while you scroll the strip beneath it.
    private func togglePin() {
        syncFocusFromSystem()
        guard let key = currentSystemFocusKey() ?? lastFocusedKey else { return }
        if pinned[key] != nil {
            unpin(key)
            return
        }
        guard let window = windows[key] ?? windowWatcher.window(forKey: key), window.isEligible else { return }
        pinned[key] = window
        if windows[key] != nil {
            detachToFloating(key)     // leaves the strip without being moved or resized
        } else {
            floating.insert(key)
        }
        window.raiseKeepingFocus()
    }

    /// Returns a pinned window to the strip.
    private func unpin(_ key: String) {
        guard let window = pinned[key] else { return }
        pinned[key] = nil
        floating.remove(key)
        adopt(window)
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
        if windows[key] != nil {
            detachToFloating(key)
        } else if let window = windowWatcher.window(forKey: key) {
            floating.remove(key)
            adopt(window)
        }
    }

    private func detachToFloating(_ key: String) {
        guard let window = windows[key] else { return }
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

    private func currentSystemFocusKey() -> String? {
        guard let element = WindowMover.shared.focusedWindow() else { return nil }
        return WindowMover.shared.windowIdentifier(of: element)
    }

    private func syncFocusFromSystem() {
        guard let key = currentSystemFocusKey() else { return }
        lastFocusedKey = key
        if let hit = stripContaining(key) {
            strips[hit.id]?.focusedKey = key
        }
    }

    private func activeDisplayID() -> String? {
        if let key = lastFocusedKey, let hit = stripContaining(key) { return hit.id }
        return displayIDUnderMouse()
    }

    // MARK: - WindowWatcherDelegate

    func watcher(_ watcher: WindowWatcher, windowAppeared window: ManagedWindow) {
        overview.close()
        adopt(window)
    }

    func watcher(_ watcher: WindowWatcher, windowGone key: String) {
        overview.close()
        floating.remove(key)
        pinned[key] = nil
        remove(key)
    }

    func watcher(_ watcher: WindowWatcher, windowFocused key: String) {
        keepPinnedOnTop()
        lastFocusedKey = key
        guard let hit = stripContaining(key) else { return }
        strips[hit.id]?.focusedKey = key
        guard interactiveDisplay == nil, CACurrentMediaTime() >= ignoreFocusRevealUntil else { return }
        reveal(hit.id)
        render(hit.id, animated: true)
    }

    func watcher(_ watcher: WindowWatcher, windowChanged key: String) {
        guard windows[key] != nil else { return }
        if animators.values.contains(where: { $0.isRunning }) { return }
        if let until = suppressUntil[key], CACurrentMediaTime() < until { return }
        touched.insert(key)
    }

    // MARK: - User drags and resizes

    /// Called when the mouse button is released. If the user moved or resized a strip window,
    /// reorder it, move it to another display's strip, or adopt its new width.
    func userInteractionEnded() {
        guard isRunning, !touched.isEmpty else { return }
        let keys = touched
        touched.removeAll()
        var dirty: Set<String> = []

        for key in keys {
            guard let window = windows[key], !parked.contains(key) else { continue }
            guard window.isEligible, let frame = window.frame else {
                remove(key)
                continue
            }
            guard let hit = stripContaining(key) else { continue }

            let targetScreen = ScreenHelper.screen(containingAXRect: frame)
            let targetID = StripDisplays.id(for: targetScreen)
            lastPlaced[key] = nil

            if targetID != hit.id, isEnabled(display: targetID) {
                // Dropped on another display: join that display's strip at the matching position.
                var from = hit.strip
                guard let item = from.items.first(where: { $0.key == key }) else { continue }
                from.remove(key: key)
                strips[hit.id] = from

                var to = strips[targetID] ?? Strip()
                let g = geometry(targetID) ?? StripDisplays.geometry(for: targetScreen, config: config)
                let frames = StripLayout.frames(fractions: to.fractions, offset: rendered[targetID] ?? to.offset, in: g)
                let index = frames.filter { $0.midX < frame.midX }.count
                to.insert(item, at: index)
                strips[targetID] = to
                appliedSize[key] = nil
                dirty.insert(hit.id)
                dirty.insert(targetID)
                continue
            }

            guard let g = geometry(hit.id) else { continue }
            var strip = hit.strip
            let widthChanged = appliedSize[key].map { abs(frame.width - $0.width) > 6 } ?? false
            let heightChanged = appliedSize[key].map { abs(frame.height - $0.height) > 6 } ?? false
            if widthChanged || heightChanged {
                // The user resized it: remember the new size.
                if widthChanged {
                    strip.setFraction(StripLayout.fraction(forWidth: frame.width, in: g), for: key)
                }
                if heightChanged, let i = strip.index(of: key) {
                    strip.items[i].height = frame.height >= g.usableHeight - 6 ? nil : Double(frame.height)
                }
            } else {
                // The user dragged it along the strip: reorder by where it was dropped.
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

    private func toggleOverview() {
        if overview.isOpen {
            overview.close()
            return
        }
        syncFocusFromSystem()
        guard let id = activeDisplayID(), let strip = strips[id], !strip.items.isEmpty,
              let screen = StripDisplays.screen(withID: id) else { return }

        var items: [OverviewController.Item] = []
        var targets: [(key: String, id: CGWindowID)] = []
        for item in strip.items {
            guard let window = windows[item.key] else { continue }
            let size = window.frame?.size ?? CGSize(width: 1600, height: 1000)
            items.append(OverviewController.Item(
                key: item.key,
                title: window.title.isEmpty ? item.title : window.title,
                aspect: size.width / max(1, size.height),
                icon: NSRunningApplication(processIdentifier: window.pid)?.icon))
            if let number = OverviewThumbnails.windowNumber(forKey: item.key) {
                targets.append((item.key, number))
            }
        }
        guard !items.isEmpty else { return }

        let selected = strip.focusedKey.flatMap { focused in items.firstIndex { $0.key == focused } } ?? 0
        overviewDisplay = id
        overview.show(on: screen, items: items, selected: selected, thumbnails: thumbnails.cache)
        thumbnails.refresh(targets) { [weak self] key, image in self?.overview.setThumbnail(image, for: key) }
    }

    /// The user picked a window in the overview: bring the strip to it.
    private func overviewSelected(_ key: String) {
        guard let hit = stripContaining(key) else { return }
        lastFocusedKey = key
        strips[hit.id]?.focusedKey = key
        reveal(hit.id)
        render(hit.id, animated: true)
        windows[key]?.raise()
        keepPinnedOnTop()
        persistSoon()
    }

    /// The user dragged windows into a new order in the overview.
    private func overviewReordered(_ keys: [String]) {
        guard let id = overviewDisplay, var strip = strips[id] else { return }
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

    // MARK: - Scroll modifier and swipe

    /// Two-finger scroll with the scroll modifier held. `location` is in global (AX) coordinates.
    func scroll(byPixels dx: CGFloat, at location: CGPoint) {
        guard isRunning else { return }
        if interactiveDisplay == nil {
            guard let id = displayID(atAXPoint: location) else { return }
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

    private func handleSwipe(_ event: SwipeEvent) {
        // Swipes come from the trackpad directly, not through the event tap, so check the pause here.
        guard isRunning, !EventBus.shared.isPausedNow else { return }
        let sign: CGFloat = config.swipe.invertDirection ? -1 : 1

        // While the overview is open the swipe turns the ring instead of scrolling the strip.
        if overview.isOpen {
            switch event {
            case .moved(let dx): overview.swipeMoved(dx: config.swipe.invertDirection ? -dx : dx)
            case .ended(let velocity): overview.swipeEnded(velocity: config.swipe.invertDirection ? -velocity : velocity)
            case .vertical(let up): if !up { overview.close() }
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
            if up && config.overviewGesture { toggleOverview() }

        case .began:
            guard config.swipe.enabled else { return }
            guard let id = displayIDUnderMouse() else { return }
            settleWork?.cancel()
            interactiveDisplay = id
            animators[id]?.cancel()

        case .moved(let dx):
            guard config.swipe.enabled else { return }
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
            windows[key]?.raise()
        }
        persistSoon()
    }

    // MARK: - Displays and Spaces

    private func screensChanged() {
        guard isRunning else { return }
        let valid = Set(NSScreen.screens.map { StripDisplays.id(for: $0) })

        // Windows of a display that was unplugged move to the main display's strip.
        if let primary = NSScreen.screens.first.map({ StripDisplays.id(for: $0) }) {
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

        appliedSize.removeAll()
        lastPlaced.removeAll()
        parked.removeAll()
        for id in strips.keys {
            reveal(id)
            render(id, animated: false)
        }
        persistSoon()
    }

    /// Takes a display's windows off the strip and makes sure they are on screen.
    private func releaseDisplay(_ displayID: String) {
        guard let strip = strips[displayID], let g = geometry(displayID) else { return }
        animators[displayID]?.cancel()
        var cascade: CGFloat = 0
        for item in strip.items {
            guard let window = windows[item.key] else { continue }
            rescue(window, in: g, cascade: cascade)
            cascade += 1
            floating.insert(item.key)
            windows[item.key] = nil
            appliedSize[item.key] = nil
            lastPlaced[item.key] = nil
            parked.remove(item.key)
        }
        strips[displayID] = nil
        rendered[displayID] = nil
    }

    private func rescueAllWindows() {
        for (id, strip) in strips {
            guard let g = geometry(id) else { continue }
            var cascade: CGFloat = 0
            for item in strip.items {
                guard let window = windows[item.key] else { continue }
                if parked.contains(item.key) || !(window.frame.map { StripLayout.isVisible($0, in: g.viewport) } ?? false) {
                    rescue(window, in: g, cascade: cascade)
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

    private func snapshot() -> StripSnapshot? {
        // While saved windows are still waiting for their apps to launch, keep the old file.
        if restorePlan?.hasUnclaimed == true { return nil }
        var snapshot = StripSnapshot()
        for (id, strip) in strips where !strip.items.isEmpty {
            let items = strip.items.map { item -> StripItem in
                var copy = item
                if let title = windows[item.key]?.title, !title.isEmpty { copy.title = title }
                return copy
            }
            snapshot.displays[id] = StripSnapshot.DisplayState(items: items, offset: Double(strip.offset))
        }
        return snapshot
    }

    private func persistSoon() {
        persistence.saveSoon { [weak self] in self?.snapshot() }
    }

    private func saveNow() {
        if let snapshot = snapshot() { persistence.saveNow(snapshot) }
    }
}

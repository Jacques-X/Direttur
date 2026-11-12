import AppKit
import CoreGraphics

/// Window management module. Listens for configured hotkeys via the EventBus
/// and moves/resizes the frontmost window using AXUIElement.
final class WindowModule: EventConsumer {

    /// The running module, for actions triggered elsewhere (mouse gestures, sequences, links).
    static weak var current: WindowModule?

    /// Runs a window action on the focused window, as its shortcut would. Main thread.
    func run(_ action: WindowAction) {
        perform(action: action)
    }

    // `config` and `shortcuts` are written on main (update) and read on the input thread.
    private let lock = NSLock()
    private var config: WindowsConfig
    private let mover = WindowMover.shared
    private let history: WindowHistory
    private var shortcuts: [HotkeyParser.Combo: WindowAction] = [:]
    /// Input-thread only: keys whose key-down was swallowed, so their key-up is swallowed too.
    private var suppressedKeyUps: Set<CGKeyCode> = []
    private var drag: DragState?
    private var snapRestoreFrames: [String: CGRect] = [:]
    private var previewWindow: NSWindow?
    /// Where the snap preview is headed (Cocoa space), or nil while it is hidden or fading out.
    private var previewTarget: CGRect?
    /// Main thread only: glides for shortcut moves, and the last half snap (for size cycling).
    private let glide = WindowGlide()
    private var lastSnap: SnapCycle.Last?
    /// Input-thread only: timestamp of the last leftMouseDragged dispatched to main.
    private var lastDragDispatch: CFAbsoluteTime = 0
    /// Cap so snapRestoreFrames can't grow without bound across long sessions.
    private static let maxSnapRestoreEntries = 64

    private struct DragState {
        let window: AXUIElement
        let windowId: String
        let originalAXFrame: CGRect
        var pendingAction: WindowAction?
        var startPoint: CGPoint
        var didBegin = false
    }

    init(config: WindowsConfig) {
        self.config = config
        self.history = WindowHistory(maxDepth: config.undoHistoryDepth)
        buildShortcutMap()
        QuitOnClose.shared.update(config: config)
    }

    func update(config: WindowsConfig) {
        lock.withLock { self.config = config }
        if !config.enabled || !config.snapToEdges.enabled {
            drag = nil
            hidePreview()
        }
        history.updateMaxDepth(config.undoHistoryDepth)
        buildShortcutMap()
        QuitOnClose.shared.update(config: config)
    }

    // MARK: - EventConsumer

    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Events this module never looks at (most of them) leave before any lock is taken.
        switch type {
        case .keyDown, .keyUp, .leftMouseDown, .leftMouseDragged, .leftMouseUp: break
        default: return Unmanaged.passUnretained(event)
        }
        // Only what is needed is read, not a copy of the whole configuration.
        let (enabled, snapEnabled, shortcuts) = lock.withLock { (config.enabled, config.snapToEdges.enabled, self.shortcuts) }
        guard enabled else { return Unmanaged.passUnretained(event) }

        if snapEnabled {
            handleDrag(type: type, event: event)
        }

        switch type {
        case .keyDown:
            // Combo(event:) normalizes flags, so a dictionary lookup matches exactly like combo.matches(event:).
            let combo = HotkeyParser.Combo(event: event)
            guard let action = shortcuts[combo] else { return Unmanaged.passUnretained(event) }
            suppressedKeyUps.insert(combo.keyCode)
            // Holding the key repeats key-downs: only the step-wise actions (grow, shrink, nudge) repeat.
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 && !action.repeatsWhenHeld {
                return nil
            }
            // Dispatch on main thread (AXUIElement must be called from main)
            DispatchQueue.main.async { [weak self] in
                self?.perform(action: action)
            }
            return nil  // suppress the hotkey event

        case .keyUp:
            // The key-down was swallowed, so the app must not see a key-up for it either.
            let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            if suppressedKeyUps.remove(code) != nil { return nil }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    func inputSuspended() {
        suppressedKeyUps.removeAll()
    }

    // MARK: - Drag snapping

    private func handleDrag(type: CGEventType, event: CGEvent) {
        // IMPORTANT: AX APIs (focusedWindow, getFrame, setFrame) MUST be called from the
        // main thread. handleDrag is called from the CGEventTap callback thread, so we
        // capture only the event location here and dispatch all AX work to DispatchQueue.main.
        //
        // COORDINATES: CGEvent.location is in CG global coordinates (top-left origin) —
        // the same space as AX frames. NSScreen frames are Cocoa coordinates (bottom-left
        // origin), so we flip the point once here and work in Cocoa space throughout.
        switch type {
        case .leftMouseDown:
            let point = ScreenHelper.axToQuartz(point: event.location)
            DispatchQueue.main.async { [weak self] in
                self?.captureWindowForDrag(at: point)
            }

        case .leftMouseDragged:
            // Coalesce: drag events arrive at hundreds of Hz; dispatching each one
            // floods the main queue. ~30 Hz is plenty for snap-zone feedback.
            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastDragDispatch >= 1.0 / 30.0 else { break }
            lastDragDispatch = now
            let point = ScreenHelper.axToQuartz(point: event.location)
            DispatchQueue.main.async { [weak self] in
                guard let self, var drag = self.drag else { return }
                if !drag.didBegin {
                    guard hypot(point.x - drag.startPoint.x, point.y - drag.startPoint.y) >= 6 else { return }
                    drag.didBegin = true
                    if let restore = self.snapRestoreFrames.removeValue(forKey: drag.windowId) {
                        self.mover.setFrame(restore, on: drag.window)
                    }
                }
                let action = self.snapAction(at: point)
                drag.pendingAction = action
                self.drag = drag
                self.showPreview(for: action, at: point)
            }

        case .leftMouseUp:
            let location = ScreenHelper.axToQuartz(point: event.location)
            DispatchQueue.main.async { [weak self] in
                guard let self, let drag = self.drag else { return }
                if drag.didBegin, let action = self.snapAction(at: location),
                   let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }) ?? NSScreen.main,
                   let quartzTarget = WindowActions.targetFrame(for: action, screen: screen) {
                    self.history.push(windowId: drag.windowId, frame: drag.originalAXFrame)
                    if self.snapRestoreFrames.count >= Self.maxSnapRestoreEntries {
                        // Simple pressure valve — stale window IDs are never reported to us,
                        // so drop everything rather than grow without bound.
                        self.snapRestoreFrames.removeAll()
                    }
                    self.snapRestoreFrames[drag.windowId] = drag.originalAXFrame
                    // Glide from where it was let go into the zone, like a keyboard snap.
                    let axTarget = ScreenHelper.quartzToAX(rect: quartzTarget)
                    let bounds = ScreenHelper.quartzToAX(rect: screen.visibleFrame)
                    let duration = self.config.animate ? Double(self.config.animationDurationMs) / 1000 : 0
                    if let current = self.mover.getFrame(of: drag.window) {
                        self.glide.move(drag.window, id: drag.windowId, from: current, to: axTarget,
                                        within: bounds, duration: duration)
                    } else {
                        self.mover.setFrame(axTarget, on: drag.window)
                    }
                }
                self.drag = nil
                self.hidePreview()
            }

        default:
            break
        }
    }

    /// Performs the AX work for a mouse-down event. Must be called on the main thread.
    private func captureWindowForDrag(at point: CGPoint) {
        drag = nil
        guard let window = mover.focusedWindow(), let axFrame = mover.getFrame(of: window) else { return }
        let quartzFrame = ScreenHelper.axToQuartz(rect: axFrame)
        guard quartzFrame.contains(point), point.y >= quartzFrame.maxY - 48 else { return }
        let id = mover.windowIdentifier(of: window)
        // Windows on the strip are placed by the strip, so edge snapping leaves them alone.
        if StripController.current?.isManaged(windowKey: id) == true { return }
        drag = DragState(window: window, windowId: id, originalAXFrame: axFrame, startPoint: point)
    }

    private func snapAction(at point: CGPoint) -> WindowAction? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return nil }
        let frame = screen.visibleFrame
        // Compute per-axis thresholds so a 2.5 % fraction feels consistent on any display size.
        let fraction = lock.withLock { config.snapToEdges.thresholdFraction }
        let thresholdX = frame.width  * CGFloat(fraction)
        let thresholdY = frame.height * CGFloat(fraction)
        let nearLeft   = point.x <= frame.minX + thresholdX
        let nearRight  = point.x >= frame.maxX - thresholdX
        let nearTop    = point.y >= frame.maxY - thresholdY
        let nearBottom = point.y <= frame.minY + thresholdY

        if nearTop && nearLeft { return .topLeft }
        if nearTop && nearRight { return .topRight }
        if nearBottom && nearLeft { return .bottomLeft }
        if nearBottom && nearRight { return .bottomRight }
        if nearTop { return .maximize }
        if nearLeft { return .leftHalf }
        if nearRight { return .rightHalf }
        return nil
    }

    private func showPreview(for action: WindowAction?, at point: CGPoint) {
        guard let action,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
              let frame = WindowActions.targetFrame(for: action, screen: screen) else {
            hidePreview()
            return
        }
        // A rounded tint, inset a little from the zone, that glides from zone to zone.
        let target = frame.insetBy(dx: 6, dy: 6)
        let window = previewWindow ?? makePreviewWindow(frame: target)
        guard previewTarget != target || !window.isVisible else { return }
        let appearing = previewTarget == nil || !window.isVisible
        previewTarget = target

        if appearing {
            // Grows out of the zone's middle as it fades in.
            let start = Motion.reduceMotion ? target : target.insetBy(dx: target.width * 0.06, dy: target.height * 0.06)
            window.setFrame(start, display: false)
            window.alphaValue = 0
            window.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduceMotion ? 0.1 : 0.24
            context.timingFunction = Motion.easeOutCurve
            context.allowsImplicitAnimation = true
            window.animator().setFrame(target, display: true)
            window.animator().alphaValue = 1
        }
    }

    private func makePreviewWindow(frame: CGRect) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .floating
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            // Accent-tinted Liquid Glass, so the windows underneath still show through.
            let glass = NSGlassEffectView(frame: CGRect(origin: .zero, size: frame.size))
            glass.autoresizingMask = [.width, .height]
            glass.cornerRadius = 16
            glass.tintColor = NSColor.controlAccentColor.withAlphaComponent(0.3)
            window.contentView = glass
            previewWindow = window
            return window
        }
        #endif

        let tint = NSView(frame: CGRect(origin: .zero, size: frame.size))
        tint.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        tint.layer?.cornerRadius = 12
        tint.layer?.cornerCurve = .continuous
        tint.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.2).cgColor
        tint.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
        tint.layer?.borderWidth = 1.5
        window.contentView = tint
        previewWindow = window
        return window
    }

    private func hidePreview() {
        guard let window = previewWindow, previewTarget != nil else { return }
        previewTarget = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            context.timingFunction = Motion.easeInCurve
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // Unless it was shown again meanwhile.
            if self?.previewTarget == nil { window.orderOut(nil) }
        })
    }

    // MARK: - Action dispatch

    private func perform(action: WindowAction) {
        guard let window = mover.focusedWindow() else {
            Toast.shared.show("No window to move", symbol: "macwindow")
            return
        }
        let windowId = mover.windowIdentifier(of: window)
        let config = lock.withLock { self.config }

        // A window on the strip: the strip applies the shortcut and the window stays on the strip
        // (see StripController.handleWindowAction). Halves, thirds, corners and the like return
        // false: they take the window off the strip below, and Undo puts it back.
        if StripController.current?.handleWindowAction(action, windowKey: windowId) == true { return }
        if action == .undo, StripController.current?.restoreEjected(windowKey: windowId) == true { return }
        // Display moves decide below: a window going to a display with a strip joins it, so it is
        // not marked as floating first.
        let movesDisplay = action == .moveToNextDisplay || action == .moveToPrevDisplay
        if action != .undo && !movesDisplay { StripController.current?.release(windowKey: windowId) }

        // Get current frame in AX space
        guard let axFrame = mover.getFrame(of: window) else { return }

        // Convert AX frame to Quartz space to find the right screen
        let quartzFrame = ScreenHelper.axToQuartz(rect: axFrame)
        let screen = ScreenHelper.screen(containingAXRect: axFrame)
        let duration = config.animate ? Double(config.animationDurationMs) / 1000 : 0

        switch action {
        case .undo:
            if let previous = history.pop(windowId: windowId) {
                // previous is stored in AX space
                let bounds = ScreenHelper.quartzToAX(rect: ScreenHelper.screen(containingAXRect: previous).visibleFrame)
                glide.move(window, id: windowId, from: axFrame, to: previous, within: bounds, duration: duration)
            }
            lastSnap = nil
            return

        case .moveToNextDisplay, .moveToPrevDisplay:
            // Spatial: Next is the display on the right (or below), Previous the one on the left (or above).
            let forward = action == .moveToNextDisplay
            let screens = NSScreen.screens
            if let index = SnapCycle.displayNeighbourIndex(of: screen.frame, forward: forward,
                                                           among: screens.map(\.frame), yUp: true) {
                moveToScreen(screens[index], window: window, windowId: windowId, axFrame: axFrame,
                             currentScreen: screen, duration: duration)
            }
            lastSnap = nil
            return

        default:
            break
        }

        var targetScreen = screen
        var quartzTarget: CGRect
        var snap: SnapCycle.Last?

        if config.cycleHalves, SnapCycle.cycles(action) {
            // Pressing the same half again steps ½ → ⅔ → ⅓ (and, if switched on, on to the next display).
            var step = SnapCycle.nextStep(after: lastSnap, action: action, windowId: windowId, currentAXFrame: axFrame)
            var applied = action
            if step >= SnapCycle.fractions.count, config.edgeMovesToNextDisplay,
               let neighbour = Self.neighbour(of: screen, toward: action) {
                targetScreen = neighbour
                applied = SnapCycle.opposite(action)
                step = 0
            }
            step %= SnapCycle.fractions.count
            guard let frame = SnapCycle.frame(for: applied, step: step, visibleFrame: targetScreen.visibleFrame) else { return }
            quartzTarget = frame
            snap = SnapCycle.Last(windowId: windowId, action: applied, step: step,
                                  target: ScreenHelper.quartzToAX(rect: frame), actual: nil)
        } else {
            // Calculate target frame in Quartz space
            guard let frame = WindowActions.targetFrame(for: action, screen: screen, currentFrame: quartzFrame) else { return }
            quartzTarget = frame
        }

        if action == .center, let bundleId = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           let size = StripController.centerSizes[bundleId] {
            quartzTarget = centeredFrame(size: size, in: screen.visibleFrame)
        }

        // Convert to AX space and apply
        let axTarget = ScreenHelper.quartzToAX(rect: quartzTarget)
        let bounds = ScreenHelper.quartzToAX(rect: targetScreen.visibleFrame)
        history.push(windowId: windowId, frame: axFrame)
        lastSnap = snap
        glide.move(window, id: windowId, from: axFrame, to: axTarget, within: bounds, duration: duration) { [weak self] in
            guard let self else { return }
            if action == .center {
                self.recenterAfterResize(window: window, target: quartzTarget)
            } else if let actual = self.mover.getFrame(of: window),
                      abs(actual.width - axTarget.width) > 20 || abs(actual.height - axTarget.height) > 20 {
                Toast.shared.show("This window can't be resized to fit", symbol: "arrow.up.left.and.arrow.down.right")
            }
            // Remember where the window really ended up (apps with a minimum size refuse some
            // sizes), so the next press still counts as a repeat.
            if var last = self.lastSnap, last.windowId == windowId {
                last.actual = self.mover.getFrame(of: window)
                self.lastSnap = last
            }
        }
    }

    /// The display next to `screen` in the direction of a half shortcut, if there is one.
    private static func neighbour(of screen: NSScreen, toward action: WindowAction) -> NSScreen? {
        let screens = NSScreen.screens
        guard let index = SnapCycle.neighbourIndex(of: screen.frame, toward: action,
                                                    among: screens.map(\.frame), yUp: true) else { return nil }
        return screens[index]
    }

    private func recenterAfterResize(window: AXUIElement, target: CGRect) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self,
                  let actualAXFrame = mover.getFrame(of: window) else { return }

            let actualQuartzFrame = ScreenHelper.axToQuartz(rect: actualAXFrame)
            let centeredQuartzFrame = CGRect(
                x: target.midX - actualQuartzFrame.width / 2,
                y: target.midY - actualQuartzFrame.height / 2,
                width: actualQuartzFrame.width,
                height: actualQuartzFrame.height
            )

            mover.setFrame(ScreenHelper.quartzToAX(rect: centeredQuartzFrame), on: window)
        }
    }

    private func centeredFrame(size: CGSize, in bounds: CGRect) -> CGRect {
        let width = min(size.width, bounds.width)
        let height = min(size.height, bounds.height)
        return CGRect(
            x: bounds.midX - width / 2,
            y: bounds.midY - height / 2,
            width: width,
            height: height
        )
    }

    private func moveToScreen(
        _ targetScreen: NSScreen,
        window: AXUIElement,
        windowId: String,
        axFrame: CGRect,
        currentScreen: NSScreen,
        duration: TimeInterval
    ) {
        let sourceVisible = currentScreen.visibleFrame
        let destVisible   = targetScreen.visibleFrame

        // Compute the window's position as a fraction of the source screen
        let quartzFrame = ScreenHelper.axToQuartz(rect: axFrame)
        let fracX = (quartzFrame.minX - sourceVisible.minX) / sourceVisible.width
        let fracY = (quartzFrame.minY - sourceVisible.minY) / sourceVisible.height
        let fracW = quartzFrame.width / sourceVisible.width
        let fracH = quartzFrame.height / sourceVisible.height

        let newQuartz = CGRect(
            x: destVisible.minX + fracX * destVisible.width,
            y: destVisible.minY + fracY * destVisible.height,
            width: fracW * destVisible.width,
            height: fracH * destVisible.height
        )

        let newAX = ScreenHelper.quartzToAX(rect: newQuartz)
        history.push(windowId: windowId, frame: axFrame)

        let displayID = StripDisplays.id(for: targetScreen)
        if let strip = StripController.current, strip.hasEnabledStrip(onDisplay: displayID) {
            // Onto a display with a strip: place it there and let that strip take it in (it glides into its slot).
            glide.cancel(id: windowId)
            mover.setFrame(newAX, on: window)
            strip.displayMoveFinished(windowKey: windowId, onDisplay: displayID)
        } else {
            // A display without a strip: the window leaves the strip it was on and glides across.
            StripController.current?.release(windowKey: windowId)
            glide.move(window, id: windowId, from: axFrame, to: newAX,
                       within: ScreenHelper.quartzToAX(rect: destVisible), duration: duration)
        }
    }

    // MARK: - Shortcut map

    private func buildShortcutMap() {
        var map: [HotkeyParser.Combo: WindowAction] = [:]
        let configShortcuts = lock.withLock { config.shortcuts }
        for shortcut in configShortcuts {
            if let combo = HotkeyParser.Combo(key: shortcut.key, modifiers: shortcut.modifiers) {
                map[combo] = shortcut.action
            }
        }
        lock.withLock { shortcuts = map }
    }
}

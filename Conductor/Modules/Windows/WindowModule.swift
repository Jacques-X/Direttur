import AppKit
import CoreGraphics

/// Window management module. Listens for configured hotkeys via the EventBus
/// and moves/resizes the frontmost window using AXUIElement.
final class WindowModule: EventConsumer {

    // `config` and `shortcuts` are written on main (update) and read on the input thread.
    private let lock = NSLock()
    private var config: WindowsConfig
    private let mover = WindowMover.shared
    private let history: WindowHistory
    private var shortcuts: [HotkeyParser.Combo: WindowAction] = [:]
    private var drag: DragState?
    private var snapRestoreFrames: [String: CGRect] = [:]
    private var previewWindow: NSWindow?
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
    }

    func update(config: WindowsConfig) {
        lock.withLock { self.config = config }
        if !config.enabled || !config.snapToEdges.enabled {
            drag = nil
            hidePreview()
        }
        history.updateMaxDepth(config.undoHistoryDepth)
        buildShortcutMap()
    }

    // MARK: - EventConsumer

    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let (config, shortcuts) = lock.withLock { (self.config, self.shortcuts) }
        guard config.enabled else { return Unmanaged.passUnretained(event) }

        if config.snapToEdges.enabled {
            handleDrag(type: type, event: event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }

        // Combo(event:) normalizes flags, so a dictionary lookup matches exactly like combo.matches(event:).
        guard let action = shortcuts[HotkeyParser.Combo(event: event)] else {
            return Unmanaged.passUnretained(event)
        }
        // Dispatch on main thread (AXUIElement must be called from main)
        DispatchQueue.main.async { [weak self] in
            self?.perform(action: action)
        }
        return nil  // suppress the hotkey event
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
                    self.mover.setFrame(ScreenHelper.quartzToAX(rect: quartzTarget), on: drag.window)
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
        let window = previewWindow ?? {
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22)
            window.isOpaque = false
            window.ignoresMouseEvents = true
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
            previewWindow = window
            return window
        }()
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
    }

    private func hidePreview() {
        previewWindow?.orderOut(nil)
    }

    // MARK: - Action dispatch

    private func perform(action: WindowAction) {
        guard let window = mover.focusedWindow() else { return }
        let windowId = mover.windowIdentifier(of: window)

        // Resize and nudge shortcuts adjust a strip window in place instead of ejecting it.
        if StripController.current?.handleWindowAction(action, windowKey: windowId) == true { return }

        // Maximize on a strip window gives it a full-width slot on the strip instead of leaving it.
        if action == .maximize || action == .almostMaximize,
           StripController.current?.toggleOwnScreen(windowKey: windowId) == true {
            return
        }

        // A tiling shortcut takes the window off the strip so the two don't fight over it.
        if action != .undo { StripController.current?.release(windowKey: windowId) }

        // Get current frame in AX space
        guard let axFrame = mover.getFrame(of: window) else { return }

        // Convert AX frame to Quartz space to find the right screen
        let quartzFrame = ScreenHelper.axToQuartz(rect: axFrame)
        let screen = ScreenHelper.screen(containingAXRect: axFrame)

        switch action {
        case .undo:
            if let previous = history.pop(windowId: windowId) {
                // previous is stored in AX space
                mover.setFrame(previous, on: window)
            }
            return

        case .moveToNextDisplay:
            let nextScreen = ScreenHelper.nextScreen(after: screen)
            moveToScreen(nextScreen, window: window, windowId: windowId, axFrame: axFrame, currentScreen: screen)
            return

        case .moveToPrevDisplay:
            let prevScreen = ScreenHelper.prevScreen(before: screen)
            moveToScreen(prevScreen, window: window, windowId: windowId, axFrame: axFrame, currentScreen: screen)
            return

        default:
            break
        }

        // Calculate target frame in Quartz space
        guard var quartzTarget = WindowActions.targetFrame(
            for: action, screen: screen, currentFrame: quartzFrame
        ) else { return }

        if action == .center, isFinderFrontmost {
            quartzTarget = centeredFrame(size: WindowModule.finderPreferredCenterSize, in: screen.visibleFrame)
        }

        // Convert to AX space and apply
        let axTarget = ScreenHelper.quartzToAX(rect: quartzTarget)
        history.push(windowId: windowId, frame: axFrame)
        mover.setFrame(axTarget, on: window)

        if action == .center {
            recenterAfterResize(window: window, target: quartzTarget)
        }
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

    /// Finder's preferred new-window size. When centering a Finder window we use this fixed
    /// size instead of 75 % of the screen so it matches what Finder naturally opens at.
    private static let finderPreferredCenterSize = CGSize(width: 940, height: 430)

    private var isFinderFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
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
        currentScreen: NSScreen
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
        mover.setFrame(newAX, on: window)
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

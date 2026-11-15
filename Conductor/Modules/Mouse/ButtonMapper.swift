import AppKit
import CoreGraphics
import QuartzCore

/// Maps extra mouse buttons (button 3+) to system actions.
final class ButtonMapper {

    // `mappings`/`keyboardMappings` are replaced wholesale on the main thread (update)
    // and read on the tap thread; guarded by `lock`. The remaining state is tap-thread only.
    private let lock = NSLock()
    private var mappings: [Int: MouseGestureMapping] = [:]
    private var keyboardMappings: [HotkeyParser.Combo: MouseGestureMapping] = [:]
    // Keyed by keycode only: modifiers are frequently released before the key itself,
    // so a combo-keyed set would fail to match the corresponding key-up.
    private var suppressedKeyUps: Set<CGKeyCode> = []
    private var activeGesture: ActiveGesture?
    /// A button held for "Swipe the Strip". Input thread only.
    private var swipe: SwipeState?

    private struct SwipeState {
        enum Axis { case undecided, horizontal, vertical }
        let button: Int
        var totalX: CGFloat = 0
        var totalY: CGFloat = 0
        var axis = Axis.undecided
        var pending: CGFloat = 0
        var lastSent: CFTimeInterval = 0
        /// Recent horizontal positions, for the speed at release.
        var samples: [(time: CFTimeInterval, x: CGFloat)] = []
    }

    /// How far the pointer moves before the swipe commits to sideways or up and down.
    static let swipeLockDistance: CGFloat = 10
    /// Moves reach the strip at most this often (a fast mouse sends far more events).
    static let swipeSendInterval: CFTimeInterval = 1.0 / 90

    private struct ActiveGesture {
        let id: Int
        let mapping: MouseGestureMapping
        let start: CGPoint
        let downAt: Date
        var claimedDirection = false
        var directionAction: BindingAction?
        /// The hold action already ran (the button was held long enough); the release does nothing more.
        var holdFired = false
        /// When a continuous scroll action last ran, so scrolling keeps the same pace on any mouse.
        var lastScrollAt: CFTimeInterval = 0
    }

    /// How long a button must be held for its hold action.
    static let holdThreshold: TimeInterval = 0.35
    /// A drag scroll steps at most this often, whatever the mouse's polling rate (125 Hz or 1000 Hz).
    static let scrollInterval: CFTimeInterval = 1.0 / 60
    /// Input-thread only: the gestures started so far, so a hold timer can tell if it is stale.
    private var gestureCount = 0
    private let scheduler: InputScheduling

    init(scheduler: InputScheduling = InputThread.shared) {
        self.scheduler = scheduler
    }

    func update(mappings: [MouseGestureMapping], legacyMappings: [ButtonMapping] = []) {
        let effective = mappings.isEmpty
            ? legacyMappings.map { MouseGestureMapping(button: $0.button, clickAction: $0.action) }
            : mappings
        let newMappings = Dictionary(
            effective
                .filter { !$0.isKeyboardTrigger }
                .map { ($0.button, $0) },
            uniquingKeysWith: { _, newer in newer }
        )
        let newKeyboardMappings = Dictionary(
            effective.compactMap { mapping -> (HotkeyParser.Combo, MouseGestureMapping)? in
                guard let combo = mapping.triggerCombo else { return nil }
                return (combo, mapping)
            },
            uniquingKeysWith: { _, newer in newer }
        )
        // Never leave the pointer frozen if the settings change in the middle of a swipe.
        CGAssociateMouseAndMouseCursorPosition(1)
        lock.withLock {
            self.mappings = newMappings
            self.keyboardMappings = newKeyboardMappings
        }
    }

    /// Returns nil to suppress the original button event when an action was fired,
    /// otherwise returns the event unchanged.
    func handle(event: CGEvent) -> CGEvent? {
        switch event.type {
        case .keyDown:
            return handleKeyboardTrigger(event: event, isDown: true)

        case .keyUp:
            return handleKeyboardTrigger(event: event, isDown: false)

        case .otherMouseDown:
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            guard let mapping = lock.withLock({ mappings[button] }) else { return event }
            if case .strip(.swipe)? = mapping.resolvedAction(.click) {
                swipe = SwipeState(button: button)
                // Like a trackpad: the pointer stays put while the strip moves.
                CGAssociateMouseAndMouseCursorPosition(0)
                return nil
            }
            gestureCount += 1
            let id = gestureCount
            activeGesture = ActiveGesture(id: id, mapping: mapping, start: event.location, downAt: Date())
            // The hold action runs when the time is up, not only when the button comes up.
            if mapping.resolvedAction(.hold) != nil {
                scheduler.schedule(after: Self.holdThreshold) { [weak self] in self?.holdTimeUp(gestureID: id) }
            }
            return nil

        case .otherMouseDragged:
            if swipe != nil { return handleSwipeDrag(event) }
            guard var activeGesture else { return event }
            if activeGesture.holdFired { return nil }
            // Once a direction is chosen the gesture is locked to it; only scrolling repeats,
            // paced by time so a fast-polling mouse does not scroll faster.
            if activeGesture.claimedDirection {
                if case .system(let system)? = activeGesture.directionAction, system.isContinuousScroll {
                    let now = CACurrentMediaTime()
                    if now - activeGesture.lastScrollAt >= Self.scrollInterval {
                        activeGesture.lastScrollAt = now
                        self.activeGesture = activeGesture
                        ActionRunner.run(.system(system))
                    }
                }
                return nil
            }
            let dx = event.location.x - activeGesture.start.x
            let dy = event.location.y - activeGesture.start.y
            guard hypot(dx, dy) >= activeGesture.mapping.dragThresholdPx else { return nil }
            let direction: GestureDirection
            if abs(dx) >= abs(dy) {
                direction = dx < 0 ? .left : .right
            } else {
                // Screen coordinates grow downward, so a negative dy is the pointer moving up.
            direction = dy < 0 ? .up : .down
            }
            let action = activeGesture.mapping.resolvedAction(direction)
            if let action { ActionRunner.run(action) }
            activeGesture.claimedDirection = true
            activeGesture.directionAction = action
            activeGesture.lastScrollAt = CACurrentMediaTime()
            self.activeGesture = activeGesture
            return nil

        case .otherMouseUp:
            if let state = swipe, state.button == Int(event.getIntegerValueField(.mouseEventButtonNumber)) {
                finishSwipe(state)
                return nil
            }
            guard let activeGesture else { return event }
            self.activeGesture = nil
            // A direction was chosen or the hold action already ran: nothing more to do on release.
            guard !activeGesture.claimedDirection, !activeGesture.holdFired else { return nil }
            if let action = activeGesture.mapping.resolvedAction(.click) { ActionRunner.run(action) }
            return nil

        default:
            return event
        }
    }

    // MARK: - Swipe the Strip

    private func handleSwipeDrag(_ event: CGEvent) -> CGEvent? {
        guard var state = swipe else { return event }
        // Movement comes from the mouse's own deltas, not the pointer position: the pointer stops at
        // the edge of the screen (and is frozen during a swipe), but the deltas keep coming.
        let ddx = CGFloat(event.getDoubleValueField(.mouseEventDeltaX))
        let ddy = CGFloat(event.getDoubleValueField(.mouseEventDeltaY))
        let now = CACurrentMediaTime()

        if state.axis == .undecided {
            state.totalX += ddx
            state.totalY += ddy
            guard hypot(state.totalX, state.totalY) >= Self.swipeLockDistance else { swipe = state; return nil }
            if abs(state.totalY) > abs(state.totalX) {
                state.axis = .vertical
                // Up opens the overview, down closes it (screen y grows downward).
                Self.send(.vertical(up: state.totalY < 0))
            } else {
                state.axis = .horizontal
                state.pending = state.totalX
                state.samples.append((now, state.totalX))
                Self.send(.began)
            }
        } else if state.axis == .horizontal {
            state.totalX += ddx
            state.pending += ddx
            state.samples.append((now, state.totalX))
            state.samples.removeAll { now - $0.time > 0.1 }
        }

        if state.axis == .horizontal, now - state.lastSent >= Self.swipeSendInterval {
            Self.send(.moved(pixels: state.pending))
            state.pending = 0
            state.lastSent = now
        }
        swipe = state
        return nil
    }

    private func finishSwipe(_ state: SwipeState) {
        swipe = nil
        CGAssociateMouseAndMouseCursorPosition(1)
        guard state.axis == .horizontal else { return }
        if state.pending != 0 { Self.send(.moved(pixels: state.pending)) }
        var velocity: CGFloat = 0
        let now = CACurrentMediaTime()
        if let first = state.samples.first, let last = state.samples.last,
           last.time - first.time > 0.005, now - last.time < 0.08 {
            velocity = (last.x - first.x) / CGFloat(last.time - first.time)
        }
        Self.send(.ended(velocity: velocity))
    }

    private static func send(_ event: MouseSwipeEvent) {
        // Main queue, not a Task: events must arrive in the order they were sent.
        DispatchQueue.main.async { StripController.current?.mouseSwipe(event) }
    }

    // MARK: - Actions

    /// Runs on the input thread when a button has been held for `holdThreshold`.
    private func holdTimeUp(gestureID: Int) {
        guard var gesture = activeGesture, gesture.id == gestureID,
              !gesture.claimedDirection, !gesture.holdFired,
              let action = gesture.mapping.resolvedAction(.hold) else { return }
        gesture.holdFired = true
        activeGesture = gesture
        ActionRunner.run(action)
    }

    private func handleKeyboardTrigger(event: CGEvent, isDown: Bool) -> CGEvent? {
        let keyboardMappings = lock.withLock { self.keyboardMappings }
        guard !keyboardMappings.isEmpty || !suppressedKeyUps.isEmpty else { return event }

        // Combo(event:) normalizes flags, so the dictionary lookup works even though
        // live events carry device-dependent flag bits.
        let combo = HotkeyParser.Combo(event: event)

        if isDown, let mapping = keyboardMappings[combo] {
            // Ignore autorepeat so a held trigger doesn't re-fire the action.
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
               let action = mapping.resolvedAction(.click) {
                ActionRunner.run(action)
            }
            suppressedKeyUps.insert(combo.keyCode)
            return nil
        }

        if !isDown, suppressedKeyUps.remove(combo.keyCode) != nil {
            return nil
        }

        return event
    }
}

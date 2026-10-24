import CoreGraphics
import Foundation

/// Temporarily suppresses keyboard events so the keyboard can be cleaned safely.
final class KeyboardCleaningMode: ObservableObject {

    static let shared = KeyboardCleaningMode()

    @Published private(set) var isActive = false
    @Published private(set) var endsAt: Date?

    static let defaultDuration: TimeInterval = 30

    private let lock = NSLock()
    private var activeUntil: Date?
    private var timer: Timer?

    private init() {}

    func start(duration: TimeInterval = defaultDuration) {
        let deadline = Date().addingTimeInterval(duration)
        lock.withLock {
            activeUntil = deadline
        }

        DispatchQueue.main.async {
            self.isActive = true
            self.endsAt = deadline
            self.timer?.invalidate()
            self.timer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
                self?.stop()
            }
        }
    }

    func stop() {
        lock.withLock {
            activeUntil = nil
        }

        DispatchQueue.main.async {
            self.timer?.invalidate()
            self.timer = nil
            self.isActive = false
            self.endsAt = nil
        }
    }

    func shouldSuppress(type: CGEventType, event: CGEvent) -> Bool {
        guard type == .keyDown || type == .keyUp || type == .flagsChanged else { return false }

        let deadline = lock.withLock { activeUntil }
        guard let deadline else { return false }

        if Date() >= deadline {
            stop()
            return false
        }

        if isEmergencyRelease(type: type, event: event) {
            stop()
            return false
        }

        return true
    }

    private func isEmergencyRelease(type: CGEventType, event: CGEvent) -> Bool {
        guard type == .keyDown else { return false }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        guard keyCode == KeyCodes.code(for: "escape") else { return false }

        let required: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
        return event.flags.intersection(required) == required
    }
}

// MARK: - Protocol

protocol EventConsumer: AnyObject {
    /// Process an event. Return the (possibly modified) event to pass it on,
    /// or nil to suppress it entirely. Modules are called in registration order.
    /// Called on the input thread.
    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>?

    /// Input processing is being paused or stopped. Release anything held down on the user's
    /// behalf (tap-hold modifiers, swallowed key-ups) so no key is left stuck. Called on the input thread.
    func inputSuspended()
}

extension EventConsumer {
    func inputSuspended() {}
}

extension Notification.Name {
    /// Posted on the main thread when input processing is paused or resumed. `object` is the new Bool.
    static let inputPauseChanged = Notification.Name("com.conductor.inputPauseChanged")
}

// MARK: - EventBus

/// Owns the single CGEventTap for the process and fans events out to registered modules.
///
/// The tap runs on `InputThread`, not the main thread, so input never waits for window work.
/// `start`/`stop`/`setPaused` are called from the main thread; `dispatch` runs on the input thread.
final class EventBus: ObservableObject {

    static let shared = EventBus()

    // Synthetic event marker — events injected by modules set this field so they are
    // not re-processed. Using field 0x41 which is unused by the system.
    static let syntheticMarkerField = CGEventField(rawValue: 0x41)!

    private let scheduler: InputScheduling

    // Protects `_consumers`. Written on the main thread; snapshotted on the input thread.
    private let consumersLock = NSLock()
    private var _consumers: [EventConsumer] = []

    // Protects everything below it: shared between the main thread and the input thread.
    private let stateLock = NSLock()
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var inputRecordingCount = 0
    private var recordedKeysDown: Set<CGKeyCode> = []
    private var pausedFlag = false
    private var pauseCombo: HotkeyParser.Combo?
    private var pauseKeyUpPending: CGKeyCode?

    /// Main thread only.
    @Published private(set) var isRunning = false
    /// Main thread only.
    @Published private(set) var failureMessage: String?
    /// Main thread only. While paused every event passes through untouched, except the pause shortcut.
    @Published private(set) var isPaused = false

    /// Thread-safe read of the pause state (for code that is not on the main thread or must not wait for it).
    var isPausedNow: Bool { stateLock.withLock { pausedFlag } }

    private init(scheduler: InputScheduling = InputThread.shared) {
        self.scheduler = scheduler
    }

    func beginInputRecording() { stateLock.withLock { inputRecordingCount += 1 } }
    func endInputRecording() { stateLock.withLock { inputRecordingCount = max(0, inputRecordingCount - 1) } }

    func replaceConsumers(_ consumers: [EventConsumer]) {
        consumersLock.withLock { _consumers = consumers }
    }

    /// Read-only access for tests/debugging.
    var consumers: [EventConsumer] { consumersLock.withLock { _consumers } }

    // MARK: - Lifecycle

    /// TCC preflight can lag behind System Settings. Creating the same kind of tap
    /// used at runtime is the authoritative fallback for effective access.
    static func canCreateEventTap() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
            userInfo: nil
        ) else {
            return false
        }
        CFMachPortInvalidate(tap)
        return true
    }

    func register(_ consumer: EventConsumer) {
        consumersLock.withLock { _consumers.append(consumer) }
    }

    /// Main thread.
    func start() {
        guard !isRunning else { return }
        failureMessage = nil

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
          | (1 << CGEventType.keyUp.rawValue)
          | (1 << CGEventType.flagsChanged.rawValue)
          | (1 << CGEventType.scrollWheel.rawValue)
          | (1 << CGEventType.otherMouseDown.rawValue)
          | (1 << CGEventType.otherMouseUp.rawValue)
          | (1 << CGEventType.otherMouseDragged.rawValue)
          | (1 << CGEventType.leftMouseDown.rawValue)
          | (1 << CGEventType.leftMouseDragged.rawValue)
          | (1 << CGEventType.leftMouseUp.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let created = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let bus = Unmanaged<EventBus>.fromOpaque(refcon).takeUnretainedValue()
                return bus.dispatch(proxy: proxy, type: type, event: event)
            },
            userInfo: selfPtr
        )

        guard let created, let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0) else {
            failureMessage = "Input processing could not start. Check permissions and retry."
            KeyboardCleaningMode.shared.stop()
            NotificationCenter.default.post(name: .eventTapFailed, object: nil)
            Log.input.error("Could not create the event tap.")
            return
        }

        stateLock.withLock {
            tap = created
            runLoopSource = source
        }
        // CFRunLoopAddSource is safe to call on another thread's run loop.
        let loop = InputThread.shared.runLoop
        CFRunLoopAddSource(loop, source, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        CFRunLoopWakeUp(loop)
        isRunning = true
        Log.input.info("Event tap started on the input thread.")
    }

    /// Main thread.
    func stop() {
        let (oldTap, oldSource) = stateLock.withLock { () -> (CFMachPort?, CFRunLoopSource?) in
            let pair = (tap, runLoopSource)
            tap = nil
            runLoopSource = nil
            return pair
        }
        guard isRunning || oldTap != nil else { return }
        if let oldTap { CGEvent.tapEnable(tap: oldTap, enable: false) }
        if let oldSource { CFRunLoopRemoveSource(InputThread.shared.runLoop, oldSource, .commonModes) }
        if let oldTap { CFMachPortInvalidate(oldTap) }
        KeyboardCleaningMode.shared.stop()
        suspendConsumers()
        isRunning = false
        Log.input.info("Event tap stopped.")
    }

    // MARK: - Pause

    /// Pauses or resumes all input processing (remaps, shortcuts, mouse actions). Any thread.
    func setPaused(_ paused: Bool) {
        let changed = stateLock.withLock { () -> Bool in
            guard pausedFlag != paused else { return false }
            pausedFlag = paused
            return true
        }
        guard changed else { return }
        if paused { suspendConsumers() }
        Log.input.info("Input processing \(paused ? "paused" : "resumed", privacy: .public).")
        // EventBus is a process-wide singleton, so capturing it strongly is fine.
        let publish = {
            self.isPaused = paused
            NotificationCenter.default.post(name: .inputPauseChanged, object: paused)
        }
        if Thread.isMainThread { publish() } else { DispatchQueue.main.async(execute: publish) }
    }

    func togglePaused() { setPaused(!isPausedNow) }

    /// The shortcut that pauses and resumes Conductor. It keeps working while paused.
    func setPauseShortcut(_ combo: HotkeyParser.Combo?) {
        stateLock.withLock { pauseCombo = combo }
    }

    private func suspendConsumers() {
        let snapshot = consumers
        scheduler.perform {
            for consumer in snapshot { consumer.inputSuspended() }
        }
    }

    // MARK: - Dispatch

    /// Input thread (tests call it directly on the main thread).
    func dispatch(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Re-enable the tap if macOS switched it off.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = stateLock.withLock({ self.tap }) {
                CGEvent.tapEnable(tap: tap, enable: true)
                if CGEvent.tapIsEnabled(tap: tap) {
                    Log.input.notice("Event tap was disabled by macOS (\(type == .tapDisabledByTimeout ? "timeout" : "user input", privacy: .public)); re-enabled.")
                } else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.stop()
                        self.failureMessage = "Input processing stopped. Check permissions and retry."
                    }
                }
            }
            return nil
        }

        // Don't re-process synthetic events injected by our own modules
        if event.getIntegerValueField(EventBus.syntheticMarkerField) == 1 {
            return Unmanaged.passUnretained(event)
        }

        if KeyboardCleaningMode.shared.shouldSuppress(type: type, event: event) {
            return nil
        }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let bypassForRecording: Bool = stateLock.withLock {
            if type == .keyUp, recordedKeysDown.remove(keyCode) != nil { return true }
            if inputRecordingCount > 0 {
                if type == .keyDown { recordedKeysDown.insert(keyCode) }
                return true
            }
            return false
        }
        if bypassForRecording { return Unmanaged.passUnretained(event) }

        if handlePauseShortcut(type: type, event: event, keyCode: keyCode) { return nil }
        if isPausedNow { return Unmanaged.passUnretained(event) }

        // Snapshot the consumers so a concurrent replaceConsumers() can't race us.
        let snapshot = consumersLock.withLock { _consumers }

        // Fan out to consumers in order; stop chain if one suppresses the event
        var current: CGEvent? = event
        for consumer in snapshot {
            guard let e = current else { break }
            let result = consumer.handle(proxy: proxy, type: type, event: e)
            current = result?.takeUnretainedValue()
        }

        guard let final = current else { return nil }
        return Unmanaged.passUnretained(final)
    }

    /// Returns true when the event was the pause shortcut (or its key-up) and has been consumed.
    private func handlePauseShortcut(type: CGEventType, event: CGEvent, keyCode: CGKeyCode) -> Bool {
        switch type {
        case .keyDown:
            let matched: Bool = stateLock.withLock {
                guard let combo = pauseCombo, combo.matches(event: event) else { return false }
                pauseKeyUpPending = keyCode
                return true
            }
            guard matched else { return false }
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { togglePaused() }
            return true
        case .keyUp:
            return stateLock.withLock {
                guard pauseKeyUpPending == keyCode else { return false }
                pauseKeyUpPending = nil
                return true
            }
        default:
            return false
        }
    }

    // MARK: - Synthetic event injection helpers

    /// Inject a key event via the tap proxy (only safe to call synchronously inside a tap callback).
    static func inject(
        keyCode: CGKeyCode,
        flags: CGEventFlags,
        isDown: Bool,
        proxy: CGEventTapProxy
    ) {
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: isDown) else { return }
        e.flags = flags
        e.setIntegerValueField(syntheticMarkerField, value: 1)
        e.tapPostEvent(proxy)
    }

    /// Inject a key event by posting directly to the HID event tap.
    /// Safe to call from any thread, including deferred timers — does NOT require a proxy.
    static func inject(keyCode: CGKeyCode, flags: CGEventFlags, isDown: Bool) {
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: isDown) else { return }
        e.flags = flags
        e.setIntegerValueField(syntheticMarkerField, value: 1)
        e.post(tap: .cghidEventTap)
    }
}

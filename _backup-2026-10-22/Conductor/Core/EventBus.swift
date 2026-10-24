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
    func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>?
}

// MARK: - EventBus

/// Owns the single CGEventTap for the process and fans events out to registered modules.
/// Must be started from the main thread after permissions are granted.
final class EventBus: ObservableObject {

    static let shared = EventBus()

    // Synthetic event marker — events injected by modules set this field so they are
    // not re-processed. Using field 0x41 which is unused by the system.
    static let syntheticMarkerField = CGEventField(rawValue: 0x41)!

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    // Protects `consumers`. Written on the main thread; snapshotted on the event tap thread.
    private let consumersLock = NSLock()
    private var _consumers: [EventConsumer] = []
    @Published private(set) var isRunning = false
    @Published private(set) var failureMessage: String?
    private var inputRecordingCount = 0
    private var recordedKeysDown: Set<CGKeyCode> = []

    func beginInputRecording() { inputRecordingCount += 1 }
    func endInputRecording() { inputRecordingCount = max(0, inputRecordingCount - 1) }

    func replaceConsumers(_ consumers: [EventConsumer]) {
        consumersLock.withLock { _consumers = consumers }
    }

    /// Read-only access for tests/debugging — always accessed on main thread only.
    var consumers: [EventConsumer] { _consumers }

    private init() {}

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

        tap = CGEvent.tapCreate(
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

        guard let tap else {
            failureMessage = "Input processing could not start. Check permissions and retry."
            KeyboardCleaningMode.shared.stop()
            NotificationCenter.default.post(name: .eventTapFailed, object: nil)
            return
        }

        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isRunning = true
        print("[EventBus] Started.")
    }

    func stop() {
        guard isRunning, let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let src = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        }
        CFMachPortInvalidate(tap)
        KeyboardCleaningMode.shared.stop()
        self.tap = nil
        runLoopSource = nil
        isRunning = false
        print("[EventBus] Stopped.")
    }

    // MARK: - Dispatch

    func dispatch(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Re-enable tap if the OS disabled it due to timeout
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                if !CGEvent.tapIsEnabled(tap: tap) {
                    stop()
                    failureMessage = "Input processing stopped. Check permissions and retry."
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
        if type == .keyUp, recordedKeysDown.remove(keyCode) != nil {
            return Unmanaged.passUnretained(event)
        }
        if inputRecordingCount > 0 {
            if type == .keyDown { recordedKeysDown.insert(keyCode) }
            return Unmanaged.passUnretained(event)
        }

        // Snapshot the consumers array under the lock so we don't race with register()
        // which may be called on the main thread concurrently.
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

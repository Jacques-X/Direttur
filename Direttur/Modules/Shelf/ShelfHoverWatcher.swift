import AppKit

/// The areas the shelf's hover logic cares about, in CG global coordinates (top-left origin, the space of
/// `CGEvent.location`). A pure value so the matching can be tested without a tap.
///
/// With no rectangles the one "zone" is everywhere (`outside`), which is how "report the first pointer move
/// after the zones were published, then nothing" is expressed.
struct ShelfHoverZones: Equatable {
    /// The zone number for a point that is in none of the rectangles.
    static let outside = -1

    var rects: [CGRect] = []

    /// Index of the first rectangle containing `point` (edges count as inside, as the pointer can rest on
    /// them), or `outside`.
    func zone(containing point: CGPoint) -> Int {
        for (index, rect) in rects.enumerated() where ShelfLayout.containsInclusive(rect, point) {
            return index
        }
        return Self.outside
    }

    /// The zone to report for a pointer move at `point`, or nil when it is the zone already reported.
    /// `last` is nil until something has been reported (after zones are published or the tap restarts), so
    /// the first move always reports.
    func transition(from last: Int?, at point: CGPoint) -> Int? {
        let current = zone(containing: point)
        return current == last ? nil : current
    }
}

/// Tells the shelf when the pointer enters or leaves a hot area, without waking the main thread for every
/// pointer move.
///
/// A global `NSEvent` monitor runs its handler on the main thread for every move anywhere on screen. This
/// is a listen-only event tap on the input thread instead: the callback compares the pointer with a small
/// list of rectangles and only when the zone changes does it dispatch once to the main thread. Listen-only
/// taps never delay or change events and need only Input Monitoring, which Direttur already has. A window
/// that tracked the pointer was ruled out because it would take clicks meant for the menu bar and the tab.
///
/// If the tap cannot be created, it falls back to the global monitor (and logs that once).
final class ShelfHoverWatcher: @unchecked Sendable {

    /// Called on the main thread when the pointer entered, left or moved between zones.
    private let onChange: () -> Void

    // Shared between the main thread and the input thread.
    private let lock = NSLock()
    private var zones: ShelfHoverZones?
    private var generation = 0
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    // Input thread only.
    private var seenGeneration = -1
    private var lastZone: Int?

    // Main thread only.
    private var fallbackMonitor: Any?
    private var loggedFallback = false

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    // MARK: - Main thread

    /// Publishes the zones to watch, or nil to stop watching. Does nothing when they are unchanged.
    func apply(_ new: ShelfHoverZones?) {
        guard let new else {
            stop()
            return
        }
        let running = lock.withLock { () -> Bool in
            if zones != new {
                zones = new
                generation += 1
            }
            return tap != nil
        }
        if running || fallbackMonitor != nil { return }
        start()
    }

    /// Makes the next pointer move report again, even if it stays in the same zone.
    func rearm() {
        lock.withLock { generation += 1 }
    }

    private func stop() {
        let (oldTap, oldSource) = lock.withLock { () -> (CFMachPort?, CFRunLoopSource?) in
            let pair = (tap, source)
            tap = nil
            source = nil
            zones = nil
            generation += 1
            return pair
        }
        if let oldTap { CGEvent.tapEnable(tap: oldTap, enable: false) }
        if let oldSource { CFRunLoopRemoveSource(InputThread.shared.runLoop, oldSource, .commonModes) }
        if let oldTap { CFMachPortInvalidate(oldTap) }
        if let fallbackMonitor {
            NSEvent.removeMonitor(fallbackMonitor)
            self.fallbackMonitor = nil
        }
    }

    private func start() {
        let mask = CGEventMask(1 << CGEventType.mouseMoved.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let created = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                if let refcon {
                    Unmanaged<ShelfHoverWatcher>.fromOpaque(refcon).takeUnretainedValue()
                        .handle(type: type, event: event)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        )
        guard let created, let newSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0) else {
            if !loggedFallback {
                loggedFallback = true
                Log.input.error("Shelf hover: could not create the listen-only event tap; using a global mouse monitor.")
            }
            // Today's behaviour: every pointer move reaches the main thread.
            fallbackMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                self?.onChange()
            }
            return
        }
        lock.withLock {
            tap = created
            source = newSource
            generation += 1
        }
        // CFRunLoopAddSource is safe to call on another thread's run loop.
        let loop = InputThread.shared.runLoop
        CFRunLoopAddSource(loop, newSource, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        CFRunLoopWakeUp(loop)
    }

    // MARK: - Input thread

    private func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = lock.withLock({ self.tap }) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }
        guard type == .mouseMoved else { return }
        let (current, gen) = lock.withLock { (self.zones, self.generation) }
        guard let current else { return }
        if gen != seenGeneration {
            seenGeneration = gen
            lastZone = nil
        }
        guard let zone = current.transition(from: lastZone, at: event.location) else { return }
        lastZone = zone
        let notify = onChange
        DispatchQueue.main.async { notify() }
    }
}

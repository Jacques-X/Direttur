import CoreGraphics
import Foundation

/// Per-key state for the tap-vs-hold complex modification engine.
enum TapHoldPhase {
    case idle
    /// Key is down; we don't know yet if it's a tap or a hold. `downAt` is on the engine's monotonic
    /// clock (`ProcessInfo.systemUptime` seconds), never wall-clock time.
    /// The proxy is intentionally NOT stored here — it is only valid during the tap callback
    /// and becomes dangling the moment the callback returns.
    case pendingDecision(downAt: TimeInterval)
    /// Decision made: treating as hold (modifier is active).
    case holdActive
}

struct TapHoldState {
    var phase: TapHoldPhase = .idle
    var otherKeyPressedWhilePending = false
    /// Which press this state belongs to. The engine hands out a new number for every press, so a
    /// timer left over from an earlier press can tell it is stale. 0 means no press yet.
    var generation: UInt64 = 0
}

/// Tracks state for all active complex modifications.
/// Thread-safe, although the engine only uses it from the input thread.
final class ModificationStateStore {

    // Keyed by the modification rule ID
    private let lock = NSLock()
    private var tapHoldStates: [String: TapHoldState] = [:]

    func state(for id: String) -> TapHoldState {
        lock.withLock { tapHoldStates[id] ?? TapHoldState() }
    }

    func setState(_ state: TapHoldState, for id: String) {
        lock.withLock { tapHoldStates[id] = state }
    }

    func reset(for id: String) {
        lock.withLock { tapHoldStates[id] = TapHoldState() }
    }

    func resetAll() {
        lock.withLock { tapHoldStates.removeAll() }
    }
}

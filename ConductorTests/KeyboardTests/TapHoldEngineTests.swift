import XCTest
import CoreGraphics
@testable import Conductor

/// Runs `perform` blocks at once and keeps timers until the test fires them.
private final class ManualScheduler: InputScheduling {
    private(set) var timers: [() -> Void] = []
    func perform(_ block: @escaping () -> Void) { block() }
    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) { timers.append(block) }
    func fireTimers() {
        let due = timers
        timers.removeAll()
        due.forEach { $0() }
    }
}

final class TapHoldEngineTests: XCTestCase {

    private struct Injected: Equatable {
        let key: String
        let down: Bool
    }

    private var scheduler: ManualScheduler!
    private var injected: [Injected] = []
    private var engine: ComplexModificationEngine!
    private let proxy = CGEventTapProxy(bitPattern: 1)!

    override func setUp() {
        super.setUp()
        scheduler = ManualScheduler()
        injected = []
        engine = ComplexModificationEngine(scheduler: scheduler) { [unowned self] keyCode, _, isDown, _ in
            self.injected.append(Injected(key: KeyCodes.name(for: keyCode) ?? "\(keyCode)", down: isDown))
        }
    }

    /// "f" alone → escape, held → left control.
    private func useRule(thresholdMs: Int = 200) {
        engine.update(rules: [ComplexModification(
            id: "f-tap-hold", description: "f", type: .tapHold,
            from: KeySpec(key: "f", modifiers: []),
            tap: KeySpec(key: "escape", modifiers: []),
            hold: KeySpec(key: "left_ctrl", modifiers: []),
            tapThresholdMs: thresholdMs)])
        injected.removeAll()
    }

    private func key(_ name: String, down: Bool) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: KeyCodes.code(for: name)!, keyDown: down)!
        event.flags = []
        return event
    }

    private func send(_ name: String, down: Bool) -> CGEvent? {
        engine.handle(proxy: proxy, type: down ? .keyDown : .keyUp, event: key(name, down: down))
    }

    func testQuickTapSendsTheTapKey() {
        useRule()
        XCTAssertNil(send("f", down: true))
        XCTAssertNil(send("f", down: false))
        XCTAssertEqual(injected, [Injected(key: "escape", down: true), Injected(key: "escape", down: false)])

        // The hold timer fires later and must do nothing for a finished tap.
        scheduler.fireTimers()
        XCTAssertEqual(injected.count, 2)
    }

    func testHoldingPastTheThresholdHoldsTheModifier() {
        useRule(thresholdMs: 50)
        XCTAssertNil(send("f", down: true))
        Thread.sleep(forTimeInterval: 0.08)
        scheduler.fireTimers()
        XCTAssertEqual(injected, [Injected(key: "left_ctrl", down: true)])

        XCTAssertNil(send("f", down: false))
        XCTAssertEqual(injected.last, Injected(key: "left_ctrl", down: false))
    }

    func testAnotherKeyWhileDecidingCommitsToHoldAndCarriesTheModifier() {
        useRule()
        XCTAssertNil(send("f", down: true))
        let j = send("j", down: true)
        XCTAssertNotNil(j)
        XCTAssertTrue(j!.flags.contains(.maskControl), "The deciding keystroke must carry the hold modifier")
        XCTAssertEqual(injected, [Injected(key: "left_ctrl", down: true)])
    }

    func testSuspendingReleasesAHeldModifier() {
        useRule()
        _ = send("f", down: true)
        _ = send("j", down: true)       // hold is now active
        injected.removeAll()

        engine.releaseActiveHolds()

        XCTAssertEqual(injected, [Injected(key: "left_ctrl", down: false)])
        // Nothing is left pending: the next key passes straight through.
        XCTAssertNotNil(send("k", down: true))
    }

    func testRemovingTheRuleReleasesAHeldModifier() {
        useRule()
        _ = send("f", down: true)
        _ = send("j", down: true)
        injected.removeAll()

        engine.update(rules: [])

        XCTAssertEqual(injected, [Injected(key: "left_ctrl", down: false)])
    }
}

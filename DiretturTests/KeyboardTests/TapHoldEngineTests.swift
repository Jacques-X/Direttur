import XCTest
import CoreGraphics
@testable import Direttur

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

/// Key sequences hold keys back instead of erasing them afterwards, and tap-or-hold timing uses an
/// injectable monotonic clock. Same fakes as above: timers fire when the test says.
final class SequenceAndClockEngineTests: XCTestCase {

    private struct Injected: Equatable {
        let key: String
        let down: Bool
    }

    private var scheduler: ManualScheduler!
    private var injected: [Injected] = []
    private var engine: ComplexModificationEngine!
    private var clock: TimeInterval = 1000
    private let proxy = CGEventTapProxy(bitPattern: 1)!

    override func setUp() {
        super.setUp()
        scheduler = ManualScheduler()
        injected = []
        clock = 1000
        engine = ComplexModificationEngine(
            scheduler: scheduler,
            inject: { [unowned self] keyCode, _, isDown, _ in
                self.injected.append(Injected(key: KeyCodes.name(for: keyCode) ?? "\(keyCode)", down: isDown))
            },
            now: { [unowned self] in self.clock })
    }

    /// "j" then "k" types escape.
    private func useSequence(windowMs: Int = 750) {
        engine.update(rules: [ComplexModification(
            id: "jk", description: "jk", type: .sequence,
            from: KeySpec(key: "j", modifiers: []),
            tap: KeySpec(key: "escape", modifiers: []),
            sequence: [KeySpec(key: "j", modifiers: []), KeySpec(key: "k", modifiers: [])],
            sequenceWindowMs: windowMs)])
        injected.removeAll()
    }

    private func useTapHold(thresholdMs: Int = 200) {
        engine.update(rules: [ComplexModification(
            id: "f-tap-hold", description: "f", type: .tapHold,
            from: KeySpec(key: "f", modifiers: []),
            tap: KeySpec(key: "escape", modifiers: []),
            hold: KeySpec(key: "left_ctrl", modifiers: []),
            tapThresholdMs: thresholdMs)])
        injected.removeAll()
    }

    private func send(_ name: String, down: Bool, flags: CGEventFlags = [], repeat isRepeat: Bool = false) -> CGEvent? {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: KeyCodes.code(for: name)!, keyDown: down)!
        event.flags = flags
        if isRepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        return engine.handle(proxy: proxy, type: down ? .keyDown : .keyUp, event: event)
    }

    private func assertNoBackspace(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(injected.contains { $0.key == "delete_or_backspace" }, "A sequence must never inject Backspace",
                       file: file, line: line)
    }

    // MARK: Sequences

    func testCompletedSequenceEmitsOnlyTheOutput() {
        useSequence()
        XCTAssertNil(send("j", down: true), "The first key is held back")
        XCTAssertNil(send("j", down: false))
        XCTAssertTrue(injected.isEmpty, "Nothing reaches the app yet")
        XCTAssertNil(send("k", down: true))
        XCTAssertEqual(injected, [Injected(key: "escape", down: true), Injected(key: "escape", down: false)])
        XCTAssertNil(send("k", down: false), "The completing key's key-up goes with its key-down")
        assertNoBackspace()

        // A stale timeout must not replay the dropped key.
        scheduler.fireTimers()
        XCTAssertEqual(injected.count, 2)
    }

    func testCompletedSequenceDropsKeyUpsOfKeysStillDown() {
        useSequence()
        _ = send("j", down: true)
        _ = send("k", down: true)           // j is still physically down
        injected.removeAll()
        XCTAssertNil(send("j", down: false))
        XCTAssertNil(send("k", down: false))
        XCTAssertTrue(injected.isEmpty)
    }

    func testBrokenSequenceReplaysHeldKeysThenTheBreakingKey() {
        useSequence()
        XCTAssertNil(send("j", down: true))
        XCTAssertNil(send("j", down: false))
        // "x" breaks the sequence. It is re-sent behind the replayed keys so the order is kept.
        XCTAssertNil(send("x", down: true))
        XCTAssertEqual(injected, [Injected(key: "j", down: true), Injected(key: "j", down: false),
                                  Injected(key: "x", down: true)])
        XCTAssertNotNil(send("x", down: false), "The real key-up passes through")
        assertNoBackspace()
    }

    func testBreakingShortcutPassesThroughUntouched() {
        useSequence()
        _ = send("j", down: true)
        _ = send("j", down: false)
        let shortcut = send("c", down: true, flags: .maskCommand)
        XCTAssertNotNil(shortcut, "A shortcut is not re-sent; it passes through as it is")
        XCTAssertEqual(injected, [Injected(key: "j", down: true), Injected(key: "j", down: false)])
    }

    func testReplayedKeyStillDownIsSentAsDownOnly() {
        useSequence()
        _ = send("j", down: true)
        _ = send("x", down: true)
        XCTAssertEqual(injected, [Injected(key: "j", down: true), Injected(key: "x", down: true)])
        XCTAssertNotNil(send("j", down: false), "The real key-up of a replayed key passes through")
    }

    func testTimeoutReplaysHeldKeys() {
        useSequence()
        _ = send("j", down: true)
        _ = send("j", down: false)
        XCTAssertTrue(injected.isEmpty)
        scheduler.fireTimers()
        XCTAssertEqual(injected, [Injected(key: "j", down: true), Injected(key: "j", down: false)])
        assertNoBackspace()
    }

    func testTimeoutWhileTheKeyIsStillDownSendsTheDownOnly() {
        useSequence()
        _ = send("j", down: true)
        scheduler.fireTimers()
        XCTAssertEqual(injected, [Injected(key: "j", down: true)])
        XCTAssertNotNil(send("j", down: false))
    }

    func testSecondKeyAfterTheWindowDoesNotCompleteTheSequence() {
        useSequence(windowMs: 500)
        _ = send("j", down: true)
        _ = send("j", down: false)
        clock += 0.6
        XCTAssertNil(send("k", down: true))     // re-sent behind the replayed j
        XCTAssertEqual(injected, [Injected(key: "j", down: true), Injected(key: "j", down: false),
                                  Injected(key: "k", down: true)])
    }

    func testRepeatOfAHeldKeyBreaksTheSequence() {
        useSequence()
        _ = send("j", down: true)
        XCTAssertNil(send("j", down: true, repeat: true))
        XCTAssertEqual(injected, [Injected(key: "j", down: true)])
        injected.removeAll()
        XCTAssertNotNil(send("j", down: true, repeat: true), "Later repeats are ordinary key events")
        XCTAssertTrue(injected.isEmpty)
    }

    func testKeysOutsideAnySequenceAreUntouched() {
        useSequence()
        XCTAssertNotNil(send("x", down: true))
        XCTAssertNotNil(send("x", down: false))
        XCTAssertTrue(injected.isEmpty)
    }

    func testSuspendingSendsHeldKeysOn() {
        useSequence()
        _ = send("j", down: true)
        _ = send("j", down: false)
        engine.releaseActiveHolds()
        XCTAssertEqual(injected, [Injected(key: "j", down: true), Injected(key: "j", down: false)])
    }

    // MARK: Monotonic clock and stale timers

    func testTapIsDecidedOnTheInjectedClock() {
        useTapHold(thresholdMs: 200)
        _ = send("f", down: true)
        clock += 0.05
        _ = send("f", down: false)
        XCTAssertEqual(injected, [Injected(key: "escape", down: true), Injected(key: "escape", down: false)])

        injected.removeAll()
        _ = send("f", down: true)
        clock += 0.5                              // no timer fired, but the threshold has passed
        _ = send("f", down: false)
        XCTAssertEqual(injected, [Injected(key: "left_ctrl", down: false)])
    }

    func testTimerFromAnEarlierPressCannotHoldANewPress() {
        useTapHold()
        _ = send("f", down: true)
        _ = send("f", down: false)               // tap
        _ = send("f", down: true)                // second press, its own timer
        XCTAssertEqual(scheduler.timers.count, 2)
        injected.removeAll()

        scheduler.timers[0]()                    // the first press's timer fires late
        XCTAssertTrue(injected.isEmpty, "A stale timer must not turn the new press into a hold")

        scheduler.timers[1]()
        XCTAssertEqual(injected, [Injected(key: "left_ctrl", down: true)])
    }
}

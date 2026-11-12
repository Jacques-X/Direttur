import XCTest
import CoreGraphics
@testable import Conductor

final class EventBusPauseTests: XCTestCase {

    private final class Consumer: EventConsumer {
        var handled = 0
        let suspended: XCTestExpectation?
        init(suspended: XCTestExpectation? = nil) { self.suspended = suspended }
        func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
            handled += 1
            return Unmanaged.passUnretained(event)
        }
        func inputSuspended() { suspended?.fulfill() }
    }

    private let bus = EventBus.shared
    private let proxy = CGEventTapProxy(bitPattern: 1)!
    private let pause = HotkeyParser.Combo(key: "p", modifiers: ["ctrl", "option", "cmd"])!

    override func tearDown() {
        bus.frontmostAppChanged(bundleId: nil, name: nil)
        bus.setPaused(false)
        bus.setPauseShortcut(nil)
        bus.replaceConsumers([])
        super.tearDown()
    }

    private func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags = []) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        event.flags = flags
        return event
    }

    /// Dispatches `event` and reports whether it was let through. (The returned Unmanaged is not
    /// kept: it points at `event`, which the caller keeps alive.)
    private func passes(_ type: CGEventType, _ event: CGEvent) -> Bool {
        bus.dispatch(proxy: proxy, type: type, event: event) != nil
    }

    func testPauseShortcutTogglesAndEverythingElsePassesThroughUntouched() {
        let suspended = expectation(description: "Consumers are told to release held keys")
        let consumer = Consumer(suspended: suspended)
        bus.replaceConsumers([consumer])
        bus.setPauseShortcut(pause)
        let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
        let pauseDown = key(pause.keyCode, down: true, flags: flags)
        let pauseUp = key(pause.keyCode, down: false, flags: flags)
        let other = key(0, down: true)

        XCTAssertFalse(passes(.keyDown, pauseDown))
        XCTAssertFalse(passes(.keyUp, pauseUp))
        XCTAssertTrue(bus.isPausedNow)
        XCTAssertTrue(bus.isPaused)
        wait(for: [suspended], timeout: 1)

        XCTAssertTrue(passes(.keyDown, other))
        XCTAssertEqual(consumer.handled, 0, "Nothing reaches the modules while paused")

        XCTAssertFalse(passes(.keyDown, pauseDown))
        XCTAssertFalse(bus.isPausedNow)
        XCTAssertTrue(passes(.keyDown, other))
        XCTAssertEqual(consumer.handled, 1)
    }

    func testPausingFromTheMenuWorksWithoutAShortcut() {
        let consumer = Consumer()
        bus.replaceConsumers([consumer])
        let other = key(0, down: true)
        bus.setPaused(true)
        XCTAssertTrue(passes(.keyDown, other))
        XCTAssertEqual(consumer.handled, 0)
        bus.setPaused(false)
        XCTAssertTrue(passes(.keyDown, other))
        XCTAssertEqual(consumer.handled, 1)
    }

    func testAnAppOnTheListPausesWhileInFrontAndResumingByHandDoesNotOverrideIt() {
        let consumer = Consumer()
        bus.replaceConsumers([consumer])
        bus.setAutoPauseApps(["com.blackmagic-design.DaVinciResolve"])
        defer { bus.setAutoPauseApps([]) }
        let other = key(0, down: true)

        bus.frontmostAppChanged(bundleId: "com.blackmagic-design.DaVinciResolve", name: "DaVinci Resolve")
        XCTAssertTrue(bus.isPausedNow)
        XCTAssertTrue(passes(.keyDown, other))
        XCTAssertEqual(consumer.handled, 0, "Everything goes straight to the app")

        bus.setPaused(false)
        XCTAssertTrue(bus.isPausedNow, "Resuming by hand doesn't override the app in front")

        bus.frontmostAppChanged(bundleId: "com.apple.finder", name: "Finder")
        XCTAssertFalse(bus.isPausedNow)
        XCTAssertTrue(passes(.keyDown, other))
        XCTAssertEqual(consumer.handled, 1)
    }

    func testAPauseByHandOutlastsLeavingTheApp() {
        bus.setAutoPauseApps(["com.blackmagic-design.*"])
        defer { bus.setAutoPauseApps([]) }
        bus.frontmostAppChanged(bundleId: "com.blackmagic-design.DaVinciResolve", name: "DaVinci Resolve")
        bus.setPaused(true)
        bus.frontmostAppChanged(bundleId: "com.apple.finder", name: "Finder")
        XCTAssertTrue(bus.isPausedNow)
    }

    func testTheTapOnlyAsksForBusyEventsThatAreUsed() {
        let quiet = EventBus.mask(for: .init(leftMouseDrags: false, otherMouseDrags: false, scrolling: false))
        XCTAssertEqual(quiet & (1 << CGEventType.leftMouseDragged.rawValue), 0)
        XCTAssertEqual(quiet & (1 << CGEventType.otherMouseDragged.rawValue), 0)
        XCTAssertEqual(quiet & (1 << CGEventType.scrollWheel.rawValue), 0)
        XCTAssertNotEqual(quiet & (1 << CGEventType.keyDown.rawValue), 0, "Keys are always watched")

        let all = EventBus.mask(for: .init())
        XCTAssertNotEqual(all & (1 << CGEventType.scrollWheel.rawValue), 0)
    }
}

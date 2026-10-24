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

    func testPauseShortcutTogglesAndEverythingElsePassesThroughUntouched() {
        let suspended = expectation(description: "Consumers are told to release held keys")
        let consumer = Consumer(suspended: suspended)
        bus.replaceConsumers([consumer])
        bus.setPauseShortcut(pause)
        let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]

        XCTAssertNil(bus.dispatch(proxy: proxy, type: .keyDown, event: key(pause.keyCode, down: true, flags: flags)))
        XCTAssertNil(bus.dispatch(proxy: proxy, type: .keyUp, event: key(pause.keyCode, down: false, flags: flags)))
        XCTAssertTrue(bus.isPausedNow)
        XCTAssertTrue(bus.isPaused)
        wait(for: [suspended], timeout: 1)

        XCTAssertNotNil(bus.dispatch(proxy: proxy, type: .keyDown, event: key(0, down: true)))
        XCTAssertEqual(consumer.handled, 0, "Nothing reaches the modules while paused")

        XCTAssertNil(bus.dispatch(proxy: proxy, type: .keyDown, event: key(pause.keyCode, down: true, flags: flags)))
        XCTAssertFalse(bus.isPausedNow)
        _ = bus.dispatch(proxy: proxy, type: .keyDown, event: key(0, down: true))
        XCTAssertEqual(consumer.handled, 1)
    }

    func testPausingFromTheMenuWorksWithoutAShortcut() {
        let consumer = Consumer()
        bus.replaceConsumers([consumer])
        bus.setPaused(true)
        _ = bus.dispatch(proxy: proxy, type: .keyDown, event: key(0, down: true))
        XCTAssertEqual(consumer.handled, 0)
        bus.setPaused(false)
        _ = bus.dispatch(proxy: proxy, type: .keyDown, event: key(0, down: true))
        XCTAssertEqual(consumer.handled, 1)
    }
}

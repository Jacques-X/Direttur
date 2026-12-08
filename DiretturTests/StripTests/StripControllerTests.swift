import XCTest
import AppKit
@testable import Direttur

// MARK: - Fakes

private final class FakeWindow: ManagedWindow {
    let key: String
    let bundleId: String
    let pid: pid_t = 1
    var title: String
    var frame: CGRect?
    var isEligible = true
    /// Like macOS: a window can't be sized past this area's right and bottom edges from where it is.
    var screenLimit: CGRect?
    private(set) var raiseCount = 0
    /// Every origin Direttur put the window at, in order.
    private(set) var origins: [CGPoint] = []

    init(_ key: String, bundle: String = "com.example.app", title: String = "", frame: CGRect) {
        self.key = key
        self.bundleId = bundle
        self.title = title
        self.frame = frame
    }

    func setPosition(_ origin: CGPoint) {
        frame?.origin = origin
        origins.append(origin)
    }
    func setFrame(_ newFrame: CGRect) {
        var applied = newFrame
        if let limit = screenLimit {
            applied.size.width = min(applied.width, limit.maxX - applied.minX)
            applied.size.height = min(applied.height, limit.maxY - applied.minY)
        }
        frame = applied
        origins.append(newFrame.origin)
    }
    func raise() { raiseCount += 1 }
    func raiseKeepingFocus() {}
}

private final class FakeWindowSource: WindowSource {
    weak var delegate: WindowWatcherDelegate?
    var excludedBundleIds: Set<String> = []
    var windows: [FakeWindow] = []

    var allWindows: [ManagedWindow] { windows }
    func start() -> [ManagedWindow] { windows }
    func stop() {}
    func rescan() -> [ManagedWindow] { [] }
    func window(forKey key: String) -> ManagedWindow? { windows.first { $0.key == key } }

    func open(_ window: FakeWindow) {
        windows.append(window)
        delegate?.watcher(self, windowAppeared: window)
    }

    func close(_ key: String) {
        windows.removeAll { $0.key == key }
        delegate?.watcher(self, windowGone: key)
    }
}

private final class FakeEnvironment: StripEnvironment {
    /// The main display, 1000 × 800 (AX space). Tests can add more to `displays`.
    static let viewport = CGRect(x: 0, y: 0, width: 1000, height: 800)
    var displays: [(id: String, frame: CGRect)] = [(id: "main", frame: FakeEnvironment.viewport)]
    var focused: String?

    var displayIDs: [String] { displays.map { $0.id } }
    func geometry(for displayID: String, config: StripConfig) -> StripLayout.Geometry? {
        guard let frame = displays.first(where: { $0.id == displayID })?.frame else { return nil }
        return StripLayout.Geometry(viewport: frame, padding: CGFloat(config.outerPadding),
                                    gap: CGFloat(config.gap), screenSlots: config.screenPerWindow)
    }
    func displayID(containing rect: CGRect) -> String {
        func overlap(_ frame: CGRect) -> CGFloat {
            let i = frame.intersection(rect)
            return i.isNull ? 0 : i.width * i.height
        }
        return displays.max { overlap($0.frame) < overlap($1.frame) }?.id ?? "main"
    }
    func displayID(at point: CGPoint) -> String? { displays.first { $0.frame.contains(point) }?.id }
    var mouseLocation: CGPoint { CGPoint(x: 500, y: 400) }
    func parkingOrigin(on displayID: String, windowSize size: CGSize) -> CGPoint {
        let frame = displays.first { $0.id == displayID }?.frame ?? Self.viewport
        return CGPoint(x: frame.maxX - 1, y: frame.maxY - 1)
    }
    func otherDisplayFrames(excluding displayID: String) -> [CGRect] {
        displays.filter { $0.id != displayID }.map { $0.frame }
    }
    func displayFrame(for displayID: String) -> CGRect? { displays.first { $0.id == displayID }?.frame }
    /// True when the window sits in the parking corner (only its top-left pixel on screen).
    func isParked(_ window: FakeWindow) -> Bool {
        guard let frame = window.frame else { return false }
        return frame.minX >= Self.viewport.maxX - 1 && frame.minY >= Self.viewport.maxY - 1
    }
    func focusedWindowKey() -> String? { focused }
    func focusedWindowKey(pid: pid_t) -> String? { focused }
    func screen(for displayID: String) -> NSScreen? { nil }
}

// MARK: - Tests

final class StripControllerTests: XCTestCase {

    private var source: FakeWindowSource!
    private var environment: FakeEnvironment!
    private var stateURL: URL!
    private var controllers: [StripController] = []

    override func setUp() {
        super.setUp()
        source = FakeWindowSource()
        environment = FakeEnvironment()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stateURL = dir.appendingPathComponent("strip-state.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    }

    override func tearDown() {
        controllers.forEach { $0.stop() }
        controllers.removeAll()
        super.tearDown()
    }

    private func makeController(animationDuration: TimeInterval = 0,
                                _ configure: (inout StripConfig) -> Void = { _ in }) -> StripController {
        var config = StripConfig()
        config.enabled = true
        config.overviewGesture = false   // keeps the real trackpad reader off
        config.swipe.enabled = false
        configure(&config)
        let controller = StripController(
            config: config,
            persistence: StripPersistence(url: stateURL),
            windowSource: source,
            environment: environment,
            runMarker: nil,
            animationDuration: animationDuration,
            restoreTimeout: 60,
            focusRevealDelay: 0)
        controller.showMessage = { _, _ in }     // no on-screen messages during tests
        controllers.append(controller)
        return controller
    }

    /// Three 600 × 500 windows, left to right, with `a` focused.
    private func openThree() -> (FakeWindow, FakeWindow, FakeWindow) {
        let a = FakeWindow("a", frame: CGRect(x: 10, y: 100, width: 600, height: 500))
        let b = FakeWindow("b", frame: CGRect(x: 200, y: 100, width: 600, height: 500))
        let c = FakeWindow("c", frame: CGRect(x: 400, y: 100, width: 600, height: 500))
        source.windows = [a, b, c]
        environment.focused = "a"
        return (a, b, c)
    }

    func testAdoptsWindowsLeftToRightAndParksTheOnesOutOfView() {
        let (a, b, c) = openThree()
        let controller = makeController()
        controller.start()

        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["a", "b", "c"])
        XCTAssertEqual(controller.focusedKey(onDisplay: "main"), "a")
        // One screen-wide slot per window: `a` is centered on screen, the others are parked below.
        XCTAssertEqual(a.frame!.midX, 500, accuracy: 1)
        XCTAssertEqual(a.frame!.width, 600, accuracy: 1)
        XCTAssertTrue(environment.isParked(b))
        XCTAssertTrue(environment.isParked(c))
    }

    func testFocusRightScrollsToTheNextWindow() {
        let (a, b, _) = openThree()
        let controller = makeController()
        controller.start()

        controller.perform(.focusRight)

        XCTAssertEqual(controller.focusedKey(onDisplay: "main"), "b")
        XCTAssertEqual(b.raiseCount, 1)
        XCTAssertEqual(b.frame!.midX, 500, accuracy: 1)
        XCTAssertTrue(environment.isParked(a))
    }

    func testMoveRightSwapsWindows() {
        _ = openThree()
        let controller = makeController()
        controller.start()

        controller.perform(.moveRight)

        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["b", "a", "c"])
    }

    func testClosedWindowLeavesNoStateBehind() {
        let (_, b, _) = openThree()
        let controller = makeController()
        controller.start()

        source.close("b")
        XCTAssertFalse(controller.isManaged(windowKey: "b"))
        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["a", "c"])

        // A new window that reuses the id starts from scratch and joins beside the focused window.
        b.frame = CGRect(x: 100, y: 100, width: 600, height: 500)
        source.open(b)
        XCTAssertTrue(controller.isManaged(windowKey: "b"))
        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["a", "b", "c"])
    }

    func testReleasedWindowLeavesTheStripAndIsNotAdoptedAgain() {
        _ = openThree()
        let controller = makeController()
        controller.start()

        controller.release(windowKey: "a")

        XCTAssertFalse(controller.isManaged(windowKey: "a"))
        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["b", "c"])
    }

    func testStoppingBringsParkedWindowsBackOnScreen() {
        let (a, b, c) = openThree()
        let controller = makeController()
        controller.start()
        XCTAssertTrue(environment.isParked(b))

        controller.stop()

        for window in [a, b, c] {
            XCTAssertTrue(FakeEnvironment.viewport.intersects(window.frame!), "\(window.key) is still off-screen")
        }
    }

    func testUserResizeIsRemembered() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()

        a.frame!.size.width = 400
        controller.userInteractionEnded()

        let g = environment.geometry(for: "main", config: controller.config)!
        let saved = controller.snapshot().displays["main"]!.items.first { $0.key == "a" }!
        XCTAssertEqual(saved.widthFraction, StripLayout.fraction(forWidth: 400, in: g), accuracy: 0.001)
    }

    func testAWindowMovedWithinItsSpaceStaysWhereItWasPut() {
        let (a, _, _) = openThree()
        let controller = makeController()      // a screen per window (the default)
        controller.start()

        // Drag "a" towards the top-left of its own space.
        let placed = CGPoint(x: 20, y: 30)
        a.frame!.origin = placed
        controller.userInteractionEnded()

        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["a", "b", "c"], "Not reordered")
        XCTAssertEqual(a.frame!.minX, placed.x, accuracy: 1)
        XCTAssertEqual(a.frame!.minY, placed.y, accuracy: 1)
        let saved = controller.snapshot().displays["main"]!.items.first { $0.key == "a" }!
        XCTAssertNotNil(saved.anchorX)
    }

    func testAnchorsDescribeWhereAWindowSitsInItsSpace() {
        let slot = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let left = StripController.anchors(of: CGRect(x: 0, y: 0, width: 500, height: 400), in: slot)
        XCTAssertEqual(left.x, 0)
        XCTAssertEqual(left.y, 0)
        let centred = StripController.anchors(of: CGRect(x: 250, y: 200, width: 500, height: 400), in: slot)
        XCTAssertNil(centred.x)
        XCTAssertNil(centred.y)
        let full = StripController.anchors(of: slot, in: slot)
        XCTAssertNil(full.x, "No room to move")
    }

    func testSavedLayoutIsRestoredAndPendingWindowsKeepTheirPlace() {
        _ = openThree()
        let first = makeController()
        first.start()
        first.perform(.moveRight)      // b, a, c
        first.stop()

        // Next launch: only `c` is open so far.
        let c = FakeWindow("c", frame: CGRect(x: 0, y: 100, width: 600, height: 500))
        source = FakeWindowSource()
        source.windows = [c]
        environment.focused = "c"
        let second = makeController()
        second.start()

        XCTAssertEqual(second.windowKeys(onDisplay: "main"), ["c"])
        // Saving now must not drop the windows that have not reopened yet.
        XCTAssertEqual(second.snapshot().displays["main"]!.items.map(\.key), ["b", "a", "c"])

        // When `a` reopens it goes back between b's spot and c.
        source.open(FakeWindow("a", frame: CGRect(x: 0, y: 100, width: 600, height: 500)))
        XCTAssertEqual(second.windowKeys(onDisplay: "main"), ["a", "c"])
        XCTAssertEqual(second.snapshot().displays["main"]!.items.map(\.key), ["b", "a", "c"])
    }

    func testShowPinnedWindowBringsItForwardAndPressingAgainGoesBack() {
        let (a, b, _) = openThree()
        let controller = makeController()
        controller.start()

        controller.perform(.togglePin)               // pins `a`; `b` slides into its place
        XCTAssertFalse(controller.isManaged(windowKey: "a"))
        XCTAssertEqual(controller.focusedKey(onDisplay: "main"), "b")

        environment.focused = "b"                    // working in the strip, `a` is covered
        controller.perform(.recallPinned)
        XCTAssertEqual(a.raiseCount, 1, "The pinned window is activated, not just raised")

        environment.focused = "a"                    // the pinned window is in front now
        let before = b.raiseCount
        controller.perform(.recallPinned)
        XCTAssertEqual(b.raiseCount, before + 1, "Pressing again returns to the strip window")
    }

    func testShowPinnedWindowDoesNothingWithoutAPin() {
        let (a, b, c) = openThree()
        let controller = makeController()
        controller.start()
        controller.perform(.recallPinned)
        XCTAssertEqual(a.raiseCount + b.raiseCount + c.raiseCount, 0)
    }

    func testClosingTheWindowInUseFocusesTheOneThatSlidesIntoItsPlace() {
        let (_, _, c) = openThree()
        environment.focused = "b"
        let controller = makeController()
        controller.start()

        source.close("b")

        XCTAssertEqual(controller.focusedKey(onDisplay: "main"), "c")
        XCTAssertEqual(c.raiseCount, 1, "Keyboard focus follows the strip, not the app's own choice")
        XCTAssertEqual(c.frame!.midX, 500, accuracy: 1)
    }

    func testClosingABackgroundWindowLeavesFocusAlone() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()

        source.close("c")

        XCTAssertEqual(controller.focusedKey(onDisplay: "main"), "a")
        XCTAssertEqual(a.raiseCount, 0)
    }

    /// Three narrow windows side by side (the tiled layout), with `a` focused.
    private func openThreeTiled() -> (FakeWindow, FakeWindow, FakeWindow) {
        let a = FakeWindow("a", frame: CGRect(x: 10, y: 100, width: 300, height: 500))
        let b = FakeWindow("b", frame: CGRect(x: 320, y: 100, width: 300, height: 500))
        let c = FakeWindow("c", frame: CGRect(x: 630, y: 100, width: 300, height: 500))
        source.windows = [a, b, c]
        environment.focused = "a"
        return (a, b, c)
    }

    func testNeighboursGlideIntoTheGapWhenAWindowCloses() {
        let (_, _, c) = openThreeTiled()
        let controller = makeController(animationDuration: 0.2) { $0.screenPerWindow = false }
        controller.start()
        let oldX = c.frame!.minX
        let before = c.origins.count

        source.close("a")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        let xs = c.origins.dropFirst(before).map(\.x)
        guard let firstX = xs.first, let finalX = xs.last else { return XCTFail("The window never moved") }
        XCTAssertGreaterThan(abs(finalX - oldX), 50, "The window moved to close the gap")
        XCTAssertGreaterThanOrEqual(xs.count, 4, "It moved in steps, not in one jump")
        XCTAssertLessThan(abs(firstX - oldX), abs(finalX - oldX) / 2, "The first step starts from where it was")
    }

    func testNewWindowGlidesFromWhereItsAppOpenedIt() {
        _ = openThreeTiled()
        let controller = makeController(animationDuration: 0.2) { $0.screenPerWindow = false }
        controller.start()

        let spawn = CGPoint(x: 600, y: 300)
        let d = FakeWindow("d", frame: CGRect(origin: spawn, size: CGSize(width: 250, height: 400)))
        source.open(d)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        XCTAssertTrue(controller.isManaged(windowKey: "d"))
        XCTAssertEqual(d.origins.first, spawn, "Resized where it opened, not teleported")
        XCTAssertGreaterThanOrEqual(d.origins.count, 4)
        XCTAssertNotEqual(d.origins.last, spawn)
    }

    // MARK: Rectangle-style shortcuts on strip windows

    private func geometry(_ controller: StripController) -> StripLayout.Geometry {
        environment.geometry(for: "main", config: controller.config)!
    }

    func testEveryWindowShortcutIsHandledOnTheStripOrTakesTheWindowOff() {
        _ = openThree()
        let controller = makeController()
        controller.start()

        for action in WindowAction.allCases {
            let handled = controller.handleWindowAction(action, windowKey: "a")
            switch StripController.effect(of: action) {
            case .handled:
                XCTAssertTrue(handled, "\(action) should be applied on the strip")
            case .leavesStrip:
                XCTAssertFalse(handled, "\(action) should take the window off the strip")
            }
            XCTAssertTrue(controller.isManaged(windowKey: "a"), "\(action) must not drop the window by itself")
        }
    }

    func testCenterGivesTheSameResultAsOffTheStrip() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()

        XCTAssertTrue(controller.handleWindowAction(.center, windowKey: "a"))

        let g = geometry(controller)
        XCTAssertEqual(a.frame!.width, 750, accuracy: 1, "75 % of the screen width")
        XCTAssertEqual(a.frame!.height, g.usableHeight * 0.75, accuracy: 1)
        XCTAssertEqual(a.frame!.midX, FakeEnvironment.viewport.midX, accuracy: 1)
        XCTAssertEqual(a.frame!.midY, FakeEnvironment.viewport.midY, accuracy: 1)
    }

    func testCenterUsesTheSpecialSizeForFinderAndTerminal() {
        for bundle in ["com.apple.finder", "com.apple.Terminal"] {
            let window = FakeWindow("w-\(bundle)", bundle: bundle, frame: CGRect(x: 10, y: 100, width: 600, height: 500))
            source = FakeWindowSource()
            source.windows = [window]
            environment.focused = window.key
            let controller = makeController()
            controller.start()

            XCTAssertTrue(controller.handleWindowAction(.center, windowKey: window.key))

            XCTAssertEqual(window.frame!.width, 940, accuracy: 1, bundle)
            XCTAssertEqual(window.frame!.height, 430, accuracy: 1, bundle)
            XCTAssertEqual(window.frame!.midX, FakeEnvironment.viewport.midX, accuracy: 1, bundle)
            controller.stop()
        }
    }

    func testCenterThirdIsAThirdWideAndFullHeight() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()

        XCTAssertTrue(controller.handleWindowAction(.centerThird, windowKey: "a"))

        let g = geometry(controller)
        XCTAssertEqual(a.frame!.width, StripLayout.width(forFraction: 1.0 / 3, in: g), accuracy: 1)
        XCTAssertEqual(a.frame!.height, g.usableHeight, accuracy: 1)
        XCTAssertEqual(a.frame!.midX, 500, accuracy: 1)
    }

    func testMakeLargerGrowsBothWaysAndUndoReverts() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()
        let original = a.frame!.size

        XCTAssertTrue(controller.handleWindowAction(.makeLarger, windowKey: "a"))
        XCTAssertGreaterThan(a.frame!.width, original.width + 50)
        XCTAssertEqual(a.frame!.height, original.height * 1.1, accuracy: 1)

        XCTAssertTrue(controller.handleWindowAction(.undo, windowKey: "a"))
        XCTAssertEqual(a.frame!.width, original.width, accuracy: 1)
        XCTAssertEqual(a.frame!.height, original.height, accuracy: 1)
    }

    func testMaximizeFillsTheWholeScreenAndPressingAgainGoesBack() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()
        let original = a.frame!

        XCTAssertTrue(controller.handleWindowAction(.maximize, windowKey: "a"))
        XCTAssertEqual(a.frame, FakeEnvironment.viewport, "Same as Maximize off the strip: no edge padding")
        XCTAssertTrue(controller.isManaged(windowKey: "a"))

        XCTAssertTrue(controller.handleWindowAction(.maximize, windowKey: "a"))
        XCTAssertEqual(a.frame!.size, original.size)
    }

    func testMaximizeFillsTheScreenEvenWhenMacOSClampsSizesFromTheCurrentSpot() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()
        XCTAssertTrue(controller.handleWindowAction(.center, windowKey: "a"))   // off the top-left corner
        a.screenLimit = FakeEnvironment.viewport

        XCTAssertTrue(controller.handleWindowAction(.maximize, windowKey: "a"))

        XCTAssertEqual(a.frame, FakeEnvironment.viewport, "No gap on the right or bottom")
    }

    func testMaximizeFillsTheScreenWhenAnimated() {
        let (a, _, _) = openThree()
        a.screenLimit = FakeEnvironment.viewport
        let controller = makeController(animationDuration: 0.1)
        controller.start()
        XCTAssertTrue(controller.handleWindowAction(.center, windowKey: "a"))
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        XCTAssertTrue(controller.handleWindowAction(.maximize, windowKey: "a"))
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        XCTAssertEqual(a.frame, FakeEnvironment.viewport)
    }

    func testOriginIsShiftedJustEnoughToFit() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
        XCTAssertEqual(StripController.origin(CGPoint(x: 100, y: 100), fitting: CGSize(width: 300, height: 300), in: area),
                       CGPoint(x: 100, y: 100))
        XCTAssertEqual(StripController.origin(CGPoint(x: 900, y: 700), fitting: CGSize(width: 300, height: 300), in: area),
                       CGPoint(x: 700, y: 500))
        XCTAssertEqual(StripController.origin(CGPoint(x: 120, y: 90), fitting: area.size, in: area), .zero)
    }

    func testMaximizeOnAFullWidthWindowFillsTheScreenInsteadOfShrinkingIt() {
        let wide = FakeWindow("wide", frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        source.windows = [wide]
        environment.focused = "wide"
        let controller = makeController()
        controller.start()
        let padded = wide.frame!
        XCTAssertLessThan(padded.width, 1000, "Joins the strip inside the edge padding")

        XCTAssertTrue(controller.handleWindowAction(.maximize, windowKey: "wide"))
        XCTAssertEqual(wide.frame, FakeEnvironment.viewport)

        XCTAssertTrue(controller.handleWindowAction(.maximize, windowKey: "wide"))
        XCTAssertEqual(wide.frame!.size, padded.size, "Back to how it was, not 60 %")
    }

    func testAlmostMaximizeKeepsTheEdgePadding() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()

        XCTAssertTrue(controller.handleWindowAction(.almostMaximize, windowKey: "a"))
        let g = geometry(controller)
        XCTAssertEqual(a.frame!.width, g.usableWidth, accuracy: 1)
        XCTAssertEqual(a.frame!.height, g.usableHeight, accuracy: 1)

        // Maximize from there fills the screen; pressing it again returns to the original size.
        XCTAssertTrue(controller.handleWindowAction(.maximize, windowKey: "a"))
        XCTAssertEqual(a.frame, FakeEnvironment.viewport)
        XCTAssertTrue(controller.handleWindowAction(.maximize, windowKey: "a"))
        XCTAssertEqual(a.frame!.width, 600, accuracy: 1)
    }

    func testResizingAMaximizedWindowEndsMaximize() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()
        XCTAssertTrue(controller.handleWindowAction(.maximize, windowKey: "a"))

        XCTAssertTrue(controller.handleWindowAction(.center, windowKey: "a"))
        XCTAssertEqual(a.frame!.width, 750, accuracy: 1)
        XCTAssertFalse(controller.snapshot().displays["main"]!.items[0].maximized)
    }

    func testMaximizeHeightFillsTheScreenHeight() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()

        XCTAssertTrue(controller.handleWindowAction(.maximizeHeight, windowKey: "a"))
        XCTAssertEqual(a.frame!.height, geometry(controller).usableHeight, accuracy: 1)
    }

    func testMoveRightSwapsWithTheNeighbour() {
        _ = openThree()
        let controller = makeController()
        controller.start()

        XCTAssertTrue(controller.handleWindowAction(.moveRight, windowKey: "a"))
        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["b", "a", "c"])
    }

    func testTilingShortcutTakesTheWindowOffAndUndoPutsItBack() {
        _ = openThree()
        let controller = makeController()
        controller.start()

        XCTAssertFalse(controller.handleWindowAction(.leftHalf, windowKey: "a"))
        controller.release(windowKey: "a")              // what WindowModule does next
        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["b", "c"])

        XCTAssertTrue(controller.restoreEjected(windowKey: "a"))
        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["a", "b", "c"])
        XCTAssertFalse(controller.restoreEjected(windowKey: "a"), "Only once")
    }

    func testNextDisplayMovesTheWindowToThatDisplaysStrip() {
        environment.displays.append((id: "side", frame: CGRect(x: 1000, y: 0, width: 800, height: 600)))
        _ = openThree()
        let controller = makeController()
        controller.start()

        XCTAssertTrue(controller.handleWindowAction(.moveToNextDisplay, windowKey: "a"))

        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["b", "c"])
        XCTAssertEqual(controller.windowKeys(onDisplay: "side"), ["a"])
    }

    func testNextDisplayWithTheStripOffThereLeavesTheStrip() {
        environment.displays.append((id: "side", frame: CGRect(x: 1000, y: 0, width: 800, height: 600)))
        _ = openThree()
        let controller = makeController { $0.disabledDisplays = ["side"] }
        controller.start()

        XCTAssertFalse(controller.handleWindowAction(.moveToNextDisplay, windowKey: "a"))
    }

    func testTilingAPinnedWindowKeepsItPinned() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()
        controller.perform(.togglePin)

        controller.release(windowKey: "a")              // e.g. ⌃⌥← on the pinned window
        environment.focused = "b"
        controller.perform(.recallPinned)

        XCTAssertEqual(a.raiseCount, 1, "Still pinned, so Show Pinned Window brings it up")
    }

    func testParkedWindowsShowAtMostOnePixel() {
        let (_, b, _) = openThree()
        let controller = makeController()
        controller.start()

        let visible = FakeEnvironment.viewport.intersection(b.frame!)
        XCTAssertLessThanOrEqual(visible.width, 1)
        XCTAssertLessThanOrEqual(visible.height, 1)
    }

    func testParkingAvoidsReachingOntoAnotherDisplay() {
        let main = CGRect(x: 0, y: 25, width: 1000, height: 775)
        let size = CGSize(width: 600, height: 500)
        // Nothing to the right: bottom-right corner.
        XCTAssertEqual(StripLayout.parkingOrigin(in: main, windowSize: size, otherDisplays: []),
                       CGPoint(x: 999, y: 799))
        // A display to the right: use the bottom-left corner instead.
        let right = CGRect(x: 1000, y: 0, width: 1200, height: 900)
        let origin = StripLayout.parkingOrigin(in: main, windowSize: size, otherDisplays: [right])
        XCTAssertEqual(origin, CGPoint(x: -599, y: 799))
        XCTAssertFalse(CGRect(origin: origin, size: size).intersects(right))
    }

    func testParkingFallsBackBelowEveryDisplayWhenBothCornersCoverAnother() {
        // A display directly below, as wide as this one: both bottom corners would reach onto it.
        let top = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let below = CGRect(x: -200, y: 800, width: 1400, height: 900)
        let origin = StripLayout.parkingOrigin(in: top, windowSize: CGSize(width: 600, height: 500),
                                               otherDisplays: [below], fallbackY: 1740)
        XCTAssertEqual(origin, CGPoint(x: 0, y: 1740))
    }

    func testWindowsMostlyOnTheNeighbouringDisplayCountAsElsewhere() {
        let main = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let right = CGRect(x: 1000, y: 0, width: 1200, height: 900)
        // Peeking 100 pt in from the right edge, 500 pt on the next display.
        XCTAssertTrue(StripLayout.isMostlyOnOtherDisplays(CGRect(x: 900, y: 0, width: 600, height: 800),
                                                         viewport: main, otherDisplays: [right]))
        XCTAssertFalse(StripLayout.isMostlyOnOtherDisplays(CGRect(x: 600, y: 0, width: 600, height: 800),
                                                          viewport: main, otherDisplays: [right]))
        // Nothing next door: peeking is fine.
        XCTAssertFalse(StripLayout.isMostlyOnOtherDisplays(CGRect(x: 900, y: 0, width: 600, height: 800),
                                                          viewport: main, otherDisplays: []))
    }

    func testStripWindowsDoNotSpillOntoTheNextDisplay() {
        environment.displays.append((id: "side", frame: CGRect(x: 1000, y: 0, width: 800, height: 600)))
        let (a, b, c) = openThree()
        let controller = makeController()
        controller.start()

        let side = environment.displays[1].frame
        let main = FakeEnvironment.viewport
        func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
        for window in [a, b, c] {
            let frame = window.frame!
            XCTAssertLessThanOrEqual(area(side.intersection(frame)), area(main.intersection(frame)),
                                     "\(window.key) spills onto the side display")
        }
    }

    func testANewDisplayGetsAnEmptyStripRightAway() {
        _ = openThree()
        let controller = makeController()
        controller.start()
        XCTAssertFalse(controller.hasStrip(onDisplay: "side"))

        environment.displays.append((id: "side", frame: CGRect(x: 1000, y: 0, width: 800, height: 600)))
        controller.screensChanged(followUp: true)

        XCTAssertTrue(controller.hasStrip(onDisplay: "side"))
        XCTAssertEqual(controller.windowKeys(onDisplay: "side"), [])
        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["a", "b", "c"])
    }

    func testScrollingOverAnEmptyDisplayLeavesOtherStripsAlone() {
        environment.displays.append((id: "side", frame: CGRect(x: 1000, y: 0, width: 800, height: 600)))
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()
        let before = a.frame

        controller.scroll(byPixels: -400, at: CGPoint(x: 1400, y: 300))   // over the empty side display

        XCTAssertEqual(a.frame, before)
    }

    func testPinningSaysSo() {
        _ = openThree()
        let controller = makeController()
        var messages: [String] = []
        controller.showMessage = { text, _ in messages.append(text) }
        controller.start()

        controller.perform(.togglePin)
        controller.perform(.togglePin)

        XCTAssertEqual(messages, ["Window pinned", "Window unpinned"])
    }

    func testStripShortcutOnASwitchedOffDisplaySaysSo() {
        environment.displays = [(id: "main", frame: FakeEnvironment.viewport)]
        _ = openThree()
        let controller = makeController { $0.disabledDisplays = ["main"] }
        var messages: [String] = []
        controller.showMessage = { text, _ in messages.append(text) }
        controller.start()

        controller.perform(.focusRight)

        XCTAssertEqual(messages, ["The strip is off on this display"])
    }

    func testRedockingPutsWindowsBackOnTheirDisplay() {
        let side = (id: "side", frame: CGRect(x: 1000, y: 0, width: 800, height: 600))
        environment.displays.append(side)
        _ = openThree()
        let controller = makeController()
        controller.start()
        XCTAssertTrue(controller.handleWindowAction(.moveToNextDisplay, windowKey: "a"))
        XCTAssertEqual(controller.windowKeys(onDisplay: "side"), ["a"])

        // Undock: "a" joins the main display's strip.
        environment.displays.removeAll { $0.id == "side" }
        controller.screensChanged(followUp: true)
        XCTAssertEqual(Set(controller.windowKeys(onDisplay: "main")), ["a", "b", "c"])

        // Dock again: "a" goes back to the side display.
        environment.displays.append(side)
        controller.screensChanged(followUp: true)
        XCTAssertEqual(controller.windowKeys(onDisplay: "side"), ["a"])
        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["b", "c"])
    }

    func testRestoreInsertionIndex() {
        XCTAssertEqual(RestorePlan.insertionIndex(forRank: 1, among: [0, 2]), 1)
        XCTAssertEqual(RestorePlan.insertionIndex(forRank: 0, among: [1, 2]), 0)
        XCTAssertEqual(RestorePlan.insertionIndex(forRank: 3, among: [0, nil, 2]), 3)
        XCTAssertNil(RestorePlan.insertionIndex(forRank: 3, among: [nil, nil]))
    }
}

final class WindowRescueTests: XCTestCase {

    private let display = CGRect(x: 0, y: 0, width: 1000, height: 800)

    func testWindowsMostlyOffEveryDisplayCountAsOffscreen() {
        XCTAssertTrue(WindowRescue.isOffscreen(CGRect(x: 0, y: 840, width: 500, height: 400), displays: [display]))
        XCTAssertTrue(WindowRescue.isOffscreen(CGRect(x: 990, y: 0, width: 500, height: 400), displays: [display]))
        XCTAssertFalse(WindowRescue.isOffscreen(CGRect(x: 900, y: 700, width: 500, height: 400), displays: [display]))
        let second = CGRect(x: 1000, y: 0, width: 800, height: 600)
        XCTAssertFalse(WindowRescue.isOffscreen(CGRect(x: 1200, y: 100, width: 300, height: 300), displays: [display, second]))
    }

    func testRescueFramesCascadeAndFitTheDisplay() {
        let first = WindowRescue.rescueFrame(for: CGSize(width: 400, height: 300), index: 0, in: display)
        let second = WindowRescue.rescueFrame(for: CGSize(width: 400, height: 300), index: 1, in: display)
        XCTAssertEqual(first.size, CGSize(width: 400, height: 300))
        XCTAssertEqual(second.minX - first.minX, 30)
        let huge = WindowRescue.rescueFrame(for: CGSize(width: 5000, height: 5000), index: 0, in: display)
        XCTAssertTrue(display.contains(huge))
    }
}

/// Display moves and app activation (these use the StripControllerTests fakes; private members are
/// visible to an extension in the same file).
extension StripControllerTests {

    // MARK: - Moving between displays

    func testNextDisplayGoesToTheRightAndPreviousToTheLeft() {
        environment.displays.append((id: "left", frame: CGRect(x: -800, y: 0, width: 800, height: 600)))
        _ = openThree()
        let controller = makeController()
        controller.start()

        // The display on the left comes second in the list, but → must not go there.
        XCTAssertTrue(controller.handleWindowAction(.moveToNextDisplay, windowKey: "a"))
        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["a", "b", "c"])
        XCTAssertEqual(controller.windowKeys(onDisplay: "left"), [])

        XCTAssertTrue(controller.handleWindowAction(.moveToPrevDisplay, windowKey: "a"))
        XCTAssertEqual(controller.windowKeys(onDisplay: "left"), ["a"])
        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["b", "c"])

        // And back again.
        XCTAssertTrue(controller.handleWindowAction(.moveToNextDisplay, windowKey: "a"))
        XCTAssertEqual(controller.windowKeys(onDisplay: "left"), [])
        XCTAssertTrue(controller.windowKeys(onDisplay: "main").contains("a"))
    }

    func testAWindowComesBackToTheStripAfterAMoveToADisplayWithoutOne() {
        environment.displays.append((id: "side", frame: CGRect(x: 1000, y: 0, width: 800, height: 600)))
        _ = openThree()
        let controller = makeController { $0.disabledDisplays = ["side"] }
        controller.start()

        // The strip is off on "side": the strip lets go (the window module then moves it normally).
        XCTAssertFalse(controller.handleWindowAction(.moveToNextDisplay, windowKey: "a"))
        controller.release(windowKey: "a")
        XCTAssertFalse(controller.isManaged(windowKey: "a"))

        // Moved back to the main display by a shortcut: it joins the strip again.
        controller.displayMoveFinished(windowKey: "a", onDisplay: "main")
        XCTAssertTrue(controller.isManaged(windowKey: "a"))
        XCTAssertTrue(controller.windowKeys(onDisplay: "main").contains("a"))

        // Nothing happens on a display whose strip is off.
        controller.release(windowKey: "b")
        controller.displayMoveFinished(windowKey: "b", onDisplay: "side")
        XCTAssertFalse(controller.isManaged(windowKey: "b"))
    }

    // MARK: - App activation (Dock click, Cmd-Tab)

    private func pump(_ seconds: TimeInterval = 0.3) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func testActivatingAnAppFollowsItsFocusedWindowWithoutRaisingIt() {
        let (_, _, c) = openThree()
        let controller = makeController()
        controller.start()

        environment.focused = "c"
        controller.appActivated(pid: 2, bundleId: "com.example.other")
        pump()

        XCTAssertEqual(controller.focusedKey(onDisplay: "main"), "c")
        XCTAssertEqual(c.raiseCount, 0, "The app already raised its own window")
        XCTAssertTrue(FakeEnvironment.viewport.intersects(c.frame!))
    }

    func testActivatingAnAppWhoseFocusedWindowIsNotOnTheStripDoesNothing() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()
        let before = a.frame

        environment.focused = "dialog"          // a new window or a dialog the strip does not know
        controller.appActivated(pid: 2, bundleId: "com.example.app")   // the same app owns a, b and c
        pump()

        XCTAssertEqual(controller.focusedKey(onDisplay: "main"), "a")
        XCTAssertEqual(a.frame, before)
        XCTAssertEqual([a].map(\.raiseCount), [0])
    }

    func testAnActivationDiretturCausedIsIgnored() {
        _ = openThree()
        let controller = makeController()
        controller.start()

        controller.perform(.focusRight)              // raises "b" and so activates its app
        XCTAssertEqual(controller.focusedKey(onDisplay: "main"), "b")
        environment.focused = "a"                    // the app has not updated its focused window yet
        controller.appActivated(pid: 1, bundleId: "com.example.app")
        pump()

        XCTAssertEqual(controller.focusedKey(onDisplay: "main"), "b")
    }

    func testSeveralActivationsInARowOnlyScrollOnce() {
        let (_, _, c) = openThree()
        let controller = makeController()
        controller.start()
        environment.focused = "c"

        controller.appActivated(pid: 2, bundleId: "com.example.app")
        controller.watcher(source, windowFocused: "c")
        controller.appActivated(pid: 2, bundleId: "com.example.app")
        pump()

        XCTAssertEqual(controller.focusedKey(onDisplay: "main"), "c")
        XCTAssertEqual(c.raiseCount, 0)
    }

    // MARK: - Drag detection (compared at mouse-up)

    func testAClickThatMovesNothingChangesNothing() {
        let (a, b, _) = openThree()
        let controller = makeController()
        controller.start()
        let before = [a.frame, b.frame]
        let order = controller.windowKeys(onDisplay: "main")

        controller.userInteractionEnded()      // e.g. a Dock click: the focused window is where the strip put it

        XCTAssertEqual([a.frame, b.frame], before)
        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), order)
        let saved = controller.snapshot().displays["main"]!.items.first { $0.key == "a" }!
        XCTAssertNil(saved.anchorX, "A click must not pin the window to a spot in its space")
    }

    func testAnAppsOwnMoveOfAnotherWindowIsNotADrag() {
        let (_, b, _) = openThree()
        let controller = makeController()
        controller.start()

        // "b" is not the focused window; only the focused one can have been dragged.
        b.frame!.origin = CGPoint(x: 5, y: 5)
        controller.userInteractionEnded()

        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["a", "b", "c"])
    }

    func testNothingIsReadAsADragRightAfterDisplaysChange() {
        let (a, _, _) = openThree()
        let controller = makeController()
        controller.start()

        environment.displays.append((id: "side", frame: CGRect(x: 1000, y: 0, width: 800, height: 600)))
        controller.screensChanged(followUp: true)
        a.frame!.origin = CGPoint(x: 1100, y: 100)      // macOS shuffled it onto the new display
        controller.userInteractionEnded()

        XCTAssertEqual(controller.windowKeys(onDisplay: "main"), ["a", "b", "c"])
        XCTAssertEqual(controller.windowKeys(onDisplay: "side"), [])
    }
}

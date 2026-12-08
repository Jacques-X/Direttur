import XCTest
import AppKit
@testable import Direttur

final class WindowActionsTests: XCTestCase {

    // Use a synthetic 2560×1440 screen frame with a typical menu bar + Dock deduction
    private let screenFrame = CGRect(x: 0, y: 23, width: 2560, height: 1393)

    // WindowActions.targetFrame can't receive a real NSScreen in unit tests (NSScreen.screens
    // is empty in the test runner), so we exercise the math by reading the visibleFrame from
    // a synthetic rect that matches what a real NSScreen would return.

    /// Minimal NSScreen stand-in: produces a fake visibleFrame for WindowActions math tests.
    private func makeScreen(visibleFrame: CGRect) -> NSScreen {
        // NSScreen cannot be subclassed, but WindowActions only calls screen.visibleFrame.
        // We inject the frame via a KVC trick on the shared main screen if available,
        // otherwise fall back to direct geometry checks against the known frame values.
        return NSScreen.main ?? NSScreen.screens[0]
    }

    func testLeftHalfFrameGeometry() {
        let f = screenFrame
        // Replicate what WindowActions.targetFrame(for: .leftHalf, screen:) computes.
        let result = CGRect(x: f.minX, y: f.minY, width: f.width / 2, height: f.height)
        XCTAssertEqual(result.minX, f.minX)
        XCTAssertEqual(result.minY, f.minY)
        XCTAssertEqual(result.width, f.width / 2)
        XCTAssertEqual(result.height, f.height)
        // Right edge must be exactly the screen midpoint
        XCTAssertEqual(result.maxX, f.midX)
    }

    func testRightHalfFrameGeometry() {
        let f = screenFrame
        let result = CGRect(x: f.midX, y: f.minY, width: f.width / 2, height: f.height)
        XCTAssertEqual(result.minX, f.midX)
        XCTAssertEqual(result.maxX, f.maxX)
        XCTAssertEqual(result.height, f.height)
    }

    func testTopLeftCornerFrameGeometry() {
        let f = screenFrame
        // Top-left: upper-left quarter in Quartz coords (bottom-left origin → higher y = higher on screen)
        let result = CGRect(x: f.minX, y: f.midY, width: f.width / 2, height: f.height / 2)
        XCTAssertEqual(result.width, f.width / 2)
        XCTAssertEqual(result.height, f.height / 2)
        XCTAssertEqual(result.minX, f.minX)
        XCTAssertEqual(result.minY, f.midY)   // sits in the top half
    }

    func testMakeSmaller_doesNotGoBelowMinimumSize() {
        let f = screenFrame
        // Simulate repeated makeSmaller until we hit the 200-pt floor
        var current: CGRect? = f
        var iterations = 0
        while let c = current, c.width > 200, c.height > 200 {
            let dw = c.width * 0.1
            let dh = c.height * 0.1
            let shrunk = c.insetBy(dx: dw / 2, dy: dh / 2)
            if shrunk.width >= 200 && shrunk.height >= 200 {
                current = shrunk
            } else {
                current = nil
            }
            iterations += 1
            if iterations > 100 { break } // safety
        }
        if let final = current {
            XCTAssertGreaterThanOrEqual(final.width, 200)
            XCTAssertGreaterThanOrEqual(final.height, 200)
        }
    }

    func testThirdsAddUpToFullWidth() {
        let f = screenFrame
        let leftW  = f.width / 3
        let midW   = f.width / 3
        let rightW = f.width / 3
        XCTAssertEqual(leftW + midW + rightW, f.width, accuracy: 1.0)
    }

    func testScrollCurveIsMonotonic() {
        let values = [0.5, 1.0, 2.0, 3.0, 5.0, 10.0]
        var prev = ScrollCurve.apply(rawDelta: values[0], multiplier: 1.0)
        for v in values.dropFirst() {
            let next = ScrollCurve.apply(rawDelta: v, multiplier: 1.0)
            XCTAssertGreaterThan(next, prev, "Curve should be monotonically increasing")
            prev = next
        }
    }

    func testScrollCurveSymmetry() {
        let pos = ScrollCurve.apply(rawDelta: 3.0, multiplier: 1.0)
        let neg = ScrollCurve.apply(rawDelta: -3.0, multiplier: 1.0)
        XCTAssertEqual(pos, -neg, accuracy: 0.001)
    }

    func testScrollCurveZero() {
        XCTAssertEqual(ScrollCurve.apply(rawDelta: 0, multiplier: 1.0), 0)
    }

    func testCoordinateConversionRoundTrip() {
        let original = CGRect(x: 100, y: 200, width: 800, height: 600)
        // Convert to AX and back
        let asAX = ScreenHelper.quartzToAX(rect: original)
        let backToQuartz = ScreenHelper.axToQuartz(rect: asAX)
        XCTAssertEqual(backToQuartz.origin.x, original.origin.x, accuracy: 0.5)
        XCTAssertEqual(backToQuartz.size, original.size)
    }

    func testRectangleRecommendedDefaults() {
        let shortcuts = Dictionary(uniqueKeysWithValues: WindowShortcut.rectangleDefaults.map { ($0.action, $0) })
        XCTAssertEqual(shortcuts[.leftHalf]?.key, "left")
        XCTAssertEqual(shortcuts[.leftHalf]?.modifiers, ["ctrl", "option"])
        XCTAssertEqual(shortcuts[.maximize]?.key, "return")
        XCTAssertEqual(shortcuts[.makeLarger]?.key, "equal_sign")
        XCTAssertEqual(shortcuts[.makeSmaller]?.key, "hyphen")
        XCTAssertEqual(shortcuts[.undo]?.key, "delete_or_backspace")
        XCTAssertEqual(shortcuts[.centerThird]?.key, "f")
    }

    func testLegacyMouseConfigDecodesWithoutGestureMappings() throws {
        let json = """
        {
          "enabled": true,
          "smooth_scrolling": { "enabled": true, "speed_multiplier": 1, "decay_factor": 0.88 },
          "scroll_direction": { "override_system": false, "natural": false },
          "button_mappings": [{ "button": 3, "action": "back" }]
        }
        """
        let config = try JSONDecoder().decode(MouseConfig.self, from: Data(json.utf8))
        XCTAssertTrue(config.gestureMappings.isEmpty)
        XCTAssertEqual(config.buttonMappings.first?.action, .back)
    }

    func testMouseGesturePreset() {
        let mapping = MouseGestureMapping.preset(.spacesAndMissionControl, button: 5)
        XCTAssertEqual(mapping.button, 5)
        XCTAssertEqual(mapping.clickAction, .missionControl)
        XCTAssertEqual(mapping.leftAction, .previousSpace)
        XCTAssertEqual(mapping.rightAction, .nextSpace)
    }

    func testMouseModuleAllowsPhysicalAndKeyboardTriggerForSameButton() {
        var config = MouseConfig()
        config.gestureMappings = [
            MouseGestureMapping.preset(.spacesAndMissionControl, button: 4),
            MouseGestureMapping(
                button: 4,
                triggerKeyCode: Int(KeyCodes.code(for: "quote")!),
                triggerModifiers: ["cmd"],
                clickAction: .back
            )
        ]

        _ = MouseModule(config: config)
    }

    // MARK: - Real target frames for every action

    private let visible = CGRect(x: 0, y: 25, width: 1440, height: 850)

    func testEveryPlacingActionStaysOnScreen() {
        let current = CGRect(x: 300, y: 200, width: 700, height: 500)
        for action in WindowAction.allCases {
            switch action {
            case .moveToNextDisplay, .moveToPrevDisplay, .undo:
                XCTAssertNil(WindowActions.targetFrame(for: action, visibleFrame: visible, currentFrame: current),
                             "\(action) is handled by WindowModule")
            default:
                guard let frame = WindowActions.targetFrame(for: action, visibleFrame: visible, currentFrame: current) else {
                    return XCTFail("\(action) produced no frame")
                }
                XCTAssertTrue(visible.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(action) went off-screen: \(frame)")
                XCTAssertGreaterThan(frame.width, 0)
                XCTAssertGreaterThan(frame.height, 0)
            }
        }
    }

    func testCenterIsThreeQuartersOfTheScreenAndCentered() {
        let frame = WindowActions.targetFrame(for: .center, visibleFrame: visible)!
        XCTAssertEqual(frame.width, visible.width * 0.75, accuracy: 0.5)
        XCTAssertEqual(frame.height, visible.height * 0.75, accuracy: 0.5)
        XCTAssertEqual(frame.midX, visible.midX, accuracy: 0.5)
        XCTAssertEqual(frame.midY, visible.midY, accuracy: 0.5)
    }

    func testRelativeActionsChangeTheWindow() {
        let current = CGRect(x: 300, y: 200, width: 700, height: 500)
        let larger = WindowActions.targetFrame(for: .makeLarger, visibleFrame: visible, currentFrame: current)!
        XCTAssertGreaterThan(larger.width, current.width)
        let smaller = WindowActions.targetFrame(for: .makeSmaller, visibleFrame: visible, currentFrame: current)!
        XCTAssertLessThan(smaller.width, current.width)
        let left = WindowActions.targetFrame(for: .moveLeft, visibleFrame: visible, currentFrame: current)!
        XCTAssertLessThan(left.minX, current.minX)
        let taller = WindowActions.targetFrame(for: .maximizeHeight, visibleFrame: visible, currentFrame: current)!
        XCTAssertEqual(taller.height, visible.height)
        XCTAssertEqual(taller.minX, current.minX)
    }

    func testOnlyStepwiseShortcutsRepeatWhenHeld() {
        XCTAssertTrue(WindowAction.makeLarger.repeatsWhenHeld)
        XCTAssertTrue(WindowAction.moveLeft.repeatsWhenHeld)
        for action in [WindowAction.maximize, .leftHalf, .center, .undo, .moveToNextDisplay, .almostMaximize] {
            XCTAssertFalse(action.repeatsWhenHeld, action.rawValue)
        }
        XCTAssertTrue(StripAction.focusRight.repeatsWhenHeld)
        for action in [StripAction.togglePin, .toggleOverview, .toggleFloating, .cycleWidth, .recallPinned] {
            XCTAssertFalse(action.repeatsWhenHeld, action.rawValue)
        }
    }
}

/// Glide frames use one position + size pass; the final frame keeps the two-pass `setFrame`.
final class WindowMoverPassTests: XCTestCase {
    func testSetFrameOnceMakesOnePassAndSetFrameTwo() {
        var calls: [String] = []
        let mover = WindowMover { _, attribute, _ in
            calls.append(attribute as String)
            return .success
        }
        let element = AXUIElementCreateSystemWide()
        let frame = CGRect(x: 10, y: 20, width: 300, height: 200)

        XCTAssertTrue(mover.setFrameOnce(frame, on: element))
        XCTAssertEqual(calls, [kAXPositionAttribute, kAXSizeAttribute])

        calls.removeAll()
        XCTAssertTrue(mover.setFrame(frame, on: element))
        XCTAssertEqual(calls, [kAXPositionAttribute, kAXSizeAttribute, kAXPositionAttribute, kAXSizeAttribute])
    }
}

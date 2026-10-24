import XCTest
@testable import Conductor

final class StripLayoutTests: XCTestCase {

    // 1000x800 viewport, 10 pt padding, 10 pt gap => usable width 980.
    private let g = StripLayout.Geometry(
        viewport: CGRect(x: 0, y: 0, width: 1000, height: 800),
        padding: 10,
        gap: 10
    )

    func testTwoHalvesFillUsableWidthExactly() {
        let frames = StripLayout.frames(fractions: [0.5, 0.5], offset: 0, in: g)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].minX, 10, accuracy: 0.001)
        XCTAssertEqual(frames[1].maxX, 990, accuracy: 0.001)
        XCTAssertEqual(frames[1].minX - frames[0].maxX, 10, accuracy: 0.001)
    }

    func testThirdAndTwoThirdsFillUsableWidthExactly() {
        let frames = StripLayout.frames(fractions: [1.0 / 3.0, 2.0 / 3.0], offset: 0, in: g)
        XCTAssertEqual(frames[1].maxX, 990, accuracy: 0.01)
    }

    func testFullWidthWindowMatchesUsableWidth() {
        let w = StripLayout.width(forFraction: 1, in: g)
        XCTAssertEqual(w, 980, accuracy: 0.001)
    }

    func testFramesUseUsableHeight() {
        let frames = StripLayout.frames(fractions: [0.5], offset: 0, in: g)
        XCTAssertEqual(frames[0].minY, 10, accuracy: 0.001)
        XCTAssertEqual(frames[0].height, 780, accuracy: 0.001)
    }

    func testShortStripIsCentered() {
        let frames = StripLayout.frames(fractions: [0.5], offset: 0, in: g)
        // One half-width window (width 485) is centered in the 980 usable width.
        XCTAssertEqual(frames[0].midX, 500, accuracy: 0.5)
    }

    func testFractionWidthRoundTrip() {
        let w = StripLayout.width(forFraction: 0.667, in: g)
        XCTAssertEqual(StripLayout.fraction(forWidth: w, in: g), 0.667, accuracy: 0.001)
    }

    func testOffsetClampedToStripExtents() {
        let fractions = [1.0, 1.0, 1.0]
        let e = StripLayout.extents(fractions: fractions, in: g)
        XCTAssertEqual(StripLayout.clamp(offset: -50, total: e.total, in: g), 0)
        XCTAssertEqual(StripLayout.clamp(offset: 99_999, total: e.total, in: g),
                       StripLayout.maxOffset(total: e.total, in: g), accuracy: 0.001)
    }

    func testRevealScrollsMinimumDistanceRight() {
        let fractions = [1.0, 1.0, 1.0]
        let offset = StripLayout.offsetToReveal(index: 1, fractions: fractions, current: 0, center: false, in: g)
        // Second full-width window starts at 990; it should end flush with the right edge.
        XCTAssertEqual(offset, 990, accuracy: 0.001)
    }

    func testRevealDoesNotMoveWhenAlreadyVisible() {
        let fractions = [0.5, 0.5, 0.5, 0.5]
        let offset = StripLayout.offsetToReveal(index: 1, fractions: fractions, current: 0, center: false, in: g)
        XCTAssertEqual(offset, 0, accuracy: 0.001)
    }

    func testRevealScrollsLeft() {
        let fractions = [1.0, 1.0, 1.0]
        let offset = StripLayout.offsetToReveal(index: 0, fractions: fractions, current: 1980, center: false, in: g)
        XCTAssertEqual(offset, 0, accuracy: 0.001)
    }

    func testCenteredReveal() {
        let fractions = [0.5, 0.5, 0.5, 0.5, 0.5, 0.5]
        let e = StripLayout.extents(fractions: fractions, in: g)
        let offset = StripLayout.offsetToReveal(index: 2, fractions: fractions, current: 0, center: true, in: g)
        let expected = e.xs[2] + e.widths[2] / 2 - g.usableWidth / 2
        XCTAssertEqual(offset, expected, accuracy: 0.001)
    }

    func testSnappedOffsetAlignsToAWindowEdge() {
        let fractions = [1.0, 1.0, 1.0]
        let snapped = StripLayout.snappedOffset(near: 1100, fractions: fractions, in: g)
        XCTAssertEqual(snapped, 990, accuracy: 0.001)
    }

    func testVisibility() {
        let viewport = g.viewport
        XCTAssertTrue(StripLayout.isVisible(CGRect(x: 900, y: 0, width: 300, height: 100), in: viewport))
        XCTAssertFalse(StripLayout.isVisible(CGRect(x: 1000, y: 0, width: 300, height: 100), in: viewport))
        XCTAssertFalse(StripLayout.isVisible(CGRect(x: -400, y: 0, width: 400, height: 100), in: viewport))
    }

    func testPresetCycling() {
        let presets = [0.5, 0.667, 1.0]
        XCTAssertEqual(StripLayout.nextPreset(after: 0.5, presets: presets, forward: true), 0.667)
        XCTAssertEqual(StripLayout.nextPreset(after: 0.667, presets: presets, forward: true), 1.0)
        XCTAssertEqual(StripLayout.nextPreset(after: 1.0, presets: presets, forward: true), 0.5)
        XCTAssertEqual(StripLayout.nextPreset(after: 0.5, presets: presets, forward: false), 1.0)
        XCTAssertEqual(StripLayout.nextPreset(after: 1.0, presets: presets, forward: false), 0.667)
    }

    func testEmptyStrip() {
        XCTAssertTrue(StripLayout.frames(fractions: [], offset: 0, in: g).isEmpty)
        XCTAssertEqual(StripLayout.snappedOffset(near: 50, fractions: [], in: g), 0)
    }

    func testScreenSlotsAreFullDisplayWidthWithNoGap() {
        let g = StripLayout.Geometry(viewport: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                     padding: 12, gap: 12, screenSlots: true)
        let frames = StripLayout.frames(fractions: [0.5, 1.0, 0.3], offset: 0, in: g)
        XCTAssertEqual(frames.map(\.minX), [0, 1000, 2000])
        XCTAssertEqual(frames.map(\.width), [1000, 1000, 1000])
        XCTAssertEqual(StripLayout.extents(fractions: [1, 1, 1], in: g).total, 3000)
        XCTAssertEqual(StripLayout.offsetToReveal(index: 2, fractions: [1, 1, 1], current: 0, center: false, in: g), 2000)
    }
}

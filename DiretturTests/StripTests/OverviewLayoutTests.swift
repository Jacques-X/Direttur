import XCTest
@testable import Direttur

final class OverviewLayoutTests: XCTestCase {

    private let panel = CGSize(width: 1600, height: 1000)
    private let viewport = CGSize(width: 1500, height: 900)

    // MARK: Scale

    func testScaleAimsForFortyPercentOfPanelHeight() {
        // 0.4 * 1000 / 900, and a strip of one viewport fits.
        let s = OverviewLayout.scale(stripWidth: 1500, viewportSize: viewport, panelSize: panel)
        XCTAssertEqual(s, 400.0 / 900.0, accuracy: 0.0001)
    }

    func testScaleIsCappedAtHalf() {
        let small = CGSize(width: 800, height: 400)
        let s = OverviewLayout.scale(stripWidth: 800, viewportSize: small, panelSize: panel)
        XCTAssertEqual(s, 0.5, accuracy: 0.0001)
    }

    func testScaleShrinksToFitAWideStrip() {
        let width: CGFloat = 4500
        let s = OverviewLayout.scale(stripWidth: width, viewportSize: viewport, panelSize: panel)
        XCTAssertEqual(s, (1600 - 96) / 4500, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(width * s, 1600 - 96 + 0.001)
    }

    func testScaleNeverGoesBelowTheMinimum() {
        let s = OverviewLayout.scale(stripWidth: 40_000, viewportSize: viewport, panelSize: panel)
        XCTAssertEqual(s, OverviewLayout.minScale, accuracy: 0.0001)
    }

    // MARK: Placement

    func testRowIsCentredWhenItFits() {
        let s: CGFloat = 0.4
        let origin = OverviewLayout.rowOrigin(stripWidth: 1500, viewportSize: viewport, scale: s, panelSize: panel)
        XCTAssertEqual(origin.x, (1600 - 600) / 2, accuracy: 0.001)
        XCTAssertEqual(origin.y, (1000 - 360) / 2, accuracy: 0.001)
    }

    func testRowStartsAtTheMarginWhenItOverflows() {
        let origin = OverviewLayout.rowOrigin(stripWidth: 40_000, viewportSize: viewport,
                                              scale: OverviewLayout.minScale, panelSize: panel)
        XCTAssertEqual(origin.x, OverviewLayout.margin, accuracy: 0.001)
    }

    func testCardRectScalesAndPans() {
        let frame = CGRect(x: 100, y: 20, width: 700, height: 860)
        let rect = OverviewLayout.cardRect(stripFrame: frame, scale: 0.5, pan: 30, rowOrigin: CGPoint(x: 48, y: 200))
        XCTAssertEqual(rect, CGRect(x: 48 + 50 - 30, y: 210, width: 350, height: 430))
    }

    func testViewportRectFollowsTheOffset() {
        let rect = OverviewLayout.viewportRect(offset: 400, viewportSize: viewport, scale: 0.4, pan: 0,
                                               rowOrigin: CGPoint(x: 100, y: 300))
        XCTAssertEqual(rect, CGRect(x: 260, y: 300, width: 600, height: 360))
    }

    // MARK: Panning

    func testNoPanWhenTheRowFits() {
        XCTAssertEqual(OverviewLayout.maxPan(stripWidth: 1500, scale: 0.4, panelWidth: 1600), 0)
        XCTAssertEqual(OverviewLayout.clampPan(200, stripWidth: 1500, scale: 0.4, panelWidth: 1600), 0)
    }

    func testPanOverflowAndClamp() {
        // 6000 * 0.2 = 1200 against 1504 available: fits. 9000 * 0.2 = 1800: overflows by 296.
        XCTAssertEqual(OverviewLayout.maxPan(stripWidth: 9000, scale: 0.2, panelWidth: 1600), 296, accuracy: 0.001)
        XCTAssertEqual(OverviewLayout.clampPan(500, stripWidth: 9000, scale: 0.2, panelWidth: 1600), 296, accuracy: 0.001)
        XCTAssertEqual(OverviewLayout.clampPan(-5, stripWidth: 9000, scale: 0.2, panelWidth: 1600), 0)
    }

    func testSelectedCardIsRevealedInsideTheMargins() {
        let stripWidth: CGFloat = 9000
        let scale: CGFloat = 0.2
        let origin = OverviewLayout.rowOrigin(stripWidth: stripWidth, viewportSize: viewport, scale: scale, panelSize: panel)
        let last = CGRect(x: 8200, y: 20, width: 800, height: 860)
        let pan = OverviewLayout.pan(toReveal: last, current: 0, stripWidth: stripWidth, scale: scale, panelWidth: 1600)
        let rect = OverviewLayout.cardRect(stripFrame: last, scale: scale, pan: pan, rowOrigin: origin)
        XCTAssertGreaterThanOrEqual(rect.minX, OverviewLayout.margin - 0.001)
        XCTAssertLessThanOrEqual(rect.maxX, 1600 - OverviewLayout.margin + 0.001)
    }

    func testRevealingAVisibleCardDoesNotPan() {
        let first = CGRect(x: 0, y: 20, width: 800, height: 860)
        XCTAssertEqual(OverviewLayout.pan(toReveal: first, current: 0, stripWidth: 9000, scale: 0.2, panelWidth: 1600), 0)
        let pan = OverviewLayout.pan(toReveal: first, current: 100, stripWidth: 9000, scale: 0.2, panelWidth: 1600)
        XCTAssertEqual(pan, 0, accuracy: 0.001)
    }

    // MARK: Order

    func testInsertionIndexCountsCardsLeftOfThePointer() {
        let mids: [CGFloat] = [100, 300, 500]
        XCTAssertEqual(OverviewLayout.insertionIndex(x: 0, cardMidXs: mids), 0)
        XCTAssertEqual(OverviewLayout.insertionIndex(x: 350, cardMidXs: mids), 2)
        XCTAssertEqual(OverviewLayout.insertionIndex(x: 900, cardMidXs: mids), 3)
        XCTAssertEqual(OverviewLayout.insertionIndex(x: 10, cardMidXs: []), 0)
    }

    func testNearestPicksTheClosestMiddle() {
        let mids: [CGFloat] = [100, 300, 500]
        XCTAssertEqual(OverviewLayout.nearest(toX: 260, cardMidXs: mids), 1)
        XCTAssertEqual(OverviewLayout.nearest(toX: -50, cardMidXs: mids), 0)
        XCTAssertEqual(OverviewLayout.nearest(toX: 5000, cardMidXs: mids), 2)
        XCTAssertEqual(OverviewLayout.nearest(toX: 5, cardMidXs: []), 0)
    }

    func testMovedKeepsTheOthersInOrder() {
        XCTAssertEqual(OverviewLayout.moved(["a", "b", "c"], key: "a", to: 2), ["b", "c", "a"])
        XCTAssertEqual(OverviewLayout.moved(["a", "b", "c"], key: "c", to: 0), ["c", "a", "b"])
        XCTAssertEqual(OverviewLayout.moved(["a", "b"], key: "z", to: 0), ["a", "b"])
    }

    // MARK: Repacking

    /// Three windows on a 940-wide viewport with 10 padding and 10 gap: slots 400, 200 and 300 wide.
    private func sample() -> (slots: [String: CGRect], frames: [String: CGRect]) {
        let slots: [String: CGRect] = [
            "a": CGRect(x: 10, y: 10, width: 400, height: 780),
            "b": CGRect(x: 420, y: 10, width: 200, height: 780),
            "c": CGRect(x: 630, y: 10, width: 300, height: 780),
        ]
        var frames = slots
        // "c" is narrower than its slot and sits 50 points in from its left edge.
        frames["c"] = CGRect(x: 680, y: 10, width: 200, height: 780)
        return (slots, frames)
    }

    func testRelaidInTheSameOrderChangesNothing() {
        let (slots, frames) = sample()
        let row = OverviewLayout.relaid(slots: slots, frames: frames, order: ["a", "b", "c"], gap: 10,
                                        edgeInset: 10, viewportWidth: 940)
        for key in ["a", "b", "c"] {
            XCTAssertEqual(row.placed[key]?.slot, slots[key])
            XCTAssertEqual(row.placed[key]?.frame, frames[key])
        }
        XCTAssertEqual(row.stripWidth, 940)
    }

    func testRelaidPacksSlotsInTheNewOrderAndKeepsWidths() {
        let (slots, frames) = sample()
        let row = OverviewLayout.relaid(slots: slots, frames: frames, order: ["c", "a", "b"], gap: 10,
                                        edgeInset: 10, viewportWidth: 940)
        XCTAssertEqual(row.placed["c"]?.slot, CGRect(x: 10, y: 10, width: 300, height: 780))
        XCTAssertEqual(row.placed["a"]?.slot, CGRect(x: 320, y: 10, width: 400, height: 780))
        XCTAssertEqual(row.placed["b"]?.slot, CGRect(x: 730, y: 10, width: 200, height: 780))
        // The window keeps its place inside its slot: 50 points in from the left.
        XCTAssertEqual(row.placed["c"]?.frame, CGRect(x: 60, y: 10, width: 200, height: 780))
        for key in ["a", "b", "c"] {
            XCTAssertEqual(row.placed[key]?.frame.width, frames[key]?.width)
        }
    }

    func testRelaidCentresAShortRow() {
        let slots = ["a": CGRect(x: 10, y: 10, width: 300, height: 780)]
        let row = OverviewLayout.relaid(slots: slots, frames: slots, order: ["a"], gap: 10, edgeInset: 10,
                                        viewportWidth: 1000)
        XCTAssertEqual(row.placed["a"]?.slot.minX ?? 0, 350, accuracy: 0.001)
    }

    func testRelaidOverflowStartsAtTheInsetAndWidensTheStrip() {
        var slots: [String: CGRect] = [:]
        var order: [String] = []
        for i in 0..<4 {
            slots["w\(i)"] = CGRect(x: 0, y: 10, width: 600, height: 780)
            order.append("w\(i)")
        }
        let row = OverviewLayout.relaid(slots: slots, frames: slots, order: order, gap: 10, edgeInset: 10,
                                        viewportWidth: 1000)
        XCTAssertEqual(row.placed["w0"]?.slot.minX, 10)
        XCTAssertEqual(row.placed["w3"]?.slot.minX, 10 + 3 * 610)
        XCTAssertEqual(row.stripWidth, 4 * 600 + 3 * 10 + 20)
    }

    func testRevealOffsetMatchesStripLayout() {
        let fractions = [0.5, 0.5, 0.5, 0.5]
        let g = StripLayout.Geometry(viewport: CGRect(x: 0, y: 0, width: 1000, height: 800), padding: 10, gap: 10)
        let e = StripLayout.extents(fractions: fractions, in: g)
        let frames = StripLayout.frames(fractions: fractions, offset: 0, in: g)
        let stripWidth = max(1000, e.total + 20)
        for center in [false, true] {
            for index in 0..<4 {
                let expected = StripLayout.offsetToReveal(index: index, fractions: fractions, current: 0, center: center, in: g)
                let actual = OverviewLayout.revealOffset(slot: frames[index], current: 0, viewportWidth: 1000,
                                                         edgeInset: 10, stripWidth: stripWidth, center: center)
                XCTAssertEqual(actual, expected, accuracy: 0.001, "index \(index) center \(center)")
            }
        }
    }

    // MARK: Filtering

    func testFilterIgnoresCaseAndAccents() {
        XCTAssertTrue(OverviewLayout.matches(query: "cafe", title: "Café menu", appName: "Safari"))
        XCTAssertTrue(OverviewLayout.matches(query: "SAFA", title: "Inbox", appName: "Safari"))
        XCTAssertFalse(OverviewLayout.matches(query: "xyz", title: "Inbox", appName: "Safari"))
    }

    func testEmptyQueryMatchesEverything() {
        XCTAssertTrue(OverviewLayout.matches(query: "", title: "", appName: ""))
    }

    func testFilterSearchesTitleOrAppName() {
        XCTAssertTrue(OverviewLayout.matches(query: "inb", title: "Inbox", appName: "Mail"))
        XCTAssertTrue(OverviewLayout.matches(query: "mai", title: "Inbox", appName: "Mail"))
        XCTAssertTrue(OverviewLayout.matches(query: "x m", title: "Inbox Mail", appName: ""))
    }

    func testNextMatchSkipsNonMatchesWithoutWrapping() {
        let flags = [true, false, false, true, false]
        XCTAssertEqual(OverviewLayout.nextMatch(from: 0, step: 1, flags: flags), 3)
        XCTAssertEqual(OverviewLayout.nextMatch(from: 3, step: -1, flags: flags), 0)
        XCTAssertNil(OverviewLayout.nextMatch(from: 3, step: 1, flags: flags))
        XCTAssertNil(OverviewLayout.nextMatch(from: 0, step: -1, flags: flags))
        XCTAssertEqual(OverviewLayout.nextMatch(from: 1, step: 1, flags: [true, true, true]), 2)
    }

    func testNthMatchCountsOnlyMatches() {
        let flags = [false, true, false, true, true]
        XCTAssertEqual(OverviewLayout.nthMatch(1, flags: flags), 1)
        XCTAssertEqual(OverviewLayout.nthMatch(2, flags: flags), 3)
        XCTAssertEqual(OverviewLayout.nthMatch(3, flags: flags), 4)
        XCTAssertNil(OverviewLayout.nthMatch(4, flags: flags))
        XCTAssertNil(OverviewLayout.nthMatch(0, flags: flags))
    }

    // MARK: Auto-pan

    func testAutoPanIsZeroAwayFromTheEdges() {
        XCTAssertEqual(OverviewLayout.autoPanVelocity(x: 800, panelWidth: 1600), 0)
        XCTAssertEqual(OverviewLayout.autoPanVelocity(x: 60, panelWidth: 1600), 0)
        XCTAssertEqual(OverviewLayout.autoPanVelocity(x: 1540, panelWidth: 1600), 0)
    }

    func testAutoPanGrowsWithDepthAndPointsTowardTheEdge() {
        let half = OverviewLayout.autoPanVelocity(x: 30, panelWidth: 1600)
        XCTAssertEqual(half, -450, accuracy: 0.001)
        XCTAssertEqual(OverviewLayout.autoPanVelocity(x: 0, panelWidth: 1600), -900, accuracy: 0.001)
        XCTAssertEqual(OverviewLayout.autoPanVelocity(x: 1570, panelWidth: 1600), 450, accuracy: 0.001)
    }

    func testAutoPanSpeedIsCappedBeyondTheEdge() {
        XCTAssertEqual(OverviewLayout.autoPanVelocity(x: -200, panelWidth: 1600), -900, accuracy: 0.001)
        XCTAssertEqual(OverviewLayout.autoPanVelocity(x: 1900, panelWidth: 1600), 900, accuracy: 0.001)
    }

    // MARK: Closing a window

    func testRelaidAfterRemovingAWindowClosesTheGap() {
        let slots: [String: CGRect] = ["a": CGRect(x: 10, y: 10, width: 300, height: 500),
                                       "b": CGRect(x: 320, y: 10, width: 300, height: 500),
                                       "c": CGRect(x: 630, y: 10, width: 300, height: 500)]
        let row = OverviewLayout.relaid(slots: slots, frames: slots, order: ["a", "c"], gap: 10, edgeInset: 10,
                                        viewportWidth: 2000)
        XCTAssertNil(row.placed["b"])
        XCTAssertEqual(row.placed["c"]!.slot.minX - row.placed["a"]!.slot.maxX, 10, accuracy: 0.001)
    }
}

import XCTest
@testable import Conductor

final class ScrollCurveTests: XCTestCase {

    func testOneSixtiethOfASecondMatchesTheOldPerFrameStep() {
        let step = ScrollCurve.advance(velocity: 100, factor: 0.88, elapsed: 1.0 / 60)
        XCTAssertEqual(step.velocity, 88, accuracy: 1e-9)
        XCTAssertEqual(step.distance, 88, accuracy: 1e-9)
    }

    func testRefreshRateDoesNotChangeTheGlide() {
        // Two 120 Hz frames cover exactly what one 60 Hz frame does.
        let sixty = ScrollCurve.advance(velocity: 100, factor: 0.88, elapsed: 1.0 / 60)
        let half1 = ScrollCurve.advance(velocity: 100, factor: 0.88, elapsed: 1.0 / 120)
        let half2 = ScrollCurve.advance(velocity: half1.velocity, factor: 0.88, elapsed: 1.0 / 120)
        XCTAssertEqual(half2.velocity, sixty.velocity, accuracy: 1e-9)
        XCTAssertEqual(half1.distance + half2.distance, sixty.distance, accuracy: 1e-9)
    }

    func testTotalDistanceIsTheSameAtAnyFrameRate() {
        func total(frameRate: Double) -> Double {
            var velocity = 100.0
            var distance = 0.0
            for _ in 0..<Int(frameRate * 5) {
                let step = ScrollCurve.advance(velocity: velocity, factor: 0.88, elapsed: 1 / frameRate)
                velocity = step.velocity
                distance += step.distance
            }
            return distance
        }
        XCTAssertEqual(total(frameRate: 60), total(frameRate: 120), accuracy: 0.01)
        XCTAssertEqual(total(frameRate: 60), 100 * 0.88 / 0.12, accuracy: 0.01)
    }

    func testNoMomentumStopsImmediately() {
        let step = ScrollCurve.advance(velocity: 100, factor: 0, elapsed: 1.0 / 60)
        XCTAssertEqual(step.velocity, 0)
        XCTAssertEqual(step.distance, 0)
    }

    func testNoTimeMeansNoMovement() {
        let step = ScrollCurve.advance(velocity: 100, factor: 0.88, elapsed: 0)
        XCTAssertEqual(step.velocity, 100)
        XCTAssertEqual(step.distance, 0)
    }
}

import XCTest
@testable import Conductor

final class SpringCurveTests: XCTestCase {

    func testStartsAtZeroAndEndsAtOne() {
        let curve = SpringCurve(duration: 0.3)
        XCTAssertEqual(curve.value(at: 0), 0)
        XCTAssertEqual(curve.value(at: 0.3), 1)
        XCTAssertEqual(curve.value(at: 1), 1)
        XCTAssertEqual(curve.value(at: 0.2999), 1, accuracy: 0.003, "Already at rest when the time runs out")
    }

    func testFromRestItNeverOvershootsOrGoesBack() {
        let curve = SpringCurve(duration: 0.3)
        var previous = 0.0
        for step in 1...300 {
            let value = curve.value(at: Double(step) / 1000)
            XCTAssertGreaterThanOrEqual(value, previous)
            XCTAssertLessThanOrEqual(value, 1)
            previous = value
        }
    }

    func testIsHalfwayAfterAboutAFifthOfTheTime() {
        let curve = SpringCurve(duration: 0.5)
        XCTAssertEqual(curve.value(at: 0.1), 0.5, accuracy: 0.05)
    }

    func testStartsAtTheGivenSpeed() {
        let curve = SpringCurve(duration: 0.3, initialVelocity: 10)
        XCTAssertEqual(curve.velocity(at: 0), 10)
        // Over a tiny step the value moves at that speed.
        XCTAssertEqual(curve.value(at: 0.0001) / 0.0001, 10, accuracy: 0.2)
    }

    func testVelocityMatchesTheSlopeOfTheValue() {
        let curve = SpringCurve(duration: 0.4, initialVelocity: 5)
        for t in [0.02, 0.08, 0.15, 0.3] {
            let slope = (curve.value(at: t + 0.00001) - curve.value(at: t - 0.00001)) / 0.00002
            XCTAssertEqual(curve.velocity(at: t), slope, accuracy: 0.01)
        }
    }

    func testFastStartsAreLimitedSoTheyDoNotOvershoot() {
        let curve = SpringCurve(duration: 0.3, initialVelocity: 1000)
        XCTAssertLessThan(curve.initialVelocity, curve.omega)
        for step in 1...300 {
            XCTAssertLessThanOrEqual(curve.value(at: Double(step) / 1000), 1.0000001)
        }
    }

    func testReversingStartsBackwardsThenArrives() {
        let curve = SpringCurve(duration: 0.3, initialVelocity: -20)
        XCTAssertLessThan(curve.value(at: 0.01), 0)
        XCTAssertEqual(curve.value(at: 0.3), 1)
    }

    // MARK: - Animator

    func testAnimatorEndsAtOneAndCompletes() {
        let animator = StripAnimator()
        var values: [Double] = []
        let done = expectation(description: "completes")
        animator.animate(duration: 0.12, frame: { values.append($0) }, completion: { done.fulfill() })
        XCTAssertTrue(animator.isRunning)
        wait(for: [done], timeout: 2)
        XCTAssertEqual(values.last, 1)
        XCTAssertFalse(animator.isRunning)
        if !Motion.reduceMotion {
            XCTAssertGreaterThan(values.count, 2, "It moved in steps")
        }
    }

    func testCancelledAnimationNeverCompletes() {
        let animator = StripAnimator()
        let done = expectation(description: "never completes")
        done.isInverted = true
        animator.animate(duration: 0.1, frame: { _ in }, completion: { done.fulfill() })
        animator.cancel()
        wait(for: [done], timeout: 0.3)
    }

    func testAGlideThatTakesOverKeepsTheSameSpeed() {
        let running = SpringCurve(duration: 0.4)
        let speed = running.velocity(at: 0.05)          // progress per second, over 100 points
        XCTAssertGreaterThan(speed, 0)

        // Same distance, same direction: the same speed.
        XCTAssertEqual(StripAnimator.carriedVelocity(from: running, elapsed: 0.05, oldDistance: 100, newDistance: 100),
                       speed, accuracy: 1e-9)
        // Half as far to go: the same points per second is twice the progress per second.
        XCTAssertEqual(StripAnimator.carriedVelocity(from: running, elapsed: 0.05, oldDistance: 100, newDistance: 50),
                       2 * speed, accuracy: 1e-9)
        // The other way: it starts by slowing down.
        XCTAssertLessThan(StripAnimator.carriedVelocity(from: running, elapsed: 0.05, oldDistance: 100, newDistance: -100), 0)
        // Nothing to carry from or to.
        XCTAssertEqual(StripAnimator.carriedVelocity(from: running, elapsed: 0.05, oldDistance: 0, newDistance: 100), 0)
        XCTAssertEqual(StripAnimator.carriedVelocity(from: running, elapsed: 0.05, oldDistance: 100, newDistance: 0), 0)
    }
}

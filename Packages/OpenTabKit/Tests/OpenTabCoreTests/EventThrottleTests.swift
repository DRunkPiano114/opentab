import XCTest
@testable import OpenTabCore

final class EventThrottleTests: XCTestCase {
    private let start = ContinuousClock.now

    func testAnIsolatedEventPassesAtOnce() {
        var throttle = EventThrottle(interval: .seconds(2))
        XCTAssertEqual(throttle.admit(at: start), .now)
        XCTAssertEqual(throttle.admit(at: start + .seconds(2)), .now)
    }

    /// The last event of a burst carries the final state, so it is delayed
    /// and never dropped.
    func testABurstGivesOneEventNowAndOneAtTheEndOfTheInterval() {
        var throttle = EventThrottle(interval: .seconds(2))
        XCTAssertEqual(throttle.admit(at: start), .now)
        XCTAssertEqual(throttle.admit(at: start + .milliseconds(500)), .after(.milliseconds(1_500)))
        XCTAssertEqual(throttle.admit(at: start + .milliseconds(600)), .joined)
        XCTAssertEqual(throttle.admit(at: start + .milliseconds(1_900)), .joined)
        throttle.delivered(at: start + .seconds(2))
        XCTAssertEqual(throttle.admit(at: start + .milliseconds(2_100)), .after(.milliseconds(1_900)))
    }

    func testAStormIsBoundedByTheInterval() {
        var throttle = EventThrottle(interval: .seconds(2))
        var delivered = 0
        var due: ContinuousClock.Instant?
        for step in 0..<270 {
            let now = start + .milliseconds(step * 37)
            if let at = due, now >= at { throttle.delivered(at: at); delivered += 1; due = nil }
            switch throttle.admit(at: now) {
            case .now: delivered += 1
            case .after(let delay): due = now + delay
            case .joined: break
            }
        }
        XCTAssertLessThanOrEqual(delivered, 6, "270 events in 10 s")
        XCTAssertNotNil(due, "the end of the storm is still to be delivered")
    }
}

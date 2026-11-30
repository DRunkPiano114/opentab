import Dispatch
import XCTest
@testable import OpenTabCore

final class BlockingReadQoSTests: XCTestCase {
    func testUpkeepPrioritiesReadAtUtility() {
        for priority in [TaskPriority.background, .low, .utility] {
            XCTAssertEqual(DispatchQoS.blockingRead(for: priority), .utility, "\(priority)")
        }
    }

    func testEveryOtherPriorityReadsAtUserInitiated() {
        for priority in [TaskPriority.medium, .high, .userInitiated] {
            XCTAssertEqual(DispatchQoS.blockingRead(for: priority), .userInitiated, "\(priority)")
        }
    }
}

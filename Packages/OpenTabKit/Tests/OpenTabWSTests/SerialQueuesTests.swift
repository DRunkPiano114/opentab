import XCTest
import os
@testable import OpenTabWS

/// The asking task is never awaited through `Task.value` here: that would
/// raise it to the test's own priority before the read is submitted.
final class SerialQueuesTests: XCTestCase {
    /// Never our own pid, which is routed to the main queue.
    private let otherPID: pid_t = 1

    func testUtilityTaskReadsAtUtilityQoS() async {
        let observed = await readQoS(askedAt: .utility)
        XCTAssertEqual(observed, QOS_CLASS_UTILITY)
    }

    func testUserInitiatedTaskReadsAtUserInitiatedQoS() async {
        let observed = await readQoS(askedAt: .userInitiated)
        XCTAssertEqual(observed, QOS_CLASS_USER_INITIATED)
    }

    private func readQoS(askedAt priority: TaskPriority) async -> qos_class_t? {
        let queues = SerialQueues()
        let pid = otherPID
        let observed = OSAllocatedUnfairLock<qos_class_t?>(initialState: nil)
        let done = expectation(description: "the read ran")
        Task.detached(priority: priority) {
            let qos = try? await queues.perform(on: pid) { qos_class_self() }
            observed.withLock { $0 = qos }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 10)
        return observed.withLock { $0 }
    }
}

import Foundation
import os

/// One serial queue per target pid so a wedged app stalls only its own reads.
/// Our own pid goes to the main queue: same-process AX runs inline in AppKit,
/// which is main-thread-only.
///
/// The queues sit at `.utility` and each read raises itself to the class its
/// caller asks for: `enforceQoS` can lift a block above its queue and never
/// lowers it, so a queue created at `.userInitiated` would run every read
/// there.
final class PIDQueues: Sendable {
    private let queues = OSAllocatedUnfairLock<[pid_t: DispatchQueue]>(initialState: [:])

    func queue(for pid: pid_t) -> DispatchQueue {
        if pid == getpid() { return .main }
        return queues.withLock { table in
            if let queue = table[pid] { return queue }
            let queue = DispatchQueue(label: "im.opentab.app.ax.\(pid)", qos: .utility,
                                      autoreleaseFrequency: .workItem)
            table[pid] = queue
            return queue
        }
    }

    func forget(_ pid: pid_t) {
        _ = queues.withLock { $0.removeValue(forKey: pid) }
    }

    func perform<T: Sendable>(on pid: pid_t, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        let queue = queue(for: pid)
        let qos = DispatchQoS.blockingRead()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async(qos: qos, flags: .enforceQoS) {
                continuation.resume(with: Result(catching: body))
            }
        }
    }
}

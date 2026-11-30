import Dispatch

extension DispatchQoS {
    /// The QoS a blocking read is dispatched at, taken from the priority of
    /// the task that asks for it. A task at `.utility` or below is upkeep
    /// nobody is waiting on, and its reads stay off the performance cores.
    /// Every other task is on a path the user is waiting on.
    ///
    /// `Task.currentPriority` includes escalation, so a read asked for after
    /// a higher-priority task started awaiting the caller runs at the higher
    /// class.
    public static func blockingRead(for priority: TaskPriority = Task.currentPriority) -> DispatchQoS {
        priority <= .utility ? .utility : .userInitiated
    }
}

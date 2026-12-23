/// Bounds how often a repeating event is acted on: the first passes at once,
/// and those that follow within `interval` become one delivery at its end, so
/// the final state of a burst is always seen.
public struct EventThrottle: Sendable {
    public enum Decision: Equatable, Sendable {
        case now
        /// Deliver once after this delay, then call `delivered(at:)`.
        case after(Duration)
        /// A delivery is already scheduled and covers this event.
        case joined
    }

    private let interval: Duration
    private var last: ContinuousClock.Instant?
    private var isScheduled = false

    public init(interval: Duration) {
        self.interval = interval
    }

    public mutating func admit(at now: ContinuousClock.Instant) -> Decision {
        if isScheduled { return .joined }
        if let last, now - last < interval {
            isScheduled = true
            return .after(interval - (now - last))
        }
        last = now
        return .now
    }

    /// The scheduled delivery was made.
    public mutating func delivered(at now: ContinuousClock.Instant) {
        isScheduled = false
        last = now
    }
}

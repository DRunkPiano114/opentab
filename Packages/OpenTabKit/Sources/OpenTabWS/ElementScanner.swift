import CoreGraphics
import Foundation

/// The bounded, resumable sweep over AXUIElement ids that turns a CGWindowID
/// the AX enumeration cannot reach into an element (strategy C).
///
/// Every probe is one IPC to the target app, so the sweep is budgeted per
/// call and picks up where it left off on the next one: a window whose id
/// sits high in a long-lived process is found across several refreshes
/// instead of never. A window that a whole cycle of `maxElementID` ids
/// failed to produce is `exhausted` and left alone for `exhaustedRetry`; it is
/// never reported as gone, because a miss says nothing about the window.
/// Each further lap without a hit doubles that wait up to
/// `exhaustedRetryCap`. In between, every `exhaustedRetry` asks for the first
/// `shortRetryIDs` ids only: an app that did not answer during its lap
/// becomes reachable later, almost always at a low id.
///
/// Window elements get low ids (an app creates them before most of its UI),
/// while the rows the WindowServer lists that have no element at all push
/// the cursor high. A window that newly becomes wanted therefore restarts
/// the sweep at 0 instead of waiting for the wrap, and every pending
/// window's exhaustion count restarts with it, so exhaustion always means
/// one full lap.
///
/// Pure with respect to AX: the probes are injected, so the scheduling is
/// unit-tested without a target process.
struct ElementScanner: Sendable {
    struct Configuration: Sendable {
        /// Exclusive upper bound of the id sweep.
        var maxElementID: UInt64 = 32_768
        /// Wall-clock budget of one `scan` call.
        var budget: Duration = .milliseconds(200)
        /// How long an exhausted window id is left alone before it is tried
        /// again; the wait before the second full cycle.
        var exhaustedRetry: Duration = .seconds(300)
        /// The longest wait between two full cycles for one window.
        var exhaustedRetryCap: Duration = .seconds(8 * 3_600)
        /// Exclusive upper bound of the retries between full cycles.
        var shortRetryIDs: UInt64 = 256

        init() {}
    }

    /// `windowID(id)`: the CGWindowID the synthesized element belongs to, or
    /// `nil`. `isWindow(id)`: whether that element's role is `AXWindow`. The
    /// second is asked only after the first matched, since `_AXUIElementGetWindow`
    /// answers the containing window's id for every descendant of a window.
    struct Probe {
        let windowID: (UInt64) -> CGWindowID?
        let isWindow: (UInt64) -> Bool
    }

    struct State: Sendable {
        var cursor: UInt64 = 0
        var totalProbed: UInt64 = 0
        /// `totalProbed` when the window became wanted; a window is exhausted
        /// once `maxElementID` probes have passed without a hit.
        var pendingSince: [CGWindowID: UInt64] = [:]
        var exhaustedAt: [CGWindowID: ContinuousClock.Instant] = [:]
        /// Full cycles in a row that failed to produce the window.
        var fruitlessLaps: [CGWindowID: Int] = [:]
        /// The latest short retry since `exhaustedAt`.
        var shortRetryAt: [CGWindowID: ContinuousClock.Instant] = [:]
        /// Every hit ever made, for the diagnostics histogram.
        var hits: [UInt64] = []

        /// Accessibility listed these windows, so each has an element: once
        /// they are off its list again the full cycles start over.
        mutating func noteListed(_ windows: Set<CGWindowID>) {
            for wid in windows where fruitlessLaps[wid] != nil { fruitlessLaps[wid] = 1 }
        }

        /// Drops what is remembered about windows the WindowServer no longer lists.
        mutating func keepOnly(_ windows: Set<CGWindowID>) {
            exhaustedAt = exhaustedAt.filter { windows.contains($0.key) }
            fruitlessLaps = fruitlessLaps.filter { windows.contains($0.key) }
            shortRetryAt = shortRetryAt.filter { windows.contains($0.key) }
        }

        fileprivate mutating func found(_ wid: CGWindowID, at id: UInt64) {
            pendingSince.removeValue(forKey: wid)
            exhaustedAt.removeValue(forKey: wid)
            fruitlessLaps.removeValue(forKey: wid)
            shortRetryAt.removeValue(forKey: wid)
            hits.append(id)
        }
    }

    enum Stop: Equatable, Sendable {
        case allFound
        case nothingWanted
        case budget
        case exhausted
    }

    struct Outcome: Sendable {
        var found: [CGWindowID: UInt64] = [:]
        var exhausted: Set<CGWindowID> = []
        var probed = 0
        var stop: Stop = .nothingWanted
    }

    var configuration = Configuration()

    private func fullRetry(afterLaps laps: Int) -> Duration {
        var wait = configuration.exhaustedRetry
        for _ in 1..<max(laps, 1) where wait < configuration.exhaustedRetryCap { wait = wait * 2 }
        return min(wait, max(configuration.exhaustedRetryCap, configuration.exhaustedRetry))
    }

    func scan(wanted: Set<CGWindowID>, state: inout State, deadline: ContinuousClock.Instant,
              now: ContinuousClock.Instant = .now, probe: Probe) -> Outcome {
        var outcome = Outcome()
        let maxID = max(configuration.maxElementID, 1)
        if state.cursor >= maxID { state.cursor = 0 }

        var pending: Set<CGWindowID> = []
        var short: Set<CGWindowID> = []
        var restart = false
        for wid in wanted {
            if let since = state.exhaustedAt[wid] {
                guard now - since >= fullRetry(afterLaps: state.fruitlessLaps[wid] ?? 1) else {
                    if now - (state.shortRetryAt[wid] ?? since) >= configuration.exhaustedRetry { short.insert(wid) }
                    continue
                }
                state.exhaustedAt.removeValue(forKey: wid)
                state.shortRetryAt.removeValue(forKey: wid)
            }
            pending.insert(wid)
            if state.pendingSince[wid] == nil { restart = true }
        }
        if restart {
            state.cursor = 0
            for wid in pending { state.pendingSince[wid] = state.totalProbed }
        }
        for wid in state.pendingSince.keys where !wanted.contains(wid) {
            state.pendingSince.removeValue(forKey: wid)
        }
        guard !pending.isEmpty || !short.isEmpty else { return outcome }

        let stopAt = min(deadline, now + configuration.budget)
        // Counted as made even when the budget cuts it off: an app that
        // answers this slowly must not be asked again on the next read.
        for wid in short { state.shortRetryAt[wid] = now }
        for id in 0..<min(configuration.shortRetryIDs, maxID) where !short.isEmpty {
            if ContinuousClock.now >= stopAt { break }
            outcome.probed += 1
            if let wid = probe.windowID(id), short.contains(wid), probe.isWindow(id) {
                outcome.found[wid] = id
                short.remove(wid)
                state.found(wid, at: id)
            }
        }
        if pending.isEmpty {
            outcome.stop = outcome.found.isEmpty ? .nothingWanted : .allFound
            return outcome
        }

        while !pending.isEmpty {
            if ContinuousClock.now >= stopAt {
                outcome.stop = .budget
                return outcome
            }
            let id = state.cursor
            state.cursor = (id + 1) % maxID
            state.totalProbed += 1
            outcome.probed += 1

            if let wid = probe.windowID(id), pending.contains(wid), probe.isWindow(id) {
                outcome.found[wid] = id
                pending.remove(wid)
                state.found(wid, at: id)
            }
            for wid in pending {
                let since = state.pendingSince[wid] ?? state.totalProbed
                if state.totalProbed - since >= maxID {
                    pending.remove(wid)
                    state.pendingSince.removeValue(forKey: wid)
                    state.exhaustedAt[wid] = now
                    state.fruitlessLaps[wid, default: 0] += 1
                    outcome.exhausted.insert(wid)
                }
            }
        }
        outcome.stop = outcome.exhausted.isEmpty ? .allFound : .exhausted
        return outcome
    }
}

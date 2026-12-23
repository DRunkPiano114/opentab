import Foundation
import OpenTabAX
import OpenTabCore
import OpenTabScript
import os
@testable import OpenTab

/// Snapshots per app, mutable from tests, plus failure injection.
final class FakeWindowSource: WindowSource, @unchecked Sendable {
    private struct State {
        var windows: [AppKey: [WindowSnapshot]] = [:]
        var failing: [AppKey: AXSourceError] = [:]
        var reads: [AppKey: Int] = [:]
        var priorities: [AppKey: [TaskPriority]] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func set(_ snapshots: [WindowSnapshot], for app: AppInfo) {
        lock.withLock { $0.windows[app.key] = snapshots }
    }

    func fail(_ app: AppInfo, with error: AXSourceError?) {
        lock.withLock { $0.failing[app.key] = error }
    }

    func reads(of app: AppInfo) -> Int { lock.withLock { $0.reads[app.key] ?? 0 } }

    /// The priority of the task behind each read of `app`, in order.
    func priorities(of app: AppInfo) -> [TaskPriority] { lock.withLock { $0.priorities[app.key] ?? [] } }

    func snapshot(of app: AppInfo, deadline: ContinuousClock.Instant) async throws -> [WindowSnapshot] {
        let priority = Task.currentPriority
        let (result, failure) = lock.withLock { state -> ([WindowSnapshot], AXSourceError?) in
            state.reads[app.key, default: 0] += 1
            state.priorities[app.key, default: []].append(priority)
            return (state.windows[app.key] ?? [], state.failing[app.key])
        }
        if let failure { throw failure }
        return result
    }
}

/// A trigger whose events the test sends by hand.
final class FakeRefreshTrigger: RefreshTrigger {
    let events: AsyncStream<RefreshEvent>
    private let continuation: AsyncStream<RefreshEvent>.Continuation

    init() {
        (events, continuation) = AsyncStream<RefreshEvent>.makeStream()
    }

    func send(_ event: RefreshEvent) { continuation.yield(event) }
}

final class FakeAppDirectory: AppDirectory, @unchecked Sendable {
    private struct State { var apps: [AppInfo] = []; var hidden: Set<AppKey> = []; var frontmost: AppInfo? }
    private let lock = OSAllocatedUnfairLock(initialState: State())

    func set(apps: [AppInfo]) { lock.withLock { $0.apps = apps } }
    func setFrontmost(_ app: AppInfo?) { lock.withLock { $0.frontmost = app } }

    func runningApps() -> [AppInfo] { lock.withLock { $0.apps } }
    func isHidden(_ app: AppInfo) -> Bool { lock.withLock { $0.hidden.contains(app.key) } }
    func frontmostApp() -> AppInfo? { lock.withLock { $0.frontmost } }
}

/// Records activations; throws whatever the test injects per key.
final class FakeActivator: WindowActivator, @unchecked Sendable {
    private struct State { var activated: [WindowKey] = []; var failures: [WindowKey: any Error] = [:] }
    private let lock = OSAllocatedUnfairLock(initialState: State())

    var activated: [WindowKey] { lock.withLock { $0.activated } }

    func fail(_ key: WindowKey, with error: any Error) {
        lock.withLock { $0.failures[key] = error }
    }

    func activate(_ key: WindowKey, deadline: ContinuousClock.Instant) async throws {
        let failure = lock.withLock { state -> (any Error)? in
            state.activated.append(key)
            return state.failures[key]
        }
        if let failure { throw failure }
    }
}

/// A scripted provider: the tabs it answers with, or the error it throws,
/// and a record of what it was asked to activate.
final class FakeTabProvider: TabProvider, @unchecked Sendable {
    private struct State {
        var tabs: [TabSnapshot] = []
        var readError: ScriptError?
        var activateError: (any Error)?
        var reads = 0
        var holding = false
        var activated: [TabSnapshot] = []
        /// Applied to `tabs` after each activation, to script what the
        /// browser does in response.
        var onActivate: (@Sendable (TabSnapshot, inout [TabSnapshot]) -> Void)?
    }

    let bundleIDs: [String]
    let tokenStability: TokenStability
    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(bundleIDs: [String], tokenStability: TokenStability = .stable) {
        self.bundleIDs = bundleIDs
        self.tokenStability = tokenStability
    }

    func set(tabs: [TabSnapshot]) { lock.withLock { $0.tabs = tabs } }
    func failReads(with error: ScriptError?) { lock.withLock { $0.readError = error } }
    func failActivation(with error: ScriptError?) { lock.withLock { $0.activateError = error } }
    func failActivation(with error: any Error) { lock.withLock { $0.activateError = error } }
    func onActivate(_ body: @escaping @Sendable (TabSnapshot, inout [TabSnapshot]) -> Void) {
        lock.withLock { $0.onActivate = body }
    }

    /// Reads that start from now on answer only after `releaseReads()`, or
    /// after two seconds, as a real read ends with its budget.
    func holdReads() { lock.withLock { $0.holding = true } }
    func releaseReads() { lock.withLock { $0.holding = false } }
    var isHoldingReads: Bool { lock.withLock { $0.holding } }

    var reads: Int { lock.withLock { $0.reads } }
    var activated: [TabSnapshot] { lock.withLock { $0.activated } }

    func readTabs(for app: AppInfo, deadline: ContinuousClock.Instant) async throws -> [TabSnapshot] {
        let (tabs, error) = lock.withLock { state -> ([TabSnapshot], ScriptError?) in
            state.reads += 1
            return (state.tabs, state.readError)
        }
        let limit = ContinuousClock.now + .seconds(2)
        while isHoldingReads, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        if let error { throw error }
        return tabs
    }

    func activate(_ tab: TabSnapshot, deadline: ContinuousClock.Instant) async throws {
        let error = lock.withLock { state -> (any Error)? in
            state.activated.append(tab)
            if let error = state.activateError { return error }
            state.onActivate?(tab, &state.tabs)
            return nil
        }
        if let error { throw error }
    }
}

@MainActor
final class FakeProviderLookup: TabProviderLookup {
    var providers: [String: any TabProvider] = [:]

    init(_ providers: [any TabProvider] = []) {
        for provider in providers {
            for bundleID in provider.bundleIDs { self.providers[bundleID] = provider }
        }
    }

    func provider(for app: AppInfo) -> (any TabProvider)? {
        providers[app.bundleID]
    }
}

@MainActor
final class FakeAutomationGate: AutomationGate {
    var allowed = true
    private(set) var deniedBundleIDs: Set<String> = []
    var unavailableBundleIDs: Set<String> = []
    private(set) var checks = 0
    var onChange: (@MainActor () -> Void)?

    func mayReadTabs(of app: AppInfo) async -> Bool {
        checks += 1
        return allowed && !deniedBundleIDs.contains(app.bundleID)
    }

    func noteRefusal(of app: AppInfo) {
        deniedBundleIDs.insert(app.bundleID)
        onChange?()
    }
}

/// Records what the store asks of the login item and never touches the
/// real one; `isEnabled` follows the last call that did not throw.
final class FakeLoginItem: LoginItemService {
    struct Failure: Error {}

    private(set) var isEnabled = false
    private(set) var calls: [Bool] = []
    var error: (any Error)?

    func setEnabled(_ enabled: Bool) throws {
        calls.append(enabled)
        if let error { throw error }
        isEnabled = enabled
    }
}

// MARK: - Fixtures

let chrome = AppInfo(bundleID: "com.google.Chrome", pid: 300, localizedName: "Google Chrome")
let safari = AppInfo(bundleID: "com.apple.Safari", pid: 400, localizedName: "Safari")
let notes = AppInfo(bundleID: "com.example.notes", pid: 500, localizedName: "Notes")

func chromeWindow(_ id: UInt32, _ page: String, focused: Bool = false) -> WindowSnapshot {
    WindowSnapshot(key: .cg(id), app: chrome, title: "\(page) - Google Chrome",
                   subrole: "AXStandardWindow", isMinimized: false, isFocused: focused)
}

func window(_ id: UInt32, _ app: AppInfo, title: String, focused: Bool = false) -> WindowSnapshot {
    WindowSnapshot(key: .cg(id), app: app, title: title, subrole: "AXStandardWindow",
                   isMinimized: false, isFocused: focused)
}

/// Chrome titles an incognito window `<page> - Google Chrome (Incognito)`
/// (measured 2026-09-03); the window `name` the provider reports is `<page>`.
func incognitoChromeWindow(_ id: UInt32, _ page: String) -> WindowSnapshot {
    WindowSnapshot(key: .cg(id), app: chrome, title: "\(page) - Google Chrome (Incognito)",
                   subrole: "AXStandardWindow", isMinimized: false)
}

/// What the provider hands over for an incognito window by default: the
/// window and the title it is shown under, none of its tabs.
func withheldChromeWindow(_ window: String, _ title: String) -> TabSnapshot {
    TabSnapshot(windowKey: .scripted(bundleID: chrome.bundleID, token: window), token: "",
                title: title, url: nil, isActive: false, isPrivate: true, withholdsTabs: true)
}

func chromeTab(_ window: String, _ token: String, _ title: String, active: Bool = false) -> TabSnapshot {
    TabSnapshot(windowKey: .scripted(bundleID: chrome.bundleID, token: window), token: token,
                title: title, url: URL(string: "https://example.test/\(token)"), isActive: active, isPrivate: false)
}

/// A tab keeps its URL when it moves, so the URL follows the title, not the index.
func safariTab(_ wid: UInt32, _ index: Int, _ title: String, active: Bool = false) -> TabSnapshot {
    let slug = title.lowercased().replacingOccurrences(of: " ", with: "-")
    return TabSnapshot(windowKey: .cg(wid), token: String(index), title: title,
                url: URL(string: "https://example.test/\(slug)"), isActive: active, isPrivate: false)
}

@MainActor
struct CoordinatorHarness {
    let source = FakeWindowSource()
    let directory = FakeAppDirectory()
    let activator = FakeActivator()
    let providers: FakeProviderLookup
    let gate = FakeAutomationGate()
    let coordinator: SwitcherCoordinator
    let windowServer: OSAllocatedUnfairLock<Set<UInt32>?>

    init(providers: [any TabProvider] = [], live: Set<UInt32>? = [],
         storeConfiguration: TabStore.Configuration = TabStore.Configuration()) {
        self.providers = FakeProviderLookup(providers)
        let box = OSAllocatedUnfairLock<Set<UInt32>?>(initialState: live)
        windowServer = box
        coordinator = SwitcherCoordinator(source: source, activator: activator, directory: directory,
                                          providers: self.providers, gate: gate, resolver: nil,
                                          windowServer: { box.withLock { $0 } },
                                          storeConfiguration: storeConfiguration)
    }

    func setLive(_ ids: Set<UInt32>?) { windowServer.withLock { $0 = ids } }

    var entries: [Entry] { coordinator.entries }
    var rows: [PanelViewModel.Row] {
        PanelController.rows(for: entries, counts: coordinator.groupCounts, status: coordinator.rowStatus)
    }
}

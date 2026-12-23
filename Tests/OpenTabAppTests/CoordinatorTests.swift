import Foundation
import OpenTabAX
import OpenTabCore
import OpenTabScript
import XCTest
import os
@testable import OpenTab

/// The store, the providers and the window source wired together the way
/// the app wires them, driven with fake snapshots. Every scenario here is an
/// integration failure that no library test can see.
@MainActor
final class CoordinatorTests: XCTestCase {
    private var harness: CoordinatorHarness!
    private var provider: FakeTabProvider!

    override func setUp() async throws {
        provider = FakeTabProvider(bundleIDs: [chrome.bundleID])
        harness = CoordinatorHarness(providers: [provider], live: [1, 2, 3])
        harness.directory.set(apps: [chrome, notes])
        harness.directory.setFrontmost(chrome)
        harness.source.set([chromeWindow(1, "GitHub", focused: true), chromeWindow(2, "Docs"), chromeWindow(3, "Mail")], for: chrome)
        harness.source.set([window(9, notes, title: "Groceries")], for: notes)
        provider.set(tabs: [
            chromeTab("w1", "t1", "GitHub", active: true), chromeTab("w1", "t2", "Pull requests"), chromeTab("w1", "t3", "Issues"),
            chromeTab("w2", "t4", "Docs", active: true), chromeTab("w2", "t5", "Sheets"),
            chromeTab("w3", "t6", "Mail", active: true),
        ])
    }

    private func activateChrome() async {
        await harness.coordinator.handle(.appActivated(chrome, FocusGeneration(raw: 1)))
    }

    private var chromeRows: [PanelViewModel.Row] {
        harness.rows.filter { $0.appName == chrome.localizedName }
    }

    // MARK: Incognito windows

    /// The provider withholding the tabs is not enough on its own: the window
    /// still reaches the list through Accessibility, under its own title.
    func testIncognitoWindowIsNeitherAWindowRowNorATabRow() async {
        harness.setLive([1, 2, 3, 4])
        harness.source.set([chromeWindow(1, "GitHub", focused: true), chromeWindow(2, "Docs"),
                            chromeWindow(3, "Mail"), incognitoChromeWindow(4, "Long Secret Page")], for: chrome)
        provider.set(tabs: [
            chromeTab("w1", "t1", "GitHub", active: true), chromeTab("w2", "t4", "Docs", active: true),
            chromeTab("w3", "t6", "Mail", active: true),
            withheldChromeWindow("w9", "Long Secret Page"),
        ])
        await activateChrome()

        XCTAssertEqual(chromeRows.map(\.title), ["GitHub", "Docs", "Mail"])
        XCTAssertFalse(harness.entries.contains { $0.title.contains("Secret") },
                       "no entry keeps the title of a private window")
        XCTAssertEqual(harness.coordinator.store.privateWindowCount, 1)
        XCTAssertEqual(harness.coordinator.store.unattributedPrivateWindowCount, 0)
        XCTAssertEqual(harness.coordinator.store.privateAttributionMissCount, 0)

        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(chromeRows.count, 3, "and it stays out over the sweep")
    }

    /// The incognito window has not been enumerated yet, so nothing says which
    /// row it is. Over-suppressing beats showing it.
    func testAnIncognitoWindowThatMatchesNoRowSuppressesTheBrowsersWindowRows() async {
        harness.setLive([1, 2, 3, 5])
        harness.source.set([chromeWindow(1, "GitHub", focused: true), chromeWindow(2, "Docs"),
                            chromeWindow(3, "Mail"), window(5, chrome, title: "Task Manager")], for: chrome)
        provider.set(tabs: [
            chromeTab("w1", "t1", "GitHub", active: true), chromeTab("w2", "t4", "Docs", active: true),
            chromeTab("w3", "t6", "Mail", active: true),
            withheldChromeWindow("w9", "Long Secret Page"),
        ])
        await activateChrome()

        XCTAssertEqual(chromeRows.map(\.title), ["GitHub", "Docs", "Mail"],
                       "the window that could be the private one is held back too")
        XCTAssertEqual(harness.coordinator.store.unattributedPrivateWindowCount, 1)
        XCTAssertGreaterThan(harness.coordinator.store.privateAttributionMissCount, 0)
    }

    func testOptedInIncognitoWindowIsListedAndMarkedPrivate() async {
        var configuration = TabStore.Configuration()
        configuration.includesPrivateTabs = true
        let provider = FakeTabProvider(bundleIDs: [chrome.bundleID])
        let opted = CoordinatorHarness(providers: [provider], live: [1, 4], storeConfiguration: configuration)
        opted.directory.set(apps: [chrome])
        opted.directory.setFrontmost(chrome)
        opted.source.set([chromeWindow(1, "GitHub", focused: true),
                          incognitoChromeWindow(4, "Long Secret Page")], for: chrome)
        provider.set(tabs: [
            chromeTab("w1", "t1", "GitHub", active: true),
            TabSnapshot(windowKey: .scripted(bundleID: chrome.bundleID, token: "w9"), token: "t9",
                        title: "Long Secret Page", url: nil, isActive: true, isPrivate: true),
        ])
        await opted.coordinator.handle(.appActivated(chrome, FocusGeneration(raw: 1)))

        XCTAssertEqual(opted.entries.count, 2)
        XCTAssertEqual(opted.entries.filter(\.isPrivate).map(\.title), ["Long Secret Page"])
        XCTAssertEqual(opted.coordinator.store.privateWindowCount, 0)
    }

    // MARK: Three Chrome windows, one row each

    func testThreeChromeWindowsGiveExactlyThreeRowsWithTabCounts() async {
        await activateChrome()

        let rows = chromeRows
        XCTAssertEqual(rows.count, 3, "\(rows.map(\.title))")
        XCTAssertEqual(harness.entries.filter { $0.app.key == chrome.key }.map(\.kind), [.tab, .tab, .tab])
        XCTAssertEqual(rows.map(\.title), ["GitHub", "Docs", "Mail"])
        XCTAssertEqual(rows.map(\.count), [3, 2, nil])
        XCTAssertEqual(rows.map(\.status), [.normal, .normal, .normal])
        XCTAssertEqual(harness.coordinator.store.flapCount, 0)
        XCTAssertEqual(harness.coordinator.store.claimConflictCount, 0)
        XCTAssertEqual(harness.rows.first?.title, "GitHub", "the focused window leads the list")
    }

    func testRepeatedReadsKeepThreeRows() async {
        await activateChrome()
        for _ in 0..<3 {
            await harness.coordinator.handle(.periodic)
            await harness.coordinator.handle(.titleChanged(chrome))
        }
        XCTAssertEqual(chromeRows.count, 3)
        XCTAssertEqual(harness.coordinator.store.flapCount, 0)
    }

    func testClosedTabLeavesTheListAfterTheNextRead() async {
        harness.coordinator.configuration.periodicTabReadInterval = .zero
        await activateChrome()
        XCTAssertEqual(harness.coordinator.store.tabs(in: .scripted(bundleID: chrome.bundleID, token: "w1")).count, 3)

        provider.set(tabs: [
            chromeTab("w1", "t1", "GitHub", active: true), chromeTab("w1", "t3", "Issues"),
            chromeTab("w2", "t4", "Docs", active: true), chromeTab("w2", "t5", "Sheets"),
            chromeTab("w3", "t6", "Mail", active: true),
        ])
        await harness.coordinator.handle(.periodic)

        let w1 = WindowKey.scripted(bundleID: chrome.bundleID, token: "w1")
        XCTAssertEqual(harness.coordinator.store.tabs(in: w1).map(\.id.tabToken), ["t1", "t3"])
        XCTAssertEqual(chromeRows.first { $0.title == "GitHub" }?.count, 2)
    }

    func testWindowRowsOfAPlainAppCarryNoCount() async {
        harness.source.set([window(9, notes, title: "Groceries", focused: true), window(10, notes, title: "Todo")], for: notes)
        await harness.coordinator.handle(.appActivated(notes, FocusGeneration(raw: 1)))

        let rows = harness.rows.filter { $0.appName == notes.localizedName }
        XCTAssertEqual(rows.count, 2, "\(rows.map(\.title))")
        XCTAssertEqual(Set(rows.map(\.title)), ["Groceries", "Todo"])
        XCTAssertTrue(rows.allSatisfy { $0.count == nil }, "\(rows.map(\.count))")
    }

    func testClosedWindowLeavesTheListAfterTheNextRead() async {
        harness.coordinator.configuration.periodicTabReadInterval = .zero
        await activateChrome()
        harness.source.set([chromeWindow(1, "GitHub", focused: true), chromeWindow(2, "Docs")], for: chrome)
        provider.set(tabs: [
            chromeTab("w1", "t1", "GitHub", active: true),
            chromeTab("w2", "t4", "Docs", active: true),
        ])
        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(chromeRows.map(\.title), ["GitHub", "Docs"])
    }

    // MARK: Failure modes

    func testAutomationRefusalDegradesTheBrowserToWindowsOnly() async {
        harness.coordinator.configuration.periodicTabReadInterval = .zero
        await activateChrome()
        provider.failReads(with: .notPermitted)
        await harness.coordinator.handle(.periodic)

        let rows = chromeRows
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(harness.entries.filter { $0.app.key == chrome.key }.map(\.kind), [.window, .window, .window])
        XCTAssertEqual(rows.map(\.status), [.tabsUnavailable, .tabsUnavailable, .tabsUnavailable])
        XCTAssertTrue(rows.allSatisfy { $0.count == nil }, "window rows carry no count: \(rows.map(\.count))")
        XCTAssertEqual(harness.gate.deniedBundleIDs, [chrome.bundleID])

        let reads = provider.reads
        await harness.coordinator.handle(.periodic)
        await activateChrome()
        XCTAssertEqual(provider.reads, reads, "a refused browser is not asked again")
        XCTAssertEqual(harness.coordinator.store.flapCount, 0)
    }

    func testTabReadTimeoutKeepsTheCachedRows() async {
        harness.coordinator.configuration.periodicTabReadInterval = .zero
        await activateChrome()
        provider.failReads(with: .timedOut)
        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(chromeRows.map(\.title), ["GitHub", "Docs", "Mail"])
        XCTAssertEqual(chromeRows.map(\.count), [3, 2, nil])
        XCTAssertEqual(chromeRows.map(\.status), [.normal, .normal, .normal])
    }

    func testWindowReadTimeoutMarksTheAppAndKeepsItsRows() async {
        await activateChrome()
        harness.source.fail(chrome, with: .deadlineExceeded)
        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(chromeRows.map(\.title), ["GitHub", "Docs", "Mail"])
        XCTAssertEqual(chromeRows.map(\.status), [.unresponsive, .unresponsive, .unresponsive])
        XCTAssertEqual(harness.rows.first { $0.appName == notes.localizedName }?.status, .normal,
                       "one wedged app does not mark the others")

        harness.source.fail(chrome, with: nil)
        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(chromeRows.map(\.status), [.normal, .normal, .normal])
    }

    func testTargetGoneMidReadRemovesTheApp() async {
        await activateChrome()
        provider.failReads(with: .targetNotRunning)
        await harness.coordinator.handle(.titleChanged(chrome))
        XCTAssertTrue(chromeRows.isEmpty)
    }

    func testRepeatedInconclusiveFailuresDropTabsAndMarkTheBrowser() async {
        harness.coordinator.configuration.periodicTabReadInterval = .zero
        await activateChrome()
        provider.failReads(with: .failed(code: -1, message: "page content must not reach a log"))
        await harness.coordinator.handle(.periodic)
        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(chromeRows.map(\.count), [3, 2, nil], "two failures keep the cache")
        XCTAssertEqual(chromeRows.map(\.status), [.normal, .normal, .normal])

        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(harness.entries.filter { $0.app.key == chrome.key }.map(\.kind), [.window, .window, .window])
        XCTAssertEqual(chromeRows.map(\.status), [.tabsUnavailable, .tabsUnavailable, .tabsUnavailable])

        provider.failReads(with: nil)
        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(chromeRows.map(\.count), [3, 2, nil])
        XCTAssertEqual(chromeRows.map(\.status), [.normal, .normal, .normal])
    }

    func testFullRefreshNeverSweeps() async {
        await harness.coordinator.handle(.appActivated(notes, FocusGeneration(raw: 1)))
        harness.source.set([WindowSnapshot(key: .cg(9), app: notes, title: "Groceries", subrole: "AXStandardWindow",
                                           isMinimized: false, isOnActiveSpace: false),
                            window(10, notes, title: "Todo")], for: notes)
        await harness.coordinator.handle(.periodic)
        harness.source.set([window(10, notes, title: "Todo")], for: notes)
        harness.setLive([1, 2, 3, 10])
        for _ in 0..<6 { await harness.coordinator.refreshEverything() }
        XCTAssertTrue(harness.entries.contains { $0.key == .cg(9) }, "Space switches must not strike a window out")
        for _ in 0..<3 { await harness.coordinator.handle(.periodic) }
        XCTAssertFalse(harness.entries.contains { $0.key == .cg(9) })
    }

    // MARK: Activation (rule I and the landing check)

    private func tabEntry(_ title: String) -> Entry {
        harness.entries.first { $0.kind == .tab && $0.title == title }!
    }

    func testActivatingATabRaisesItsWindowThenSelectsIt() async {
        await activateChrome()
        provider.onActivate { tab, tabs in
            tabs = tabs.map { TabSnapshot(windowKey: $0.windowKey, token: $0.token, title: $0.title, url: $0.url,
                                          isActive: $0.token == tab.token, isPrivate: $0.isPrivate) }
        }
        let entry = tabEntry("Docs")
        await harness.coordinator.activate(entry)
        XCTAssertEqual(harness.activator.activated, [.cg(2)], "the claimed window is raised first")
        XCTAssertEqual(provider.activated.map(\.token), ["t4"])
        XCTAssertNotNil(harness.entries.first { $0.id == entry.id })
    }

    func testTabReportedGoneIsRemovedWithoutStrikes() async {
        await activateChrome()
        provider.failActivation(with: .notFound)
        provider.failReads(with: .timedOut)
        let entry = tabEntry("Docs")
        await harness.coordinator.activate(entry)
        XCTAssertNil(harness.entries.first { $0.id == entry.id })
        XCTAssertEqual(provider.activated.count, 1, "nothing to retry with")
        XCTAssertEqual(chromeRows.count, 3, "the window keeps a row through its remaining tab")
    }

    /// Safari selects by index. The read taken after the selection shows
    /// that a different tab became active; the tab with the expected title
    /// is now at another index, and that one is selected on the retry.
    func testPositionalMissRetriesOnceWithTheTabThatMoved() async {
        let safariProvider = FakeTabProvider(bundleIDs: [safari.bundleID], tokenStability: .positional)
        harness = CoordinatorHarness(providers: [safariProvider], live: [7])
        harness.directory.set(apps: [safari])
        harness.source.set([window(7, safari, title: "Apple", focused: true)], for: safari)
        safariProvider.set(tabs: [safariTab(7, 1, "Apple", active: true), safariTab(7, 2, "Swift Forums"), safariTab(7, 3, "WWDC")])
        await harness.coordinator.handle(.appActivated(safari, FocusGeneration(raw: 1)))
        XCTAssertEqual(harness.rows.map(\.count), [3])

        // Tab 2 was closed before the user committed: Safari's tab 3 is now
        // "WWDC" at index 2, and selecting index 2 lands on it.
        safariProvider.set(tabs: [safariTab(7, 1, "Apple"), safariTab(7, 2, "WWDC", active: true), safariTab(7, 3, "Swift Forums")])
        safariProvider.onActivate { tab, tabs in
            tabs = tabs.map { TabSnapshot(windowKey: $0.windowKey, token: $0.token, title: $0.title, url: $0.url,
                                          isActive: $0.token == tab.token, isPrivate: $0.isPrivate) }
        }
        let entry = harness.entries.first!
        XCTAssertEqual(entry.kind, .tab)
        let forums = harness.coordinator.store.tabs(in: entry.key).first { $0.title == "Swift Forums" }!
        await harness.coordinator.activate(forums)

        XCTAssertEqual(safariProvider.activated.map(\.token), ["2", "3"], "index 2 missed; the retry addresses index 3")
        XCTAssertEqual(safariProvider.activated.map(\.title), ["Swift Forums", "Swift Forums"])
        let tabs = harness.coordinator.store.tabs(in: entry.key)
        XCTAssertEqual(tabs.map(\.title), ["Apple", "WWDC", "Swift Forums"], "the read taken for the landing check is kept")
    }

    /// A Finder-like group of three positional tabs in window 82, read once.
    private func nativeTabGroup() async -> (provider: FakeTabProvider, group: WindowKey, two: Entry) {
        let finder = AppInfo(bundleID: "com.apple.finder", pid: 600, localizedName: "Finder")
        let finderProvider = FakeTabProvider(bundleIDs: [finder.bundleID], tokenStability: .positional)
        harness = CoordinatorHarness(providers: [finderProvider], live: [82])
        harness.directory.set(apps: [finder])
        harness.source.set([window(82, finder, title: "one", focused: true)], for: finder)
        func tab(_ index: Int, _ title: String, active: Bool = false) -> TabSnapshot {
            TabSnapshot(windowKey: .cg(82), token: String(index), title: title, url: nil, isActive: active, isPrivate: false)
        }
        finderProvider.set(tabs: [tab(0, "one", active: true), tab(1, "two"), tab(2, "three")])
        await harness.coordinator.handle(.appActivated(finder, FocusGeneration(raw: 1)))
        let group = harness.entries.first!.key
        let two = harness.coordinator.store.tabs(in: group).first { $0.title == "two" }!
        return (finderProvider, group, two)
    }

    /// An Accessibility provider presses a tab button it read earlier. For a
    /// group read on another Space, raising the window can leave that element
    /// stale, and the press fails with `invalidElement`. A fresh read then
    /// names the tab's current button, found by title, and that one is pressed.
    func testStaleTabButtonIsReadAgainAndPressedOnceMore() async {
        let (provider, group, two) = await nativeTabGroup()
        provider.failActivation(with: AXSourceError.invalidElement)
        let reads = provider.reads
        await harness.coordinator.activate(two)

        XCTAssertEqual(provider.activated.map(\.title), ["two", "two"],
                       "the failed press is followed by one press of the tab the fresh read found")
        XCTAssertEqual(provider.reads, reads + 2, "each failed press is followed by one read")
        XCTAssertEqual(harness.coordinator.store.tabs(in: group).map(\.title), ["one", "two", "three"])
    }

    /// Unlike a provider reporting the tab missing, a stale element says
    /// nothing about the tab, so no read to settle it removes nothing.
    func testStaleTabButtonWithoutAFreshReadKeepsTheTab() async {
        let (provider, group, two) = await nativeTabGroup()
        provider.failActivation(with: AXSourceError.invalidElement)
        provider.failReads(with: .timedOut)
        await harness.coordinator.activate(two)

        XCTAssertEqual(provider.activated.count, 1)
        XCTAssertEqual(harness.coordinator.store.tabs(in: group).map(\.title), ["one", "two", "three"])
    }

    /// A neighbouring tab whose title merely extends the expected one is
    /// not a landing, and two equally plausible candidates mean no retry.
    func testPositionalLandingIsExactAndAmbiguityStopsTheRetry() async {
        let safariProvider = FakeTabProvider(bundleIDs: [safari.bundleID], tokenStability: .positional)
        harness = CoordinatorHarness(providers: [safariProvider], live: [7])
        harness.directory.set(apps: [safari])
        harness.source.set([window(7, safari, title: "Apple", focused: true)], for: safari)
        func tab(_ index: Int, _ title: String, active: Bool = false) -> TabSnapshot {
            TabSnapshot(windowKey: .cg(7), token: String(index), title: title, url: nil, isActive: active, isPrivate: false)
        }
        safariProvider.set(tabs: [tab(1, "Apple", active: true), tab(2, "Swift Forums"), tab(3, "Swift Forums - Thread")])
        await harness.coordinator.handle(.appActivated(safari, FocusGeneration(raw: 1)))
        let key = harness.entries.first!.key
        let forums = harness.coordinator.store.tabs(in: key).first { $0.title == "Swift Forums" }!

        // Index 2 now lands on the extended title; the exact title exists twice.
        safariProvider.set(tabs: [tab(1, "Apple"), tab(2, "Swift Forums - Thread", active: true), tab(3, "Swift Forums"), tab(4, "Swift Forums")])
        await harness.coordinator.activate(forums)
        XCTAssertEqual(safariProvider.activated.map(\.token), ["2"], "a prefix match is not a landing, and an ambiguous retry is skipped")
    }

    func testSafariWindowsAreClaimedByResolutionNotTitle() async {
        let safariProvider = FakeTabProvider(bundleIDs: [safari.bundleID], tokenStability: .positional)
        harness = CoordinatorHarness(providers: [safariProvider], live: [7, 8])
        harness.directory.set(apps: [safari])
        harness.source.set([window(7, safari, title: "Untitled"), window(8, safari, title: "Untitled", focused: true)], for: safari)
        safariProvider.set(tabs: [safariTab(7, 1, "Apple", active: true), safariTab(8, 1, "Swift Forums", active: true)])
        await harness.coordinator.handle(.appActivated(safari, FocusGeneration(raw: 1)))

        let entries = harness.entries
        XCTAssertEqual(entries.map(\.kind), [.tab, .tab])
        XCTAssertEqual(Set(entries.map(\.key)), [.scripted(bundleID: safari.bundleID, token: "7"),
                                                .scripted(bundleID: safari.bundleID, token: "8")])
        XCTAssertEqual(harness.coordinator.store.claimedWindow(for: .scripted(bundleID: safari.bundleID, token: "7")), .cg(7))
        XCTAssertEqual(harness.coordinator.store.claimedWindow(for: .scripted(bundleID: safari.bundleID, token: "8")), .cg(8))
        XCTAssertEqual(entries.first?.title, "Swift Forums", "the focused window's tab leads")
        XCTAssertEqual(harness.coordinator.store.claimConflictCount, 0)
    }

    func testTabRowWithoutAProviderActivatesItsClaimedWindow() async {
        await activateChrome()
        let entry = tabEntry("Docs")
        harness.providers.providers.removeAll()
        await harness.coordinator.activate(entry)
        XCTAssertEqual(harness.activator.activated, [.cg(2)])
    }

    func testWindowWithoutAnElementFallsBackToTheAppAndARead() async {
        await harness.coordinator.handle(.appActivated(notes, FocusGeneration(raw: 1)))
        let entry = harness.entries.first { $0.app.key == notes.key }!
        harness.activator.fail(.cg(9), with: AXActivationError.unknownWindow(.cg(9)))
        let reads = harness.source.reads(of: notes)
        await harness.coordinator.activate(entry)
        XCTAssertNotNil(harness.entries.first { $0.id == entry.id }, "no evidence the window is gone")
        XCTAssertEqual(harness.source.reads(of: notes), reads + 1)
    }

    func testActivationTimeoutKeepsTheEntry() async {
        await harness.coordinator.handle(.appActivated(notes, FocusGeneration(raw: 1)))
        let entry = harness.entries.first { $0.app.key == notes.key }!
        harness.activator.fail(.cg(9), with: AXActivationError.unconfirmed)
        await harness.coordinator.activate(entry)
        XCTAssertNotNil(harness.entries.first { $0.id == entry.id })
    }

    // MARK: Panel visibility and the periodic sweep

    func testRemovalsWaitForThePanelToClose() async {
        harness.source.set([window(9, notes, title: "Groceries", focused: true), window(10, notes, title: "Todo")], for: notes)
        await harness.coordinator.handle(.appActivated(notes, FocusGeneration(raw: 1)))
        harness.coordinator.setPanelVisible(true)
        harness.source.set([window(9, notes, title: "Groceries", focused: true)], for: notes)
        await harness.coordinator.handle(.periodic)
        XCTAssertTrue(harness.entries.contains { $0.key == .cg(10) }, "nothing vanishes under the selection")

        harness.coordinator.setPanelVisible(false)
        XCTAssertFalse(harness.entries.contains { $0.key == .cg(10) })
    }

    func testAppsMissingFromTheProcessTableAreSweptOnlyWithAWindowServerRead() async {
        await activateChrome()
        await harness.coordinator.handle(.appActivated(notes, FocusGeneration(raw: 2)))
        XCTAssertEqual(harness.entries.map(\.app.key).contains(notes.key), true)

        harness.directory.set(apps: [chrome])
        harness.setLive(nil)
        await harness.coordinator.handle(.periodic)
        XCTAssertTrue(harness.entries.contains { $0.app.key == notes.key }, "no WindowServer read, no evidence")

        harness.setLive([1, 2, 3])
        await harness.coordinator.handle(.periodic)
        XCTAssertFalse(harness.entries.contains { $0.app.key == notes.key })
    }

    func testWindowGoneFromTheWindowServerIsStruckOutOverThreeSweeps() async {
        // Window 9 sits on another Space: AX reads no longer list it, which
        // is not evidence (G); only the WindowServer's silence counts, and
        // only three times in a row.
        harness.source.set([WindowSnapshot(key: .cg(9), app: notes, title: "Groceries", subrole: "AXStandardWindow",
                                           isMinimized: false, isOnActiveSpace: false),
                            window(10, notes, title: "Todo", focused: true)], for: notes)
        harness.setLive([1, 2, 3, 9, 10])
        await harness.coordinator.handle(.appActivated(notes, FocusGeneration(raw: 1)))
        XCTAssertEqual(harness.entries.filter { $0.app.key == notes.key }.count, 2)

        harness.source.set([window(10, notes, title: "Todo", focused: true)], for: notes)
        harness.setLive([1, 2, 3, 10])
        for sweep in 1...2 {
            await harness.coordinator.handle(.periodic)
            XCTAssertTrue(harness.entries.contains { $0.key == .cg(9) }, "sweep \(sweep)")
        }
        await harness.coordinator.handle(.periodic)
        XCTAssertFalse(harness.entries.contains { $0.key == .cg(9) })
        XCTAssertTrue(harness.entries.contains { $0.key == .cg(10) })
    }

    func testRebuildStartsOverAndReadsEverything() async {
        await activateChrome()
        await harness.coordinator.rebuild()
        XCTAssertEqual(chromeRows.map(\.title), ["GitHub", "Docs", "Mail"])
        XCTAssertEqual(chromeRows.map(\.count), [3, 2, nil])
    }

    // MARK: Window read backoff

    /// An accessory process that owns one empty window and fails every read.
    private let silent = AppInfo(bundleID: "com.example.silent", pid: 600, localizedName: "Silent")

    /// Threshold 3, gap 1, 2, 4, 4, ...: failures on ticks 1-3 put the next
    /// read on tick 5, then 8, 13, 18.
    private func backOffSilentApp() {
        harness.coordinator.configuration.windowBackoffThreshold = 3
        harness.coordinator.configuration.windowBackoffMaxSkip = 4
        harness.directory.set(apps: [chrome, notes, silent])
        harness.source.fail(silent, with: .cannotComplete)
    }

    private func tick() async { await harness.coordinator.handle(.periodic) }

    func testARowlessAppWhoseReadsKeepFailingIsSkippedOnLaterTicks() async {
        backOffSilentApp()
        let expected = [1, 2, 3, 3, 4, 4, 4, 5, 5, 5, 5, 5, 6, 6, 6, 6, 6, 7]
        for (index, reads) in expected.enumerated() {
            await tick()
            XCTAssertEqual(harness.source.reads(of: silent), reads, "after tick \(index + 1)")
        }
        XCTAssertEqual(harness.source.reads(of: notes), expected.count, "a healthy app is read every tick")
    }

    func testEventReadsAndFullRefreshesStillReadABackedOffApp() async {
        backOffSilentApp()
        for _ in 0..<4 { await tick() }
        XCTAssertEqual(harness.source.reads(of: silent), 3, "tick 4 skips it")

        await harness.coordinator.handle(.titleChanged(silent))
        XCTAssertEqual(harness.source.reads(of: silent), 4)
        await harness.coordinator.handle(.appActivated(silent, FocusGeneration(raw: 1)))
        XCTAssertEqual(harness.source.reads(of: silent), 5)
        await harness.coordinator.refreshEverything()
        XCTAssertEqual(harness.source.reads(of: silent), 6)
    }

    func testASuccessfulReadEndsTheBackoff() async {
        backOffSilentApp()
        for _ in 0..<3 { await tick() }
        harness.source.fail(silent, with: nil)
        await harness.coordinator.handle(.titleChanged(silent))
        XCTAssertEqual(harness.source.reads(of: silent), 4)

        harness.source.fail(silent, with: .cannotComplete)
        for reads in [5, 6, 7] {
            await tick()
            XCTAssertEqual(harness.source.reads(of: silent), reads, "the count starts over")
        }
        await tick()
        XCTAssertEqual(harness.source.reads(of: silent), 7, "three new failures back it off again")
    }

    func testRebuildEndsTheBackoff() async {
        backOffSilentApp()
        for _ in 0..<4 { await tick() }
        XCTAssertEqual(harness.source.reads(of: silent), 3)

        await harness.coordinator.rebuild()
        XCTAssertEqual(harness.source.reads(of: silent), 4)
        await tick()
        XCTAssertEqual(harness.source.reads(of: silent), 5, "one failure since the rebuild")
    }

    func testAnAppWithRowsIsReadEveryTickWhileItsReadsFail() async {
        backOffSilentApp()
        await activateChrome()
        XCTAssertEqual(chromeRows.count, 3)

        harness.source.fail(chrome, with: .cannotComplete)
        let before = harness.source.reads(of: chrome)
        for _ in 0..<8 { await tick() }
        XCTAssertEqual(harness.source.reads(of: chrome), before + 8)
        XCTAssertEqual(chromeRows.count, 3)
        XCTAssertEqual(chromeRows.map(\.status), [.unresponsive, .unresponsive, .unresponsive])
    }

    // MARK: Tab reads on the periodic tick

    func testTicksWithinTheIntervalReadABrowsersTabsOnce() async {
        harness.coordinator.configuration.periodicTabReadInterval = .seconds(3600)
        for _ in 0..<3 { await harness.coordinator.handle(.periodic) }
        XCTAssertEqual(provider.reads, 1)
        XCTAssertEqual(harness.source.reads(of: chrome), 3, "the windows are read on every tick")
    }

    func testReadsOutsideTheTickIgnoreTheIntervalAndCountForIt() async {
        harness.coordinator.configuration.periodicTabReadInterval = .seconds(3600)
        await activateChrome()
        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(provider.reads, 1, "the activation's read counts for the interval")

        await harness.coordinator.handle(.titleChanged(chrome))
        await harness.coordinator.refreshEverything()
        await harness.coordinator.rebuild()
        XCTAssertEqual(provider.reads, 4)

        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(provider.reads, 4)
    }

    func testEveryTickReadsWithAZeroInterval() async {
        harness.coordinator.configuration.periodicTabReadInterval = .zero
        for _ in 0..<3 { await harness.coordinator.handle(.periodic) }
        XCTAssertEqual(provider.reads, 3)
    }

    /// A pid can be reused, so a new process must not inherit the old one's
    /// interval.
    func testAForgottenAppIsReadOnTheNextTick() async {
        harness.coordinator.configuration.periodicTabReadInterval = .seconds(3600)
        await activateChrome()
        await harness.coordinator.handle(.appTerminated(chrome))
        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(provider.reads, 2)
    }

    // MARK: Slow tab reads

    /// The recency order must follow the user at once: a browser that takes
    /// its whole budget to list its tabs cannot hold up the next switch.
    func testASwitchIsRecordedWhileATabReadIsStillRunning() async throws {
        await activateChrome()
        harness.source.set([window(9, notes, title: "Groceries", focused: true)], for: notes)
        let trigger = FakeRefreshTrigger()
        harness.coordinator.start(trigger: trigger)
        defer { harness.coordinator.stop() }

        provider.holdReads()
        defer { provider.releaseReads() }
        harness.coordinator.configuration.periodicTabReadInterval = .zero
        let reads = provider.reads
        trigger.send(.titleChanged(chrome))
        try await poll("the tab read to start") { provider.reads > reads }
        trigger.send(.periodic)
        let switched = ContinuousClock.now
        trigger.send(.appActivated(notes, FocusGeneration(raw: 2)))
        try await poll("the switch to lead the list") { harness.rows.first?.appName == notes.localizedName }
        XCTAssertLessThan(ContinuousClock.now - switched, .seconds(1), "the held read ends after two")
    }

    func testASwitchIsRecordedWhileAFullRefreshReadsTabs() async throws {
        await activateChrome()
        harness.source.set([window(9, notes, title: "Groceries", focused: true)], for: notes)
        provider.holdReads()
        let reads = provider.reads
        let refresh = Task { await harness.coordinator.refreshEverything() }
        try await poll("the tab read to start") { provider.reads > reads }
        let switched = ContinuousClock.now
        await harness.coordinator.handle(.appActivated(notes, FocusGeneration(raw: 2)))
        XCTAssertLessThan(ContinuousClock.now - switched, .seconds(1), "the held read ends after two")
        XCTAssertEqual(harness.rows.first?.appName, notes.localizedName)
        provider.releaseReads()
        await refresh.value
    }

    func testATabReadThatOutlivesItsBrowserAddsNothing() async throws {
        await activateChrome()
        provider.holdReads()
        let reads = provider.reads
        let read = Task { await harness.coordinator.handle(.titleChanged(chrome)) }
        try await poll("the tab read to start") { provider.reads > reads }
        harness.directory.set(apps: [notes])
        await harness.coordinator.handle(.appTerminated(chrome))
        provider.releaseReads()
        await read.value
        XCTAssertTrue(chromeRows.isEmpty)
    }

    /// A switch in the middle of a tab read makes the store drop the result;
    /// the next tick has to read again and not wait out the interval.
    func testATabReadDroppedByASwitchIsRepeatedOnTheNextTick() async throws {
        harness.coordinator.configuration.periodicTabReadInterval = .seconds(3600)
        await activateChrome()
        provider.holdReads()
        let reads = provider.reads
        let read = Task { await harness.coordinator.handle(.titleChanged(chrome)) }
        try await poll("the tab read to start") { provider.reads > reads }
        await harness.coordinator.handle(.appActivated(notes, FocusGeneration(raw: 2)))
        provider.releaseReads()
        await read.value
        await harness.coordinator.handle(.periodic)
        XCTAssertEqual(provider.reads, reads + 2)
    }

    /// A browser cooling down after a timeout was not asked again, so its
    /// tabs stay; only answers that never came count towards dropping them.
    func testReadsRefusedDuringACooldownKeepTheTabs() async {
        harness.coordinator.configuration.periodicTabReadInterval = .zero
        await activateChrome()
        provider.failReads(with: .timedOut)
        await harness.coordinator.handle(.periodic)
        provider.failReads(with: .coolingDown)
        for _ in 0..<10 { await harness.coordinator.handle(.periodic) }
        XCTAssertEqual(chromeRows.map(\.count), [3, 2, nil])
        XCTAssertEqual(chromeRows.map(\.status), [.normal, .normal, .normal])
    }

    // MARK: Read priority

    func testPeriodicTickFromTheTriggerReadsAtUtilityPriority() async throws {
        let trigger = FakeRefreshTrigger()
        harness.coordinator.start(trigger: trigger)
        defer { harness.coordinator.stop() }

        trigger.send(.periodic)
        try await poll("the tick's window read") { harness.source.reads(of: notes) > 0 }
        let duringTick = harness.source.priorities(of: notes)
        // Queues behind the tick, so the tick is over before the test is.
        await harness.coordinator.refreshEverything()

        XCTAssertEqual(duringTick, [.utility])
    }

    func testOtherEventsFromTheTriggerReadAboveUtilityPriority() async throws {
        let trigger = FakeRefreshTrigger()
        harness.coordinator.start(trigger: trigger)
        defer { harness.coordinator.stop() }

        trigger.send(.titleChanged(notes))
        try await poll("the event's window read") { harness.source.reads(of: notes) > 0 }
        let duringEvent = harness.source.priorities(of: notes)
        await harness.coordinator.refreshEverything()

        XCTAssertEqual(duringEvent.count, 1)
        XCTAssertTrue(duringEvent.allSatisfy { $0 > .utility }, "\(duringEvent)")
    }

    private func poll(_ what: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
final class AutomationGateKeeperTests: XCTestCase {
    private final class MemoryRequestLog: AutomationRequestLog, @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock(initialState: Set<String>())
        func hasRequested(_ bundleID: String) -> Bool { lock.withLock { $0.contains(bundleID) } }
        func markRequested(_ bundleID: String) { lock.withLock { _ = $0.insert(bundleID) } }
    }

    private func keeper(status: AutomationStatus, request: AutomationStatus = .authorized,
                        log: MemoryRequestLog = MemoryRequestLog(),
                        guide: @escaping @MainActor (AppInfo) async -> Bool) -> (AutomationGateKeeper, OSAllocatedUnfairLock<Int>) {
        let requests = OSAllocatedUnfairLock(initialState: 0)
        let keeper = AutomationGateKeeper(status: { _ in status },
                                          request: { bundleID in
                                              requests.withLock { $0 += 1 }
                                              log.markRequested(bundleID)
                                              return request
                                          },
                                          requestLog: log, guide: guide)
        return (keeper, requests)
    }

    /// The consent dialog never comes from a refresh: an undetermined
    /// browser is listed as windows only and offered for the guided step.
    func testRefreshPathNeverPromptsAndMarksTheBrowser() async {
        var guided = 0
        let (keeper, requests) = keeper(status: .undetermined) { _ in guided += 1; return true }
        let allowed = await keeper.mayReadTabs(of: chrome)
        XCTAssertFalse(allowed)
        XCTAssertEqual(guided, 0)
        XCTAssertEqual(requests.withLock { $0 }, 0)
        XCTAssertEqual(keeper.deniedBundleIDs, [chrome.bundleID])
        XCTAssertEqual(keeper.awaitingRequest, [chrome.bundleID])
    }

    func testGuidedRequestGrantsAndReportsOnce() async {
        var guided = 0
        let log = MemoryRequestLog()
        let (keeper, requests) = keeper(status: .undetermined, log: log) { _ in guided += 1; return true }
        var authorized: [String] = []
        keeper.onAuthorized = { authorized.append($0.bundleID) }
        _ = await keeper.mayReadTabs(of: chrome)
        await keeper.requestThroughGuide(chrome)
        XCTAssertEqual(guided, 1)
        XCTAssertEqual(authorized, [chrome.bundleID])
        XCTAssertTrue(keeper.deniedBundleIDs.isEmpty)
        let allowed = await keeper.mayReadTabs(of: chrome)
        XCTAssertTrue(allowed)

        await keeper.requestThroughGuide(chrome)
        XCTAssertEqual(requests.withLock { $0 }, 1, "a browser is asked about once")
    }

    func testDeclinedGuideAndRefusedRequestStayWindowsOnly() async {
        let log = MemoryRequestLog()
        let (declined, requests) = keeper(status: .undetermined, log: log) { _ in false }
        await declined.requestThroughGuide(chrome)
        XCTAssertEqual(requests.withLock { $0 }, 0)

        let (refused, _) = keeper(status: .undetermined, request: .denied, log: log) { _ in true }
        await refused.requestThroughGuide(chrome)
        XCTAssertEqual(refused.deniedBundleIDs, [chrome.bundleID])
        XCTAssertTrue(refused.awaitingRequest.isEmpty, "asked and refused: only the settings pane can change it")
        let allowed = await refused.mayReadTabs(of: chrome)
        XCTAssertFalse(allowed)
    }
}

@MainActor
final class SystemMonitorTests: XCTestCase {
    func testWakeAndSpaceNotificationsReachTheHandlers() {
        let monitor = SystemEventMonitor()
        var events: [String] = []
        monitor.onWake = { events.append("wake") }
        monitor.onActiveSpaceChanged = { events.append("space") }
        monitor.onScreensChanged = { events.append("screens") }
        monitor.onSessionResigned = { events.append("resign") }
        monitor.onSessionResumed = { events.append("resume") }
        monitor.start()
        defer { monitor.stop() }

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(events, ["wake", "space", "screens", "resign", "resume"])

        monitor.stop()
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(events.count, 5)
    }

    func testAccessibilityWatchReportsBothEdges() async throws {
        let trusted = OSAllocatedUnfairLock(initialState: true)
        let watch = AccessibilityWatch(isTrusted: { trusted.withLock { $0 } }, interval: .milliseconds(10))
        var seen: [Bool] = []
        watch.onChange = { seen.append($0) }
        watch.start()
        defer { watch.stop() }

        try await Task.sleep(for: .milliseconds(40))
        trusted.withLock { $0 = false }
        try await Task.sleep(for: .milliseconds(40))
        trusted.withLock { $0 = true }
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(seen, [true, false, true])
    }
}

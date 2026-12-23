import XCTest
@testable import OpenTabScript

final class BrowserScriptParserTests: XCTestCase {
    private func window(_ fields: [ScriptValue]) -> ScriptValue { .list(fields) }
    private func strings(_ values: [String]) -> ScriptValue { .list(values.map { .text($0) }) }

    func testSafariRowsCarryIndicesTitlesAndURLs() {
        let value = ScriptValue.list([
            window([.text("36879"), .text("2"),
                    strings(["1", "2", "3"]),
                    strings(["Example Domain", "Apple", ""]),
                    strings(["https://example.com/", "https://www.apple.com/", "favorites://"])]),
        ])
        let rows = BrowserScriptParser.safariWindows(value)
        XCTAssertEqual(rows, [SafariWindowRow(windowID: "36879",
                                              activeTabIndex: 2,
                                              tabIndices: [1, 2, 3],
                                              titles: ["Example Domain", "Apple", ""],
                                              urls: ["https://example.com/", "https://www.apple.com/", "favorites://"])])
    }

    func testSafariWindowWithNoTabsIsKept() {
        let value = ScriptValue.list([
            window([.text("1"), .text("0"), .list([]), .list([]), .list([])]),
        ])
        XCTAssertEqual(BrowserScriptParser.safariWindows(value).first?.tabIndices, [])
    }

    func testMismatchedListsDropOnlyThatWindow() {
        let value = ScriptValue.list([
            window([.text("1"), .text("1"), strings(["1", "2"]), strings(["a"]), strings(["u", "v"])]),
            window([.text("2"), .text("1"), strings(["1"]), strings(["b"]), strings(["w"])]),
        ])
        XCTAssertEqual(BrowserScriptParser.safariWindows(value).map(\.windowID), ["2"])
    }

    func testMalformedTopLevelYieldsNothing() {
        XCTAssertTrue(BrowserScriptParser.safariWindows(.text("not a list")).isEmpty)
        XCTAssertTrue(BrowserScriptParser.chromiumWindows(.empty).isEmpty)
        XCTAssertTrue(BrowserScriptParser.safariWindows(.list([.text("bare")])).isEmpty)
    }

    func testChromiumRowsCarryModeAndTabIDs() {
        let value = ScriptValue.list([
            window([.text("1391121581"), .text("normal"), .text("12"),
                    strings(["1391122136", "1391122140"]),
                    strings(["Docs", "Mail"]),
                    strings(["https://docs.example/", "https://mail.example/"])]),
            window([.text("1391121538"), .text("incognito"), .text("1"),
                    strings(["9"]), strings(["Secret"]), strings(["https://private.example/"])]),
        ])
        let rows = BrowserScriptParser.chromiumWindows(value)
        XCTAssertEqual(rows.map(\.mode), ["normal", "incognito"])
        XCTAssertEqual(rows.first?.tabIDs, ["1391122136", "1391122140"])
        XCTAssertEqual(rows.first?.activeTabIndex, 12)
    }

    /// The bulk read answers one list per property; it has to mean exactly
    /// what the per-window rows mean.
    func testChromiumColumnsParseToTheSameRows() {
        let rows = ScriptValue.list([
            window([.text("11"), .text("normal"), .text("2"),
                    strings(["a", "b"]), strings(["Docs", "Mail"]), strings(["https://d.example/", "https://m.example/"])]),
            window([.text("12"), .text("incognito"), .text("1"),
                    strings(["c"]), strings(["Secret"]), strings(["https://p.example/"])]),
        ])
        let columns = ScriptValue.list([
            .text("columns"), strings(["11", "12"]), strings(["normal", "incognito"]), strings(["2", "1"]),
            .list([strings(["a", "b"]), strings(["c"])]),
            .list([strings(["Docs", "Mail"]), strings(["Secret"])]),
            .list([strings(["https://d.example/", "https://m.example/"]), strings(["https://p.example/"])]),
        ])
        XCTAssertEqual(BrowserScriptParser.chromiumWindows(columns).count, 2)
        XCTAssertEqual(BrowserScriptParser.chromiumWindows(columns), BrowserScriptParser.chromiumWindows(rows))
    }

    func testAMismatchedTabListInColumnsDropsOnlyThatWindow() {
        let columns = ScriptValue.list([
            .text("columns"), strings(["11", "12"]), strings(["normal", "normal"]), strings(["1", "1"]),
            .list([strings(["a", "b"]), strings(["c"])]),
            .list([strings(["Docs"]), strings(["Mail"])]),
            .list([strings(["u", "v"]), strings(["w"])]),
        ])
        XCTAssertEqual(BrowserScriptParser.chromiumWindows(columns).map(\.windowID), ["12"])
    }

    func testColumnsOfDifferentLengthsYieldNothing() {
        let columns = ScriptValue.list([
            .text("columns"), strings(["11", "12"]), strings(["normal"]), strings(["1", "1"]),
            .list([]), .list([]), .list([]),
        ])
        XCTAssertTrue(BrowserScriptParser.chromiumWindows(columns).isEmpty)
    }
}

import XCTest
@testable import Cove

/// ✕ Clear resume point, and the subtitle check's list while it runs.
@MainActor
final class ClearResumeTests: XCTestCase {
    private func item(_ id: String) throws -> Item {
        try JSONDecoder().decode(Item.self, from: Data(#"{"Id":"\#(id)","Name":"N","Type":"Movie"}"#.utf8))
    }

    func testJellyfinGetsThePositionAlone() {
        let b = ClearResume.body(isJellyfin: true, record: nil, ticks: 0)
        XCTAssertEqual(b?.count, 1)
        XCTAssertEqual(b?["PlaybackPositionTicks"] as? Int64, 0)
    }

    func testEmbyKeepsTheWatchedMark() {
        let record: [String: Any] = ["Played": true, "PlayCount": 2, "PlayedPercentage": 18.5, "PlaybackPositionTicks": 12_000]
        let b = ClearResume.body(isJellyfin: false, record: record, ticks: 0)
        XCTAssertEqual(b?["Played"] as? Bool, true)
        XCTAssertEqual(b?["PlayCount"] as? Int, 2)
        XCTAssertEqual(b?["PlaybackPositionTicks"] as? Int64, 0)
        XCTAssertNil(b?["PlayedPercentage"])
        XCTAssertNil(ClearResume.body(isJellyfin: false, record: nil, ticks: 0), "without the record the mark would be lost")
        XCTAssertNil(ClearResume.body(isJellyfin: false, record: [:], ticks: 0))
    }

    func testTitleLeavesContinueWatchingOnly() throws {
        let rows = [Row(title: "Continue Watching", items: [try item("a"), try item("b")], feed: .resume),
                    Row(title: "Movies", items: [try item("a")], libId: "L")]
        let n = ClearResume.removing("a", from: rows)
        XCTAssertEqual(n?[0].items.map(\.id), ["b"])
        XCTAssertEqual(n?[1].items.map(\.id), ["a"])
        XCTAssertNil(ClearResume.removing("x", from: rows))
        XCTAssertEqual(ClearResume.removing("b", from: [Row(title: "Continue Watching", items: [try item("b")], feed: .resume)])?.count, 0)
    }

    func testCheckKeepsOldRowsUntilTheirFileIsRead() {
        func row(_ i: String, _ p: SubtitleProblem = SubtitleProblem.allCases[0]) -> SubtitleCheckRow {
            SubtitleCheckRow(itemId: i, title: i, fileName: "f", problem: p)
        }
        let out = SubtitleCheck.merge([row("1"), row("2"), row("3")], read: ["1|f", "2|f"], new: [row("2")])
        XCTAssertEqual(out.map(\.itemId), ["3", "2"])
    }

    func testOldSavedCheckStillOpens() throws {
        let s = try JSONDecoder().decode(SubtitleCheckStore.Saved.self, from: Data(#"{"date":0,"checked":5,"unread":0,"rows":[]}"#.utf8))
        XCTAssertFalse(s.stopped)
    }

    func testStoppedCheckCountsOlderRows() {
        func row(_ i: String) -> SubtitleCheckRow { SubtitleCheckRow(itemId: i, title: i, fileName: "f", problem: SubtitleProblem.allCases[0]) }
        var s = SubtitleCheckStore.Saved(date: Date(), checked: 2, unread: 0, rows: [row("1"), row("2"), row("3")], seen: ["1|f", "9|f"], total: 5)
        XCTAssertEqual(s.older, 2)
        s.seen = nil
        XCTAssertEqual(s.older, 0, "a complete check has no older rows")
    }

    func testNotCalledRepairedBeforeSave() {
        XCTAssertEqual(RepairMethod.badge(nil, unsaved: true), "Backup kept")
        XCTAssertEqual(RepairMethod.badge(.wordList, unsaved: true), "Repaired with word list \u{00B7} backup kept")
    }
}

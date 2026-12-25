import XCTest
@testable import Cove

/// Playback Reporting stores the server's local time: the server works out the real start, Cove shows it on this
/// Mac's clock, and the days Stats asks for come from the same rows.
final class PlaybackStartTimeTests: XCTestCase {
    private let user = "0123456789abcdef0123456789abcdef"
    private var cet: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Berlin")!; return c }
    private func at(_ s: String) -> Int { Int(ISO8601DateFormatter().date(from: s)!.timeIntervalSince1970) }

    private func row(_ date: String, _ start: Int?) -> PRRow {
        PRRow(date: date, userId: user, itemId: "a", itemType: "Movie", itemName: "Band Camp", method: "", client: "Cove",
              device: "Mac", play: 3721, pause: nil, remote: nil, rowId: "1", start: start)
    }
    private func plays(_ r: PRRow, jf: Bool) -> [StatsPlay] {
        PlaybackReportingQuery.plays([r], isJellyfin: jf, types: ["Movie"], offsetSeconds: 3600, calendar: cet)
    }

    /// The owner's case: the server two hours, the Mac one hour ahead of UTC. 18:48 there is 17:48 here, not 19:48.
    func testStartOnThisMacsClock() {
        for jf in [true, false] {
            let p = plays(row("2026-12-25 18:48:28.1", at("2026-12-25T16:48:28Z")), jf: jf)
            let c = cet.dateComponents([.day, .hour, .minute], from: p[0].start)
            XCTAssertEqual([c.day, c.hour, c.minute], [25, 17, 48])
            XCTAssertEqual(p[0].day, "2026-12-25")
        }
    }

    func testAfterMidnightOnTheServerIsTheEveningBeforeHere() {
        for jf in [true, false] {
            XCTAssertEqual(plays(row("2026-07-02 00:30:00", at("2026-07-01T21:30:00Z")), jf: jf)[0].day, "2026-07-01")
        }
    }

    func testDecodeReadsTheStart() throws {
        func answer(_ v: String) -> Data {
            Data(#"{"colums":["rowid","DateCreated","UserId","ItemId","ItemType","ItemName","PlaybackMethod","ClientName","DeviceName","PlayDuration","StartUTC"],"results":[["1","2026-12-25 18:48:28","\#(user)","a","Movie","A","","","","100","\#(v)"]],"message":""}"#.utf8)
        }
        XCTAssertEqual(try PlaybackReportingQuery.decode(answer("1798217308"), isJellyfin: true).get()[0].start, 1_798_217_308)
        XCTAssertNil(try PlaybackReportingQuery.decode(answer(""), isJellyfin: true).get()[0].start)
    }

    func testDaysComeFromTheSameRows() {
        let p = plays(row("2026-12-26 00:30:00", at("2026-12-25T22:30:00Z")), jf: true)
        let all = [user: Dictionary(grouping: p, by: \.day)]
        func end(_ s: String) -> Date { StatsDecode.dayFormat.date(from: s)! }
        XCTAssertEqual(PlaybackReportingPlays.usage(all, days: 1, end: end("2026-12-25")), [user: ["2026-12-25": 3721]])
        XCTAssertEqual(PlaybackReportingPlays.usage(all, days: 7, end: end("2026-12-31"))[user]?.count, 1)
        XCTAssertEqual(PlaybackReportingPlays.usage(all, days: 6, end: end("2026-12-31"))[user]?.count, 0)
    }

    func testOldSavedRowsAreReadAgain() {
        var c = PRCache(server: "s", isJellyfin: true, userCount: nil, maxDate: "", lastFull: Date(), rows: [])
        XCTAssertFalse(PRCache.needsFull(c, server: "s", isJellyfin: true, userCount: nil, force: false))
        c.version = 1
        XCTAssertTrue(PRCache.needsFull(c, server: "s", isJellyfin: true, userCount: nil, force: false))
    }
}

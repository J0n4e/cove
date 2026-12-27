import XCTest
@testable import Cove

/// Watch activity: real viewings per user instead of Jellyfin's PlayCount.
final class WatchActivityCountTests: XCTestCase {
    private func p(_ hour: Double, _ sec: Int, _ user: String) -> WatchHistoryEmbyPlay {
        WatchHistoryEmbyPlay(date: Date(timeIntervalSince1970: 1_780_000_000 + hour * 3600), userId: user, seconds: sec)
    }

    func testJellyfinShowsRealViewingsOnly() {
        XCTAssertEqual(WatchActivity.countText(playCount: 52, watches: 1, jellyfin: true), "Watched 1×")
        XCTAssertNil(WatchActivity.countText(playCount: 52, watches: 0, jellyfin: true))
        XCTAssertNil(WatchActivity.countText(playCount: 52, watches: nil, jellyfin: true), "not read, or none")
    }

    func testEmbyKeepsItsCount() {
        XCTAssertEqual(WatchActivity.countText(playCount: 1, watches: nil, jellyfin: false), "1 play")
        XCTAssertEqual(WatchActivity.countText(playCount: 3, watches: nil, jellyfin: false), "3 plays")
        XCTAssertNil(WatchActivity.countText(playCount: 0, watches: nil, jellyfin: false))
    }

    func testViewingsPerUser() {
        var plays = (0..<50).map { p(Double($0) * 10, 30, "AB-1") }               // tests: nothing
        plays += [p(1000, 3000, "AB-1"), p(1001, 3000, "AB-1")]                   // one film in two parts
        plays += [p(1000, 6000, "cd2"), p(1100, 6000, "cd2"), p(1200, 600, "ef3")]
        XCTAssertEqual(WatchActivity.watchesByUser(plays, runtime: 7200), ["ab1": 1, "cd2": 2])
    }
}

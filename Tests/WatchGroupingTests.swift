import XCTest
@testable import Cove

final class WatchGroupingTests: XCTestCase {
    private func d(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    private func p(_ start: String, _ sec: Int, user: String = "u1", key: String = "") -> WatchHistoryEmbyPlay {
        WatchHistoryEmbyPlay(date: d(start), userId: user, userName: user, key: key, seconds: sec)
    }
    private let film: TimeInterval = 130 * 60

    /// The real sample: one viewing over four sittings, PlayCount 4.
    func testSpiderManSampleIsOneWatchDatedAtTheEnd() {
        let plays = [p("2026-12-01T21:41:11Z", 939), p("2026-12-01T22:11:47Z", 42),
                     p("2026-12-01T22:25:08Z", 249), p("2026-12-01T22:36:01Z", 6998)]
        let w = WatchGrouping.watches(plays.reversed()) { _ in self.film }
        XCTAssertEqual(w.count, 1)
        XCTAssertEqual(w[0].date, d("2026-12-01T22:36:01Z").addingTimeInterval(6998))
        XCTAssertEqual(w[0].seconds, 939 + 42 + 249 + 6998)
        XCTAssertEqual(WatchGrouping.groups(plays).count, 1)
    }

    func testTwoEveningsAreTwoWatches() {
        let plays = [p("2026-11-01T20:00:00Z", 7000), p("2026-11-02T20:00:00Z", 7000)]
        XCTAssertEqual(WatchGrouping.watches(plays) { _ in self.film }.count, 2)
    }

    func testShortAbandonedPlayIsNoWatch() {
        XCTAssertEqual(WatchGrouping.watches([p("2026-11-01T20:00:00Z", 600)]) { _ in self.film }.count, 0)
        // 70% boundary
        XCTAssertEqual(WatchGrouping.watches([p("2026-11-01T20:00:00Z", 5460)]) { _ in self.film }.count, 1)
        XCTAssertEqual(WatchGrouping.watches([p("2026-11-01T20:00:00Z", 5459)]) { _ in self.film }.count, 0)
    }

    func testRuntimeUnknownUsesTwentyMinutes() {
        XCTAssertEqual(WatchGrouping.watches([p("2026-11-01T20:00:00Z", 1200)]) { _ in nil }.count, 1)
        XCTAssertEqual(WatchGrouping.watches([p("2026-11-01T20:00:00Z", 1199)]) { _ in nil }.count, 0)
        XCTAssertEqual(WatchGrouping.watches([p("2026-11-01T20:00:00Z", 1199)]) { _ in 0 }.count, 0)
    }

    func testSixHourGapBoundary() {
        // first play ends 21:00; a start at exactly 03:00 merges, one second later doesn't
        let a = p("2026-11-01T20:00:00Z", 3600)
        XCTAssertEqual(WatchGrouping.groups([a, p("2026-11-02T03:00:00Z", 3600)]).count, 1)
        XCTAssertEqual(WatchGrouping.groups([a, p("2026-11-02T03:00:01Z", 3600)]).count, 2)
        // merged halves make one watch; split halves make none
        XCTAssertEqual(WatchGrouping.watches([a, p("2026-11-02T03:00:00Z", 3600)]) { _ in 6000 }.count, 1)
        XCTAssertEqual(WatchGrouping.watches([a, p("2026-11-02T03:00:01Z", 3600)]) { _ in 6000 }.count, 0)
    }

    func testPerUserSplit() {
        let plays = [p("2026-11-01T20:00:00Z", 3000, user: "a"), p("2026-11-01T20:55:00Z", 3000, user: "b")]
        XCTAssertEqual(WatchGrouping.watches(plays) { _ in 5000 }.count, 0)   // neither user alone reaches 70%
        let full = plays + [p("2026-11-01T21:00:00Z", 3000, user: "a")]
        let w = WatchGrouping.watches(full) { _ in 5000 }
        XCTAssertEqual(w.map(\.userId), ["a"])
    }

    func testEpisodesGroupedPerEpisode() {
        let plays = [p("2026-11-01T20:00:00Z", 1500, key: "s1e1"), p("2026-11-01T20:26:00Z", 300, key: "s1e2"),
                     p("2026-11-01T20:31:00Z", 1400, key: "s1e2")]
        let rt: [String: TimeInterval] = ["s1e1": 1600, "s1e2": 1600]
        let w = WatchGrouping.watches(plays) { rt[$0] }
        XCTAssertEqual(Set(w.map(\.key)), ["s1e1", "s1e2"])
        XCTAssertEqual(w.first { $0.key == "s1e2" }?.date, d("2026-11-01T20:31:00Z").addingTimeInterval(1400))
    }

    func testCreditsMarker() {
        let g = WatchGrouping.Group(plays: [p("2026-11-01T20:00:00Z", 5000)])
        XCTAssertFalse(WatchGrouping.qualifies(g, runtime: 8000))
        XCTAssertTrue(WatchGrouping.qualifies(g, runtime: 8000, creditsAt: 4900))
    }

    func testCountLabel() {
        XCTAssertEqual(WatchGrouping.jellyfinCount(watches: 2, played: true, playCount: 9).count, 2)
        let hand = WatchGrouping.jellyfinCount(watches: 0, played: true, playCount: 0)
        XCTAssertEqual(WatchHistory.infoText(hand.count, exact: hand.exact), "✓ Watched")
        let noPlugin = WatchGrouping.jellyfinCount(watches: nil, played: false, playCount: 4)
        XCTAssertEqual(WatchHistory.infoText(noPlugin.count, exact: noPlugin.exact), "✓ Watched")
        let never = WatchGrouping.jellyfinCount(watches: 0, played: false, playCount: 0)
        XCTAssertNil(WatchHistory.infoText(never.count, exact: never.exact))
        XCTAssertEqual(WatchHistory.infoText(1), "✓ Watched 1×")
    }

    func testEpisodeRuntimesDecode() {
        let json = #"{"Items":[{"ParentIndexNumber":1,"IndexNumber":2,"RunTimeTicks":26000000000},{"ParentIndexNumber":1,"IndexNumber":3}]}"#
        XCTAssertEqual(WatchGrouping.episodeRuntimes(Data(json.utf8)), ["s1e2": 2600])
        XCTAssertNil(WatchGrouping.seconds(ticks: 0))
    }
}

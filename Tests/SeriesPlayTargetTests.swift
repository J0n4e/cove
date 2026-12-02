import XCTest
@testable import Cove

/// Series Play: an episode in progress (also a re-watch of a watched one) beats Next Up; then Next Up; then the
/// first episode that isn't a special. And a watched mark on the show reloads the page's state.
@MainActor
final class SeriesPlayTargetTests: XCTestCase {
    private func ep(_ id: String, _ s: Int, _ e: Int, played: Bool = false, pos: Int64? = nil, last: String? = nil,
                    runtime: Int64 = 13_200_000_000) -> Item {
        var ud = "\"Played\":\(played)"
        if let pos { ud += ",\"PlaybackPositionTicks\":\(pos)" }
        if let last { ud += ",\"LastPlayedDate\":\"\(last)\"" }
        let json = "{\"Id\":\"\(id)\",\"Name\":\"n\(id)\",\"Type\":\"Episode\",\"ParentIndexNumber\":\(s),\"IndexNumber\":\(e),\"RunTimeTicks\":\(runtime),\"UserData\":{\(ud)}}"
        return try! JSONDecoder().decode(Item.self, from: Data(json.utf8))
    }
    private func secs(_ it: Item) -> Double {
        let t = Double(it.UserData?.PlaybackPositionTicks ?? 0) / 10_000_000
        return t > 30 ? t : 0
    }
    private func pick(_ eps: [Item], next: Item?) -> SeriesPlayTarget.Pick? {
        SeriesPlayTarget.pick(episodes: eps, nextUp: next, resumeAt: secs, isPlayed: { $0.UserData?.Played ?? false })
    }

    func testRewatchInProgressBeatsNextUp() {
        // Seinfeld: S1E2 Played=true with ~2 min saved; the server's Next Up says S1E3
        let e1 = ep("e1", 1, 1, played: true), e2 = ep("e2", 1, 2, played: true, pos: 900_000_000, last: "2026-12-01T20:14:03.1234567Z")
        let e3 = ep("e3", 1, 3)
        let p = pick([e1, e2, e3], next: e3)
        XCTAssertEqual(p?.item.Id, "e2")
        XCTAssertEqual(p?.reason, .inProgress)
        XCTAssertEqual(p?.resumeAt, 90)
        XCTAssertEqual(p.map(SeriesPlayTarget.logLine), "series play: resume S1E2 at 90s (in progress)")
    }

    func testPlainInProgress() {
        let e1 = ep("e1", 1, 1, pos: 6_000_000_000)
        let p = pick([e1, ep("e2", 1, 2)], next: e1)
        XCTAssertEqual(p?.item.Id, "e1"); XCTAssertEqual(p?.reason, .inProgress); XCTAssertEqual(p?.resumeAt, 600)
    }

    func testNoneInProgressUsesNextUp() {
        let e3 = ep("e3", 1, 3)
        let p = pick([ep("e1", 1, 1, played: true), ep("e2", 1, 2, pos: 200_000_000), e3], next: e3)   // 20 s: ignored
        XCTAssertEqual(p?.item.Id, "e3"); XCTAssertEqual(p?.reason, .nextUp)
        XCTAssertEqual(p.map(SeriesPlayTarget.logLine), "series play: next up S1E3")
    }

    func testPositionAtTheEndIsNotInProgress() {
        let e1 = ep("e1", 1, 1, played: true, pos: 600_000_000, runtime: 600_000_000)
        XCTAssertEqual(pick([e1, ep("e2", 1, 2)], next: nil)?.item.Id, "e2")
    }

    func testNothingFallsBackToFirstEpisodeSkippingSpecials() {
        let eps = [ep("sp1", 0, 1), ep("e1", 1, 1), ep("e2", 1, 2)]
        let p = pick(eps, next: nil)
        XCTAssertEqual(p?.item.Id, "e1"); XCTAssertEqual(p?.reason, .firstEpisode)
        // All watched: still the first regular episode, not the special
        let all = [ep("sp1", 0, 1, played: true), ep("e1", 1, 1, played: true)]
        XCTAssertEqual(pick(all, next: nil)?.item.Id, "e1")
        XCTAssertNil(pick([], next: nil))
    }

    func testLatestLastPlayedWins() {
        let a = ep("a", 1, 1, pos: 6_000_000_000, last: "2026-11-01T10:00:00Z")
        let b = ep("b", 2, 4, played: true, pos: 3_000_000_000, last: "2026-12-01T10:00:00.0000000Z")
        let c = ep("c", 1, 5, pos: 3_000_000_000)   // no date: oldest
        XCTAssertEqual(pick([a, b, c], next: nil)?.item.Id, "b")
        XCTAssertEqual(pick([c, a], next: nil)?.item.Id, "a")
    }

    func testLastPlayedDateFormats() {
        XCTAssertNotNil(SeriesPlayTarget.lastPlayed(ep("x", 1, 1, last: "2026-12-01T20:14:03.1234567Z")))
        XCTAssertNotNil(SeriesPlayTarget.lastPlayed(ep("x", 1, 1, last: "2026-12-01T20:14:03.000Z")))
        XCTAssertNotNil(SeriesPlayTarget.lastPlayed(ep("x", 1, 1, last: "2026-12-01T20:14:03Z")))
        XCTAssertNil(SeriesPlayTarget.lastPlayed(ep("x", 1, 1)))
    }

    // MARK: The series page

    final class Fake: DetailSource {
        var eps: [Item] = [], seasonList: [Item] = []
        var next: Item?
        var playedOverride: [String: Bool] = [:]
        var noted: [String] = []
        var openSeason: Int?
        var playing: PlayRequest?
        var episodeCalls = 0
        func full(_ id: String) async -> Full? { nil }
        func episodes(_ seriesId: String) async -> [Item] { episodeCalls += 1; return eps }
        func seasons(_ seriesId: String) async -> [Item] { seasonList }
        func nextUp(_ seriesId: String) async -> Item? { next }
        func children(_ parentId: String) async -> [Item] { [] }
        func collections(containing id: String) async -> [Item] { [] }
        func similar(_ id: String) async -> [Item] { [] }
        func isPlayed(_ it: Item) -> Bool { playedOverride[it.id] ?? it.UserData?.Played ?? false }
        func notePlayed(_ ids: [String], _ v: Bool) { noted += ids; for i in ids { playedOverride[i] = v } }
        func resumeAt(_ it: Item) -> Double {
            let t = Double(it.UserData?.PlaybackPositionTicks ?? 0) / 10_000_000
            return t > 30 ? t : 0
        }
        func play(_ it: Item) async {}
    }

    private func series() -> Item {
        try! JSONDecoder().decode(Item.self, from: Data("{\"Id\":\"show\",\"Name\":\"Show\",\"Type\":\"Series\"}".utf8))
    }

    func testDetailPagePicksTheRewatchAndShowsResume() async {
        let f = Fake()
        let e3 = ep("e3", 1, 3)
        f.eps = [ep("e1", 1, 1, played: true), ep("e2", 1, 2, played: true, pos: 900_000_000, last: "2026-12-01T20:14:03Z"), e3]
        f.next = e3
        let m = DetailModel(item: series()); m.bind(f)
        await m.load()
        XCTAssertEqual(m.playTarget?.Id, "e2")
        XCTAssertEqual(m.playLabel, "Play S1:E2")
        XCTAssertEqual(m.resumePoint, 90)
    }

    func testMarkingTheShowReloadsEpisodesAndTarget() async {
        let f = Fake()
        f.eps = [ep("e1", 1, 1, played: true), ep("e2", 1, 2, played: true)]
        let m = DetailModel(item: series()); m.bind(f)
        await m.load()
        XCTAssertEqual(m.unwatched(1), 0)
        let before = f.episodeCalls
        // The server now has everything unwatched
        f.eps = [ep("e1", 1, 1), ep("e2", 1, 2)]
        f.next = f.eps[0]
        m.playedChanged("show", false)
        XCTAssertEqual(Set(f.noted), ["e1", "e2"])
        await m.reloadSeriesState()
        XCTAssertGreaterThan(f.episodeCalls, before)
        XCTAssertEqual(m.unwatched(1), 2)
        XCTAssertEqual(m.playTarget?.Id, "e1")

        // A mark on some other item leaves the page alone
        f.noted = []
        m.playedChanged("elsewhere", true)
        XCTAssertTrue(f.noted.isEmpty)
    }
}

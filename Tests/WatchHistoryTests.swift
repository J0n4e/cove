import XCTest
@testable import Cove

final class WatchHistoryTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: Count selection
    func testCountPrefersTraktWhenConnectedAndAvailable() {
        XCTAssertEqual(WatchHistory.count(traktConnected: true, traktPlays: 4, embyPlayCount: 2, embyPlayed: true), 4)
    }

    func testCountFallsBackToServer() {
        XCTAssertEqual(WatchHistory.count(traktConnected: false, traktPlays: 4, embyPlayCount: 2, embyPlayed: true), 2)
        XCTAssertEqual(WatchHistory.count(traktConnected: true, traktPlays: 0, embyPlayCount: 3, embyPlayed: true), 3)
        XCTAssertEqual(WatchHistory.count(traktConnected: true, traktPlays: nil, embyPlayCount: 0, embyPlayed: true), 1)
        XCTAssertEqual(WatchHistory.count(traktConnected: false, traktPlays: nil, embyPlayCount: 0, embyPlayed: false), 0)
    }

    func testInfoTextOnlyWhenWatched() {
        XCTAssertNil(WatchHistory.infoText(0))
        XCTAssertEqual(WatchHistory.infoText(3), "✓ Watched 3×")
    }

    // MARK: Series text
    func testSeriesText() {
        XCTAssertEqual(WatchHistory.seriesText(watched: 34, total: 52), "34 of 52 episodes watched")
        XCTAssertEqual(WatchHistory.seriesText(watched: 1, total: 1), "1 of 1 episode watched")
        XCTAssertNil(WatchHistory.seriesText(watched: 0, total: 52))
        XCTAssertNil(WatchHistory.seriesText(watched: 3, total: 0))
        XCTAssertEqual(WatchHistory.seriesText(watched: 60, total: 52), "52 of 52 episodes watched")
    }

    // MARK: Merge (±3 h)
    func testMergeWithinThreeHours() {
        let trakt = [WatchHistoryTraktPlay(historyId: 1, date: t0)]
        let emby = [WatchHistoryEmbyPlay(date: t0.addingTimeInterval(2.5 * 3600), userId: "u1")]
        let rows = WatchHistory.merge(trakt: trakt, emby: emby, currentUserId: "u1")
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].trakt && rows[0].emby)
        XCTAssertEqual(rows[0].traktHistoryId, 1)
    }

    func testNoMergeBeyondThreeHoursAndNewestFirst() {
        let trakt = [WatchHistoryTraktPlay(historyId: 1, date: t0)]
        let emby = [WatchHistoryEmbyPlay(date: t0.addingTimeInterval(3.5 * 3600), userId: "u1")]
        let rows = WatchHistory.merge(trakt: trakt, emby: emby, currentUserId: "u1")
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows[0].emby && !rows[0].trakt)
        XCTAssertTrue(rows[1].trakt && !rows[1].emby)
    }

    func testEachPlayMergesOnceClosestFirst() {
        let trakt = [WatchHistoryTraktPlay(historyId: 1, date: t0)]
        let emby = [WatchHistoryEmbyPlay(date: t0.addingTimeInterval(7200), userId: "u1"),
                    WatchHistoryEmbyPlay(date: t0.addingTimeInterval(600), userId: "u1")]
        let rows = WatchHistory.merge(trakt: trakt, emby: emby, currentUserId: "u1")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.filter { $0.trakt && $0.emby }.count, 1)
        XCTAssertEqual(rows.first { !$0.trakt }?.date, t0.addingTimeInterval(7200))
    }

    func testOtherUsersNeverMergeAndShowTheirName() {
        let trakt = [WatchHistoryTraktPlay(historyId: 1, date: t0)]
        let emby = [WatchHistoryEmbyPlay(date: t0, userId: "u2", userName: "Anna")]
        let rows = WatchHistory.merge(trakt: trakt, emby: emby, currentUserId: "u1")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first { !$0.trakt }?.userName, "Anna")
    }

    func testDifferentEpisodesDontMerge() {
        let trakt = [WatchHistoryTraktPlay(historyId: 1, date: t0, key: "s1e1")]
        let emby = [WatchHistoryEmbyPlay(date: t0, userId: "u1", key: "s1e2")]
        XCTAssertEqual(WatchHistory.merge(trakt: trakt, emby: emby, currentUserId: "u1").count, 2)
    }

    // MARK: Delete only Trakt rows
    func testDeleteOnlyOnTraktRows() {
        let rows = WatchHistory.merge(trakt: [WatchHistoryTraktPlay(historyId: 9, date: t0)],
                                      emby: [WatchHistoryEmbyPlay(date: t0.addingTimeInterval(-86_400), userId: "u1")],
                                      currentUserId: "u1")
        XCTAssertEqual(rows.filter(\.canDelete).map(\.traktHistoryId), [9])
        XCTAssertFalse(rows.first { !$0.trakt }!.canDelete)
        XCTAssertEqual(WatchHistory.removeBody(9)["ids"] as? [Int64], [9])
    }

    // MARK: Admin toggle + fallback
    func testAllUsersToggleOnlyForAdminsWithPlaybackReporting() {
        XCTAssertTrue(WatchHistory.showsAllUsersToggle(isAdmin: true, mode: .playbackReporting))
        XCTAssertFalse(WatchHistory.showsAllUsersToggle(isAdmin: true, mode: .lastPlayedOnly))
        XCTAssertFalse(WatchHistory.showsAllUsersToggle(isAdmin: false, mode: .lastPlayedOnly))
    }

    func testFallbackSelection() {
        XCTAssertEqual(WatchHistory.mode(isAdmin: true, pluginAvailable: true), .playbackReporting)
        XCTAssertEqual(WatchHistory.mode(isAdmin: true, pluginAvailable: false), .lastPlayedOnly)
        XCTAssertEqual(WatchHistory.mode(isAdmin: false, pluginAvailable: true), .lastPlayedOnly)
        let rows = WatchHistory.merge(trakt: [], emby: [WatchHistoryEmbyPlay(date: t0, userId: "u1")],
                                      currentUserId: "u1", lastPlayedOnly: true)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].lastPlayedOnly)
    }

    func testMarkUnwatchedShownWhenPlayed() {
        XCTAssertTrue(WatchHistory.showsMarkUnwatched(WatchHistoryUserData(played: true), episodes: nil))
        XCTAssertTrue(WatchHistory.showsMarkUnwatched(WatchHistoryUserData(playCount: 2), episodes: nil))
        XCTAssertFalse(WatchHistory.showsMarkUnwatched(WatchHistoryUserData(), episodes: nil))
        XCTAssertFalse(WatchHistory.showsMarkUnwatched(WatchHistoryUserData(played: true), episodes: (0, 10)))
    }

    // MARK: Decoding / paths
    func testTraktDecoding() {
        let json = #"[{"id":123,"watched_at":"2024-05-01T20:15:00.000Z","action":"watch","type":"episode","episode":{"season":1,"number":2,"title":"Pilot"}},{"id":124,"watched_at":"2024-04-01T20:15:00.000Z","movie":{}}]"#
        let p = WatchHistory.traktPlays(Data(json.utf8))
        XCTAssertEqual(p.map(\.historyId), [123, 124])
        XCTAssertEqual(p[0].key, "s1e2")
        XCTAssertEqual(p[0].label, "S1:E2 · Pilot")
        XCTAssertEqual(WatchHistory.traktId(Data(#"[{"type":"movie","movie":{"ids":{"trakt":42}}}]"#.utf8), kind: "movie"), 42)
        XCTAssertEqual(WatchHistory.historyPath(type: "movies", traktId: 42, page: 1), "/sync/history/movies/42?limit=100&page=1")
        XCTAssertEqual(WatchHistory.traktType("Episode"), "episodes")
        XCTAssertNil(WatchHistory.traktType("BoxSet"))
    }

    func testUserDataDecoding() {
        let json = #"{"Items":[{"Id":"1","Name":"X","Type":"Movie","UserData":{"Played":true,"PlayCount":3,"LastPlayedDate":"2024-05-01T20:15:00.0000000Z"}}]}"#
        let u = WatchHistory.userData(Data(json.utf8))
        XCTAssertEqual(u?.playCount, 3)
        XCTAssertEqual(u?.played, true)
        XCTAssertNotNil(u?.lastPlayed)
    }

    func testDaysWithPlaysNewestFirstCapped() {
        XCTAssertEqual(WatchHistory.daysWithPlays(["2024-01-01": 1, "2024-01-03": 2, "2024-01-02": 0], cap: 1), ["2024-01-03"])
    }

    func testHelpTopicExists() {
        XCTAssertTrue(HelpTopics.all.contains { $0.id == "watch-history" })
    }
}

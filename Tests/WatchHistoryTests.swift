import XCTest
@testable import Cove

final class WatchHistoryTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: Source (one at a time)
    func testDefaultSourceSelection() {
        XCTAssertEqual(WatchHistory.defaultSource(traktConnected: true, stored: nil), .trakt)
        XCTAssertEqual(WatchHistory.defaultSource(traktConnected: true, stored: ""), .trakt)
        XCTAssertEqual(WatchHistory.defaultSource(traktConnected: false, stored: nil), .emby)
        XCTAssertEqual(WatchHistory.defaultSource(traktConnected: false, stored: "trakt"), .emby)
    }

    func testRememberedChoice() {
        XCTAssertEqual(WatchHistory.defaultSource(traktConnected: true, stored: "emby"), .emby)
        XCTAssertEqual(WatchHistory.defaultSource(traktConnected: true, stored: "trakt"), .trakt)
        XCTAssertEqual(WatchHistory.sourceKey, "watchHistorySource")
        XCTAssertEqual(WatchHistorySource.emby.rawValue, "emby")
    }

    func testSwitchHiddenWithoutTrakt() {
        XCTAssertTrue(WatchHistory.showsSourceSwitch(traktConnected: true))
        XCTAssertFalse(WatchHistory.showsSourceSwitch(traktConnected: false))
    }

    func testCountPerSource() {
        XCTAssertEqual(WatchHistory.count(source: .trakt, traktPlays: 4, embyPlayCount: 2, embyPlayed: true), 4)
        XCTAssertEqual(WatchHistory.count(source: .emby, traktPlays: 4, embyPlayCount: 2, embyPlayed: true), 2)
        XCTAssertEqual(WatchHistory.count(source: .emby, traktPlays: 4, embyPlayCount: 0, embyPlayed: true), 1)
        XCTAssertEqual(WatchHistory.count(source: .emby, traktPlays: 0, embyPlayCount: 0, embyPlayed: false), 0)
        XCTAssertEqual(WatchHistory.count(source: .trakt, traktPlays: 0, embyPlayCount: 3, embyPlayed: true), 0)
    }

    func testShownSourceFallsBackOnlyWhenChosenIsEmpty() {
        XCTAssertEqual(WatchHistory.shownSource(.trakt, traktConnected: true, traktCount: 2, embyCount: 5), .trakt)
        XCTAssertEqual(WatchHistory.shownSource(.trakt, traktConnected: true, traktCount: 0, embyCount: 5), .emby)
        XCTAssertEqual(WatchHistory.shownSource(.emby, traktConnected: true, traktCount: 3, embyCount: 0), .trakt)
        XCTAssertEqual(WatchHistory.shownSource(.trakt, traktConnected: false, traktCount: 3, embyCount: 0), .emby)
    }

    func testSeriesWatchedPerSource() {
        let p = [WatchHistoryTraktPlay(historyId: 1, date: t0, key: "s1e1"), WatchHistoryTraktPlay(historyId: 2, date: t0, key: "s1e1"),
                 WatchHistoryTraktPlay(historyId: 3, date: t0, key: "s1e2")]
        XCTAssertEqual(WatchHistory.seriesWatched(source: .trakt, traktPlays: p, serverWatched: 9), 2)
        XCTAssertEqual(WatchHistory.seriesWatched(source: .emby, traktPlays: p, serverWatched: 9), 9)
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

    // MARK: Per-source rows (no merging)
    func testTraktRowsNewestFirstAndDeletable() {
        let rows = WatchHistory.traktRows([WatchHistoryTraktPlay(historyId: 1, date: t0),
                                           WatchHistoryTraktPlay(historyId: 2, date: t0.addingTimeInterval(600))])
        XCTAssertEqual(rows.map(\.traktHistoryId), [2, 1])
        XCTAssertTrue(rows.allSatisfy { WatchHistory.canDelete($0, source: .trakt) })
    }

    func testEmbyRowsNeverMergeOrDelete() {
        let emby = [WatchHistoryEmbyPlay(date: t0, userId: "u1"), WatchHistoryEmbyPlay(date: t0.addingTimeInterval(60), userId: "u2", userName: "Anna")]
        let rows = WatchHistory.embyRows(emby, currentUserId: "u1")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].userName, "Anna")
        XCTAssertEqual(rows[1].userName, "")
        XCTAssertTrue(rows.allSatisfy { !WatchHistory.canDelete($0, source: .emby) && $0.traktHistoryId == nil })
    }

    func testDeleteOnlyInTraktView() {
        let r = WatchHistory.traktRows([WatchHistoryTraktPlay(historyId: 9, date: t0)])[0]
        XCTAssertTrue(WatchHistory.canDelete(r, source: .trakt))
        XCTAssertFalse(WatchHistory.canDelete(r, source: .emby))
        XCTAssertEqual(WatchHistory.removeBody(9)["ids"] as? [Int64], [9])
        XCTAssertTrue(WatchHistory.showsServerControls(.emby))
        XCTAssertFalse(WatchHistory.showsServerControls(.trakt))
    }

    func testNoMergeLogicLeft() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let s = try String(contentsOf: root.appendingPathComponent("Sources/Shared/WatchHistory.swift"), encoding: .utf8)
        XCTAssertFalse(s.contains("mergeWindow"))
        XCTAssertFalse(s.contains("func merge("))
    }

    // MARK: Pill: one click, full hit area, below
    func testPillClickToggles() {
        let now = Date()
        XCTAssertTrue(WatchHistory.pillClickOpens(isOpen: false, closedAt: nil, now: now))
        XCTAssertFalse(WatchHistory.pillClickOpens(isOpen: true, closedAt: nil, now: now))
        XCTAssertFalse(WatchHistory.pillClickOpens(isOpen: false, closedAt: now.addingTimeInterval(-0.1), now: now))
        XCTAssertTrue(WatchHistory.pillClickOpens(isOpen: false, closedAt: now.addingTimeInterval(-2), now: now))
    }

    func testPillHitAreaAndPlacement() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let s = try String(contentsOf: root.appendingPathComponent("Sources/Classic/Glass3DWatchHistory.swift"), encoding: .utf8)
        XCTAssertTrue(s.contains(".frame(minWidth: 26, minHeight: 26)"))
        XCTAssertTrue(s.contains(".contentShape(Capsule())"))
        XCTAssertTrue(s.contains("arrowEdge: .top"))
        XCTAssertTrue(s.contains("Glass3DSegmentTabs("))
        XCTAssertFalse(s.contains("onTapGesture"))
        XCTAssertGreaterThanOrEqual(WatchHistoryPanel.width, 400)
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
        let rows = WatchHistory.embyRows([WatchHistoryEmbyPlay(date: t0, userId: "u1")], currentUserId: "u1", lastPlayedOnly: true)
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

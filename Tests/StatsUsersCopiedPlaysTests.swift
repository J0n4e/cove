import XCTest
@testable import Cove

/// A user whose Playback Reporting plays were copied in from another server (owner: Larisa, 544 rows with old
/// dates, copied from Emby) must get her card on Activity → Users and count on every Stats page; the saved plays
/// re-read everything when the server's play count differs; one debug line per user.
final class StatsUsersCopiedPlaysTests: XCTestCase {
    let jonae = "5e005a5f36204d9cbc5a68a074b6ea7c"
    let larisa = "7a7832297a404c5895c2d83c51f2c793"
    static let cols = #"["rowid","DateCreated","UserId","ItemId","ItemType","ItemName","PlaybackMethod","ClientName","DeviceName","PlayDuration"]"#

    private func answer(_ rows: [[String]]) -> String {
        let r = rows.map { "[" + $0.map { "\"\($0)\"" }.joined(separator: ",") + "]" }.joined(separator: ",")
        return #"{"colums":"# + Self.cols + #","results":["# + r + #"],"message":""}"#
    }

    /// jonae's own play, then Larisa's copied rows: old dates, Emby client, one numeric Emby ItemId, a 30 s one.
    private var jonaeRows: [[String]] {
        [["1", "2024-10-30 02:33:33.3686366Z", jonae, "710561bc02ba2776bf01dfb20f525308", "Movie", "A", "DirectPlay", "Cove", "Mac", "2013"]]
    }
    private var larisaRows: [[String]] {
        [["7417", "2024-11-06 08:12:14.7201211Z", larisa, "38d8cea1a4896c80ae6266f6cff8530a", "Movie", "B", "DirectStream", "Emby for LG", "LG Smart TV (43NANO773PA)", "2165"],
         ["7418", "2024-11-06 08:54:18.2132977Z", larisa, "73336", "Episode", "Show - s1e1 - Pilot", "DirectStream", "Emby for LG", "LG Smart TV (43NANO773PA)", "687"],
         ["7960", "2026-09-06 15:15:49.7794566Z", larisa, "141076b6582864eb6fb94be56cf1dca0", "Movie", "C", "Transcode (v:direct a:direct)", "Emby for LG", "LG Smart TV (43NANO773PA)", "30"]]
    }

    // MARK: The mapping itself keeps her plays (the cause was elsewhere)

    func testLarisaShapedRowsMapToHerDaysAndCard() throws {
        let rows = try PlaybackReportingQuery.decode(Data(answer(jonaeRows + larisaRows).utf8), isJellyfin: true).get()
        XCTAssertEqual(PlaybackReportingQuery.rowsPerUser(rows), [jonae: 1, larisa: 3])
        let plays = PlaybackReportingQuery.plays(rows, isJellyfin: true, types: ["Movie", "Episode"], offsetSeconds: 3600)
        let byUser = Dictionary(grouping: plays, by: \.userId).mapValues { Dictionary(grouping: $0, by: \.day) }
        // the days PlayActivity lists for her (same timezone offset) find her plays, numeric item id included
        let usage = StatsDecode.activityAll(Data(#"[{"user_id":"\#(jonae)","user_usage":{"2024-10-30":2013}},{"user_id":"labels_user","user_usage":{}},{"user_id":"\#(larisa)","user_name":"Larisa","user_usage":{"2024-11-06":2852,"2026-09-06":0}}]"#.utf8))
        let days = StatsAggregate.activeDays(usage[StatsDecode.norm("7A783229-7A40-4C58-95C2-D83C51F2C793")] ?? [:])
        XCTAssertEqual(days, ["2024-11-06"])
        let hers = days.flatMap { byUser[larisa]?[$0] ?? [] }
        XCTAssertEqual(hers.count, 2)                       // the 30 s play left out, as the per-day path does
        XCTAssertEqual(Set(hers.map(\.itemId)), ["38d8cea1a4896c80ae6266f6cff8530a", "73336"])
        XCTAssertEqual(Set(hers.map(\.id)), ["2024-11-06-7417", "2024-11-06-7418"])   // no clash with jonae's ids
        let card = StatsUsersAggregate.summary(StatsServerUser(id: larisa, name: "Larisa", lastActivity: nil, imageTag: nil), plays: hers)
        XCTAssertEqual(card.plays, 2)
        XCTAssertEqual(StatsUsersAggregate.withPlays([card]).map(\.name), ["Larisa"])
    }

    // MARK: Root cause: the open page never recomputed after the saved plays changed

    @MainActor
    func testUpdatedSavedPlaysBumpTheStatsRevision() async throws {
        let m = StatsModel()
        let before = m.dataRevision
        NotificationCenter.default.post(name: PlaybackReportingStore.updated, object: "https://test.invalid")
        for _ in 0..<100 where m.dataRevision == before { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(m.dataRevision, before + 1)
        XCTAssertNil(m.usersRange); XCTAssertNil(m.allPlaysRange); XCTAssertNil(m.graphsRange); XCTAssertNil(m.librariesRange)
    }

    func testEveryStatsPageReloadsOnTheRevision() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Stats")
        for (file, call) in [("StatsUsers.swift", "loadUsers()"), ("StatsUsers.swift", "loadUserOverview()"),
                             ("StatsGraphs.swift", "loadGraphs()"), ("StatsOverview.swift", "loadOverview()"),
                             ("StatsLibraries.swift", "loadLibraries(emby)"), ("StatsHistory.swift", "hist.load(model, emby, force: true)")] {
            let s = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            let line = s.split(separator: "\n").first { ($0.contains("await model.\(call)") || $0.contains("await \(call)")) && $0.contains(".task(") }
            XCTAssertNotNil(line, "\(file) \(call)")
            XCTAssertTrue(line?.contains("model.dataRevision") == true, "\(file): \(line ?? "")")
        }
    }

    // MARK: Count check → full reload

    func testCountDecodeAndMismatchRule() {
        XCTAssertEqual(PlaybackReportingQuery.countSQL, "SELECT COUNT(*) FROM PlaybackActivity")
        XCTAssertEqual(PlaybackReportingQuery.decodeCount(Data(#"{"colums":["COUNT(*)"],"results":[["7960"]],"message":""}"#.utf8)), 7960)
        XCTAssertEqual(PlaybackReportingQuery.decodeCount(Data(#"{"colums":["COUNT(*)"],"results":[[12]]}"#.utf8)), 12)
        XCTAssertNil(PlaybackReportingQuery.decodeCount(Data(#"{"colums":[],"results":[],"message":"Error"}"#.utf8)))
        XCTAssertNil(PlaybackReportingQuery.decodeCount(Data("nope".utf8)))
        var c = PRCache(server: "s", isJellyfin: true, userCount: 2, maxDate: "", lastFull: Date(), rows: [])
        c.rows = (try? PlaybackReportingQuery.decode(Data(answer(jonaeRows).utf8), isJellyfin: true).get()) ?? []
        XCTAssertTrue(PRCache.countMismatch(server: 4, cache: c))
        XCTAssertFalse(PRCache.countMismatch(server: 1, cache: c))
        c.duplicates = 1                                     // a duplicate row on the server is not a mismatch
        XCTAssertFalse(PRCache.countMismatch(server: 2, cache: c))
        XCTAssertEqual(PRCache.mismatchLog(server: 7960, cache: 7416), "stats: count mismatch (server 7960, cache 7416) -> full reload")
    }

    func testOldCacheFileWithoutDuplicatesStillReads() throws {
        let json = #"{"version":1,"server":"https://s","isJellyfin":true,"maxDate":"","lastFull":0,"rows":[]}"#
        let c = try JSONDecoder().decode(PRCache.self, from: Data(json.utf8))
        XCTAssertNil(c.duplicates)
    }

    /// The cache has only jonae (read before Larisa's rows were copied in with OLD dates); the incremental read
    /// can't see them, the count can: one full read then holds both.
    @MainActor
    func testCountMismatchAfterIncrementalReadsEverythingAgain() async {
        let server = "https://pr-count-\(UUID().uuidString.prefix(8)).invalid"
        let store = PlaybackReportingStore()
        defer { store.removeServer(server) }
        let log = SQLLog()
        let first = answer(jonaeRows), later = answer(jonaeRows + larisaRows)
        let empty = #"{"colums":[],"results":[],"message":"Query executed, no data returned."}"#
        let post: StatsPost = { _, body in
            let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            let sql = o?["CustomQueryString"] as? String ?? ""
            let fulls = await log.add(sql)
            if sql.contains("COUNT(*)") { return (Data(#"{"colums":["COUNT(*)"],"results":[["4"]],"message":""}"#.utf8), 200) }
            if sql.contains("WHERE") { return (Data(empty.utf8), 200) }
            return (Data((fulls <= 1 ? first : later).utf8), 200)
        }
        let c = PlaybackReportingStore.Context(server: server, sessionKey: server + "|u", isJellyfin: true, post: post, userCount: 2)
        let a = await store.rows(c)
        XCTAssertEqual(a?.rows.count, 1)
        store.markStale(server: server)
        let stale = await store.rows(c)                      // the cache at once, a newer read in the background
        XCTAssertEqual(stale?.rows.count, 1)
        await store.settle(server: server)
        let b = await store.rows(c)
        XCTAssertEqual(b?.rows.count, 4)
        XCTAssertEqual(Set(b?.rows.map(\.userId) ?? []), [jonae, larisa])
        let all = await log.all
        XCTAssertEqual(all.count, 4)
        XCTAssertFalse(all[0].contains("WHERE"))
        XCTAssertTrue(all[1].contains("WHERE"))
        XCTAssertEqual(all[2], PlaybackReportingQuery.countSQL)
        XCTAssertFalse(all[3].contains("WHERE"))
    }

    @MainActor
    func testMatchingCountKeepsTheIncrementalRead() async {
        let server = "https://pr-count-\(UUID().uuidString.prefix(8)).invalid"
        let store = PlaybackReportingStore()
        defer { store.removeServer(server) }
        let log = SQLLog()
        let full = answer(jonaeRows)
        let empty = #"{"colums":[],"results":[],"message":"Query executed, no data returned."}"#
        let post: StatsPost = { _, body in
            let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            let sql = o?["CustomQueryString"] as? String ?? ""
            _ = await log.add(sql)
            if sql.contains("COUNT(*)") { return (Data(#"{"colums":["COUNT(*)"],"results":[["1"]],"message":""}"#.utf8), 200) }
            return (Data((sql.contains("WHERE") ? empty : full).utf8), 200)
        }
        let c = PlaybackReportingStore.Context(server: server, sessionKey: server + "|u", isJellyfin: true, post: post, userCount: 2)
        _ = await store.rows(c)
        store.markStale(server: server)
        _ = await store.rows(c)
        await store.settle(server: server)
        let all = await log.all
        XCTAssertEqual(all.count, 3)                         // full, newer rows, count: no second full read
        XCTAssertEqual(all[2], PlaybackReportingQuery.countSQL)
    }

    // MARK: Debug log

    func testPerUserLogLine() {
        XCTAssertEqual(StatsUsersAggregate.logLine(name: "Larisa", rows: 544, plays: 389, days: 69),
                       "stats users: Larisa 544 rows -> 389 plays (69 days)")
        XCTAssertEqual(StatsUsersAggregate.logLine(name: "jonae", rows: nil, plays: 0, days: 0),
                       "stats users: jonae - rows -> 0 plays (0 days)")
    }
}

/// SQL sent, in order; `add` returns how many full reads (no WHERE, no COUNT) were sent so far.
private actor SQLLog {
    var all: [String] = []
    func add(_ s: String) -> Int {
        all.append(s)
        return all.filter { !$0.contains("WHERE") && !$0.contains("COUNT(*)") }.count
    }
}

import XCTest
@testable import Cove

/// Playback Reporting in one request: the SQL builder, decoding both plugins' answers, the mapping matching the
/// per-day path (same plays, same Insights numbers), the fallback choice and the incremental cache.
final class PlaybackReportingQueryTests: XCTestCase {
    let u1 = "0123456789abcdef0123456789abcdef"
    let u2 = "fedcba9876543210fedcba9876543210"

    // MARK: SQL builder

    func testSQLFixedColumnsEmbyAndJellyfin() throws {
        XCTAssertEqual(try PlaybackReportingQuery.sql(isJellyfin: false),
                       "SELECT rowid, DateCreated, UserId, ItemId, ItemType, ItemName, PlaybackMethod, ClientName, DeviceName, PlayDuration, PauseDuration, RemoteAddress, strftime('%s', replace(DateCreated, 'Z', ''), 'utc') AS StartUTC FROM PlaybackActivity ORDER BY DateCreated")
        XCTAssertEqual(try PlaybackReportingQuery.sql(isJellyfin: true),
                       "SELECT rowid, DateCreated, UserId, ItemId, ItemType, ItemName, PlaybackMethod, ClientName, DeviceName, PlayDuration, strftime('%s', replace(DateCreated, 'Z', ''), 'utc') AS StartUTC FROM PlaybackActivity ORDER BY DateCreated")
    }

    func testSQLDateFormatIsUTC() throws {
        let d = Date(timeIntervalSince1970: 1_764_541_473)   // 2025-11-30 22:24:33 UTC
        XCTAssertEqual(PlaybackReportingQuery.sqlDate(d), "2025-11-30 22:24:33")
        let s = try PlaybackReportingQuery.sql(isJellyfin: true, since: d)
        XCTAssertTrue(s.contains(" WHERE DateCreated >= '2025-11-30 22:24:33' ORDER BY DateCreated"), s)
    }

    func testSQLUserIdNormalisedAndValidated() throws {
        let s = try PlaybackReportingQuery.sql(isJellyfin: false, since: Date(timeIntervalSince1970: 0),
                                               userId: "01234567-89AB-CDEF-0123-456789ABCDEF")
        XCTAssertTrue(s.hasSuffix("WHERE DateCreated >= '1970-01-01 00:00:00' AND UserId = '\(u1)' ORDER BY DateCreated"), s)
        XCTAssertEqual(PlaybackReportingQuery.validUserId(u1), u1)
    }

    func testSQLRejectsInjection() {
        for bad in ["x' OR '1'='1", "\(u1)'; DROP TABLE PlaybackActivity; --", String(u1.dropLast()),
                    String(repeating: "g", count: 32), "", "０123456789abcdef0123456789abcde"] {
            XCTAssertThrowsError(try PlaybackReportingQuery.sql(isJellyfin: true, userId: bad), bad)
            XCTAssertNil(PlaybackReportingQuery.validUserId(bad))
        }
    }

    func testSQLHasNoQuoteOutsideCoveValues() throws {
        let s = try PlaybackReportingQuery.sql(isJellyfin: false, since: Date(), userId: u2)
        XCTAssertEqual(s.filter { $0 == "'" }.count, 12)   // 8 of them in the fixed start column
        XCTAssertFalse(s.contains(";")); XCTAssertFalse(s.contains("--"))
        XCTAssertTrue(s.hasPrefix("SELECT "))
    }

    func testBody() throws {
        let o = try JSONSerialization.jsonObject(with: PlaybackReportingQuery.body("SELECT 1")) as? [String: Any]
        XCTAssertEqual(o?["CustomQueryString"] as? String, "SELECT 1")
        XCTAssertEqual(o?["ReplaceUserId"] as? Bool, false)
    }

    // MARK: Decoding

    let embyAnswer = """
    {"colums":["rowid","DateCreated","UserId","ItemId","ItemType","ItemName","PlaybackMethod","ClientName","DeviceName","PlayDuration","PauseDuration","RemoteAddress","TranscodeReasons"],
     "results":[["17","2026-11-30 22:34:33.4432858","0123456789ABCDEF0123456789ABCDEF","12345","Movie","The Matrix","DirectPlay","Cove","MacBook","7300","100","10.0.0.2",""]],
     "message":""}
    """
    let jellyAnswer = """
    {"colums":["rowid","DateCreated","UserId","ItemId","ItemType","ItemName","PlaybackMethod","ClientName","DeviceName","PlayDuration"],
     "results":[["5","2026-11-30 22:34:33.4432858Z","fedcba9876543210fedcba9876543210","a1b2c3","Episode","Severance - s1e2 - Half Loop","Transcode (v:h264 a:aac)","Jellyfin Web","Firefox","3000"]],
     "message":""}
    """

    func testDecodeEmbyWithExtraColumns() throws {
        let rows = try PlaybackReportingQuery.decode(Data(embyAnswer.utf8), isJellyfin: false).get()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].userId, u1)
        XCTAssertEqual(rows[0].play, 7300); XCTAssertEqual(rows[0].pause, 100)
        XCTAssertEqual(rows[0].remote, "10.0.0.2"); XCTAssertEqual(rows[0].rowId, "17")
    }

    func testDecodeJellyfinWithZ() throws {
        let rows = try PlaybackReportingQuery.decode(Data(jellyAnswer.utf8), isJellyfin: true).get()
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows[0].pause); XCTAssertNil(rows[0].remote)
        XCTAssertEqual(PlaybackReportingQuery.instant(rows[0].date),
                       PlaybackReportingQuery.instant("2026-11-30 22:34:33.4432858"))
        XCTAssertEqual(PlaybackReportingQuery.instant("2026-11-30T22:34:33Z"),
                       PlaybackReportingQuery.instant("2026-11-30 22:34:33"))
        XCTAssertNil(PlaybackReportingQuery.instant("yesterday"))
    }

    func testDecodeFailures() {
        func f(_ s: String, jf: Bool = true) -> PRFailure? {
            if case .failure(let e) = PlaybackReportingQuery.decode(Data(s.utf8), isJellyfin: jf) { return e }
            return nil
        }
        XCTAssertEqual(f("<html>nope</html>"), .decode)
        XCTAssertEqual(f(#"{"colums":[],"results":[],"message":"Error Running Query</br>no such column: Foo"}"#),
                       .message("Error Running Query</br>no such column: Foo"))
        XCTAssertEqual(f(#"{"colums":["DateCreated","UserId"],"results":[["2026-01-01 00:00:00","x"]],"message":""}"#),
                       .missingColumns(["itemid", "itemtype", "itemname", "playbackmethod", "clientname", "devicename", "playduration"]))
        // Emby needs PauseDuration (GetItems reports PlayDuration − PauseDuration)
        let noPause = jellyAnswer
        XCTAssertEqual(f(noPause, jf: false), .missingColumns(["pauseduration"]))
        // No rows: no columns + "Query executed, no data returned."
        XCTAssertEqual(try PlaybackReportingQuery.decode(Data(#"{"colums":[],"results":[],"message":"Query executed, no data returned.</br>Number of rows effected : 0"}"#.utf8), isJellyfin: true).get(), [])
    }

    // MARK: Mapping = the per-day path

    /// What the plugin's GetItems would answer for that user and day (same rules as its SQL), for comparison.
    private func getItems(_ rows: [PRRow], day: String, user: String, jf: Bool, types: Set<String>, offset: Int) -> Data {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let jfTime = DateFormatter(); jfTime.locale = Locale(identifier: "en_US_POSIX"); jfTime.timeZone = TimeZone(identifier: "UTC")
        jfTime.dateFormat = "h:mm a"
        let embyTime = DateFormatter(); embyTime.locale = Locale(identifier: "en_US_POSIX"); embyTime.dateFormat = "HH:mm"
        let dayF = DateFormatter(); dayF.locale = Locale(identifier: "en_US_POSIX"); dayF.timeZone = TimeZone(identifier: "UTC")
        dayF.dateFormat = "yyyy-MM-dd"
        var out: [[String: Any]] = []
        for r in rows where r.userId == user && types.contains(r.itemType) {
            let at = PlaybackReportingQuery.instant(r.date)!
            let rowDay = jf ? dayF.string(from: at.addingTimeInterval(TimeInterval(offset))) : String(r.date.prefix(10))
            guard rowDay == day else { continue }
            out.append(["Time": jf ? jfTime.string(from: at.addingTimeInterval(TimeInterval(offset))) : embyTime.string(from: at),
                        "Id": r.itemId, "Name": r.itemName, "Type": r.itemType, "Client": r.client, "Method": r.method,
                        "Device": r.device, "Duration": String(jf ? r.play : r.play - (r.pause ?? 0)),
                        "RowId": r.rowId ?? "", "RemoteAddress": jf ? "" : (r.remote ?? "")])
        }
        let json: Any = jf ? out : ["user_name": "x", "user_id": user, "activity": out]
        return try! JSONSerialization.data(withJSONObject: json)
    }

    private func sample(jf: Bool) -> [PRRow] {
        func r(_ id: String, _ date: String, _ u: String, _ item: String, _ type: String, _ name: String, _ play: Int, _ pause: Int = 0) -> PRRow {
            PRRow(date: date + (jf ? "Z" : ""), userId: u, itemId: item, itemType: type, itemName: name, method: "DirectPlay",
                  client: "Cove", device: "Mac", play: play, pause: jf ? nil : pause, remote: jf ? nil : "10.0.0.2", rowId: id)
        }
        return [
            r("1", "2026-11-10 20:05:00.1234567", u1, "12345", "Movie", "The Matrix", 7300, 100),
            r("2", "2026-11-10 21:10:00.0000000", u1, "999", "Movie", "Trailer", 30),
            r("3", "2026-11-10 23:30:00.0000000", u2, "a1", "Episode", "Severance - s1e2 - Half Loop", 3000),
            r("4", "2026-11-11 08:00:00.0000000", u2, "a2", "Episode", "Severance - s1e3 - In Perpetuity", 2900, 200),
            r("5", "2026-11-11 09:00:00.0000000", u1, "b1", "Book", "Not played media", 4000),
            r("6", "2026-11-12 00:20:00.0000000", u1, "12345", "Movie", "The Matrix", 1800),
            r("7", "2026-11-12 14:00:00.0000000", u2, "c1", "Audio", "", 240),
        ]
    }

    private func equivalence(jf: Bool) {
        let rows = sample(jf: jf), types: Set<String> = ["Movie", "Episode", "Audio"], offset = 3600
        let one = PlaybackReportingQuery.plays(rows, isJellyfin: jf, types: types, offsetSeconds: offset)
        let days = Set(one.map(\.day)).union(["2026-11-09", "2026-11-10", "2026-11-11", "2026-11-12", "2026-11-13"])
        var perDay: [StatsPlay] = []
        for u in [u1, u2] {
            for d in days {
                perDay += StatsAggregate.filtered(StatsDecode.dayPlays(getItems(rows, day: d, user: u, jf: jf, types: types, offset: offset), day: d))
            }
        }
        let a = one.map { p -> StatsPlay in var p = p; p.userId = ""; return p }.sorted { $0.id < $1.id }
        let b = perDay.sorted { $0.id < $1.id }
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.count, 5)   // trailer (30 s) and the Book left out
        XCTAssertEqual(Insights.data(current: a, previous: [], hasPrevious: false, genres: [:]),
                       Insights.data(current: b, previous: [], hasPrevious: false, genres: [:]))
        XCTAssertEqual(YearAggregate.review(a, year: 2026, genres: [:]), YearAggregate.review(b, year: 2026, genres: [:]))
        XCTAssertEqual(Set(one.map(\.userId)), [u1, u2])
    }

    func testMappingMatchesPerDayEmby() {
        equivalence(jf: false)
        let p = PlaybackReportingQuery.plays(sample(jf: false), isJellyfin: false, types: ["Movie"])
        XCTAssertEqual(p.first?.seconds, 7200)          // PlayDuration − PauseDuration
        XCTAssertEqual(p.first?.day, "2026-11-10")      // DateCreated's own date, like GetItems
        XCTAssertEqual(p.first?.id, "2026-11-10-1")
        XCTAssertEqual(p.first?.remoteAddress, "10.0.0.2")
    }

    func testMappingMatchesPerDayJellyfin() {
        equivalence(jf: true)
        // 23:30 UTC with +1 h is the next day, as Jellyfin's per-day request with that offset
        let p = PlaybackReportingQuery.plays(sample(jf: true), isJellyfin: true, types: ["Episode"], offsetSeconds: 3600)
        XCTAssertEqual(p.first?.day, "2026-11-11")
        XCTAssertEqual(p.first?.remoteAddress, "")
    }

    func testEmbyIgnoreSmallerThan() {
        let rows = sample(jf: false)
        let all = PlaybackReportingQuery.plays(rows, isJellyfin: false, types: ["Movie", "Episode"])
        let some = PlaybackReportingQuery.plays(rows, isJellyfin: false, types: ["Movie", "Episode"], ignoreSmallerThan: 2700)
        XCTAssertEqual(all.count, 4)
        XCTAssertEqual(some.map(\.id).sorted(), ["2026-11-10-1", "2026-11-10-3"])
        XCTAssertEqual(PlaybackReportingQuery.ignoreSmallerThan(Data(#"{"IgnoreSmallerThan":"90"}"#.utf8)), 90)
        XCTAssertEqual(PlaybackReportingQuery.typeSet("Movie, Episode,,Audio"), ["Movie", "Episode", "Audio"])
    }

    // MARK: Fallback choice

    func testFallbackChoice() {
        XCTAssertTrue(PRPathChoice.use(isAdmin: true, available: true, rememberedFailure: nil))
        XCTAssertTrue(PRPathChoice.use(isAdmin: nil, available: true, rememberedFailure: nil))
        XCTAssertFalse(PRPathChoice.use(isAdmin: false, available: true, rememberedFailure: nil))
        XCTAssertFalse(PRPathChoice.use(isAdmin: true, available: false, rememberedFailure: nil))
        XCTAssertFalse(PRPathChoice.use(isAdmin: true, available: true, rememberedFailure: "HTTP 404"))
        for f in [PRFailure.notAdmin, .status(404), .status(500), .message("Error"), .decode, .missingColumns(["x"])] {
            XCTAssertTrue(f.isPermanent, f.reason)
        }
        XCTAssertFalse(PRFailure.noAnswer.isPermanent)
    }

    @MainActor
    func testStoreRemembersFailureAndSkipsTheCall() async {
        let store = PlaybackReportingStore()
        let calls = Counter()
        let post: StatsPost = { _, _ in await calls.inc(); return (Data(), 403) }
        let c = PlaybackReportingStore.Context(server: "https://pr-test.invalid", sessionKey: "pr-test|u", isJellyfin: true,
                                               post: post, userCount: nil)
        let first = await store.rows(c)
        XCTAssertNil(first)
        XCTAssertEqual(store.failure("pr-test|u"), "not admin")
        let second = await store.rows(c)
        XCTAssertNil(second)
        let n = await calls.n
        XCTAssertEqual(n, 1)
    }

    @MainActor
    func testStoreFullReadThenRefresh() async {
        let server = "https://pr-test-\(UUID().uuidString.prefix(8)).invalid"
        let store = PlaybackReportingStore()
        defer { store.removeServer(server) }
        let sqls = Recorder()
        let answers = [jellyAnswer, #"{"colums":[],"results":[],"message":"Query executed, no data returned."}"#]
        let post: StatsPost = { _, body in
            let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            let i = await sqls.add(o?["CustomQueryString"] as? String ?? "")
            return (Data(answers[min(i, answers.count - 1)].utf8), 200)
        }
        let c = PlaybackReportingStore.Context(server: server, sessionKey: server + "|u", isJellyfin: true, post: post, userCount: 3)
        let full = await store.rows(c)
        XCTAssertEqual(full?.rows.count, 1)
        store.invalidate(server: server)   // Refresh: a full read again
        _ = await store.rows(c)
        let all = await sqls.all
        XCTAssertEqual(all.count, 2)
        XCTAssertFalse(all[0].contains("WHERE"))
        XCTAssertFalse(all[1].contains("WHERE"))
    }

    // MARK: Cache merge

    private func row(_ date: String, _ item: String, play: Int, user: String? = nil) -> PRRow {
        PRRow(date: date, userId: user ?? u1, itemId: item, itemType: "Movie", itemName: item, method: "", client: "",
              device: "", play: play, pause: nil, remote: nil, rowId: nil)
    }

    func testMergeDedupesAndNewerWins() {
        let old = [row("2026-11-10 20:00:00", "a", play: 100), row("2026-11-09 20:00:00", "b", play: 50)]
        let new = [row("2026-11-10 20:00:00", "A", play: 5000), row("2026-11-11 20:00:00", "c", play: 70)]
        let m = PRCache.merge(old, new)
        XCTAssertEqual(m.map(\.itemId), ["b", "A", "c"])   // same play (ids compared without case), oldest first
        XCTAssertEqual(m[1].play, 5000)
        XCTAssertEqual(PRCache.added(old: old, merged: m), 1)
        XCTAssertEqual(PRCache.maxDate(m), "2026-11-11 20:00:00")
        // the same play twice in one answer, another user at the same time stays separate
        XCTAssertEqual(PRCache.merge([], [old[0], old[0], row("2026-11-10 20:00:00", "a", play: 1, user: u2)]).count, 2)
    }

    func testIncrementalSinceAndFullRules() {
        let now = Date()
        let c = PRCache(server: "https://s", isJellyfin: false, userCount: 12, maxDate: "2026-11-30 22:34:33.4432858",
                        lastFull: now, rows: [row("2026-11-30 22:34:33.4432858", "a", play: 1)])
        XCTAssertEqual(PRCache.since(c).map(PlaybackReportingQuery.sqlDate), "2026-11-29 22:34:33")
        XCTAssertFalse(PRCache.needsFull(c, server: "https://S", isJellyfin: false, userCount: 12, force: false, now: now))
        XCTAssertFalse(PRCache.needsFull(c, server: "https://s", isJellyfin: false, userCount: nil, force: false, now: now))
        XCTAssertTrue(PRCache.needsFull(nil, server: "https://s", isJellyfin: false, userCount: 12, force: false, now: now))
        XCTAssertTrue(PRCache.needsFull(c, server: "https://s", isJellyfin: false, userCount: 12, force: true, now: now))
        XCTAssertTrue(PRCache.needsFull(c, server: "https://s", isJellyfin: false, userCount: 13, force: false, now: now))
        XCTAssertTrue(PRCache.needsFull(c, server: "https://other", isJellyfin: false, userCount: 12, force: false, now: now))
        XCTAssertTrue(PRCache.needsFull(c, server: "https://s", isJellyfin: true, userCount: 12, force: false, now: now))
        XCTAssertTrue(PRCache.needsFull(c, server: "https://s", isJellyfin: false, userCount: 12, force: false,
                                        now: now.addingTimeInterval(PRCache.fullAge + 1)))
    }

    func testCacheFileRoundTripAndName() throws {
        let c = PRCache(server: "https://s", isJellyfin: true, userCount: 2, maxDate: "2026-11-30 22:34:33Z",
                        lastFull: Date(timeIntervalSince1970: 1000), rows: [row("2026-11-30 22:34:33Z", "a", play: 61)])
        let back = try JSONDecoder().decode(PRCache.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back, c)
        let n = PRCache.fileName(server: "https://S")
        XCTAssertEqual(n, PRCache.fileName(server: "https://s"))
        XCTAssertTrue(n.hasSuffix(".json")); XCTAssertEqual(n.count, 37)
        XCTAssertNotEqual(n, PRCache.fileName(server: "https://t"))
    }
}

private actor Counter { var n = 0; func inc() { n += 1 } }
private actor Recorder {
    var all: [String] = []
    func add(_ s: String) -> Int { all.append(s); return all.count - 1 }
}

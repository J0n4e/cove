import XCTest
@testable import Cove

/// Home's taste recommendations (Sources/Shared/Taste): signal weights incl. early stops and recency, the scorer's
/// exclusions, the diversity cap, the signal threshold, reset and per-user separation. Pure fakes, no network.
final class TasteRecommendationsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func daysAgo(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }
    private func finished(_ d: Double = 0) -> TastePlay { TastePlay(date: daysAgo(d), fraction: 1, seconds: 6000, finished: true) }
    private func movie(_ id: String, _ plays: [TastePlay], fav: Bool = false) -> TasteSubject {
        TasteSubject(id: id, name: "Film \(id)", plays: plays, favourite: fav)
    }
    private func facts(_ id: String, _ genres: [String], people: [TastePersonRef] = []) -> TasteFacts {
        TasteFacts(id: id, name: id, genres: genres, people: people)
    }
    private func cand(_ id: String, _ genres: [String], played: Bool = false, progress: Bool = false,
                      lib: String? = nil, coll: String? = nil) -> TasteCandidate {
        TasteCandidate(facts: facts(id, genres), played: played, inProgress: progress, libraryId: lib, collectionId: coll)
    }
    /// A profile with `n` finished Drama films (and nothing else).
    private func dramaProfile(_ n: Int) -> HomeTasteProfile {
        let subs = (0..<n).map { (i: Int) in movie("w\(i)", [finished()]) }
        var f: [String: TasteFacts] = [:]
        for s in subs { f[s.id] = facts(s.id, ["Drama"]) }
        return TasteBuilder.build(subs, facts: f, now: now)
    }
    private func item(_ id: String) -> Item {
        try! JSONDecoder().decode(Item.self, from: Data("{\"Id\":\"\(id)\",\"Name\":\"Film \(id)\",\"Type\":\"Movie\"}".utf8))
    }

    // MARK: Signals

    func testSignalWeights() {
        XCTAssertEqual(TasteSignal.value(movie("a", [finished()]), now: now), 3, accuracy: 1e-9)
        XCTAssertEqual(TasteSignal.value(movie("a", [TastePlay(date: now, fraction: 0.6, seconds: 3600, finished: false)]), now: now), 2, accuracy: 1e-9)
        XCTAssertEqual(TasteSignal.value(movie("a", [], fav: true), now: now), 3, accuracy: 1e-9)
        // Rewatch: first finish +3, every further one +1
        XCTAssertEqual(TasteSignal.value(movie("a", [finished(), finished(), finished()]), now: now), 5, accuracy: 1e-9)
        // Between 15 % and 50 %: neutral
        XCTAssertEqual(TasteSignal.value(movie("a", [TastePlay(date: now, fraction: 0.3, seconds: 1800, finished: false)]), now: now), 0, accuracy: 1e-9)
    }

    func testEarlyStopIsNegative() {
        let early = TastePlay(date: now, fraction: 0.1, seconds: 600, finished: false)
        XCTAssertTrue(TasteSignal.isEarlyStop(early))
        XCTAssertEqual(TasteSignal.value(movie("a", [early]), now: now), -2, accuracy: 1e-9)
        // Under 15 % but past 20 minutes (a long film): not an early stop
        XCTAssertFalse(TasteSignal.isEarlyStop(TastePlay(date: now, fraction: 0.12, seconds: 1500, finished: false)))
        // An early stop pushes its genre below zero
        let p = TasteBuilder.build([movie("h", [early])], facts: ["h": facts("h", ["Horror"])], now: now)
        XCTAssertLessThan(p.weight("g:Horror"), 0)
    }

    func testRecencyHalfLife() {
        XCTAssertEqual(TasteSignal.decay(now, now: now), 1, accuracy: 1e-9)
        XCTAssertEqual(TasteSignal.decay(daysAgo(90), now: now), 0.5, accuracy: 1e-9)
        XCTAssertEqual(TasteSignal.decay(daysAgo(180), now: now), 0.25, accuracy: 1e-9)
        XCTAssertEqual(TasteSignal.value(movie("a", [finished(90)]), now: now), 1.5, accuracy: 1e-9)
        XCTAssertGreaterThan(TasteSignal.value(movie("a", [finished(1)]), now: now), TasteSignal.value(movie("b", [finished(400)]), now: now))
    }

    func testSeriesEpisodesAreScaledAndCapped() {
        let s = TasteSubject(id: "s", name: "Show", isSeries: true, plays: (0..<60).map { _ in finished() })
        XCTAssertEqual(TasteSignal.value(s, now: now), TasteSignal.subjectMax, accuracy: 1e-9)
        let one = TasteSubject(id: "s", name: "Show", isSeries: true, plays: [finished()])
        XCTAssertEqual(TasteSignal.value(one, now: now), 1, accuracy: 1e-9)
    }

    func testServerPlayDataBecomesPlays() {
        // Played twice per the server, no Playback Reporting: two finished plays (a rewatch)
        var w = TasteWire(Id: "m1", Name: "M", Type: "Movie", RunTimeTicks: 60 * 60 * 10_000_000)
        w.UserData = .init(Played: true, PlayCount: 2, LastPlayedDate: "2027-01-01T10:00:00.000Z")
        XCTAssertEqual(TasteAssemble.plays(w, reporting: [], now: now).filter(\.finished).count, 2)
        // Reporting plays win: a 5-minute play of a 1-hour film is an early stop
        var r = TasteWire(Id: "ab-cd", Name: "R", Type: "Movie", RunTimeTicks: 60 * 60 * 10_000_000)
        r.UserData = .init(Played: false)
        let subs = TasteAssemble.subjects(items: [r], favourites: [], reporting: [TastePRPlay(itemId: "abcd", date: daysAgo(10), seconds: 300)], now: now)
        XCTAssertEqual(subs.count, 1)
        XCTAssertTrue(TasteSignal.isEarlyStop(subs[0].plays[0]))
        // Episodes fold into their series
        var e = TasteWire(Id: "e1", Name: "Pilot", Type: "Episode", SeriesId: "s1", SeriesName: "Show")
        e.UserData = .init(Played: true)
        let s = TasteAssemble.subjects(items: [e], favourites: [], reporting: [], now: now)
        XCTAssertEqual(s.first?.id, "s1")
        XCTAssertEqual(s.first?.isSeries, true)
    }

    func testFreshResumeIsNotPunishedYet() {
        var w = TasteWire(Id: "m", Name: "M", Type: "Movie", RunTimeTicks: 60 * 60 * 10_000_000)
        let iso = ISO8601DateFormatter()
        w.UserData = .init(Played: false, LastPlayedDate: iso.string(from: daysAgo(1)), PlaybackPositionTicks: 300 * 10_000_000)
        XCTAssertFalse(TasteSignal.isEarlyStop(TasteAssemble.plays(w, reporting: [], now: now)[0]))
        w.UserData = .init(Played: false, LastPlayedDate: iso.string(from: daysAgo(30)), PlaybackPositionTicks: 300 * 10_000_000)
        XCTAssertTrue(TasteSignal.isEarlyStop(TasteAssemble.plays(w, reporting: [], now: now)[0]))
    }

    // MARK: Scorer

    func testScorerExcludesWatchedInProgressAndHiddenLibraries() {
        let p = dramaProfile(12)
        let cs = [cand("ok", ["Drama"], lib: "movies"), cand("watched", ["Drama"], played: true),
                  cand("started", ["Drama"], progress: true), cand("hidden", ["Drama"], lib: "kids"),
                  cand("w0", ["Drama"])]   // in the profile's history
        let ids = TasteScorer.rank(cs, profile: p, hidden: ["kids"]).map(\.0.facts.id)
        XCTAssertEqual(ids, ["ok"])
    }

    func testScorerPrefersTasteAndNormalises() {
        let p = dramaProfile(12)
        let r = TasteScorer.rank([cand("c", ["Comedy"]), cand("d", ["Drama"])], profile: p)
        XCTAssertEqual(r.map(\.0.facts.id), ["d", "c"])
        XCTAssertEqual(r.first?.1, 1)
        XCTAssertEqual(r.last?.1, 0)
    }

    func testDiversityCapsCollectionsAndMixesGenres() {
        let p = dramaProfile(12)
        var cs = (0..<5).map { (i: Int) in cand("box\(i)", ["Drama"], coll: "saga") }
        cs += (0..<20).map { (i: Int) in cand("d\(i)", ["Drama"]) }
        cs += (0..<20).map { (i: Int) in cand("c\(i)", ["Comedy"]) }
        let out = TasteScorer.diversify(TasteScorer.rank(cs, profile: p), count: 20)
        XCTAssertEqual(out.count, 20)
        XCTAssertLessThanOrEqual(out.filter { $0.collectionId == "saga" }.count, TasteScorer.maxPerCollection)
        // The first third may be one genre; the rest of the row mixes in others before more Drama
        XCTAssertTrue(out.contains { $0.facts.genres.first == "Comedy" })
        XCTAssertEqual(out.prefix(6).filter { $0.facts.genres.first == "Drama" }.count, 6)
    }

    func testScoringFiveThousandItemsIsFast() {
        let p = dramaProfile(30)
        let cs = (0..<5000).map { (i: Int) in cand("x\(i)", [i % 2 == 0 ? "Drama" : "Comedy", "G\(i % 40)"], coll: i % 50 == 0 ? "b\(i % 7)" : nil) }
        let t0 = Date()
        let out = TasteScorer.diversify(TasteScorer.rank(cs, profile: p), count: 20)
        XCTAssertEqual(out.count, 20)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.2)
    }

    // MARK: Rows

    func testThresholdHidesRows() {
        XCTAssertFalse(TasteRows.enoughSignal(dramaProfile(9)))
        XCTAssertTrue(TasteRows.enoughSignal(dramaProfile(10)))
        XCTAssertEqual(TasteRows.becauseTitle("Heat"), "Because you watched Heat")
        XCTAssertEqual(TasteRows.personTitle("Ana"), "More with Ana")
    }

    func testTopPersonNeedsTwoTitles() {
        let ana = TastePersonRef(id: "p1", name: "Ana")
        let bo = TastePersonRef(id: "p2", name: "Bo", director: true)
        let subs = [movie("a", [finished()]), movie("b", [finished()])]
        let f = ["a": facts("a", ["Drama"], people: [ana, bo]), "b": facts("b", ["Drama"], people: [ana])]
        let p = TasteBuilder.build(subs, facts: f, now: now)
        XCTAssertEqual(p.topPerson()?.name, "Ana")
        XCTAssertEqual(p.recentFinished.count, 2)
    }

    func testRowsSitAfterContinueWatchingAndStayOutOfTheBanner() {
        let rows = [Row(title: "Continue Watching", items: [item("r")], feed: .resume),
                    Row(title: "Movies", items: [item("m")], libId: "lib")]
        let taste = [Row(title: TasteRows.forYouTitle, items: [item("t")], taste: true)]
        let merged = TasteHomeRows.merge(rows, taste: taste)
        XCTAssertEqual(merged.map(\.title), ["Continue Watching", "For you", "Movies"])
        // Merging again replaces, never duplicates; no taste rows = taken out
        XCTAssertEqual(TasteHomeRows.merge(merged, taste: taste).count, 3)
        XCTAssertEqual(TasteHomeRows.merge(merged, taste: []).map(\.title), ["Continue Watching", "Movies"])
    }

    func testLogLineHasNoIds() {
        let line = TasteRows.logLine(dramaProfile(12), forYou: 20, because: 1, person: 0)
        XCTAssertTrue(line.hasPrefix("taste: profile 12 signals"))
        XCTAssertTrue(line.contains("top genres Drama"))
        XCTAssertTrue(line.contains("rows for you 20, because 1, person 0"))
        XCTAssertFalse(line.contains("w0"))
    }

    // MARK: Store

    private func tempStore() -> TasteStore {
        TasteStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("taste-\(UUID().uuidString)"))
    }

    func testResetClears() {
        let s = tempStore()
        let k = TasteStore.key(server: "https://a.example", userId: "U1")
        var f = TasteStoreFile(); f.profile = dramaProfile(12)
        s.save(f, key: k)
        XCTAssertEqual(s.load(k).profile.finished, 12)
        s.reset(k)
        XCTAssertFalse(s.exists(k))
        XCTAssertEqual(s.load(k), TasteStoreFile())
    }

    func testProfilesArePerServerAndUser() {
        let s = tempStore()
        let a = TasteStore.key(server: "https://a.example", userId: "u1")
        let b = TasteStore.key(server: "https://a.example", userId: "u2")
        let c = TasteStore.key(server: "https://b.example", userId: "u1")
        XCTAssertEqual(Set([a, b, c]).count, 3)
        XCTAssertEqual(a, TasteStore.key(server: "HTTPS://A.example", userId: "U1"))
        var f = TasteStoreFile(); f.profile = dramaProfile(12)
        s.save(f, key: a)
        XCTAssertEqual(s.load(b).profile.finished, 0)
        XCTAssertEqual(s.load(c).profile.finished, 0)
        s.reset(b)
        XCTAssertEqual(s.load(a).profile.finished, 12)
    }

    // MARK: Settings, help

    func testSettingsAndHelp() {
        func first(_ q: String) -> SettingsEntry? { SettingsSearch.results(q, admin: false).first }
        XCTAssertEqual(first("recommendations")?.anchor, "tasteRecs")
        XCTAssertEqual(first("for you")?.anchor, "tasteRecs")
        XCTAssertEqual(first("suggestions")?.tab, .homeLibraries)
        XCTAssertNotNil(SettingsIndex.entry(anchor: "tasteReset"))
        let home = HelpTopics.all.first { $0.id == "home" }
        XCTAssertTrue(home?.sections.contains { $0.heading == "Recommendations from your taste" } ?? false)
        XCTAssertTrue(TasteSettingsRows.hint.contains("nothing leaves your Mac"))
    }
}

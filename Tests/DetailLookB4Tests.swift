import XCTest
@testable import Cove

/// Beta 4 detail look: rating badge source, the plain facts line, Cast & Crew rows, the weekly ratings refresh
/// schedule and the ⌘. Manage server rule.
final class DetailLookB4Tests: XCTestCase {

    // MARK: Rating badge

    func testImdbBadgeNeedsCriticAndImdbId() {
        XCTAssertEqual(RatingSource.label(critic: 87, imdbId: "tt0816692"), .imdb)
        XCTAssertEqual(RatingSource.label(critic: nil, imdbId: "tt0816692"), .tmdb)
        XCTAssertEqual(RatingSource.label(critic: 87, imdbId: nil), .tmdb)
        XCTAssertEqual(RatingSource.label(critic: 87, imdbId: "  "), .tmdb)
        XCTAssertEqual(RatingSource.imdb.title, "IMDb")
        XCTAssertEqual(RatingSource.tmdb.title, "TMDB")
        XCTAssertEqual(RatingSource.imdbId(["Tmdb": "1", "Imdb": "tt1"]), "tt1")
        XCTAssertEqual(RatingSource.imdbId(["IMDB": "tt2"]), "tt2")
        XCTAssertNil(RatingSource.imdbId(nil))
    }

    // MARK: Facts line

    func testMovieFactsAreNormalCaseWithoutGenre() {
        let ticks: Int64 = 114 * 60 * 10_000_000
        let q = DetailFacts.quality(resolution: "1080p", hdr: nil, videoRange: "SDR")
        let f = DetailFacts.movie(year: 2014, officialRating: "PG-13", runTimeTicks: ticks, quality: q)
        XCTAssertEqual(f, ["2014", "PG-13", "1h 54m", "1080p SDR"])
        XCTAssertEqual(DetailFacts.line(f), "2014 · PG-13 · 1h 54m · 1080p SDR")
        XCTAssertEqual(DetailFacts.movie(year: nil, officialRating: " ", runTimeTicks: nil, quality: nil), [])
    }

    func testQualityAndRuntime() {
        XCTAssertEqual(DetailFacts.quality(resolution: "4K", hdr: "HDR10"), "4K HDR")
        XCTAssertEqual(DetailFacts.quality(resolution: "4K", hdr: "Dolby Vision"), "4K DV")
        XCTAssertEqual(DetailFacts.quality(resolution: "720p", hdr: nil), "720p")
        XCTAssertNil(DetailFacts.quality(resolution: nil, hdr: "HDR"))
        XCTAssertEqual(DetailFacts.runtime(48 * 60 * 10_000_000), "48m")
        XCTAssertEqual(DetailFacts.runtime(120 * 60 * 10_000_000), "2h")
        XCTAssertNil(DetailFacts.runtime(0))
    }

    func testSeriesAndCollectionFacts() {
        XCTAssertEqual(DetailFacts.series(year: 1989, endYear: 1998, continuing: false, officialRating: "TV-PG",
                                          seasons: 9, episodes: 180), ["1989–1998", "TV-PG", "9 Seasons", "180 Episodes"])
        let films = [CollectionFilm(Id: "a", Name: "A", ProductionYear: 2001, OfficialRating: "PG-13",
                                    RunTimeTicks: 152 * 60 * 10_000_000, CommunityRating: nil, Genres: ["Fantasy"], People: nil),
                     CollectionFilm(Id: "b", Name: "B", ProductionYear: 2004, OfficialRating: "PG-13",
                                    RunTimeTicks: 142 * 60 * 10_000_000, CommunityRating: nil, Genres: ["Fantasy"], People: nil)]
        let f = DetailFacts.collection(films)
        XCTAssertEqual(f, ["2001–2004", "PG-13", "2 Films", "4h 54m"])
        XCTAssertFalse(f.contains("Fantasy"))
    }

    func testGreyTail() {
        XCTAssertEqual(DetailFacts.grey(note: nil, endsAt: "22:14", added: "2 Dec 2026"), "Ends at 22:14 · Added 2 Dec 2026")
        XCTAssertEqual(DetailFacts.grey(note: "Average of 8 films", endsAt: nil, added: nil), "Average of 8 films")
        XCTAssertEqual(DetailFacts.grey(note: nil, endsAt: nil, added: nil), "")
    }

    // MARK: Cast & Crew rows

    private func p(_ id: String, _ type: String, role: String? = nil) -> Full.Person {
        Full.Person(Id: id, Name: "N" + id, Role: role, Type: type)
    }

    func testDirectorWhoActsIsInBothRows() {
        let rows = DetailCrew.split([p("a1", "Actor", role: "Hero"), p("d1", "Director"), p("d1", "Actor", role: "Cameo"),
                                     p("w1", "Writer"), p("d1", "Writer"), p("a2", "Actor", role: "Villain")])
        XCTAssertEqual(rows.crew.map(\.person.Id), ["d1", "w1"])
        XCTAssertEqual(rows.crew.map(\.group), [.directors, .writers])
        XCTAssertEqual(rows.crew.first?.person.Role, "Director")   // not their cast role
        XCTAssertEqual(rows.crew.map(\.startsGroup), [true, true])
        XCTAssertEqual(rows.cast.map(\.person.Id), ["a1", "d1", "a2"])
        XCTAssertEqual(rows.cast.first { $0.person.Id == "d1" }?.person.Role, "Cameo")
        XCTAssertEqual(rows.cast.map(\.startsGroup), [true, false, false])
    }

    func testCrewGroupsAndCastLimit() {
        let rows = DetailCrew.split([p("d1", "Director"), p("d2", "Director"), p("c1", "Creator")])
        XCTAssertEqual(rows.crew.map(\.startsGroup), [true, false, true])
        XCTAssertEqual(rows.crew.last?.person.Role, "Creator")
        XCTAssertTrue(rows.cast.isEmpty)
        let many = (0..<40).map { (i: Int) in p("a\(i)", "Actor") }
        XCTAssertEqual(DetailCrew.split(many).cast.count, DetailCrew.castLimit)
        XCTAssertTrue(DetailCrew.split([]).isEmpty)
    }

    // MARK: Weekly ratings refresh

    func testRefreshSchedule() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        XCTAssertTrue(RatingsRefreshPlan.enabled(nil))   // default on
        XCTAssertFalse(RatingsRefreshPlan.enabled(false))
        XCTAssertTrue(RatingsRefreshPlan.isDue(enabled: true, admin: true, playing: false, lastRun: nil, now: now))
        XCTAssertFalse(RatingsRefreshPlan.isDue(enabled: true, admin: false, playing: false, lastRun: nil, now: now))
        XCTAssertFalse(RatingsRefreshPlan.isDue(enabled: true, admin: nil, playing: false, lastRun: nil, now: now))
        XCTAssertFalse(RatingsRefreshPlan.isDue(enabled: false, admin: true, playing: false, lastRun: nil, now: now))
        XCTAssertFalse(RatingsRefreshPlan.isDue(enabled: true, admin: true, playing: true, lastRun: nil, now: now))
        XCTAssertFalse(RatingsRefreshPlan.isDue(enabled: true, admin: true, playing: false,
                                                lastRun: now.addingTimeInterval(-6 * 86_400), now: now))
        XCTAssertTrue(RatingsRefreshPlan.isDue(enabled: true, admin: true, playing: false,
                                               lastRun: now.addingTimeInterval(-7 * 86_400), now: now))
    }

    func testRefreshCandidatesBatchesAndStore() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let items: [(id: String, added: Date?)] = [("new", now.addingTimeInterval(-86_400)),
                                                   ("edge", now.addingTimeInterval(-60 * 86_400)),
                                                   ("old", now.addingTimeInterval(-61 * 86_400)), ("none", nil)]
        XCTAssertEqual(RatingsRefreshPlan.candidates(items, now: now), ["new", "edge"])
        XCTAssertEqual(RatingsRefreshPlan.batches(["a", "b", "c", "d", "e"]), [["a", "b", "c"], ["d", "e"]])
        XCTAssertEqual(RatingsRefreshPlan.batches([]), [])
        XCTAssertEqual(RatingsRefreshPlan.path(itemId: "abc"),
                       "/Items/abc/Refresh?MetadataRefreshMode=FullRefresh&ImageRefreshMode=Default&ReplaceAllMetadata=true&ReplaceAllImages=false")
        let s = RatingsRefreshPlan.recording(server: "https://A.example", at: now, in: [:])
        XCTAssertEqual(RatingsRefreshPlan.lastRun(server: "https://a.example", in: s), now)
        XCTAssertNil(RatingsRefreshPlan.lastRun(server: "https://b.example", in: s))
    }

    // MARK: ⌘.

    func testCmdPeriodOnlyForAdminsOutsideDialogs() {
        XCTAssertTrue(MainKeys.cmdPeriodOpensManage(admin: true, modal: false, sheet: false))
        XCTAssertFalse(MainKeys.cmdPeriodOpensManage(admin: false, modal: false, sheet: false))
        XCTAssertFalse(MainKeys.cmdPeriodOpensManage(admin: nil, modal: false, sheet: false))
        XCTAssertFalse(MainKeys.cmdPeriodOpensManage(admin: true, modal: true, sheet: false))
        XCTAssertFalse(MainKeys.cmdPeriodOpensManage(admin: true, modal: false, sheet: true))
        XCTAssertEqual(ProfileMenuSpec.title(.manageServer), "Manage server…")
    }
}

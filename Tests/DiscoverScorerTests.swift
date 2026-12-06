import XCTest
@testable import Cove

/// Shared fixtures for the Discover tests.
enum DiscoverFixture {
    static let now = DiscoverDate.parse("2026-12-01T12:00:00Z")!

    static func iso(daysAgo: Double) -> String {
        let f = ISO8601DateFormatter()
        return f.string(from: now.addingTimeInterval(-daysAgo * 86_400))
    }

    static func facts(_ id: String, _ type: String = "Movie", genres: [String] = [], people: [(String, String, String)] = [],
                      rating: Double? = nil, critic: Double? = nil, minutes: Int? = nil, played: Bool = false,
                      started: Bool = false, fav: Bool = false, plays: Int? = nil, lastPlayed: String? = nil,
                      added: String? = nil, series: String? = nil, percent: Double? = nil) -> DiscoverFacts {
        var f = DiscoverFacts(Id: id)
        f.Name = "Title " + id
        f.`Type` = type
        f.Genres = genres
        f.People = people.map { (p: (String, String, String)) -> DiscoverFacts.Person in
            var x = DiscoverFacts.Person(Name: p.1)
            x.Id = p.0
            x.`Type` = p.2
            return x
        }
        f.CommunityRating = rating
        f.CriticRating = critic
        f.RunTimeTicks = minutes.map { Int64($0) * 600_000_000 }
        f.DateCreated = added
        f.SeriesId = series
        f.UserData = DiscoverFacts.UD(Played: played, PlayCount: plays, LastPlayedDate: lastPlayed, IsFavorite: fav,
                                      PlaybackPositionTicks: started ? 12_000_000_000 : 0, PlayedPercentage: percent)
        return f
    }
}

final class DiscoverScorerTests: XCTestCase {
    typealias F = DiscoverFixture
    let actor = ("p1", "Al Pacino", "Actor")

    private func dramaProfile() -> TasteProfile {
        let h = [F.facts("h1", genres: ["Drama"], people: [actor], played: true),
                 F.facts("h2", genres: ["Drama", "Crime"], people: [actor], played: true),
                 F.facts("h3", genres: ["Crime"], played: true)]
        return TasteProfile.build(history: h, favourites: [], now: F.now)
    }

    func testScoringOrderOnFixtures() {
        let p = dramaProfile()
        let x = F.facts("x", genres: ["Drama"], people: [actor], rating: 7.5)
        let z = F.facts("z", genres: ["Drama"], rating: 6)
        let y = F.facts("y", genres: ["Comedy"], rating: 7.5)
        let ranked = DiscoverScorer.rank([y, z, x], profile: p, excluded: [], now: F.now).map(\.0.Id)
        XCTAssertEqual(ranked, ["x", "z", "y"])
        // Similar-to-liked lifts a title above an otherwise equal one
        let a = F.facts("a", genres: ["Comedy"]), b = F.facts("b", genres: ["Comedy"])
        XCTAssertGreaterThan(DiscoverScorer.score(a, profile: p, similar: true, now: F.now),
                             DiscoverScorer.score(b, profile: p, now: F.now))
    }

    func testWatchedAndStartedNeverSuggested() {
        let p = dramaProfile()
        let watched = F.facts("w", genres: ["Drama"], rating: 9, played: true)
        let started = F.facts("s", genres: ["Drama"], rating: 9, started: true)
        let again = F.facts("h1", genres: ["Drama"], rating: 9)          // watched per the profile
        let fresh = F.facts("f", genres: ["Drama"], rating: 5.5)
        let ranked = DiscoverScorer.rank([watched, started, again, fresh], profile: p, excluded: [], now: F.now).map(\.0.Id)
        XCTAssertEqual(ranked, ["f"])
        XCTAssertTrue(DiscoverScorer.isSeen(started, profile: p))
        XCTAssertFalse(DiscoverScorer.isSeen(started, profile: p, allowStarted: true))
    }

    func testExcludedAndDuplicatesAndKinds() {
        let p = dramaProfile()
        let a = F.facts("a"), b = F.facts("b"), ep = F.facts("e", "Episode"), box = F.facts("c", "BoxSet")
        let ranked = DiscoverScorer.rank([a, b, a, ep, box], profile: p, excluded: ["b"], now: F.now).map(\.0.Id)
        XCTAssertEqual(ranked, ["a"])
    }

    func testTiesAreDeterministic() {
        let p = TasteProfile()
        var b = F.facts("1"); b.Name = "Beta"
        var a = F.facts("2"); a.Name = "Alpha"
        XCTAssertEqual(DiscoverScorer.rank([b, a], profile: p, excluded: [], now: F.now).map(\.0.Id), ["2", "1"])
    }

    func testRatingAndFreshness() {
        XCTAssertEqual(DiscoverScorer.rating(F.facts("a", rating: 10)), 1)
        XCTAssertEqual(DiscoverScorer.rating(F.facts("a", rating: 4)), 0)
        XCTAssertEqual(DiscoverScorer.rating(F.facts("a", rating: 7.5)), 0.5, accuracy: 0.0001)
        XCTAssertEqual(DiscoverScorer.rating(F.facts("a", critic: 75)), 0.5, accuracy: 0.0001)   // Emby / Jellyfin critic %
        XCTAssertEqual(DiscoverScorer.rating(F.facts("a")), 0)
        XCTAssertEqual(DiscoverScorer.freshness(F.facts("a", added: F.iso(daysAgo: 0)), now: F.now), 1, accuracy: 0.001)
        XCTAssertEqual(DiscoverScorer.freshness(F.facts("a", added: F.iso(daysAgo: 15)), now: F.now), 0.5, accuracy: 0.001)
        XCTAssertEqual(DiscoverScorer.freshness(F.facts("a", added: F.iso(daysAgo: 45)), now: F.now), 0)
    }

    func testTimeFilter() {
        XCTAssertTrue(DiscoverLength.rewatch.allows(F.facts("a", minutes: 185)))       // a mode, not a length
        XCTAssertTrue(DiscoverLength.episodes.allows(F.facts("s", "Series", minutes: 45)))
        XCTAssertTrue(DiscoverLength.episodes.allows(F.facts("e", "Episode")))
        XCTAssertFalse(DiscoverLength.episodes.allows(F.facts("m", minutes: 80)))
        XCTAssertTrue(DiscoverLength.any.allows(F.facts("m", minutes: 300)))
        XCTAssertEqual(DiscoverLength.allCases.map(\.title), ["Any length", "Rewatch", "An episode or two"])
        XCTAssertEqual(DiscoverLength(raw: "bogus"), .any)
    }

    func testProfileWeightsAndPeople() {
        let director = ("d1", "Michael Mann", "Director")
        let h = [F.facts("h1", genres: ["Crime"], people: [director, actor], played: true, lastPlayed: F.iso(daysAgo: 2)),
                 F.facts("h2", genres: ["Crime"], people: [director], played: true),
                 F.facts("h3", genres: ["Comedy"], people: [actor], played: true)]
        let favs = [F.facts("f1", genres: ["Western"], fav: true)]
        let p = TasteProfile.build(history: h, favourites: favs, watchedSeriesIds: ["s9"], now: F.now)
        XCTAssertEqual(p.genres.values.max(), 1)                 // normalised
        XCTAssertEqual(p.genres["Crime"], 1)
        XCTAssertTrue(p.seen.contains("h1")); XCTAssertTrue(p.seen.contains("s9")); XCTAssertFalse(p.seen.contains("f1"))
        XCTAssertEqual(p.historyCount, 4)
        XCTAssertTrue(p.hasHistory)
        XCTAssertEqual(p.topPeople(3).map(\.id), ["d1", "p1"])   // director counts 1.5×; both in 2 titles
        XCTAssertTrue(p.topPeople(1)[0].director)
        // The ♡ and the recent play make the strongest seeds
        XCTAssertEqual(p.seeds.first?.id, "f1")
        XCTAssertGreaterThan(TasteProfile.weight(h[0], favourite: false, position: nil, now: F.now),
                             TasteProfile.weight(h[1], favourite: false, position: nil, now: F.now))
        // Emby: no LastPlayedDate for marked-watched titles → the history's order gives the recency
        XCTAssertGreaterThan(TasteProfile.weight(h[1], favourite: false, position: 0, now: F.now),
                             TasteProfile.weight(h[1], favourite: false, position: 15, now: F.now))
    }

    func testEmptyProfile() {
        let p = TasteProfile.build(history: [], favourites: [], now: F.now)
        XCTAssertFalse(p.hasHistory)
        XCTAssertTrue(p.seeds.isEmpty)
        XCTAssertTrue(p.topPeople(3).isEmpty)
        XCTAssertEqual(TasteProfile.normalised([:]), [:])
    }

    func testServerDates() {
        XCTAssertNotNil(DiscoverDate.parse("2026-12-05T23:30:25.0555689Z"))   // Jellyfin
        XCTAssertNotNil(DiscoverDate.parse("2026-12-05T23:30:25.000Z"))       // Emby
        XCTAssertEqual(DiscoverDate.parse("2026-12-05T23:30:25.0555689Z"), DiscoverDate.parse("2026-12-05T23:30:25Z"))
        XCTAssertNil(DiscoverDate.parse("garbage"))
        XCTAssertNil(DiscoverDate.parse(nil))
    }

    func testFactsDecodeFromBothServers() throws {
        // Emby: studio ids are numbers, no LastPlayedDate; Jellyfin: string ids
        let emby = #"{"Id":"1","Name":"A","Type":"Movie","Studios":[{"Name":"Fox","Id":798}],"People":[{"Name":"X","Id":"14301","Type":"Actor"}],"UserData":{"Played":true,"PlayCount":0}}"#
        let jf = #"{"Id":"2","Name":"B","Type":"Movie","Studios":[{"Name":"Fox","Id":"bc81"}],"UserData":{"Played":true,"PlayCount":2,"LastPlayedDate":"2026-12-05T23:30:25.0555689Z"}}"#
        let a = try JSONDecoder().decode(DiscoverFacts.self, from: Data(emby.utf8))
        let b = try JSONDecoder().decode(DiscoverFacts.self, from: Data(jf.utf8))
        XCTAssertEqual(a.Studios?.first?.Name, "Fox"); XCTAssertEqual(a.People?.first?.Id, "14301"); XCTAssertTrue(a.played)
        XCTAssertEqual(b.UserData?.PlayCount, 2); XCTAssertNotNil(DiscoverDate.parse(b.UserData?.LastPlayedDate))
    }

    // MARK: rewatch
    func testRewatchChipsAndMigration() {
        XCTAssertEqual(DiscoverLength.allCases.map(\.rawValue), ["any", "rewatch", "episodes"])
        XCTAssertEqual(DiscoverLength(raw: DiscoverLength.legacyShort), .any)
        XCTAssertEqual(DiscoverLength.migrated("short"), "any")
        XCTAssertEqual(DiscoverLength.migrated("rewatch"), "rewatch")
        XCTAssertEqual(DiscoverLength.migrated("episodes"), "episodes")
    }

    func testRewatchCandidates() {
        let old = F.iso(daysAgo: 800), recent = F.iso(daysAgo: 30)
        XCTAssertTrue(DiscoverRewatch.isCandidate(F.facts("fav", played: true, fav: true, lastPlayed: old), now: F.now))
        XCTAssertTrue(DiscoverRewatch.isCandidate(F.facts("twice", played: true, plays: 2), now: F.now))   // no date: old enough
        XCTAssertTrue(DiscoverRewatch.isCandidate(F.facts("rated", rating: 8.3, played: true), now: F.now))
        XCTAssertFalse(DiscoverRewatch.isCandidate(F.facts("show", "Series", played: false, fav: true, percent: 80), now: F.now))
        XCTAssertFalse(DiscoverRewatch.isCandidate(F.facts("bit", "Series", fav: true, percent: 30), now: F.now))
        XCTAssertFalse(DiscoverRewatch.isCandidate(F.facts("unseen", fav: true), now: F.now))                // not watched
        XCTAssertFalse(DiscoverRewatch.isCandidate(F.facts("meh", rating: 6, played: true, plays: 1), now: F.now))  // not liked
        XCTAssertFalse(DiscoverRewatch.isCandidate(F.facts("fresh", played: true, fav: true, lastPlayed: recent), now: F.now))
        XCTAssertFalse(DiscoverRewatch.isCandidate(F.facts("mid", played: true, started: true, fav: true), now: F.now))
        XCTAssertFalse(DiscoverRewatch.isCandidate(F.facts("ep", "Episode", played: true, fav: true), now: F.now))
        XCTAssertEqual(DiscoverRewatch.reason(F.facts("fav", played: true, fav: true, lastPlayed: old), now: F.now),
                       "You loved it · last watched 2 years ago")
        XCTAssertEqual(DiscoverRewatch.reason(F.facts("t", played: true, plays: 3), now: F.now), "Watched 3 times")
    }

    // MARK: rewatch gaps
    private func show(_ id: String, played: Bool = false, unplayed: Int?, lastPlayed: String? = nil) -> DiscoverFacts {
        var f = F.facts(id, "Series", played: played, fav: true, lastPlayed: lastPlayed, percent: 90)
        f.UserData?.UnplayedItemCount = unplayed
        return f
    }

    func testRewatchSeriesMustBeFullyWatched() {
        XCTAssertFalse(DiscoverRewatch.isCandidate(show("part", unplayed: 3), now: F.now))       // 90% but in progress
        XCTAssertTrue(DiscoverRewatch.isCandidate(show("done", unplayed: 0, lastPlayed: F.iso(daysAgo: 400)), now: F.now))
        XCTAssertTrue(DiscoverRewatch.isCandidate(show("flag", played: true, unplayed: nil), now: F.now))
        XCTAssertFalse(DiscoverRewatch.isCandidate(show("fresh", unplayed: 0, lastPlayed: F.iso(daysAgo: 30)), now: F.now))
    }
}

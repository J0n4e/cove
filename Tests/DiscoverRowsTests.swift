import XCTest
@testable import Cove

final class DiscoverRowsTests: XCTestCase {
    typealias F = DiscoverFixture
    let actor = ("p1", "Al Pacino", "Actor")

    /// A user who watched three crime dramas with the same actor, and a library around them.
    private func input() -> DiscoverInput {
        var i = DiscoverInput()
        i.history = [F.facts("heat", genres: ["Crime", "Drama"], people: [actor], played: true),
                     F.facts("h2", genres: ["Crime"], people: [actor], played: true),
                     F.facts("h3", genres: ["Drama"], played: true)]
        i.similar = ["heat": [F.facts("s1", genres: ["Crime"], rating: 7.8), F.facts("s2", genres: ["Crime"]),
                              F.facts("s3", genres: ["Drama"]), F.facts("h2", genres: ["Crime"], played: true)]]
        i.people = ["p1": [F.facts("p1a", genres: ["Crime"], people: [actor]), F.facts("p1b", people: [actor]),
                           F.facts("p1c", people: [actor]), F.facts("s1", people: [actor])]]
        i.gems = [F.facts("g1", genres: ["Drama"], rating: 8.4, minutes: 80), F.facts("g2", genres: ["Comedy"], rating: 8.9, minutes: 130),
                  F.facts("g3", genres: ["Crime"], rating: 7.2, played: true), F.facts("s2", rating: 7.5)]
        i.continueStory = [DiscoverContinue(facts: F.facts("ep5", "Episode", minutes: 45, series: "show1"), reason: "S1·E5 · left 2 weeks ago",
                                            hideId: "show1", activity: F.now.addingTimeInterval(-14 * 86_400))]
        return i
    }

    private func build(_ i: DiscoverInput, hidden: Set<String> = [], length: DiscoverLength = .any) -> DiscoverPage {
        let p = TasteProfile.build(history: i.history, favourites: i.favourites, watchedSeriesIds: i.watchedSeriesIds, now: F.now)
        return DiscoverRows.build(i, profile: p, hidden: hidden, length: length, now: F.now)
    }

    func testRowOrderAndReasons() {
        let page = build(input())
        XCTAssertEqual(page.rows.map(\.kind), [.continueStory, .because, .people, .gems])
        let because = page.rows[1]
        XCTAssertTrue(because.title.hasPrefix("Because you watched "))
        XCTAssertEqual(because.cards.first?.id, "s1")                    // best match + rating
        XCTAssertTrue(because.cards.allSatisfy { $0.reason.hasPrefix("Similar to ") })
        XCTAssertEqual(page.rows[2].cards.first?.reason, "With Al Pacino")
        XCTAssertEqual(page.rows[0].cards.first?.reason, "S1·E5 · left 2 weeks ago")
        XCTAssertEqual(page.rows[0].cards.first?.hideId, "show1")       // ✕ on a next episode hides the show
        XCTAssertTrue(page.rows[3].cards.first!.reason.hasPrefix("Rated "))
        XCTAssertFalse(page.picks.isEmpty)
        XCTAssertLessThanOrEqual(page.picks.count, DiscoverRows.pickLimit)
        XCTAssertEqual(Set(page.picks.map(\.id)).count, page.picks.count)
    }

    func testWatchedNeverSuggestedAndEachTitleOnce() {
        let page = build(input())
        let ids = page.rows.flatMap { $0.cards.map(\.id) }
        for watched in ["heat", "h2", "h3", "g3"] { XCTAssertFalse(page.allIds.contains(watched), watched) }
        XCTAssertEqual(ids.count, Set(ids).count, "a title shows in one row only")
        XCTAssertFalse(page.rows.first { $0.kind == .people }!.cards.contains { $0.id == "s1" })   // taken by Because
    }

    func testNotInterestedExcluded() {
        let page = build(input(), hidden: ["s1", "show1", "g1"])
        XCTAssertFalse(page.allIds.contains("s1"))
        XCTAssertFalse(page.allIds.contains("ep5"), "hiding the show hides its next episode")
        XCTAssertFalse(page.allIds.contains("g1"))
        XCTAssertNil(page.rows.first { $0.kind == .continueStory })
    }

    func testTimeFilterAppliesToEveryRow() {
        let eps = build(input(), length: .episodes)
        XCTAssertEqual(Set(eps.allIds), ["ep5"])
    }

    func testEmptyHistoryFallsBackToRecentWellRated() {
        var i = DiscoverInput()
        i.recent = [F.facts("n1", rating: 7.9), F.facts("n2", rating: 5.0), F.facts("n3"), F.facts("n4", rating: 6.8, played: true)]
        i.similar = ["x": [F.facts("s1"), F.facts("s2"), F.facts("s3")]]
        i.gems = [F.facts("g1", rating: 9)]
        let page = build(i)
        XCTAssertEqual(page.rows.map(\.kind), [.gems])                   // no Because / people rows
        XCTAssertEqual(page.rows[0].cards.map(\.id), ["n1"])
        XCTAssertEqual(page.rows[0].cards[0].reason, "New · rated 7.9")
        XCTAssertEqual(page.picks.map(\.id), ["n1"])
        XCTAssertTrue(build(DiscoverInput()).isEmpty)
    }

    func testShortRowsAreHidden() {
        var i = input()
        i.similar = ["heat": [F.facts("s1"), F.facts("s2")]]           // only two: below minRow
        XCTAssertNil(build(i).rows.first { $0.kind == .because })
    }

    func testDeterministic() {
        XCTAssertEqual(build(input()), build(input()))
    }

    func testContinueHelpers() {
        let films = [F.facts("a", played: true), F.facts("b"), F.facts("c")]
        XCTAssertEqual(DiscoverRows.nextInCollection(films)?.Id, "b")
        XCTAssertNil(DiscoverRows.nextInCollection([F.facts("a"), F.facts("b")]))            // not started
        XCTAssertNil(DiscoverRows.nextInCollection([F.facts("a", played: true)]))             // all watched
        XCTAssertEqual(DiscoverRows.collectionReason("The Dark Knight Trilogy"), "Next in The Dark Knight Trilogy")
        XCTAssertTrue(DiscoverRows.stalled(lastPlayed: nil, now: F.now))
        XCTAssertFalse(DiscoverRows.stalled(lastPlayed: F.now.addingTimeInterval(-2 * 86_400), now: F.now))
        XCTAssertTrue(DiscoverRows.stalled(lastPlayed: F.now.addingTimeInterval(-8 * 86_400), now: F.now))
        XCTAssertEqual(DiscoverRows.ago(F.now.addingTimeInterval(-3 * 86_400), now: F.now), "3 days ago")
        XCTAssertEqual(DiscoverRows.ago(F.now.addingTimeInterval(-21 * 86_400), now: F.now), "3 weeks ago")
        XCTAssertEqual(DiscoverRows.ago(F.now.addingTimeInterval(-95 * 86_400), now: F.now), "3 months ago")
        XCTAssertEqual(DiscoverRows.episodeReason(season: 2, episode: 3, lastPlayed: nil, now: F.now), "S2·E3 · next episode")
        let old = DiscoverContinue(facts: F.facts("o"), reason: "", hideId: "o", activity: F.now.addingTimeInterval(-90 * 86_400))
        let new = DiscoverContinue(facts: F.facts("n"), reason: "", hideId: "n", activity: F.now.addingTimeInterval(-9 * 86_400))
        let none = DiscoverContinue(facts: F.facts("u"), reason: "", hideId: "u", activity: nil)
        XCTAssertEqual(DiscoverRows.sortedByActivity([none, old, new]).map(\.hideId), ["n", "o", "u"])
    }

    func testNotInterestedStore() throws {
        let d = NotInterestedData()
            .adding("a", server: "https://Emby.example.com/", user: "u1")
            .adding("b", server: "https://emby.example.com", user: "u1")
            .adding("c", server: "https://emby.example.com", user: "u2")
            .adding("j", server: "https://jf.example.com", user: "u1")
        XCTAssertEqual(d.ids(server: "https://emby.example.com", user: "u1"), ["a", "b"])   // per server AND user
        XCTAssertEqual(d.ids(server: "https://emby.example.com", user: "u2"), ["c"])
        XCTAssertEqual(d.removing("a", server: "https://emby.example.com", user: "u1").ids(server: "https://emby.example.com", user: "u1"), ["b"])
        let gone = d.removingServer("https://EMBY.example.com/")
        XCTAssertTrue(gone.ids(server: "https://emby.example.com", user: "u1").isEmpty)
        XCTAssertEqual(gone.ids(server: "https://jf.example.com", user: "u1"), ["j"])
        // Saved and read back
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ni-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode(d).write(to: url)
        XCTAssertEqual(NotInterestedStore.load(from: url), d)
        XCTAssertEqual(NotInterestedStore.load(from: url.appendingPathExtension("missing")), NotInterestedData())
    }

    @MainActor func testStoreClearedOnSignOutAndServerRemoval() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let emby = try ["Sources/Emby+Auth.swift", "Sources/Emby+Servers.swift"].map {
            try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8)
        }.joined(separator: "\n")
        XCTAssertEqual(emby.components(separatedBy: "NotInterestedStore.shared.removeServer(").count - 1, 2,
                       "logout() and removeServer(_:) both clear the server's Not interested list")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ni-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let s = NotInterestedStore(url: url)
        s.hide("x", server: "https://s", user: "u")
        XCTAssertEqual(NotInterestedStore(url: url).ids(server: "https://s", user: "u"), ["x"])
        s.removeServer("https://s")
        XCTAssertTrue(NotInterestedStore(url: url).ids(server: "https://s", user: "u").isEmpty)
    }

    // MARK: rewatch
    private func rewatchInput() -> DiscoverInput {
        var i = input()
        let old = F.iso(daysAgo: 400)
        i.favourites = [F.facts("f1", genres: ["Drama"], played: true, fav: true, lastPlayed: old),
                        F.facts("f2", played: true, fav: true, lastPlayed: F.iso(daysAgo: 20))]     // too recent
        i.history += [F.facts("t1", played: true, plays: 3), F.facts("r1", rating: 8.5, played: true, lastPlayed: old),
                      F.facts("wip", played: true, started: true, fav: true)]
        i.playedLongAgo = [F.facts("r2", critic: 90, played: true), F.facts("f1", played: true, fav: true, lastPlayed: old)]
        return i
    }

    func testRewatchModeRows() {
        let page = build(rewatchInput(), length: .rewatch)
        XCTAssertEqual(page.rows.map(\.title), [DiscoverRows.rewatchFavouritesTitle, DiscoverRows.rewatchOftenTitle,
                                                 DiscoverRows.rewatchOldTitle])
        XCTAssertEqual(page.picks.first?.id, "f1")
        XCTAssertEqual(page.picks.first?.reason, "You loved it · last watched 1 year ago")
        XCTAssertEqual(Set(page.allIds), ["f1", "t1", "r1", "r2"])
        XCTAssertFalse(page.rows.contains { $0.kind == .continueStory || $0.kind == .gems || $0.kind == .because })
        let ids = page.rows.flatMap { $0.cards.map(\.id) }
        XCTAssertEqual(ids.count, Set(ids).count)
        XCTAssertTrue(page.rows.allSatisfy { r in r.cards.allSatisfy { $0.hideId == $0.id } })   // ✕ hides the title
    }

    func testRewatchExclusions() {
        let page = build(rewatchInput(), hidden: ["f1"], length: .rewatch)
        XCTAssertFalse(page.allIds.contains("f1"))
        for no in ["f2", "wip", "s1", "g1", "ep5", "heat"] { XCTAssertFalse(page.allIds.contains(no), no) }
    }

    // MARK: new suggestions
    private func cards(_ n: Int) -> [DiscoverCard] {
        (0..<n).map { DiscoverCard(id: "c\($0)", reason: "", hideId: "c\($0)", score: Double(n - $0)) }
    }

    func testSeededPickIsStableAndVaries() {
        let all = cards(30)
        let a = DiscoverShuffle.pick(all, limit: 10, pool: 30, seed: 7)
        XCTAssertEqual(a, DiscoverShuffle.pick(all, limit: 10, pool: 30, seed: 7))
        XCTAssertEqual(a.count, 10)
        XCTAssertEqual(Set(a.map(\.id)).count, 10)
        let others = (1...6).map { DiscoverShuffle.pick(all, limit: 10, pool: 30, seed: UInt64($0) * 1_000_003) }
        XCTAssertTrue(others.contains { $0.map(\.id) != a.map(\.id) })
        XCTAssertTrue(DiscoverShuffle.pick(all, limit: 5, pool: 8, seed: 3).allSatisfy { Int($0.id.dropFirst())! < 8 })
    }

    func testNewSuggestionsNeverShowWatchedOrHidden() {
        let i = input()
        let p = TasteProfile.build(history: i.history, favourites: [], watchedSeriesIds: [], now: F.now)
        let plain = DiscoverRows.build(i, profile: p, hidden: ["s1"], length: .any, now: F.now)
        for seed: UInt64 in [1, 42, 99_999] {
            let page = DiscoverRows.build(i, profile: p, hidden: ["s1"], length: .any, now: F.now, seed: seed)
            for no in ["heat", "h2", "h3", "g3", "s1"] { XCTAssertFalse(page.allIds.contains(no), no) }
            XCTAssertEqual(Set(page.allIds), Set(plain.allIds))
            XCTAssertEqual(page, DiscoverRows.build(i, profile: p, hidden: ["s1"], length: .any, now: F.now, seed: seed))
        }
        XCTAssertEqual(DiscoverRows.build(i, profile: p, hidden: [], length: .any, now: F.now, seed: 0),
                       DiscoverRows.unshuffled(i, profile: p, hidden: [], length: .any, now: F.now))
    }

    func testChipsAndRefreshAreClickable() throws {
        let s = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Classic/Glass3DDiscover.swift"), encoding: .utf8)
        XCTAssertTrue(s.contains(".zIndex(1)"), "the header (chips, New suggestions) sits above Tonight's pick")
        XCTAssertTrue(s.contains(".clipped().contentShape(Rectangle())"), "the banner only takes clicks inside its frame")
        XCTAssertTrue(s.contains("model.refresh(emby)"))
        XCTAssertTrue(s.contains(".disabled(busy)"))
        XCTAssertTrue(s.contains("DiscoverLength.migrated(lengthRaw)"))
    }

    // MARK: rewatch gaps
    func testRewatchSkipsShowsInProgress() {
        var i = rewatchInput()
        var part = F.facts("part", "Series", fav: true, percent: 90); part.UserData?.UnplayedItemCount = 2
        var nextUp = F.facts("nu", "Series", fav: true); nextUp.UserData?.UnplayedItemCount = 0
        var done = F.facts("done", "Series", fav: true, lastPlayed: F.iso(daysAgo: 500)); done.UserData?.UnplayedItemCount = 0
        i.favourites += [part, nextUp, done]
        i.activeSeriesIds = ["nu"]
        let page = build(i, length: .rewatch)
        XCTAssertFalse(page.allIds.contains("part"))
        XCTAssertFalse(page.allIds.contains("nu"))
        XCTAssertTrue(page.allIds.contains("done"))
    }

    private func bigInput() -> DiscoverInput {
        var i = DiscoverInput()
        i.recent = (0..<200).map { F.facts("n\($0)", rating: 7 + Double($0 % 20) / 10) }
        return i
    }

    func testNewSuggestionsShowDifferentTitles() {
        let i = bigInput()
        let p = TasteProfile.build(history: [], favourites: [], watchedSeriesIds: [], now: F.now)
        let a = DiscoverRows.build(i, profile: p, hidden: [], length: .any, now: F.now, seed: 11)
        let b = DiscoverRows.build(i, profile: p, hidden: [], length: .any, now: F.now, seed: 987_654_321)
        XCTAssertEqual(a, DiscoverRows.build(i, profile: p, hidden: [], length: .any, now: F.now, seed: 11))
        let ra = Set(a.rows[0].cards.map(\.id)), rb = Set(b.rows[0].cards.map(\.id))
        XCTAssertEqual(ra.count, DiscoverRows.rowLimit)
        XCTAssertGreaterThanOrEqual(ra.subtracting(rb).count * 2, ra.count, "at least half the row is new")
    }

    func testNewSuggestionsNoTitleInTwoRows() {
        var i = DiscoverInput()
        let shared = (0..<60).map { F.facts("x\($0)", rating: 8) }
        i.favourites = (0..<60).map { F.facts("w\($0)", played: true, fav: true) }
        i.history = (0..<60).map { F.facts("o\($0)", played: true, plays: 2) } + shared.map { var f = $0; f.UserData = DiscoverFacts.UD(Played: true, IsFavorite: true); return f }
        let p = TasteProfile.build(history: i.history, favourites: i.favourites, watchedSeriesIds: [], now: F.now)
        for seed: UInt64 in [0, 3, 77, 123_456] {
            let page = DiscoverRows.build(i, profile: p, hidden: [], length: .rewatch, now: F.now, seed: seed)
            let ids = page.rows.flatMap { $0.cards.map(\.id) }
            XCTAssertEqual(ids.count, Set(ids).count, "seed \(seed)")
        }
        let j = bigInput()
        let q = TasteProfile.build(history: [], favourites: [], watchedSeriesIds: [], now: F.now)
        for seed: UInt64 in [5, 6] {
            let ids = DiscoverRows.build(j, profile: q, hidden: [], length: .any, now: F.now, seed: seed).rows.flatMap { $0.cards.map(\.id) }
            XCTAssertEqual(ids.count, Set(ids).count)
        }
    }

    // MARK: pick crop

    func testPickHeroHeightClamp() {
        XCTAssertEqual(DiscoverCardLayout.heroHeight(forWidth: 600), 420)
        XCTAssertEqual(DiscoverCardLayout.heroHeight(forWidth: 1280), 1280 * 0.42, accuracy: 0.001)
        XCTAssertEqual(DiscoverCardLayout.heroHeight(forWidth: 3000), 620)
    }

    private func pickSource(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testPickCropSourceGuards() throws {
        let home = try pickSource("Sources/Classic/ClassicHome.swift")
        XCTAssertTrue(home.contains("var cropAnchor: Alignment = .center"), "Home's banner keeps a centred crop")
        XCTAssertTrue(home.contains("var heightForWidth: ((CGFloat) -> CGFloat)? = nil"))
        XCTAssertTrue(home.contains(".overlay(alignment: cropAnchor)"))
        let disc = try pickSource("Sources/Classic/Glass3DDiscover.swift")
        XCTAssertTrue(disc.contains("heightForWidth: DiscoverCardLayout.heroHeight(forWidth:), cropAnchor: .top"))
        XCTAssertTrue(disc.contains(".clipped().contentShape(Rectangle())"))
    }

    // MARK: pick fit
    func testPickFitHelpers() {
        XCTAssertEqual(HeroBackdropFit.fittedWidth(height: 540), 960, accuracy: 0.001)
        XCTAssertEqual(HeroBackdropFit.fittedWidth(height: 400, aspect: 2), 800, accuracy: 0.001)
        XCTAssertTrue(HeroBackdropFit.usesFit(.fitRight, height: 540, bannerWidth: 1280))
        XCTAssertTrue(HeroBackdropFit.usesFit(.fitRight, height: 540, bannerWidth: 960))
        XCTAssertFalse(HeroBackdropFit.usesFit(.fitRight, height: 420, bannerWidth: 700), "narrow window falls back to fill")
        XCTAssertFalse(HeroBackdropFit.usesFit(.fill, height: 540, bannerWidth: 3000), "Home never fits")
        let w: CGFloat = 1400
        XCTAssertTrue(HeroBackdropFit.usesFit(.fitRight, height: DiscoverCardLayout.heroHeight(forWidth: w), bannerWidth: w))
    }

    func testPickFitSourceGuards() throws {
        let home = try pickSource("Sources/Classic/ClassicHome.swift")
        XCTAssertTrue(home.contains("var backdropFit: HeroBackdropFit = .fill"), "Home's default stays fill")
        XCTAssertTrue(home.contains("kenBurns(seed: item.id) }.clipped()"), "fill path keeps the Ken Burns crop")
        let disc = try pickSource("Sources/Classic/Glass3DDiscover.swift")
        XCTAssertTrue(disc.contains("cropAnchor: .top, backdropFit: .fitRight)"))
        let homeCalls = try pickSource("Sources/Classic/ClassicHome.swift").components(separatedBy: "backdropFit: .fitRight").count - 1
        XCTAssertEqual(homeCalls, 0, "Home never asks for fitRight")
    }
}

import XCTest
@testable import Cove

/// Rewatch series… / collection… in the ⋯ menu (series + collections, every user) and the series Play target that follows the
/// most recently watched episode instead of the furthest one.
@MainActor
final class RewatchTests: XCTestCase {
    private func ep(_ id: String, _ s: Int, _ e: Int, played: Bool = false, pos: Int64? = nil, last: String? = nil) -> Item {
        var ud = "\"Played\":\(played)"
        if let pos { ud += ",\"PlaybackPositionTicks\":\(pos)" }
        if let last { ud += ",\"LastPlayedDate\":\"\(last)\"" }
        let json = "{\"Id\":\"\(id)\",\"Name\":\"n\(id)\",\"Type\":\"Episode\",\"ParentIndexNumber\":\(s),\"IndexNumber\":\(e),\"RunTimeTicks\":13200000000,\"UserData\":{\(ud)}}"
        return try! JSONDecoder().decode(Item.self, from: Data(json.utf8))
    }
    private func secs(_ it: Item) -> Double {
        let t = Double(it.UserData?.PlaybackPositionTicks ?? 0) / 10_000_000
        return t > 30 ? t : 0
    }
    private func pick(_ eps: [Item], next: Item?) -> SeriesPlayTarget.Pick? {
        SeriesPlayTarget.pick(episodes: eps, nextUp: next, resumeAt: secs, isPlayed: { $0.UserData?.Played ?? false })
    }
    /// Seinfeld-like: 9 seasons × `per` episodes plus 2 specials.
    private func show(per: Int = 3, played: (Int, Int) -> (Bool, String?)) -> [Item] {
        var out = [ep("sp1", 0, 1), ep("sp2", 0, 2)]
        for s in 1...9 { for e in 1...per {
            let p = played(s, e)
            out.append(ep("s\(s)e\(e)", s, e, played: p.0, last: p.1))
        } }
        return out
    }

    // MARK: Play target

    func testOwnerCaseAfterLastWatchedBeatsNextUp() {
        // S1 and S2 played (S2E12 last at 16:07), S8 still played from earlier (14:29): Play S3:E1, not S9:E1
        let eps = show(per: 12) { s, e in
            if s == 1 || s == 2 { return (true, "2026-12-01T\(s == 2 && e == 12 ? "16:07" : "15:\(String(format: "%02d", e))"):00.0000000Z") }
            if s == 8 { return (true, "2026-12-01T14:29:00Z") }
            return (false, nil)
        }
        let nextUp = eps.first { $0.id == "s9e1" }
        let p = pick(eps, next: nextUp)
        XCTAssertEqual(p?.item.id, "s3e1")
        XCTAssertEqual(p?.reason, .afterLastWatched)
        XCTAssertEqual(p.map(SeriesPlayTarget.logLine), "series play: after last watched S2E12 \u{2192} S3E1")
    }

    func testInProgressStillWins() {
        var eps = show { s, _ in s == 1 ? (true, "2026-12-01T10:00:00Z") : (false, nil) }
        eps.append(ep("s5e2x", 5, 2, pos: 6_000_000_000))
        XCTAssertEqual(pick(eps, next: nil)?.reason, .inProgress)
    }

    func testLastPlayedIsFinalEpisodeWrapsToFirstUnplayed() {
        let eps = show { s, e in
            if s == 9 && e == 3 { return (true, "2026-12-01T20:00:00Z") }
            if s == 1 { return (true, "2026-11-01T20:00:00Z") }
            return (false, nil)
        }
        let p = pick(eps, next: nil)
        XCTAssertEqual(p?.item.id, "s2e1"); XCTAssertEqual(p?.reason, .afterLastWatched)
    }

    func testSkipsPlayedEpisodesAfterTheLastOne() {
        let eps = show { s, e in
            if s == 2 && e == 1 { return (true, "2026-12-01T20:00:00Z") }
            if s == 2 && e == 2 { return (true, "2026-11-01T20:00:00Z") }
            return (false, nil)
        }
        XCTAssertEqual(pick(eps, next: nil)?.item.id, "s2e3")
    }

    func testAllPlayedFallsBackToFirstEpisode() {
        let eps = show { _, _ in (true, "2026-12-01T20:00:00Z") }
        let p = pick(eps, next: nil)
        XCTAssertEqual(p?.item.id, "s1e1"); XCTAssertEqual(p?.reason, .firstEpisode)
    }

    func testNothingPlayedUsesNextUpThenFirst() {
        let eps = show { _, _ in (false, nil) }
        XCTAssertEqual(pick(eps, next: nil)?.item.id, "s1e1")
        XCTAssertEqual(pick(eps, next: eps[5])?.reason, .nextUp)
    }

    func testSpecialsIgnoredForLastWatched() {
        var eps = show { s, e in s == 1 && e == 1 ? (true, "2026-11-01T20:00:00Z") : (false, nil) }
        eps[0] = ep("sp1", 0, 1, played: true, last: "2026-12-02T20:00:00Z")
        XCTAssertEqual(pick(eps, next: nil)?.item.id, "s1e2")
    }

    // MARK: Menu

    func testMenuVisibilityPerType() {
        XCTAssertEqual(Rewatch.entries(type: "Series"), [.rewatch, .markUnwatched, .markWatched])
        XCTAssertEqual(Rewatch.entries(type: "BoxSet"), [.rewatch, .playFromStart, .markUnwatched, .markWatched])
        for t in ["Movie", "Season", "Episode", "Person", nil] { XCTAssertEqual(Rewatch.entries(type: t), [], t ?? "nil") }
    }

    func testMenuLayoutWatchFirstForEveryone() {
        // Non-admin: only the Watch section
        let user = ItemMoreMenu.layout(watch: ["Rewatch series\u{2026}", "a", "b"], admin: [], delete: false)
        XCTAssertEqual(user.options.first, "Watch")
        XCTAssertEqual(user.headers, [0])
        XCTAssertEqual(user.target(1), .watch(0))
        // Admin: Watch on top, then Admin, then Danger zone
        let admin = ItemMoreMenu.layout(watch: ["r", "u", "w"], admin: ["Edit metadata…", "Open in web dashboard"], delete: true)
        XCTAssertEqual(admin.options, ["Watch", "r", "u", "w", "Admin", "Edit metadata…", "Open in web dashboard", "Danger zone", "Delete\u{2026}"])
        XCTAssertEqual(admin.headers, [0, 4, 7])
        XCTAssertEqual(admin.target(5), .admin(0))
        XCTAssertEqual(admin.target(8), .delete)
        XCTAssertEqual(admin.target(4), .header)
        // A movie (no Watch) keeps the old admin menu
        let movie = ItemMoreMenu.layout(watch: [], admin: ["x"], delete: true)
        XCTAssertEqual(movie.options, ["Admin", "x", "Danger zone", "Delete\u{2026}"])
        XCTAssertEqual(movie.headers, [0, 2])
    }

    func testTitlesAndTruncation() {
        XCTAssertEqual(Rewatch.title(.rewatch, type: "Series", name: "Seinfeld"), "Rewatch series\u{2026}")
        XCTAssertEqual(Rewatch.title(.rewatch, type: "BoxSet", name: "X"), "Rewatch collection\u{2026}")
        XCTAssertEqual(Rewatch.title(.markUnwatched, type: "Series", name: "Seinfeld"), "Mark whole series as unwatched\u{2026}")
        XCTAssertEqual(Rewatch.title(.markWatched, type: "Series", name: "Seinfeld"), "Mark whole series as watched")
        XCTAssertEqual(Rewatch.title(.markUnwatched, type: "BoxSet", name: "X", filmCount: 4), "Mark all 4 films unwatched")
        XCTAssertEqual(Rewatch.title(.markWatched, type: "BoxSet", name: "X", filmCount: 4), "Mark all 4 films watched")
        let long = Rewatch.shortName("The Lord of the Rings Extended Edition Collection Deluxe")
        XCTAssertTrue(long.hasSuffix("\u{2026}"))
        XCTAssertLessThanOrEqual(long.count, Rewatch.maxNameLength)
        XCTAssertEqual(Rewatch.shortName("Seinfeld"), "Seinfeld")
    }

    func testRewatchLabelsAreNameFreeAndTipHasFullName() {
        let box = "The Chronicles of Riddick Collection (Extended Director's Cut Edition)"
        let film = "The Chronicles of Riddick: Pitch Black (Unrated Director's Cut)"
        for type in ["Series", "BoxSet"] {
            for e in Rewatch.entries(type: type) {
                let label = Rewatch.title(e, type: type, name: box, filmCount: 3)
                XCTAssertFalse(label.contains("Riddick"), label)
                XCTAssertFalse(label.contains("\u{201C}"), label)
            }
        }
        XCTAssertEqual(Rewatch.tip(.rewatch, type: "BoxSet", name: box, firstFilm: film), "Starts again with \(film)")
        XCTAssertEqual(Rewatch.tip(.rewatch, type: "BoxSet", name: box), "Starts \(box) again from the first film")
        XCTAssertEqual(Rewatch.tip(.rewatch, type: "Series", name: box), "Starts \(box) again from the first episode")
        XCTAssertNil(Rewatch.tip(.markWatched, type: "BoxSet", name: box))
        let tips = ItemMoreMenu.tips(watch: [Rewatch.tip(.rewatch, type: "BoxSet", name: box, firstFilm: film), nil, nil])
        XCTAssertEqual(tips, [1: "Starts again with \(film)"])
        let m = ItemMoreMenu.layout(watch: ["Rewatch collection\u{2026}", "a", "b"], admin: [], delete: false)
        XCTAssertEqual(m.target(1), .watch(0))   // tip index 1 is the Rewatch row
    }

    func testConfirmationCountsExcludeSpecials() {
        // 171 regular episodes over 9 seasons (19 each) + 2 specials
        var eps = [ep("sp1", 0, 1), ep("sp2", 0, 2)]
        for s in 1...9 { for e in 1...19 { eps.append(ep("s\(s)e\(e)", s, e)) } }
        let c = Rewatch.seriesConfirm(name: "Seinfeld", episodes: eps)
        XCTAssertEqual(c.title, "Rewatch Seinfeld?")
        XCTAssertEqual(c.text, "All 171 episodes (9 seasons) are marked unwatched and playback starts at S1:E1. Your watch history, statistics and Trakt stay unchanged.")
        XCTAssertEqual(c.button, "Rewatch")
        XCTAssertEqual(Rewatch.firstEpisode(eps)?.id, "s1e1")
        let b = Rewatch.collectionConfirm(name: "Alien", films: 4)
        XCTAssertEqual(b.text, "All 4 films are marked unwatched and the collection starts from the first film. Your watch history, statistics and Trakt stay unchanged.")
        XCTAssertEqual(Rewatch.markUnwatchedConfirm(name: "Seinfeld", episodes: eps).text,
                       "All 171 episodes (9 seasons) are marked unwatched. Your watch history, statistics and Trakt stay unchanged.")
    }

    func testSeriesRequestsClearPositionsAndNeverTrakt() {
        let eps = [ep("a", 1, 1, played: true), ep("b", 1, 2, pos: 9_000_000_000), ep("c", 3, 1, played: true, pos: 600_000_000)]
        let r = Rewatch.seriesRequests(userId: "u", seriesId: "ser", episodes: eps,
                                       hasPosition: { ($0.UserData?.PlaybackPositionTicks ?? 0) > 0 })
        XCTAssertEqual(r.map(\.method), ["DELETE", "DELETE", "DELETE"])
        XCTAssertEqual(r.map(\.path), ["/Users/u/PlayedItems/ser", "/Users/u/PlayedItems/b", "/Users/u/PlayedItems/c"])
        XCTAssertFalse(r.contains { $0.path.lowercased().contains("trakt") || $0.path.contains("/sync/") })
    }

    /// Source guard: the rewatch code paths never call Trakt and mark collections with name: nil (Trakt only
    /// runs for named clicks).
    func testRewatchCodeHasNoTraktCall() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for f in ["Sources/Shared/Rewatch.swift", "Sources/Classic/Glass3DRewatch.swift"] {
            let s = try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
            XCTAssertFalse(s.contains("Trakt.shared"), f)
        }
        let ui = try String(contentsOf: root.appendingPathComponent("Sources/Classic/Glass3DRewatch.swift"), encoding: .utf8)
        XCTAssertTrue(ui.contains("setCollectionPlayed(item.id, false, name: nil)"))
        XCTAssertTrue(ui.contains("markSeriesUnwatched("))
    }
}

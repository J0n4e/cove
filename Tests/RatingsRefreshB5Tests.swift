import XCTest
@testable import Cove

/// Beta 5: ratings-only weekly refresh (write-back rule, lock skip) and the collection Cast & Crew grouping
/// (a person who directed and acted shows in both rows).
final class RatingsRefreshB5Tests: XCTestCase {
    typealias P = RatingsRefreshPlan

    func testWriteBackTakesOnlyTheRefreshedRatings() {
        let saved: [String: Any] = ["Name": "Heat", "Overview": "old text", "Genres": ["Crime"], "CommunityRating": 7.1,
                                    "CriticRating": 80, "TagItems": [["Name": "x", "Id": 1] as [String: Any]]]
        let refreshed: [String: Any] = ["Name": "Heat (new)", "Overview": "replaced", "Genres": ["Drama"],
                                        "CommunityRating": 8.3, "CriticRating": 88]
        let w = P.writeBack(saved: saved, refreshed: refreshed)
        XCTAssertEqual(w["CommunityRating"] as? Double, 8.3)
        XCTAssertEqual(P.rating(w["CriticRating"]), 88)
        XCTAssertEqual(w["Name"] as? String, "Heat")
        XCTAssertEqual(w["Overview"] as? String, "old text")
        XCTAssertEqual(w["Genres"] as? [String], ["Crime"])
        XCTAssertNotNil(w["TagItems"])
        XCTAssertTrue(P.ratingsChanged(saved: saved, written: w))
    }

    func testWriteBackKeepsOldRatingWhenRefreshReturnsNone() {
        let saved: [String: Any] = ["CommunityRating": 6.5, "CriticRating": 70]
        let w = P.writeBack(saved: saved, refreshed: ["CommunityRating": NSNull()])
        XCTAssertEqual(P.rating(w["CommunityRating"]), 6.5)
        XCTAssertEqual(P.rating(w["CriticRating"]), 70)
        XCTAssertFalse(P.ratingsChanged(saved: saved, written: w))
        let fresh = P.writeBack(saved: [:], refreshed: ["CriticRating": 91])
        XCTAssertEqual(P.rating(fresh["CriticRating"]), 91)
        XCTAssertNil(fresh["CommunityRating"])
    }

    func testLockedRatingsAreSkipped() {
        XCTAssertTrue(P.isLocked(["LockedFields": ["CommunityRating"]]))
        XCTAssertTrue(P.isLocked(["LockedFields": ["criticrating"]]))
        XCTAssertTrue(P.isLocked(["LockData": true]))
        XCTAssertFalse(P.isLocked(["LockedFields": ["Overview", "Genres"]]))
        XCTAssertFalse(P.isLocked([:]))
    }

    func testRefreshRequestAndPollingRules() {
        XCTAssertTrue(P.path(itemId: "a").contains("ReplaceAllMetadata=true"))
        XCTAssertTrue(P.path(itemId: "a").contains("ReplaceAllImages=false"))
        XCTAssertEqual(P.itemPath(itemId: "i1", userId: "u1", jellyfin: true), "/Items/i1?userId=u1")
        XCTAssertTrue(P.itemPath(itemId: "i1", userId: "u1", jellyfin: false).hasPrefix("/Users/u1/Items/i1"))
        XCTAssertFalse(P.refreshDone(before: "2026-01-01", now: "2026-01-01"))
        XCTAssertTrue(P.refreshDone(before: "2026-01-01", now: "2026-12-22"))
        XCTAssertTrue(P.refreshDone(before: nil, now: "2026-12-22"))
    }

    func testMismatchesListOnlyChangedKeptFields() {
        let saved: [String: Any] = ["Name": "A", "Overview": "o", "Genres": ["G"], "Taglines": [String](), "OfficialRating": "R"]
        XCTAssertEqual(P.mismatches(saved: saved, check: saved), [])
        XCTAssertEqual(P.mismatches(saved: saved, check: ["Name": "A", "Overview": "x", "Genres": ["G"], "OfficialRating": "R"]),
                       ["Overview"])
    }

    // MARK: Collections: director who acts

    private func person(_ id: String, _ type: String, role: String? = nil) -> Full.Person {
        Full.Person(Id: id, Name: "N" + id, Role: role, Type: type)
    }

    func testCollectionDirectorWhoActsIsInBothRows() {
        let films = [
            CollectionFilm(Id: "f1", Name: "One", People: [person("ce", "Director"), person("ce", "Actor", role: "Man"),
                                                            person("a", "Actor", role: "Hero")]),
            CollectionFilm(Id: "f2", Name: "Two", People: [person("ce", "Director"), person("a", "Actor", role: "Hero")]),
        ]
        let rows = DetailCrew.split(collection: CollectionTextBlock.castEntries(films))
        XCTAssertEqual(rows.crew.map(\.person.Id), ["ce"])
        XCTAssertEqual(rows.crew.first?.group, .directors)
        XCTAssertEqual(rows.crew.first?.person.Role, "Director · 2 films")
        XCTAssertEqual(rows.cast.map(\.person.Id), ["a", "ce"])
        XCTAssertEqual(rows.cast.last?.person.Role, "Man · 1")
        // a director who also wrote still shows once in the crew row
        let w = [CollectionFilm(Id: "f", Name: "F", People: [person("d", "Director"), person("d", "Writer")])]
        XCTAssertEqual(DetailCrew.split(collection: CollectionTextBlock.castEntries(w)).crew.map(\.person.Id), ["d"])
    }
}

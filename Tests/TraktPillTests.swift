import XCTest
@testable import Cove

/// The About card always offers a Trakt pill when the item has an id (Jellyfin sends no Trakt link).
final class TraktPillTests: XCTestCase {
    private let imdb = URL(string: "https://www.imdb.com/title/tt1517268")!

    func testAddedWhenMissing() {
        let r = TraktLink.withTrakt([("IMDb", imdb)], ids: ["imdb": "tt1517268", "tmdb": "346698"], kind: "movie")
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r.last?.0, "Trakt")
        XCTAssertEqual(TraktLink.parse(r.last!.1), TraktLink.Parsed(provider: "imdb", id: "tt1517268", type: "movie"))
    }

    func testNotDuplicatedWhenServerSentOne() {
        let t = URL(string: "https://trakt.tv/search/tmdb/346698?id_type=movie")!
        XCTAssertEqual(TraktLink.withTrakt([("Trakt", t)], ids: ["tmdb": "346698"], kind: "movie").count, 1)
    }

    func testNoIdsNoPill() {
        XCTAssertEqual(TraktLink.withTrakt([("IMDb", imdb)], ids: [:], kind: "movie").count, 1)
    }

    func testShowAndEpisodeTypes() {
        XCTAssertEqual(TraktLink.parse(TraktLink.withTrakt([], ids: ["tvdb": "1"], kind: "show")[0].1)?.type, "show")
        XCTAssertEqual(TraktLink.parse(TraktLink.withTrakt([], ids: ["tvdb": "1"], kind: "episode")[0].1)?.type, "episode")
    }
}

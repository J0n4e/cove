import XCTest
@testable import Cove

/// The About card's Trakt pill: parsing the server's dead link and building the real app.trakt.tv pages.
final class TraktLinkTests: XCTestCase {
    func testParseServerLinks() {
        XCTAssertEqual(TraktLink.parse(URL(string: "https://trakt.tv/search/tmdb/603?id_type=movie")!),
                       .init(provider: "tmdb", id: "603", type: "movie"))
        XCTAssertEqual(TraktLink.parse(URL(string: "https://trakt.tv/search/imdb/tt0133093?id_type=movie")!),
                       .init(provider: "imdb", id: "tt0133093", type: "movie"))
        XCTAssertEqual(TraktLink.parse(URL(string: "https://trakt.tv/search/tvdb/81189?id_type=show")!),
                       .init(provider: "tvdb", id: "81189", type: "show"))
        XCTAssertEqual(TraktLink.parse(URL(string: "https://trakt.tv/search/tvdb/349232?id_type=episode")!)?.type, "episode")
        XCTAssertEqual(TraktLink.parse(URL(string: "https://trakt.tv/search/tmdb/603")!)?.type, nil)
        XCTAssertNil(TraktLink.parse(URL(string: "https://www.imdb.com/title/tt0133093")!))
        XCTAssertNil(TraktLink.parse(URL(string: "https://app.trakt.tv/movies/the-matrix-1999")!))
        XCTAssertNil(TraktLink.parse(URL(string: "https://trakt.tv/search/foo/1")!))
    }

    func testIsTrakt() {
        XCTAssertTrue(TraktLink.isTrakt(name: "Trakt", url: URL(string: "https://example.com")!))
        XCTAssertTrue(TraktLink.isTrakt(name: "x", url: URL(string: "https://trakt.tv/search/tmdb/1")!))
        XCTAssertFalse(TraktLink.isTrakt(name: "IMDb", url: URL(string: "https://www.imdb.com/title/tt1")!))
        XCTAssertFalse(TraktLink.isTrakt(name: "x", url: URL(string: "https://nottrakt.tv/")!))
    }

    func testPreferredIdOrderAndIds() {
        let ids = TraktLink.ids(["Imdb": "tt1", "Tmdb": "2", "Tvdb": "3", "Other": "9", "Zap2It": ""])
        XCTAssertEqual(ids, ["imdb": "tt1", "tmdb": "2", "tvdb": "3"])
        XCTAssertEqual(TraktLink.preferredId(ids)?.provider, "imdb")
        XCTAssertEqual(TraktLink.preferredId(["tmdb": "2", "tvdb": "3"])?.provider, "tmdb")
        XCTAssertEqual(TraktLink.preferredId(["tvdb": "3"])?.id, "3")
        XCTAssertNil(TraktLink.preferredId([:]))
    }

    @MainActor func testApiPath() {
        XCTAssertEqual(TraktLink.apiPath(provider: "imdb", id: "tt0133093", type: "movie"), "/search/imdb/tt0133093?type=movie")
        XCTAssertEqual(Trakt.url(TraktLink.apiPath(provider: "tvdb", id: "81189", type: "show")).absoluteString,
                       "https://api.trakt.tv/search/tvdb/81189?type=show")
    }

    func testSlugFromAnswer() {
        let movie = #"[{"type":"movie","score":1000,"movie":{"title":"The Matrix","year":1999,"ids":{"trakt":481,"slug":"the-matrix-1999","imdb":"tt0133093","tmdb":603}}}]"#
        XCTAssertEqual(TraktLink.slug(from: Data(movie.utf8), type: "movie"), "the-matrix-1999")
        XCTAssertNil(TraktLink.slug(from: Data(movie.utf8), type: "show"))
        let show = #"[{"type":"show","show":{"ids":{"slug":"breaking-bad"}}}]"#
        XCTAssertEqual(TraktLink.slug(from: Data(show.utf8), type: "show"), "breaking-bad")
        XCTAssertNil(TraktLink.slug(from: Data("[]".utf8), type: "movie"))
        XCTAssertNil(TraktLink.slug(from: Data("nope".utf8), type: "movie"))
    }

    func testPageURLs() {
        XCTAssertEqual(TraktLink.pageURL(kind: "movie", slug: "the-matrix-1999")?.absoluteString, "https://app.trakt.tv/movies/the-matrix-1999")
        XCTAssertEqual(TraktLink.pageURL(kind: "show", slug: "breaking-bad")?.absoluteString, "https://app.trakt.tv/shows/breaking-bad")
        XCTAssertEqual(TraktLink.pageURL(kind: "episode", slug: "breaking-bad", season: 2, episode: 5)?.absoluteString,
                       "https://app.trakt.tv/shows/breaking-bad/seasons/2/episodes/5")
        XCTAssertEqual(TraktLink.pageURL(kind: "episode", slug: "breaking-bad", season: nil, episode: 5)?.absoluteString,
                       "https://app.trakt.tv/shows/breaking-bad")
    }

    func testSearchFallbackNeverOldLink() {
        XCTAssertEqual(TraktLink.searchURL(imdb: "tt0133093", title: "The Matrix", year: 1999).absoluteString,
                       "https://app.trakt.tv/search?query=tt0133093")
        XCTAssertEqual(TraktLink.searchURL(imdb: nil, title: "The Matrix", year: 1999).absoluteString,
                       "https://app.trakt.tv/search?query=The%20Matrix%201999")
        XCTAssertEqual(TraktLink.searchURL(imdb: "", title: "Tom & Jerry+", year: nil).absoluteString,
                       "https://app.trakt.tv/search?query=Tom%20%26%20Jerry%2B")
        XCTAssertFalse(TraktLink.searchURL(imdb: nil, title: "x", year: nil).path.contains("/search/"))
    }

    func testKind() {
        XCTAssertEqual(TraktLink.kind(type: "Movie", parsed: nil), "movie")
        XCTAssertEqual(TraktLink.kind(type: "Series", parsed: nil), "show")
        XCTAssertEqual(TraktLink.kind(type: "Episode", parsed: nil), "episode")
        XCTAssertEqual(TraktLink.kind(type: nil, parsed: .init(provider: "tvdb", id: "1", type: "show")), "show")
        XCTAssertEqual(TraktLink.kind(type: nil, parsed: nil), "movie")
    }

    @MainActor func testResolveWithoutClientIdOpensSearch() async {
        guard Trakt.shared.clientId.isEmpty else { return }
        let ctx = TraktLink.Context(kind: "movie", ids: [:], title: "The Matrix", year: 1999)
        let u = await TraktLink.resolve(URL(string: "https://trakt.tv/search/imdb/tt0133093?id_type=movie")!, context: ctx) { nil }
        XCTAssertEqual(u.absoluteString, "https://app.trakt.tv/search?query=tt0133093")
    }
}

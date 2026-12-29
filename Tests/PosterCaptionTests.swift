import XCTest
@testable import Cove

/// The line under a poster: year, IMDb / TMDB rating, 🍅.
final class PosterCaptionTests: XCTestCase {
    private func line(_ year: String, series: Bool = false, _ community: Double?, _ critic: Double?, imdb: String? = "tt1",
                      showYear: Bool = true, showRatings: Bool = true) -> String {
        PosterCaption.plain(PosterCaption.parts(year: year, isSeries: series, community: community, critic: critic, imdbId: imdb,
                                                showYear: showYear, showRatings: showRatings))
    }

    func testMovieLine() {
        XCTAssertEqual(line("2026", 6.3, 79), "2026 · IMDb 6.3 · 🍅 79%")
        XCTAssertEqual(line("2024", 5.8, nil), "2024 · TMDB 5.8")
        XCTAssertEqual(line("2024", nil, 40), "2024 · 🍅 40%")
        XCTAssertEqual(line("2024", nil, nil), "2024")
        XCTAssertEqual(line("2024", 0, 0), "2024", "0 means not rated")
        XCTAssertEqual(line(" ", 7, nil), "TMDB 7.0", "no year: no separator")
        XCTAssertEqual(line(" ", nil, nil), "")
    }

    func testSwitches() {
        XCTAssertEqual(line("2026", 6.3, 79, showRatings: false), "2026")
        XCTAssertEqual(line("2026", 6.3, 79, showYear: false), "IMDb 6.3 · 🍅 79%")
        XCTAssertEqual(line("2026", 6.3, 79, showYear: false, showRatings: false), "")
    }

    func testShowsStayNarrowEnough() {
        XCTAssertEqual(line("2007 – 2019", series: true, 8.7, 79), "2007 – 2019 · IMDb 8.7")
        XCTAssertEqual(line("2019", series: true, 8.7, 79), "2019 · IMDb 8.7 · 🍅 79%")
    }

    func testOnlyMoviesAndShowsHaveRatings() throws {
        func item(_ type: String) throws -> Item {
            try JSONDecoder().decode(Item.self, from: Data(#"{"Id":"1","Name":"N","Type":"\#(type)","ProductionYear":2020,"CommunityRating":7.5,"CriticRating":89,"ProviderIds":{"Imdb":"tt1"}}"#.utf8))
        }
        func text(_ i: Item) -> String { PosterCaption.plain(PosterCaption.parts(i, showYear: true, showRatings: true)) }
        XCTAssertEqual(text(try item("Movie")), "2020 · IMDb 7.5 · 🍅 89%")
        XCTAssertEqual(text(try item("Series")), "2020 · IMDb 7.5 · 🍅 89%")
        XCTAssertEqual(text(try item("BoxSet")), "2020")
        XCTAssertEqual(text(try item("Episode")), "2020")
    }
}

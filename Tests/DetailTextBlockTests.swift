import XCTest
@testable import Cove

/// Detail page info block (v1.20.5): fact chips, credits line, Cast & Crew grouping.
final class DetailTextBlockTests: XCTestCase {
    typealias B = DetailTextBlock
    let ticks: Int64 = 142 * 60 * 10_000_000   // 2h 22m

    // MARK: Chips
    func testSeriesChips() {
        XCTAssertEqual(B.seriesChips(year: 1989, endYear: 1998, continuing: false, officialRating: "TV-PG", seasons: 9, episodes: 180),
                       ["1989–1998", "TV-PG", "9 SEASONS", "180 EPISODES"])
        XCTAssertEqual(B.seriesChips(year: 2019, endYear: nil, continuing: true, officialRating: nil, seasons: 1, episodes: 1),
                       ["2019–", "1 SEASON", "1 EPISODE"])
        XCTAssertEqual(B.seriesChips(year: nil, endYear: 1998, continuing: false, officialRating: nil, seasons: nil, episodes: 0), [])
        XCTAssertEqual(B.yearRange(year: 2010, endYear: 2010, continuing: false), "2010")
    }

    func testRuntimeAndQuality() {
        XCTAssertEqual(B.runtime(ticks), "2H 22M")
        XCTAssertEqual(B.runtime(48 * 60 * 10_000_000), "48M")
        XCTAssertEqual(B.runtime(120 * 60 * 10_000_000), "2H")
        XCTAssertNil(B.runtime(nil))
        XCTAssertEqual(B.quality(resolution: "4K", hdr: "HDR10"), "4K HDR")
        XCTAssertEqual(B.quality(resolution: "4K", hdr: "Dolby Vision"), "4K DV")
        XCTAssertEqual(B.quality(resolution: "4K", hdr: nil, videoRange: "SDR"), "4K SDR")
        XCTAssertEqual(B.quality(resolution: "1080p", hdr: nil), "1080P")
        XCTAssertNil(B.quality(resolution: nil, hdr: "HDR"))
    }

    // MARK: Credits line
    func testMovieCreditsLimitsAndOmission() {
        let c = B.credits(isSeries: false, directors: ["A", "B", "C", "D"], writers: ["W", "W"], creators: [],
                          genres: ["Drama", "Crime", "Thriller", "War"])
        XCTAssertEqual(c, [.people(lead: "Directed by ", names: "A, B, C"), .people(lead: "Written by ", names: "W"),
                           .plain("Drama · Crime · Thriller")])
        XCTAssertEqual(B.credits(isSeries: false, directors: [], writers: ["W"], creators: [], genres: []),
                       [.people(lead: "Written by ", names: "W")])
        XCTAssertEqual(B.credits(isSeries: false, directors: [], writers: [], creators: [], genres: []), [])
    }

    func testSeriesCredits() {
        XCTAssertEqual(B.credits(isSeries: true, directors: ["X"], writers: ["Larry David"], creators: ["Jerry Seinfeld"], genres: ["Comedy"]),
                       [.people(lead: "Created by ", names: "Jerry Seinfeld"), .plain("Comedy")])
        XCTAssertEqual(B.credits(isSeries: true, directors: [], writers: ["Larry David"], creators: [], genres: []),
                       [.people(lead: "Created by ", names: "Larry David")])
        XCTAssertEqual(B.credits(isSeries: true, directors: ["X"], writers: [], creators: [], genres: ["Comedy"]), [.plain("Comedy")])
    }
}

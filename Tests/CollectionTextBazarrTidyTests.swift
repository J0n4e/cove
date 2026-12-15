import XCTest
@testable import Cove

/// Beta 6: the collection page's info block across its films (CollectionTextBlock) and the tidied Subtitles
/// (Bazarr) window texts (BazarrWindowText, SubtitleFilesAPI.chips).
final class CollectionTextBazarrTidyTests: XCTestCase {
    typealias C = CollectionTextBlock

    private func person(_ id: String, _ type: String, role: String? = nil) -> Full.Person {
        Full.Person(Id: id, Name: "N" + id, Role: role, Type: type)
    }

    private func film(_ n: Int, year: Int?, rating: String? = nil, minutes: Int? = nil, score: Double? = nil,
                      genres: [String]? = nil, people: [Full.Person]? = nil) -> CollectionFilm {
        CollectionFilm(Id: "f\(n)", Name: "Film \(n)", ProductionYear: year, OfficialRating: rating,
                       RunTimeTicks: minutes.map { Int64($0) * 60 * 10_000_000 }, CommunityRating: score,
                       Genres: genres, People: people)
    }

    // MARK: Chips, average, runtime, years

    func testChipsAcrossTheFilms() {
        let films = [film(1, year: 2004, rating: "PG", minutes: 142, genres: ["Fantasy", "Adventure"]),
                     film(2, year: 2001, rating: "PG-13", minutes: 152, genres: ["Adventure", "Family"]),
                     film(3, year: 2011, rating: "PG-13", minutes: 130, genres: ["Fantasy", "Adventure"])]
        // years 2001–2011, PG-13 twice, 3 films, 424 min = 7H 4M, Adventure in all three
        XCTAssertEqual(C.chips(films), ["2001–2011", "PG-13", "3 FILMS", "7H 4M", "ADVENTURE"])
    }

    func testChipsLeaveOutWhatIsMissing() {
        XCTAssertEqual(C.chips([]), [])
        XCTAssertEqual(C.chips([film(1, year: 1999)]), ["1999", "1 FILM"])
        XCTAssertEqual(C.chips([film(1, year: nil), film(2, year: nil)]), ["2 FILMS"])
        XCTAssertEqual(C.yearRange([film(1, year: 2000), film(2, year: 2000)]), "2000")
    }

    func testTotalRuntimeOfEightFilms() {
        // the mockup: 8 films, 19H 39M = 1179 min
        let mins = [152, 161, 142, 157, 138, 153, 146, 130]
        XCTAssertEqual(mins.reduce(0, +), 1179)
        let films = mins.enumerated().map { film($0.offset, year: 2001 + $0.offset, minutes: $0.element) }
        XCTAssertEqual(DetailTextBlock.runtime(C.totalTicks(films)), "19H 39M")
        XCTAssertNil(C.totalTicks([film(1, year: 2000)]))
    }

    func testAverageRatingOfRatedFilms() {
        let films = [film(1, year: 2001, score: 7.6), film(2, year: 2002, score: 7.4), film(3, year: 2003, score: nil),
                     film(4, year: 2004, score: 8.0)]
        let a = C.averageRating(films)
        XCTAssertEqual(a?.count, 3)
        XCTAssertEqual(a?.value ?? 0, 7.7, accuracy: 0.0001)   // 23.0 / 3 = 7.67 → 7.7
        XCTAssertNil(C.averageRating([film(1, year: 2000)]))
        XCTAssertEqual(C.averageNote(count: 8), "Average of 8 films")
        XCTAssertEqual(C.averageNote(count: 1), "Average of 1 film")
    }

    // MARK: People across the films

    func testAggregatedPeopleDedupeCountAndOrder() {
        let films = [
            film(1, year: 2001, people: [person("dan", "Actor", role: "Harry Potter"), person("cc", "Director"),
                                         person("sk", "Writer"), person("jkr", "Writer"), person("rup", "Actor", role: "Ron")]),
            film(2, year: 2002, people: [person("dan", "Actor", role: "Harry Potter"), person("cc", "Director"),
                                         person("sk", "Writer"), person("rup", "Actor", role: "Ron Weasley")]),
            film(3, year: 2007, people: [person("rup", "Actor", role: "Ron Weasley"), person("dan", "Actor", role: "Harry"),
                                         person("dy", "Director"), person("dy", "Director"), person("sk", "Writer")]),
            film(4, year: 2009, people: [person("dan", "Actor", role: "Harry Potter"), person("dy", "Director"),
                                         person("cc", "Director"), person("cc", "Writer")]),
        ]
        let all = C.aggregate(films.map { $0.People ?? [] })
        // every person once per group; a director who also wrote stays only under Director
        XCTAssertEqual(all.map(\.id), ["cc", "dy", "sk", "jkr", "dan", "rup"])
        XCTAssertEqual(all.map(\.films), [3, 2, 3, 1, 4, 3])
        XCTAssertEqual(all.first { $0.id == "rup" }?.role, "Ron Weasley")   // most often played
        XCTAssertEqual(C.roleText(all[0]), "Director · 3 films")
        XCTAssertEqual(C.roleText(all[3]), "Writer · 1 film")
        XCTAssertEqual(C.roleText(all[4]), "Harry Potter · 4")

        let row = C.castEntries(films)
        XCTAssertEqual(row.map(\.person.Id), ["cc", "dy", "sk", "jkr", "dan", "rup"])
        XCTAssertEqual(row.map(\.startsGroup), [false, false, true, false, true, false])
        XCTAssertEqual(row[1].person.Role, "Director · 2 films")

        let credits = C.credits(films)
        XCTAssertEqual(credits.first, .people(lead: "Directed by ", names: "Ncc, Ndy"))
        XCTAssertEqual(credits.dropFirst().first, .people(lead: "Written by ", names: "Nsk, Njkr"))
    }

    func testCastTiesGoByBillingAndCapAtTwenty() {
        let cast = (0..<30).map { person("a\($0)", "Actor", role: "R\($0)") }
        let films = [film(1, year: 2000, people: cast), film(2, year: 2001, people: Array(cast.reversed().prefix(3)))]
        let row = C.castEntries(films)
        XCTAssertEqual(row.count, C.maxCast)
        // a29, a28, a27 are in both films (best billing: a29 first in film 2); then everyone else by billing
        XCTAssertEqual(Array(row.prefix(5).map(\.person.Id)), ["a29", "a28", "a27", "a0", "a1"])
    }

    func testCreditsCapsDirectorsAndWriters() {
        let films = (0..<6).map { i in film(i, year: 2000 + i, genres: ["Drama"],
                                           people: [person("d\(i)", "Director"), person("w\(i)", "Writer")]) }
        let c = C.credits(films)
        XCTAssertEqual(c[0], .people(lead: "Directed by ", names: "Nd0, Nd1, Nd2, Nd3"))
        XCTAssertEqual(c[1], .people(lead: "Written by ", names: "Nw0, Nw1, Nw2"))
        XCTAssertEqual(c[2], .plain("Drama"))
    }

    // MARK: Bazarr window

    func testNotFoundTextForFilmsShowsAndSource() {
        let why = "Not in Bazarr: no film there has IMDb id tt0090605. Bazarr only knows the films its Radarr source hands it."
        let film = BazarrWindowText.notFoundMessage(why: why, title: "Aliens", series: false, nexcrate: true)
        XCTAssertEqual(film, "Bazarr only knows films that nexcrate sends it. Add Aliens in nexcrate, then try again.")
        XCTAssertFalse(film.contains("tt0090605"))   // the id goes to the debug log only
        XCTAssertEqual(BazarrWindowText.notFoundMessage(why: why, title: "Aliens", series: false, nexcrate: false),
                       "Bazarr only knows films that Radarr sends it. Add Aliens in Radarr, then try again.")
        XCTAssertEqual(BazarrWindowText.notFoundHint(title: "Dark", series: true, nexcrate: true),
                       "Bazarr only knows shows that nexcrate sends it. Add Dark in nexcrate, then try again.")
        XCTAssertEqual(BazarrWindowText.notFoundHint(title: "Dark", series: true, nexcrate: false),
                       "Bazarr only knows shows that Sonarr sends it. Add Dark in Sonarr, then try again.")
        // other reasons keep their own short text
        XCTAssertEqual(BazarrWindowText.notFoundMessage(why: "Not in Bazarr: the show is there, but not season 1 episode 2 (no file for it in Bazarr yet?).",
                                                        title: "Dark", series: true, nexcrate: true),
                       "The show is there, but not season 1 episode 2 (no file for it in Bazarr yet?).")
        XCTAssertEqual(BazarrWindowText.notFoundMessage(why: "Couldn't read this title from the media server.", title: "X",
                                                        series: false, nexcrate: true),
                       "Couldn't read this title from the media server.")
    }

    func testSubtitleLineAndHeight() {
        XCTAssertEqual(BazarrWindowText.subtitle(name: "Aliens", year: 1986), "Aliens (1986)")
        XCTAssertEqual(BazarrWindowText.subtitle(name: "Aliens", year: nil), "Aliens")
        XCTAssertEqual(BazarrWindowText.subtitle(name: "Pilot", year: 2017, seriesName: "Dark", season: 1, episode: 2),
                       "Dark · S1:E2 · Pilot")
        XCTAssertLessThan(BazarrWindowText.notFoundHeight(files: 0), BazarrWindowText.notFoundHeight(files: 1))
        XCTAssertLessThan(BazarrWindowText.notFoundHeight(files: 1), 400)
    }

    func testSubtitleFileChips() {
        let srt = ServerSubtitleFile(index: 3, path: "/m/Aliens/Aliens.1986.en.srt", language: "en", title: "English",
                                     forced: false, hi: false, codec: "subrip")
        XCTAssertEqual(SubtitleFilesAPI.chips(srt), ["ENGLISH", "SRT", "EXTERNAL"])
        let pgs = ServerSubtitleFile(index: 4, path: "/m/x.sup", language: nil, title: "", forced: true, hi: true,
                                     codec: "PGSSUB", external: false)
        XCTAssertEqual(SubtitleFilesAPI.chips(pgs), ["PGS", "EMBEDDED", "HI", "FORCED"])
        // no codec from the server: the file's extension
        let ass = ServerSubtitleFile(index: 5, path: "/m/x.ro.ass", language: "und", title: "", forced: false, hi: false)
        XCTAssertEqual(SubtitleFilesAPI.chips(ass), ["ASS", "EXTERNAL"])
        XCTAssertEqual(SubtitleFilesAPI.format(codec: nil, path: "/m/noext"), nil)
        XCTAssertEqual(SubtitleFilesAPI.format(codec: "webvtt", path: ""), "VTT")
    }
}

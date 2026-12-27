import XCTest
@testable import Cove

/// Activity → History search, filters and CSV export (Sources/Shared/HistoryFilter.swift).
final class HistoryFilterB6Tests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = utc; return c }
    private func date(_ s: String) -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = utc
        f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: s)!
    }
    private func play(_ id: String, name: String = "Film", type: String = "Movie", method: String = "DirectPlay",
                      client: String = "Cove", device: String = "Mac", user: String = "u1", userName: String = "Jonas",
                      day: String = "2026-12-20", time: String = "20:15", seconds: Int = 2700) -> StatsPlay {
        var p = StatsPlay(id: id, start: date(day + " " + time), day: day, itemId: "i" + id, name: name, type: type,
                          client: client, device: device, method: method, seconds: seconds)
        p.userId = user; p.userName = userName
        return p
    }
    private let now = { () -> Date in
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: "2026-12-23 12:00")!
    }()
    private func all(_ f: HistoryFilter = HistoryFilter(), _ ps: [StatsPlay], years: [String: Int] = [:]) -> [String] {
        f.apply(ps, years: years, now: now, calendar: cal).map(\.id)
    }

    // MARK: Search

    func testSearchAnyOrderCaseAndDiacritics() {
        let p = play("1", name: "Moromeții - s1e2 - Întoarcerea acasă", type: "Episode")
        XCTAssertTrue(HistoryFilter.matches(p, query: "acasa morometii"))
        XCTAssertTrue(HistoryFilter.matches(p, query: "ÎNTOARCEREA"))
        XCTAssertTrue(HistoryFilter.matches(p, query: "moro into"))   // prefixes
        XCTAssertFalse(HistoryFilter.matches(p, query: "moromete 1999"))
        XCTAssertTrue(HistoryFilter.matches(p, query: "  "))
    }

    func testSearchSeriesAndEpisodeName() {
        let p = play("1", name: "The Office - s2e4 - Fire Drill", type: "Episode")
        XCTAssertTrue(HistoryFilter.matches(p, query: "office"))
        XCTAssertTrue(HistoryFilter.matches(p, query: "drill fire"))
        XCTAssertFalse(HistoryFilter.matches(p, query: "parks"))
    }

    func testSearchYear() {
        let p = play("1", name: "Parasite")
        XCTAssertTrue(HistoryFilter.matches(p, query: "parasite 2019", year: 2019))
        XCTAssertTrue(HistoryFilter.matches(p, query: "2019", year: 2019))
        XCTAssertFalse(HistoryFilter.matches(p, query: "2019", year: 2020))
        XCTAssertFalse(HistoryFilter.matches(p, query: "2019"))
        var f = HistoryFilter(); f.query = "2019"
        XCTAssertEqual(all(f, [p, play("2", name: "Joker")], years: ["i1": 2019, "i2": 2019 + 0]).sorted(), ["1", "2"])
        XCTAssertEqual(all(f, [p, play("2", name: "Joker")], years: ["i1": 2019]), ["1"])
    }

    func testNormalise() {
        XCTAssertEqual(HistoryFilter.normalise("Ștefan ȚARĂ"), "stefan tara")
        XCTAssertEqual(HistoryFilter.words("Spider-Man: No Way Home"), ["spider", "man", "no", "way", "home"])
    }

    // MARK: Filters

    func testKindFilter() {
        let ps = [play("m"), play("e", name: "Show - s1e1 - Pilot", type: "Episode")]
        var f = HistoryFilter(); f.kind = .movies
        XCTAssertEqual(all(f, ps), ["m"])
        f.kind = .episodes
        XCTAssertEqual(all(f, ps), ["e"])
        f.kind = .all
        XCTAssertEqual(all(f, ps).count, 2)
    }

    func testMethodFilter() {
        let ps = [play("dp", method: "DirectPlay"), play("ds", method: "DirectStream"), play("tc", method: "Transcode (v:h264 a:aac)")]
        var f = HistoryFilter()
        f.method = .directPlay; XCTAssertEqual(all(f, ps), ["dp"])
        f.method = .directStream; XCTAssertEqual(all(f, ps), ["ds"])
        f.method = .transcode; XCTAssertEqual(all(f, ps), ["tc"])
    }

    func testDeviceFilterAndOptions() {
        let ps = [play("a", client: "Cove", device: "Mac"), play("b", client: "Emby Web", device: "Safari"), play("c", client: "Cove", device: "Mac")]
        XCTAssertEqual(HistoryFilter.devices(ps), ["Cove · Mac", "Emby Web · Safari"])
        var f = HistoryFilter(); f.device = "Emby Web · Safari"
        XCTAssertEqual(all(f, ps), ["b"])
    }

    func testUserFilter() {
        let ps = [play("a", user: "aaaa-1111"), play("b", user: "bbbb2222")]
        var f = HistoryFilter(); f.user = "AAAA1111"
        XCTAssertEqual(all(f, ps), ["a"])
        f.user = ""
        XCTAssertEqual(all(f, ps).count, 2)
    }

    func testPeriodFilter() {
        let ps = [play("new", day: "2026-12-20"), play("old", day: "2026-11-01"), play("older", day: "2025-06-01")]
        var f = HistoryFilter(); f.period = StatsRange.week.rawValue
        XCTAssertEqual(all(f, ps), ["new"])
        f.period = StatsRange.month.rawValue; XCTAssertEqual(all(f, ps), ["new"])
        f.period = StatsRange.year.rawValue; XCTAssertEqual(all(f, ps), ["new", "old"])
        f.period = StatsRange.all.rawValue; XCTAssertEqual(all(f, ps), ["new", "old", "older"])
    }

    func testCombinedNewestFirst() {
        let ps = [play("1", name: "Dune", method: "Transcode", time: "18:00"),
                  play("2", name: "Dune", method: "Transcode", time: "21:00"),
                  play("3", name: "Dune", method: "DirectPlay"),
                  play("4", name: "Dune - s1e1 - Dune", type: "Episode", method: "Transcode")]
        var f = HistoryFilter(); f.query = "dune"; f.kind = .movies; f.method = .transcode; f.period = StatsRange.year.rawValue
        XCTAssertEqual(all(f, ps), ["2", "1"])
        XCTAssertTrue(f.narrows(defaultUser: ""))
        XCTAssertEqual(f.cleared.query, "")
        XCTAssertEqual(f.cleared.kind, .all)
        XCTAssertEqual(f.cleared.period, StatsRange.year.rawValue)
        XCTAssertFalse(f.cleared.narrows(defaultUser: ""))
    }

    func testEmptyResult() {
        var f = HistoryFilter(); f.query = "nothing here"
        XCTAssertEqual(all(f, [play("1")]), [])
        XCTAssertEqual(all(f, []), [])
        XCTAssertEqual(HistoryCSV.text([]), "\u{FEFF}" + HistoryCSV.header.joined(separator: ",") + "\r\n")
    }

    func testPrefsRoundTripDropsQuery() {
        let d = UserDefaults(suiteName: "HistoryFilterB6Tests")!
        d.removePersistentDomain(forName: "HistoryFilterB6Tests")
        var f = HistoryFilter(); f.query = "dune"; f.user = "u9"; f.kind = .episodes; f.method = .transcode; f.device = "Cove · Mac"; f.period = 2
        f.save(server: "HTTPS://Emby.Example", defaults: d)
        let back = HistoryFilter.load(server: "https://emby.example", defaults: d)
        XCTAssertEqual(back?.query, "")
        XCTAssertEqual(back?.user, "u9"); XCTAssertEqual(back?.kind, .episodes); XCTAssertEqual(back?.method, .transcode)
        XCTAssertEqual(back?.device, "Cove · Mac"); XCTAssertEqual(back?.period, 2)
        XCTAssertNil(HistoryFilter.load(server: "other", defaults: d))
    }

    func testYearsDecode() {
        let json = #"{"Items":[{"Id":"a","ProductionYear":2019},{"Id":"b"}]}"#
        XCTAssertEqual(HistoryFilter.years(Data(json.utf8)), ["a": 2019])
    }

    // MARK: CSV

    func testCSVHeaderBOMAndRows() {
        let ps = [play("1", name: "Moromeții - s1e2 - Întoarcerea, \"acasă\"", type: "Episode", method: "DirectStream",
                       client: "Cove", device: "Mac", userName: "Jonas", time: "20:15", seconds: 2700),
                  play("2", name: "Film", time: "09:05", seconds: 5520)]
        let text = HistoryCSV.text(ps, timeZone: utc)
        XCTAssertTrue(text.hasPrefix("\u{FEFF}Date,Time,User,Title,Series,Season,Episode,Type,Duration (minutes),Play method,Device,App\r\n"))
        let lines = text.dropFirst().components(separatedBy: "\r\n")
        XCTAssertEqual(lines.count, 4)   // header, 2 rows, trailing empty
        XCTAssertEqual(lines[1], "2026-12-20,20:15,Jonas,\"Întoarcerea, \"\"acasă\"\"\",Moromeții,1,2,Episode,45,Direct stream,Mac,Cove")
        XCTAssertEqual(lines[2], "2026-12-20,09:05,Jonas,Film,,,,Movie,92,Direct play,Mac,Cove")
        let data = HistoryCSV.data(ps, timeZone: utc)
        XCTAssertEqual(Array(data.prefix(3)), [0xEF, 0xBB, 0xBF])
        XCTAssertEqual(String(data: data, encoding: .utf8), text)
    }

    func testCSVOneRowPerPlayNotCollapsed() {
        let ps = [play("1", name: "Dune"), play("2", name: "Dune"), play("3", name: "Dune")]
        XCTAssertEqual(StatsHistoryText.cards(ps.map { p in
            StatsPlay(id: p.id, start: p.start, day: p.day, itemId: "same", name: p.name, type: p.type, client: p.client,
                      device: p.device, method: p.method, seconds: p.seconds)
        }).count, 1)
        XCTAssertEqual(HistoryCSV.text(ps).components(separatedBy: "\r\n").count, 5)
    }

    func testCSVFieldQuoting() {
        XCTAssertEqual(HistoryCSV.field("plain"), "plain")
        XCTAssertEqual(HistoryCSV.field("a,b"), "\"a,b\"")
        XCTAssertEqual(HistoryCSV.field("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(HistoryCSV.field("two\nlines"), "\"two\nlines\"")
    }

    func testFileNameAndToast() {
        XCTAssertEqual(HistoryCSV.fileName(server: "Home", date: date("2026-12-23 10:00"), timeZone: utc), "Cove History Home 2026-12-23.csv")
        XCTAssertEqual(HistoryCSV.fileName(server: "https://a.b", date: date("2026-12-23 10:00"), timeZone: utc), "Cove History https---a.b 2026-12-23.csv")
        XCTAssertEqual(HistoryCSV.toastText(1), "Exported 1 play")
        XCTAssertEqual(HistoryCSV.toastText(12), "Exported 12 plays")
    }

    func testHelpMentionsHistorySearch() {
        let t = HelpTopics.all.first { $0.id == "activity" }
        XCTAssertNotNil(t)
        XCTAssertTrue(t?.bodyText.contains("Export CSV…") == true)
        XCTAssertTrue(t?.bodyText.contains("Clear filters") == true)
    }
}

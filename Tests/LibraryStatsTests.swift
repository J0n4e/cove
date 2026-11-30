import XCTest
@testable import Cove

/// Cove Helper 0.3.0-beta.9 Library Stats: decoding the /CoveHelper/Stats answers (full, partial, nulls omitted),
/// mapping them onto Cove's own view models (same numbers as Cove's computation), the fallback rules, permissions,
/// the Info/Status blocks, settings schema 5 and the Cove Helper tab card.
final class LibraryStatsTests: XCTestCase {
    private var utc: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }()

    private func play(_ id: String, day: String, hour: Int = 20, item: String? = nil, name: String = "Movie",
                      type: String = "Movie", seconds: Int = 3600, user: String = "u1", userName: String = "Ann",
                      device: String = "Mac") -> StatsPlay {
        let p = day.split(separator: "-").compactMap { Int($0) }
        let start = utc.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: hour))!
        var s = StatsPlay(id: id, start: start, day: day, itemId: item ?? id, name: name, type: type,
                          client: "Cove", device: device, method: "DirectPlay", seconds: seconds)
        s.userId = user; s.userName = userName
        return s
    }
    private func ep(_ id: String, day: String, series: String = "Lost", n: Int = 1, user: String = "u1", userName: String = "Ann",
                    hour: Int = 21) -> StatsPlay {
        play(id, day: day, hour: hour, item: "e\(n)", name: "\(series) - s1e\(n) - Ep \(n)", type: "Episode", seconds: 1800,
             user: user, userName: userName)
    }

    // MARK: JSON the way the plugin writes it

    private func playJSON(_ p: StatsPlay?) -> Any {
        guard let p else { return NSNull() }
        let h = utc.component(.hour, from: p.start), m = utc.component(.minute, from: p.start)
        return ["Id": p.id, "Day": p.day, "Time": String(format: "%02d:%02d", h, m), "ItemId": p.itemId, "Name": p.name,
                "Type": p.type, "Client": p.client, "Device": p.device, "Method": p.method, "Seconds": p.seconds,
                "RemoteAddress": p.remoteAddress, "UserId": p.userId, "UserName": p.userName]
    }
    private func bingeJSON(_ b: InsightsBinge?) -> Any {
        guard let b else { return NSNull() }
        return ["Series": b.series, "User": b.user, "Day": b.day, "Episodes": b.episodes, "Seconds": b.seconds, "ItemId": b.itemId]
    }
    private func insightsJSON(_ d: InsightsData) -> [String: Any] {
        var o: [String: Any] = ["Count": d.count, "Weekdays": d.weekdays, "Hours": d.hours,
                                "Binge": bingeJSON(d.binge), "Longest": playJSON(d.longest),
                                "Genres": d.genres.map { ["Label": $0.label, "Seconds": $0.seconds, "Plays": $0.plays] },
                                "Trend": ["Movies": d.trend.movies, "Episodes": d.trend.episodes, "PrevMovies": d.trend.prevMovies,
                                          "PrevEpisodes": d.trend.prevEpisodes, "HasPrevious": d.trend.hasPrevious],
                                "Split": ["New": d.split.new, "Rewatch": d.split.rewatch], "Quiet": d.quiet]
        if let s = d.busiestDay { o["BusiestDay"] = ["Index": s.index, "Seconds": s.seconds] }
        if let s = d.busiestHour { o["BusiestHour"] = ["Index": s.index, "Seconds": s.seconds] }
        if let p = d.popular { o["Popular"] = ["Title": p.title, "ItemId": p.itemId, "Show": p.show, "Plays": p.plays, "Users": p.users] }
        if let f = d.finish { o["Finish"] = ["Seconds": f.seconds, "Movies": f.movies] }
        return o
    }
    private func data(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }

    // MARK: Insights

    func testInsightsMappingGivesCovesOwnNumbers() throws {
        let cur = [play("1", day: "2026-11-02", hour: 21, item: "m1", name: "Dune", seconds: 9900),
                   play("2", day: "2026-11-03", item: "m1", name: "Dune", seconds: 600, user: "u2", userName: "Bob"),
                   play("3", day: "2026-11-05", item: "m1", name: "Dune", seconds: 1200),
                   ep("4", day: "2026-11-04", n: 1), ep("5", day: "2026-11-04", n: 2, hour: 22), ep("6", day: "2026-11-04", n: 3, hour: 23)]
        let prev = [play("7", day: "2026-10-01", item: "m2", name: "Heat", user: "u3", userName: "Cleo")]
        let genres = ["m1": ["Science Fiction"], "e1": ["Drama"], "e2": ["Drama"], "e3": ["Drama"]]
        let expected = Insights.data(current: cur, previous: prev, hasPrevious: true, genres: genres, calendar: utc)
        let answer: [String: Any] = ["Ready": true, "ComputedUtc": "2026-11-30T03:00:00.0000000Z", "Stale": false,
                                     "PlaybackReportingAvailable": true, "MaxDataAge": -1,
                                     "Ranges": [["Range": "month", "Days": 30, "FirstDay": "2026-11-01", "LastDay": "2026-11-30",
                                                 "Data": insightsJSON(expected)]]]
        let dto = LibraryStatsDTO.decode(LibraryStatsDTO.Insights.self, data(answer))
        XCTAssertNotNil(dto)
        XCTAssertEqual(dto?.maxDataAge, -1)
        let d = try XCTUnwrap(LibraryStatsMap.insights(try XCTUnwrap(dto?.ranges?.first?.data), range: .month, calendar: utc))
        XCTAssertEqual(d, expected, "the server's numbers land in the same InsightsData Cove computes")
        let pick = LibraryStatsPlan.insights(dto, range: .month, status: 200)
        XCTAssertNotNil(pick.value)
        XCTAssertEqual(pick.source?.stale, false)
        XCTAssertNotNil(pick.source?.computed)
        XCTAssertTrue(pick.log("insights").hasPrefix("stats: insights from server (computed "))
    }

    func testInsightsContractSampleDecodes() throws {
        let j = #"""
        {"Ready":true,"ComputedUtc":"2026-11-30T03:00:00.0000000Z","Stale":true,"PlaybackReportingAvailable":true,"MaxDataAge":-1,
         "Ranges":[{"Range":"month","Days":30,"FirstDay":"2026-11-01","LastDay":"2026-11-30","Data":{
           "Count":182,"Weekdays":[3600,0,7200,0,0,10800,5400],
           "Hours":[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,25200,0,0],
           "BusiestDay":{"Index":5,"Seconds":10800},"BusiestHour":{"Index":21,"Seconds":25200},
           "Binge":{"Series":"Lost","User":"Ann","Day":"2026-11-14","Episodes":6,"Seconds":15840,"ItemId":"12345"},
           "Longest":{"Id":"2026-11-20-4711","Day":"2026-11-20","Time":"20:05","ItemId":"998","Name":"Dune: Part Two","Type":"Movie",
             "Client":"Cove","Device":"Mac","Method":"DirectPlay","Seconds":9900,"RemoteAddress":"192.168.1.20",
             "UserId":"4c0ea7608f3a41629a0a43a2f23fbb4c","UserName":"Ann"},
           "Genres":[{"Label":"Drama","Seconds":54000,"Plays":40}],
           "Trend":{"Movies":12,"Episodes":170,"PrevMovies":10,"PrevEpisodes":150,"HasPrevious":true,"MoviesChange":20,"EpisodesChange":13},
           "Split":{"New":150,"Rewatch":32},
           "Popular":{"Title":"Lost","ItemId":"12345","Show":true,"Plays":40,"Users":["Ann","Bob"]},
           "Quiet":["Cleo"],"Finish":{"Seconds":90000,"Movies":3}}}]}
        """#
        let dto = LibraryStatsDTO.decode(LibraryStatsDTO.Insights.self, Data(j.utf8))
        let d = try XCTUnwrap(LibraryStatsPlan.insights(dto, range: .month, status: 200).value)
        XCTAssertEqual(d.count, 182)
        XCTAssertEqual(d.busiestDay, InsightsSlot(index: 5, seconds: 10800))
        XCTAssertEqual(d.busiestHour?.index, 21)
        XCTAssertEqual(d.binge?.episodes, 6)
        XCTAssertEqual(d.longest?.id, "2026-11-20-4711")
        XCTAssertEqual(d.longest?.remoteAddress, "192.168.1.20")
        XCTAssertEqual(d.trend.moviesChange, 20, "Cove's own rule gives the same change")
        XCTAssertEqual(d.trend.episodesChange, 13)
        XCTAssertEqual(d.split.newPercent, 82)
        XCTAssertEqual(d.popular?.users, ["Ann", "Bob"])
        XCTAssertEqual(d.quiet, ["Cleo"])
        XCTAssertEqual(d.finish, InsightsFinish(seconds: 90000, movies: 3))
        XCTAssertEqual(LibraryStatsPlan.insights(dto, range: .month, status: 200).source?.stale, true)
        XCTAssertTrue(LibraryStatsPlan.insights(dto, range: .year, status: 200).description.contains("range missing"))
    }

    func testInsightsPartialAndNullsOmitted() throws {
        let j = #"{"Ready":true,"PlaybackReportingAvailable":true,"Ranges":[{"Range":"all","Data":{"Count":0,"Longest":null,"Quiet":[]}}]}"#
        let d = try XCTUnwrap(LibraryStatsPlan.insights(LibraryStatsDTO.decode(LibraryStatsDTO.Insights.self, Data(j.utf8)),
                                                        range: .all, status: 200).value)
        XCTAssertEqual(d.count, 0)
        XCTAssertEqual(d.weekdays, Array(repeating: 0, count: 7))
        XCTAssertEqual(d.hours.count, 24)
        XCTAssertNil(d.longest); XCTAssertNil(d.binge); XCTAssertNil(d.popular); XCTAssertNil(d.finish)
        XCTAssertFalse(d.trend.hasPrevious, "All has nothing to compare with")
        // Wrong shapes are Cove's to compute
        let bad = #"{"Ready":true,"PlaybackReportingAvailable":true,"Ranges":[{"Range":"month","Data":{"Weekdays":[1,2]}}]}"#
        XCTAssertNil(LibraryStatsPlan.insights(LibraryStatsDTO.decode(LibraryStatsDTO.Insights.self, Data(bad.utf8)), range: .month, status: 200).value)
    }

    // MARK: Fallback selection

    func testFallbackSelection() {
        let ok = LibraryStatsDTO.decode(LibraryStatsDTO.Insights.self,
                                        Data(#"{"Ready":true,"PlaybackReportingAvailable":true,"Ranges":[{"Range":"month","Data":{}}]}"#.utf8))
        func why(_ p: LibraryStatsPlan.Pick<InsightsData>) -> String { p.description }
        XCTAssertEqual(why(LibraryStatsPlan.insights(ok, range: .month, status: 200)).hasPrefix("from server"), true)
        XCTAssertEqual(why(LibraryStatsPlan.insights(nil, range: .month, timedOut: true, status: nil)), "on Mac (timeout)")
        XCTAssertEqual(why(LibraryStatsPlan.insights(nil, range: .month, status: 404)), "on Mac (404)")
        XCTAssertEqual(why(LibraryStatsPlan.insights(nil, range: .month, status: 500)), "on Mac (error 500)")
        XCTAssertEqual(why(LibraryStatsPlan.insights(nil, range: .month, status: 0)), "on Mac (no answer)")
        XCTAssertEqual(why(LibraryStatsPlan.insights(nil, range: .month, status: 200)), "on Mac (decode failure)")
        XCTAssertNil(LibraryStatsDTO.decode(LibraryStatsDTO.Insights.self, Data("<html>".utf8)))
        let notReady = LibraryStatsDTO.decode(LibraryStatsDTO.Insights.self, Data(#"{"Ready":false}"#.utf8))
        XCTAssertEqual(why(LibraryStatsPlan.insights(notReady, range: .month, status: 200)), "on Mac (not ready)")
        let noReady = LibraryStatsDTO.decode(LibraryStatsDTO.Insights.self, Data("{}".utf8))
        XCTAssertEqual(why(LibraryStatsPlan.insights(noReady, range: .month, status: 200)), "on Mac (not ready)", "Ready omitted = not ready")
        let noPR = LibraryStatsDTO.decode(LibraryStatsDTO.Insights.self, Data(#"{"Ready":true,"PlaybackReportingAvailable":false,"Ranges":[]}"#.utf8))
        XCTAssertEqual(why(LibraryStatsPlan.insights(noPR, range: .month, status: 200)), "on Mac (no Playback Reporting on the server)")
        XCTAssertEqual(LibraryStatsPlan.precheck(isJellyfin: true, capability: true, endpoint: .insights, isAdmin: true), "Jellyfin")
        XCTAssertEqual(LibraryStatsPlan.precheck(isJellyfin: false, capability: false, endpoint: .insights, isAdmin: true), "no capability")
        XCTAssertNil(LibraryStatsPlan.precheck(isJellyfin: false, capability: true, endpoint: .cleanup, isAdmin: true))
        XCTAssertEqual(LibraryStatsPlan.timeout, 4)
        XCTAssertEqual(LibraryStatsPlan.Pick<Int>.mac("404").log("cleanup"), "stats: cleanup on Mac (404)")
    }

    // MARK: Year in review

    func testYearMappingGivesCovesOwnNumbers() throws {
        let plays = [play("1", day: "2026-01-03", item: "m1", name: "Dune", seconds: 9000, device: "TV"),
                     play("2", day: "2026-03-12", item: "m1", name: "Dune", seconds: 3000, device: "TV"),
                     ep("3", day: "2026-03-12", n: 1), ep("4", day: "2026-03-12", n: 2, hour: 22),
                     play("5", day: "2025-12-31", item: "m9", name: "Old")]
        let genres = ["m1": ["Science Fiction"], "e1": ["Drama"], "e2": ["Drama"]]
        let r = YearAggregate.review(plays, year: 2026, genres: genres, calendar: utc)
        func top(_ t: StatsTop, _ eps: Int? = nil) -> [String: Any] {
            var o: [String: Any] = ["Id": t.id, "Title": t.title, "ItemId": t.itemId, "Seconds": t.seconds, "Plays": t.plays]
            if let eps { o["Episodes"] = eps }
            return o
        }
        var review: [String: Any] = ["Year": r.year, "Seconds": r.seconds, "Movies": r.movies, "Episodes": r.episodes,
                                     "ActiveDays": r.activeDays, "TopMovies": r.topMovies.map { top($0) },
                                     "TopShows": r.topShows.map { top($0.top, $0.episodes) }, "Months": r.months,
                                     "Binge": bingeJSON(r.binge), "First": playJSON(r.first), "Last": playJSON(r.last),
                                     "IsEmpty": r.isEmpty]
        if let g = r.topGenre { review["TopGenre"] = g }
        if let m = r.busiestMonth { review["BusiestMonth"] = m }
        if let w = r.weekday { review["Weekday"] = w }
        if let h = r.hour { review["Hour"] = h }
        if let d = r.device { review["Device"] = d }
        let answer: [String: Any] = ["Ready": true, "ComputedUtc": "2026-11-30T03:00:00Z", "Stale": false,
                                     "PlaybackReportingAvailable": true, "Limited": false, "UserId": "u1", "UserName": "Ann",
                                     "Year": 2026, "Years": [2026, 2025],
                                     "Users": [["Id": "u1", "Name": "Ann", "IsDisabled": false], ["Id": "u2", "Name": "Bob"]],
                                     "Review": review]
        let dto = try XCTUnwrap(LibraryStatsDTO.decode(LibraryStatsDTO.Year.self, data(answer)))
        let mapped = try XCTUnwrap(LibraryStatsMap.review(try XCTUnwrap(dto.review), year: 2026, calendar: utc))
        XCTAssertEqual(mapped, r, "the server's review lands in the same YearReview Cove computes")
        XCTAssertEqual(dto.years, [2026, 2025])
        XCTAssertEqual(LibraryStatsMap.users(dto.users).map(\.name), ["Ann", "Bob"])
        XCTAssertNotNil(LibraryStatsPlan.year(dto, year: 2026, coveFull: true, status: 200).value)
        // Modes must match what Cove would build itself
        XCTAssertTrue(LibraryStatsPlan.year(dto, year: 2026, coveFull: false, status: 200).description.contains("full review"))
        XCTAssertTrue(LibraryStatsPlan.year(dto, year: 2025, coveFull: true, status: 200).description.contains("review missing"))
    }

    func testYearLimitedAndEmpty() throws {
        let j = #"{"Ready":true,"Stale":true,"PlaybackReportingAvailable":false,"Limited":true,"Year":2026,"Years":[2026],"Review":{"Year":2026,"Months":[0,0,0,0,0,0,0,0,0,0,0,0],"IsEmpty":true}}"#
        let dto = LibraryStatsDTO.decode(LibraryStatsDTO.Year.self, Data(j.utf8))
        let limited = LibraryStatsPlan.year(dto, year: 2026, coveFull: false, status: 200)
        let r = try XCTUnwrap(limited.value)
        XCTAssertTrue(r.isEmpty)
        XCTAssertNil(r.busiestMonth); XCTAssertNil(r.device); XCTAssertNil(r.topGenre)
        XCTAssertEqual(limited.source?.stale, true)
        // Cove has Playback Reporting, the server doesn't: Cove computes the full review itself
        XCTAssertEqual(LibraryStatsPlan.year(dto, year: 2026, coveFull: true, status: 200).description,
                       "on Mac (no Playback Reporting on the server)")
        XCTAssertEqual(LibraryStatsPlan.year(nil, year: 2026, coveFull: false, status: 403).description, "on Mac (error 403)")
    }

    // MARK: Cleanup

    private let cleanupJSON = #"""
    {"Ready":true,"ComputedUtc":"2026-11-30T03:00:00.0000000Z","Stale":false,"Users":6,
     "Libraries":[{"Id":"4","Name":"Movies","CollectionType":"movies"},{"Id":"7","Name":"4K","CollectionType":"movies"}],
     "Summary":{"Titles":2,"NeverWatched":1,"SizeBytes":61234567890},
     "Items":[
      {"Id":"998","Name":"Dune: Part Two","Type":"Movie","ProductionYear":2024,"LibraryIds":["7","4"],
       "CommunityRating":8.3,"CriticRating":92,"DateCreated":"2024-05-02T10:11:12.0000000Z","SizeBytes":61234567890,
       "TmdbId":693134,"ProviderIds":{"Tmdb":"693134","Imdb":"tt15239678"},"PrimaryImageTag":"a1b2c3",
       "RunTimeTicks":99600000000,"RecursiveItemCount":0,"Path":"/movies/Dune.mkv","UserCount":6,
       "WatchedBy":["Ann"],"InProgressBy":["Bob"],"PlayCount":3,"LastPlayedDate":"2026-11-20T21:00:00.0000000Z","Favourites":1,
       "NeverWatched":false,"WatchedFraction":0.16666666666666666,
       "Entries":[
        {"UserId":"a","UserName":"Ann","Played":true,"PlayCount":2,"PlaybackPositionTicks":0,
         "LastPlayedDate":"2026-11-20T21:00:00.0000000Z","IsFavorite":true,"RunTimeTicks":99600000000},
        {"UserId":"b","UserName":"Bob","Played":false,"PlayCount":1,"PlaybackPositionTicks":30000000000,"RunTimeTicks":99600000000}]},
      {"Id":"55","Name":"Lost","Type":"Series","LibraryIds":["9"],"UserCount":6,"NeverWatched":true,"WatchedFraction":0}]}
    """#

    func testCleanupMappingMatchesCovesOwnRead() throws {
        let pick = LibraryStatsPlan.cleanup(LibraryStatsDTO.decode(LibraryStatsDTO.Cleanup.self, Data(cleanupJSON.utf8)),
                                            libraryOrder: ["4", "7"], status: 200)
        let items = try XCTUnwrap(pick.value)
        XCTAssertEqual(items.count, 2)
        let m = try XCTUnwrap(items.first { $0.id == "998" })
        // Cove's own read of the same title: the facts call + every enabled user's state (4 never started it)
        let facts: [String: Any] = ["Id": "998", "Name": "Dune: Part Two", "Type": "Movie", "ProductionYear": 2024,
                                    "CommunityRating": 8.3, "CriticRating": 92, "DateCreated": "2024-05-02T10:11:12.0000000Z",
                                    "MediaSources": [["Size": NSNumber(value: Int64(61234567890))]],
                                    "ProviderIds": ["Tmdb": "693134", "Imdb": "tt15239678"], "ImageTags": ["Primary": "a1b2c3"],
                                    "RunTimeTicks": 99600000000, "Path": "/movies/Dune.mkv"]
        var map = ["998": try XCTUnwrap(Cleanup.item(facts, libraryId: "4"))]
        let users = ["a": "Ann", "b": "Bob", "c": "Cleo", "d": "Dan", "e": "Eve", "f": "Fay"]
        for (id, name) in users {
            let u = WatchActivityUser(id: id, name: name, imageTag: nil, disabled: false)
            var ud: [String: Any] = ["Played": false, "PlayCount": 0, "PlaybackPositionTicks": 0, "IsFavorite": false]
            if id == "a" { ud = ["Played": true, "PlayCount": 2, "PlaybackPositionTicks": 0, "IsFavorite": true,
                                 "LastPlayedDate": "2026-11-20T21:00:00.0000000Z"] }
            if id == "b" { ud = ["Played": false, "PlayCount": 1, "PlaybackPositionTicks": 30000000000, "IsFavorite": false] }
            Cleanup.merge([["Id": "998", "UserData": ud, "RunTimeTicks": 99600000000]], user: u, into: &map)
        }
        let c = try XCTUnwrap(map["998"])
        XCTAssertEqual(m.userCount, c.userCount)
        XCTAssertEqual(m.userCount, 6, "users the server leaves out of Entries still count")
        XCTAssertEqual(m.watchedBy, c.watchedBy)
        XCTAssertEqual(m.inProgressBy, c.inProgressBy)
        XCTAssertEqual(m.playCount, c.playCount)
        XCTAssertEqual(m.lastPlayed, c.lastPlayed)
        XCTAssertEqual(m.favourites, c.favourites)
        XCTAssertEqual(m.neverWatched, c.neverWatched)
        XCTAssertEqual(m.watchedFraction, c.watchedFraction, accuracy: 1e-12)
        XCTAssertEqual(m.watchedFraction, 0.16666666666666666, accuracy: 1e-12)
        XCTAssertEqual(m.watchedText, c.watchedText)
        XCTAssertEqual(m.sizeBytes, c.sizeBytes)
        XCTAssertEqual(m.dateAdded, c.dateAdded)
        XCTAssertEqual(m.year, c.year)
        XCTAssertEqual(m.communityRating, c.communityRating)
        XCTAssertEqual(m.criticRating, c.criticRating)
        XCTAssertEqual(m.tmdbId, c.tmdbId)
        XCTAssertEqual(m.libraryId, "4", "the first of its libraries in Cove's own order")
        XCTAssertEqual(m.item?.Id, "998")
        XCTAssertEqual(m.item?.ImageTags?["Primary"], "a1b2c3")
        XCTAssertEqual(m.item?.ProviderIds?["Imdb"], "tt15239678", "provider keys keep their case (Trakt ratings)")
        XCTAssertEqual(CleanupItem.lastPlayedText(m), CleanupItem.lastPlayedText(c))
        let s = try XCTUnwrap(items.first { $0.id == "55" })
        XCTAssertTrue(s.neverWatched)
        XCTAssertEqual(s.watchedText, "0/6")
        XCTAssertEqual(s.libraryId, "9", "a library Cove doesn't list: the server's first")
        XCTAssertNil(s.sizeBytes)
        XCTAssertEqual(Cleanup.summary(items).titles, 2)
        XCTAssertEqual(Cleanup.summary(items).neverWatched, 1)
        XCTAssertEqual(Cleanup.summary(items).sizeBytes, 61234567890)
        // Sorting by "least watched" works on the padded entries as on Cove's
        XCTAssertEqual(Cleanup.sorted(items, by: .leastWatched).map(\.id), ["55", "998"])
    }

    func testCleanupNotReadyAndPartial() {
        XCTAssertEqual(LibraryStatsPlan.cleanup(LibraryStatsDTO.decode(LibraryStatsDTO.Cleanup.self, Data(#"{"Ready":false}"#.utf8)),
                                                libraryOrder: [], status: 200).description, "on Mac (not ready)")
        let empty = LibraryStatsPlan.cleanup(LibraryStatsDTO.decode(LibraryStatsDTO.Cleanup.self, Data(#"{"Ready":true}"#.utf8)),
                                             libraryOrder: [], status: 200)
        XCTAssertEqual(empty.value?.count, 0)
        // Titles without an id or of another type are skipped
        let odd = #"{"Ready":true,"Items":[{"Name":"x","Type":"Movie"},{"Id":"1","Type":"Episode"},{"Id":"2","Type":"Movie"}]}"#
        let p = LibraryStatsPlan.cleanup(LibraryStatsDTO.decode(LibraryStatsDTO.Cleanup.self, Data(odd.utf8)), libraryOrder: [], status: 200)
        XCTAssertEqual(p.value?.map(\.id), ["2"])
        XCTAssertEqual(p.value?.first?.userCount, 0)
        XCTAssertEqual(LibraryStatsMap.restoredKeys(["tmdb": "1", "imdb": "tt"]), ["Tmdb": "1", "Imdb": "tt"])
    }

    // MARK: Permissions

    @MainActor
    func testNonAdminNeverCallsAdminEndpoints() async {
        XCTAssertTrue(LibraryStatsPlan.allowed(.yearInReview, isAdmin: false))
        for e in [LibraryStatsPlan.Endpoint.insights, .cleanup, .refresh, .status] {
            XCTAssertFalse(LibraryStatsPlan.allowed(e, isAdmin: false), e.rawValue)
            XCTAssertTrue(LibraryStatsPlan.allowed(e, isAdmin: true), e.rawValue)
            XCTAssertEqual(LibraryStatsPlan.precheck(isJellyfin: false, capability: true, endpoint: e, isAdmin: false), "not admin")
        }
        XCTAssertNil(LibraryStatsPlan.precheck(isJellyfin: false, capability: true, endpoint: .yearInReview, isAdmin: false))
        let r = LibraryStatsRefresher()
        var calls: [String] = []
        let e = await r.refresh(isAdmin: false, call: { m, p in calls.append(m + " " + p); return (nil, 200) })
        XCTAssertEqual(e, "Admin rights needed.")
        XCTAssertTrue(calls.isEmpty, "a non-admin never posts Refresh nor reads Status")
    }

    @MainActor
    func testRefreshPostsThenPollsUntilDone() async {
        let r = LibraryStatsRefresher()
        r.sleep = { _ in }
        var calls: [String] = []
        var polls = 0
        let e = await r.refresh(isAdmin: true, call: { m, p in
            calls.append(m + " " + p)
            if m == "POST" { return (Data(#"{"Enabled":true,"Running":false,"ComputedUtc":"2026-11-29T03:00:00Z"}"#.utf8), 200) }
            polls += 1
            let body = polls < 3 ? #"{"LibraryStats":{"Enabled":true,"Running":true,"ComputedUtc":"2026-11-29T03:00:00Z"}}"#
                                 : #"{"LibraryStats":{"Enabled":true,"Running":false,"ComputedUtc":"2026-11-30T10:00:00Z","Items":12}}"#
            return (Data(body.utf8), 200)
        })
        XCTAssertNil(e)
        XCTAssertEqual(calls.first, "POST /CoveHelper/Stats/Refresh")
        XCTAssertEqual(calls.dropFirst().allSatisfy { $0 == "GET /CoveHelper/Status" }, true)
        XCTAssertEqual(polls, 3)
        XCTAssertEqual(r.generation, 1)
        XCTAssertFalse(r.running)
        let off = await r.refresh(isAdmin: true, call: { _, _ in (nil, 404) })
        XCTAssertEqual(off, "The server answered with error 404.")
        XCTAssertEqual(r.generation, 1)
    }

    // MARK: Info / Status / caption

    func testInfoBlockAndOverviewLine() throws {
        let on = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["manage","libraryStats"],"SettingsSchema":5,"LibraryStats":{"Enabled":true,"ComputedUtc":"2026-11-30T03:00:00.0000000Z"}}"#.utf8)))
        XCTAssertTrue(on.libraryStatsOn)
        XCTAssertFalse(on.hasNewerSettings, "schema 5 is known")
        XCTAssertGreaterThanOrEqual(CoveHelperInfo.knownSettingsSchema, 5)
        let now = try XCTUnwrap(ServerAdminDate.parse("2026-11-30T05:00:00Z"))
        XCTAssertEqual(on.libraryStatsLine(now: now), "Library Stats: on · " + ServerAdminDate.relative(on.libraryStats!.computed!, now: now))
        let off = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["manage"],"SettingsSchema":5,"LibraryStats":{"Enabled":false}}"#.utf8)))
        XCTAssertFalse(off.libraryStatsOn)
        XCTAssertEqual(off.libraryStatsLine(), "Library Stats: off")
        let never = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["libraryStats"],"LibraryStats":{"Enabled":true}}"#.utf8)))
        XCTAssertEqual(never.libraryStatsLine(), "Library Stats: on · not computed yet")
        let old = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["manage"],"SettingsSchema":4}"#.utf8)))
        XCTAssertNil(old.libraryStatsLine())
        XCTAssertFalse(old.libraryStatsOn)
    }

    func testStatusBlockLines() throws {
        let j = #"{"Version":"0.3.0-beta.9","LibraryStats":{"Enabled":true,"Running":false,"ComputedUtc":"2026-11-30T03:00:00.0000000Z","DurationSeconds":14.2,"Items":12,"PlaybackReportingAvailable":false}}"#
        let s = try XCTUnwrap(CoveHelperStatus.decode(Data(j.utf8))?.libraryStats)
        let now = try XCTUnwrap(ServerAdminDate.parse("2026-11-30T05:00:00Z"))
        XCTAssertTrue(s.line(now: now).hasPrefix("Last computed "))
        XCTAssertTrue(s.line(now: now).hasSuffix(" in 14 s · 12 titles"), s.line(now: now))
        XCTAssertEqual(s.playbackReportingLine?.hasPrefix("Playback Reporting: not found"), true)
        XCTAssertEqual(LibraryStatsStatus(running: true).line(), "Computing now\u{2026}")
        XCTAssertEqual(LibraryStatsStatus(enabled: true, error: "Disk full").line(), "Disk full")
        XCTAssertEqual(LibraryStatsStatus(enabled: true).line(), "Not computed yet")
        XCTAssertNil(LibraryStatsStatus().playbackReportingLine)
        XCTAssertEqual(LibraryStatsStatus(playbackReportingAvailable: true).playbackReportingLine, "Playback Reporting: found")
        XCTAssertNil(CoveHelperStatus.decode(Data(#"{"Version":"0.3.0"}"#.utf8))?.libraryStats, "older plugin: no block")
    }

    func testCaption() throws {
        let now = try XCTUnwrap(ServerAdminDate.parse("2026-11-30T05:00:00Z"))
        let src = LibraryStatsPlan.source("2026-11-30T03:00:00.0000000Z", stale: true)
        let rel = ServerAdminDate.relative(src.computed!, now: now)
        XCTAssertEqual(src.caption(now: now), "Calculated \(rel) on the server · newer plays since")
        XCTAssertEqual(LibraryStatsPlan.source("2026-11-30T03:00:00Z", stale: nil).caption(now: now), "Calculated \(rel) on the server")
    }

    // MARK: Settings + card

    func testConfigKeyAndCardWiring() throws {
        let with = try XCTUnwrap(CoveHelperConfig.decode(Data(#"{"Enabled":true,"LibraryStats":false,"Future":1}"#.utf8)))
        XCTAssertTrue(with.hasLibraryStats)
        XCTAssertFalse(with.settings.libraryStats)
        var s = with.settings; s.libraryStats = true
        XCTAssertEqual(with.applying(s)["LibraryStats"] as? Bool, true)
        XCTAssertEqual(with.applying(s)["Future"] as? Int, 1, "unknown keys are kept")
        let without = try XCTUnwrap(CoveHelperConfig.decode(Data(#"{"Enabled":true}"#.utf8)))
        XCTAssertFalse(without.hasLibraryStats, "older plugin: the card stays hidden")
        XCTAssertTrue(without.settings.libraryStats, "default on, as the plugin's")
        XCTAssertNil(without.applying(without.settings)["LibraryStats"], "never adds a key an older plugin doesn't know")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let tab = try String(contentsOf: root.appendingPathComponent("Sources/Classic/Glass3DServerCoveHelper.swift"), encoding: .utf8)
        XCTAssertTrue(tab.contains("if model.config?.hasLibraryStats == true { libraryStatsCard }"))
        XCTAssertTrue(tab.contains("ServerAdminCard(title: \"Library Stats\")"))
        XCTAssertTrue(tab.contains("toggle(\"Pre-compute statistics on the server\", $model.edit.libraryStats)"))
        XCTAssertTrue(tab.contains("Label(\"Compute now\""))
        let order = ["playbackInsightCard }", "libraryStatsCard }"].map { tab.range(of: $0)!.lowerBound }
        XCTAssertLessThan(order[0], order[1], "after Playback Insight")
        let card = try String(contentsOf: root.appendingPathComponent("Sources/Classic/Glass3DCoveHelperCard.swift"), encoding: .utf8)
        XCTAssertTrue(card.contains("h.libraryStatsLine()"))
    }

    @MainActor
    func testComputeNowPostsRefreshAndTakesStatus() async {
        var calls: [String] = []
        let api = ServerAdminAPI(call: { m, p in
            calls.append(m + " " + p)
            return p == "/CoveHelper/Status" ? (Data(#"{"LibraryStats":{"Enabled":true,"Running":true}}"#.utf8), 200) : (nil, 404)
        }, userId: "u", send: { m, p, _ in
            calls.append(m + " " + p)
            return (Data(#"{"Enabled":true,"Running":true}"#.utf8), 200)
        })
        let m = CoveHelperManageModel(api: api, pluginId: "x")
        let e = await m.computeStats()
        XCTAssertNil(e)
        XCTAssertEqual(calls, ["POST /CoveHelper/Stats/Refresh", "GET /CoveHelper/Status"])
        XCTAssertEqual(m.status?.libraryStats?.running, true)
        XCTAssertFalse(m.computingStats)
    }
}

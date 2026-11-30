import Foundation

// Cove Helper 0.3.0-beta.9 "Library Stats": the server pre-computes Activity → Insights, Year in review and
// Cleanup (GET /CoveHelper/Stats/*, C# LibraryStats.cs / LibraryStatsLogic.cs). Cove maps a Ready answer onto the
// SAME view models it builds itself (InsightsData, YearReview, CleanupItem), so the pages look the same; anything
// else (not Ready, 404, error, timeout, decode failure, Jellyfin, no capability, or no Playback Reporting on the
// server while Cove has it) falls back to computing on the Mac exactly as before. Pure rules here, tested in
// Tests/LibraryStatsTests.swift.

// MARK: - Answers (Emby omits nulls: everything optional)

enum LibraryStatsDTO {
    /// The plugin's PascalCase keys → camelCase properties ("ComputedUtc" → computedUtc).
    struct Key: CodingKey {
        var stringValue: String
        var intValue: Int?
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
    }
    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .custom { path in
            let k = path.last?.stringValue ?? ""
            return Key(stringValue: k.prefix(1).lowercased() + k.dropFirst())
        }
        return d
    }
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) -> T? { try? decoder().decode(type, from: data) }

    struct Play: Decodable, Equatable {
        var id: String?, day: String?, time: String?, itemId: String?, name: String?, type: String?
        var client: String?, device: String?, method: String?, seconds: Int?, remoteAddress: String?
        var userId: String?, userName: String?
    }
    struct Slot: Decodable, Equatable { var index: Int?; var seconds: Int? }
    struct Count: Decodable, Equatable { var label: String?; var seconds: Int?; var plays: Int? }
    struct Binge: Decodable, Equatable {
        var series: String?, user: String?, day: String?, episodes: Int?, seconds: Int?, itemId: String?
    }
    struct Trend: Decodable, Equatable {
        var movies: Int?, episodes: Int?, prevMovies: Int?, prevEpisodes: Int?, hasPrevious: Bool?
        var moviesChange: Int?, episodesChange: Int?
    }
    struct Split: Decodable, Equatable { var new: Int?; var rewatch: Int? }
    struct Popular: Decodable, Equatable { var title: String?, itemId: String?, show: Bool?, plays: Int?, users: [String]? }
    struct Finish: Decodable, Equatable { var seconds: Int?; var movies: Int? }
    struct InsightsData: Decodable, Equatable {
        var count: Int?, weekdays: [Int]?, hours: [Int]?, busiestDay: Slot?, busiestHour: Slot?, binge: Binge?
        var longest: Play?, genres: [Count]?, trend: Trend?, split: Split?, popular: Popular?, quiet: [String]?
        var finish: Finish?
    }
    struct InsightsRange: Decodable, Equatable {
        var range: String?, days: Int?, firstDay: String?, lastDay: String?, data: InsightsData?
    }
    struct Insights: Decodable, Equatable {
        var ready: Bool?, computedUtc: String?, stale: Bool?, playbackReportingAvailable: Bool?, maxDataAge: Int?
        var ranges: [InsightsRange]?
    }

    struct Top: Decodable, Equatable { var id: String?, title: String?, itemId: String?, seconds: Int?, plays: Int?, episodes: Int? }
    struct Review: Decodable, Equatable {
        var year: Int?, seconds: Int?, movies: Int?, episodes: Int?, activeDays: Int?
        var topMovies: [Top]?, topShows: [Top]?, topGenre: String?, months: [Int]?, busiestMonth: Int?
        var binge: Binge?, first: Play?, last: Play?, weekday: Int?, hour: Int?, device: String?, isEmpty: Bool?
    }
    struct User: Decodable, Equatable { var id: String?, name: String?, isDisabled: Bool? }
    struct Year: Decodable, Equatable {
        var ready: Bool?, computedUtc: String?, stale: Bool?, playbackReportingAvailable: Bool?, limited: Bool?
        var maxDataAge: Int?, userId: String?, userName: String?, year: Int?, years: [Int]?, users: [User]?
        var review: Review?
    }

    struct Library: Decodable, Equatable { var id: String?, name: String?, collectionType: String? }
    struct Entry: Decodable, Equatable {
        var userId: String?, userName: String?, played: Bool?, playCount: Int?, playbackPositionTicks: Int64?
        var playedPercentage: Double?, unplayedItemCount: Int?, recursiveItemCount: Int?, lastPlayedDate: String?
        var isFavorite: Bool?, runTimeTicks: Int64?
    }
    struct CleanupItem: Decodable, Equatable {
        var id: String?, name: String?, type: String?, productionYear: Int?, libraryIds: [String]?
        var communityRating: Double?, criticRating: Double?, dateCreated: String?, sizeBytes: Int64?, tmdbId: Int?
        var providerIds: [String: String]?, primaryImageTag: String?, runTimeTicks: Int64?, recursiveItemCount: Int?
        var path: String?, userCount: Int?, watchedBy: [String]?, inProgressBy: [String]?, playCount: Int?
        var lastPlayedDate: String?, favourites: Int?, neverWatched: Bool?, watchedFraction: Double?, entries: [Entry]?
    }
    struct Summary: Decodable, Equatable { var titles: Int?, neverWatched: Int?, sizeBytes: Int64? }
    struct Cleanup: Decodable, Equatable {
        var ready: Bool?, computedUtc: String?, stale: Bool?, users: Int?, libraries: [Library]?
        var summary: Summary?, items: [CleanupItem]?
    }
}

/// Info → LibraryStats (C# LibraryStatsInfoDto).
struct LibraryStatsInfo: Decodable, Equatable {
    var enabled: Bool?
    var computedUtc: String?
    enum CodingKeys: String, CodingKey { case enabled = "Enabled", computedUtc = "ComputedUtc" }
    var computed: Date? { computedUtc.flatMap(ServerAdminDate.parse) }
}

/// Status → LibraryStats, also the answer of POST /CoveHelper/Stats/Refresh (C# LibraryStatsStatusDto).
struct LibraryStatsStatus: Decodable, Equatable {
    var enabled: Bool?
    var running: Bool?
    var computedUtc: String?
    var durationSeconds: Double?
    var items: Int?
    var playbackReportingAvailable: Bool?
    var error: String?
    enum CodingKeys: String, CodingKey {
        case enabled = "Enabled", running = "Running", computedUtc = "ComputedUtc", durationSeconds = "DurationSeconds"
        case items = "Items", playbackReportingAvailable = "PlaybackReportingAvailable", error = "Error"
    }
    static func decode(_ data: Data) -> LibraryStatsStatus? { try? JSONDecoder().decode(LibraryStatsStatus.self, from: data) }
    var computed: Date? { computedUtc.flatMap(ServerAdminDate.parse) }
    var errorText: String? { error.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }

    /// "Computing now…", the error, "Last computed 2 hours ago in 14 s · 2,140 titles" or "Not computed yet".
    func line(now: Date = Date()) -> String {
        if running == true { return "Computing now\u{2026}" }
        if let e = errorText { return e }
        guard let d = computed else { return "Not computed yet" }
        var s = "Last computed " + ServerAdminDate.relative(d, now: now)
        if let t = durationSeconds { s += " in " + ServerAdminDate.duration(t) }
        let n = items ?? 0
        return s + " · \(n.formatted()) title" + (n == 1 ? "" : "s")
    }

    /// "Playback Reporting: found" / "Playback Reporting: not found (Insights are computed on the Mac)"; nil when unknown.
    var playbackReportingLine: String? {
        guard let p = playbackReportingAvailable else { return nil }
        return p ? "Playback Reporting: found" : "Playback Reporting: not found (Insights and full Year in review are computed on the Mac)"
    }
}

// MARK: - Where a page's numbers came from

struct LibraryStatsSource: Equatable {
    let computed: Date?
    let stale: Bool

    /// "Calculated 5 minutes ago on the server · newer plays since"
    func caption(now: Date = Date()) -> String {
        var s = "Calculated " + (computed.map { ServerAdminDate.relative($0, now: now) } ?? "earlier") + " on the server"
        if stale { s += " · newer plays since" }
        return s
    }
    /// "5 minutes ago" for the debug log.
    func age(now: Date = Date()) -> String { computed.map { ServerAdminDate.relative($0, now: now) } ?? "unknown" }
}

// MARK: - Decisions (pure)

enum LibraryStatsPlan {
    /// The server answer's time budget: never waited for longer.
    static let timeout: TimeInterval = 4

    enum Endpoint: String { case insights, yearInReview, cleanup, refresh, status }
    /// Insights, Cleanup, Refresh and Status are admin-only on the server; Year in review is for everyone (themselves).
    static func allowed(_ e: Endpoint, isAdmin: Bool) -> Bool { e == .yearInReview || isAdmin }

    enum Pick<T>: CustomStringConvertible {
        case server(T, LibraryStatsSource)
        case mac(String)
        var value: T? { if case .server(let v, _) = self { return v }; return nil }
        var source: LibraryStatsSource? { if case .server(_, let s) = self { return s }; return nil }
        var description: String {
            switch self {
            case .server(_, let s): return "from server (computed \(s.age()))"
            case .mac(let r): return "on Mac (\(r))"
            }
        }
        func log(_ page: String) -> String { "stats: \(page) " + description }
    }

    /// Why the server can't be asked at all (nil = ask it).
    static func precheck(isJellyfin: Bool, capability: Bool, endpoint: Endpoint, isAdmin: Bool) -> String? {
        if isJellyfin { return "Jellyfin" }
        if !capability { return "no capability" }
        if !allowed(endpoint, isAdmin: isAdmin) { return "not admin" }
        return nil
    }

    /// The common envelope: a decoded 200 in time that is Ready.
    static func envelope(timedOut: Bool, status: Int?, decoded: Bool, ready: Bool?) -> String? {
        if timedOut { return "timeout" }
        guard let s = status, s != 0 else { return "no answer" }
        if s == 404 { return "404" }
        if !(200..<300).contains(s) { return "error \(s)" }
        if !decoded { return "decode failure" }
        if ready != true { return "not ready" }
        return nil
    }

    static func source(_ computedUtc: String?, stale: Bool?) -> LibraryStatsSource {
        LibraryStatsSource(computed: computedUtc.flatMap(ServerAdminDate.parse), stale: stale == true)
    }

    // MARK: Insights

    static func insights(_ r: LibraryStatsDTO.Insights?, range: StatsRange, timedOut: Bool = false, status: Int?) -> Pick<InsightsData> {
        if let why = envelope(timedOut: timedOut, status: status, decoded: r != nil, ready: r?.ready) { return .mac(why) }
        guard let r else { return .mac("decode failure") }
        // Cove only asks while it has Playback Reporting itself, so a server without it can't stand in.
        guard r.playbackReportingAvailable == true else { return .mac("no Playback Reporting on the server") }
        guard let key = rangeKey(range),
              let block = r.ranges?.first(where: { ($0.range ?? "").lowercased() == key }), let d = block.data,
              let data = LibraryStatsMap.insights(d, range: range) else { return .mac("range missing") }
        return .server(data, source(r.computedUtc, stale: r.stale))
    }

    static func rangeKey(_ r: StatsRange) -> String? {
        switch r { case .month: return "month"; case .year: return "year"; case .all: return "all"; case .week: return nil }
    }

    // MARK: Year in review

    /// `coveFull`: Cove would build the full review itself (admin + Playback Reporting); the server's mode must match.
    static func year(_ r: LibraryStatsDTO.Year?, year: Int, coveFull: Bool, timedOut: Bool = false, status: Int?) -> Pick<YearReview> {
        if let why = envelope(timedOut: timedOut, status: status, decoded: r != nil, ready: r?.ready) { return .mac(why) }
        guard let r else { return .mac("decode failure") }
        if coveFull && r.playbackReportingAvailable != true { return .mac("no Playback Reporting on the server") }
        let serverLimited = r.limited ?? true
        if serverLimited == coveFull { return .mac(coveFull ? "server sent the limited review" : "server sent the full review") }
        guard r.year == nil || r.year == year, let rv = r.review, let out = LibraryStatsMap.review(rv, year: year) else {
            return .mac("review missing")
        }
        return .server(out, source(r.computedUtc, stale: r.stale))
    }

    // MARK: Cleanup

    static func cleanup(_ r: LibraryStatsDTO.Cleanup?, libraryOrder: [String], timedOut: Bool = false, status: Int?) -> Pick<[CleanupItem]> {
        if let why = envelope(timedOut: timedOut, status: status, decoded: r != nil, ready: r?.ready) { return .mac(why) }
        guard let r else { return .mac("decode failure") }
        let items = (r.items ?? []).compactMap { LibraryStatsMap.cleanupItem($0, libraryOrder: libraryOrder) }
        return .server(items, source(r.computedUtc, stale: r.stale))
    }
}

// MARK: - Server → Cove's own view models (pure)

enum LibraryStatsMap {
    static func play(_ p: LibraryStatsDTO.Play?, calendar: Calendar = .current) -> StatsPlay? {
        guard let p else { return nil }
        let day = p.day ?? ""
        let start = StatsDecode.time(p.time ?? "", day: day, calendar: calendar) ?? .distantPast
        return StatsPlay(id: p.id ?? "", start: start, day: day, itemId: p.itemId ?? "", name: p.name ?? "",
                         type: p.type ?? "", client: p.client ?? "", device: p.device ?? "", method: p.method ?? "",
                         seconds: p.seconds ?? 0, remoteAddress: p.remoteAddress ?? "", userId: p.userId ?? "",
                         userName: p.userName ?? "")
    }

    static func binge(_ b: LibraryStatsDTO.Binge?) -> InsightsBinge? {
        guard let b else { return nil }
        return InsightsBinge(series: b.series ?? "", user: b.user ?? "", day: b.day ?? "", episodes: b.episodes ?? 0,
                             seconds: b.seconds ?? 0, itemId: b.itemId ?? "")
    }

    static func slot(_ s: LibraryStatsDTO.Slot?) -> InsightsSlot? {
        guard let s, let i = s.index else { return nil }
        return InsightsSlot(index: i, seconds: s.seconds ?? 0)
    }

    /// nil when the arrays don't have Cove's shape (7 weekdays, 24 hours): then Cove computes it itself.
    static func insights(_ d: LibraryStatsDTO.InsightsData, range: StatsRange, calendar: Calendar = .current) -> InsightsData? {
        let w = d.weekdays ?? Array(repeating: 0, count: 7), h = d.hours ?? Array(repeating: 0, count: 24)
        guard w.count == 7, h.count == 24 else { return nil }
        let t = d.trend
        let hasPrev = t?.hasPrevious ?? (range != .all)
        return InsightsData(count: d.count ?? 0, weekdays: w, hours: h,
                            busiestDay: slot(d.busiestDay), busiestHour: slot(d.busiestHour),
                            binge: binge(d.binge), longest: play(d.longest, calendar: calendar),
                            genres: (d.genres ?? []).map { InsightsCount(label: $0.label ?? "", seconds: $0.seconds ?? 0, plays: $0.plays ?? 0) },
                            trend: InsightsTrend(movies: t?.movies ?? 0, episodes: t?.episodes ?? 0, prevMovies: t?.prevMovies ?? 0,
                                                 prevEpisodes: t?.prevEpisodes ?? 0, hasPrevious: hasPrev),
                            split: InsightsSplit(new: d.split?.new ?? 0, rewatch: d.split?.rewatch ?? 0),
                            popular: d.popular.map { InsightsPopular(title: $0.title ?? "", itemId: $0.itemId ?? "", show: $0.show ?? false,
                                                                     plays: $0.plays ?? 0, users: $0.users ?? []) },
                            quiet: d.quiet ?? [],
                            finish: d.finish.map { InsightsFinish(seconds: $0.seconds ?? 0, movies: $0.movies ?? 0) })
    }

    static func top(_ t: LibraryStatsDTO.Top) -> StatsTop {
        StatsTop(id: t.id ?? t.itemId ?? t.title ?? "", title: t.title ?? "", itemId: t.itemId ?? "", seconds: t.seconds ?? 0, plays: t.plays ?? 0)
    }

    /// nil when the months don't have Cove's shape (12 values).
    static func review(_ r: LibraryStatsDTO.Review, year: Int, calendar: Calendar = .current) -> YearReview? {
        let months = r.months ?? Array(repeating: 0, count: 12)
        guard months.count == 12 else { return nil }
        let device = r.device.flatMap { $0.isEmpty ? nil : $0 }
        return YearReview(year: r.year ?? year, seconds: r.seconds ?? 0, movies: r.movies ?? 0, episodes: r.episodes ?? 0,
                          activeDays: r.activeDays ?? 0, topMovies: (r.topMovies ?? []).map(top),
                          topShows: (r.topShows ?? []).map { YearShow(top: top($0), episodes: $0.episodes ?? 0) },
                          topGenre: r.topGenre.flatMap { $0.isEmpty ? nil : $0 }, months: months, busiestMonth: r.busiestMonth,
                          binge: binge(r.binge), first: play(r.first, calendar: calendar), last: play(r.last, calendar: calendar),
                          weekday: r.weekday, hour: r.hour, device: device)
    }

    static func users(_ us: [LibraryStatsDTO.User]?) -> [StatsServerUser] {
        (us ?? []).compactMap { u in
            guard let id = u.id, !id.isEmpty else { return nil }
            return StatsServerUser(id: id, name: u.name ?? "", lastActivity: nil, imageTag: nil)
        }
    }

    /// A user's state, as `WatchActivity.entry(item:user:)` reads it from /Users/{u}/Items.
    static func entry(_ e: LibraryStatsDTO.Entry) -> WatchActivityEntry {
        var ud: [String: Any] = ["Played": e.played ?? false, "PlayCount": e.playCount ?? 0,
                                 "PlaybackPositionTicks": NSNumber(value: e.playbackPositionTicks ?? 0),
                                 "IsFavorite": e.isFavorite ?? false]
        if let p = e.playedPercentage { ud["PlayedPercentage"] = p }
        if let u = e.unplayedItemCount { ud["UnplayedItemCount"] = u }
        if let l = e.lastPlayedDate { ud["LastPlayedDate"] = l }
        var o: [String: Any] = ["UserData": ud]
        if let r = e.recursiveItemCount { o["RecursiveItemCount"] = r }
        if let t = e.runTimeTicks { o["RunTimeTicks"] = NSNumber(value: t) }
        let user = WatchActivityUser(id: e.userId ?? "", name: e.userName ?? "", imageTag: nil, disabled: false)
        return WatchActivity.entry(item: o, user: user).0
    }

    /// Placeholder user id for the users the server leaves out of `Entries` (they haven't started the title).
    static let notStartedPrefix = "server-not-started-"

    /// The server's title → Cove's CleanupItem. `Entries` is compact (users who haven't started it are left out), so
    /// "not started" entries are added up to the server's `UserCount`: watched/userCount/watchedFraction then match.
    /// `libraryOrder`: Cove's own library order; the first of the title's libraries in that order is used.
    static func cleanupItem(_ c: LibraryStatsDTO.CleanupItem, libraryOrder: [String]) -> CleanupItem? {
        guard let id = c.id, !id.isEmpty, let type = c.type, ["Movie", "Series"].contains(type) else { return nil }
        let libs = c.libraryIds ?? []
        let lib = libraryOrder.first { libs.contains($0) } ?? libs.first
        var o: [String: Any] = ["Id": id, "Name": c.name ?? "", "Type": type]
        if let y = c.productionYear { o["ProductionYear"] = y }
        if let v = c.communityRating { o["CommunityRating"] = v }
        if let v = c.criticRating { o["CriticRating"] = v }
        if let v = c.dateCreated { o["DateCreated"] = v }
        if let v = c.providerIds { o["ProviderIds"] = restoredKeys(v) }
        if let t = c.primaryImageTag, !t.isEmpty { o["ImageTags"] = ["Primary": t] }
        if let v = c.runTimeTicks { o["RunTimeTicks"] = NSNumber(value: v) }
        if let v = c.recursiveItemCount { o["RecursiveItemCount"] = v }
        if let v = c.path { o["Path"] = v }
        let item = (try? JSONSerialization.data(withJSONObject: o)).flatMap { try? JSONDecoder().decode(Item.self, from: $0) }
        var entries = (c.entries ?? []).map(entry)
        let missing = max(0, (c.userCount ?? entries.count) - entries.count)
        for n in 0..<missing {
            entries.append(WatchActivityEntry(user: WatchActivityUser(id: notStartedPrefix + String(n), name: "", imageTag: nil, disabled: false)))
        }
        let tmdb = c.tmdbId ?? Cleanup.tmdbId(c.providerIds.map { $0 as [String: Any] })
        return CleanupItem(id: id, name: c.name ?? "", type: type, year: c.productionYear, libraryId: lib,
                           communityRating: c.communityRating, criticRating: c.criticRating,
                           dateAdded: c.dateCreated.flatMap(WatchActivity.isoDate),
                           sizeBytes: type == "Movie" ? c.sizeBytes : nil, item: item, entries: entries, tmdbId: tmdb)
    }

    /// The decoder lower-cases the first letter of every key, dictionary keys included: "tmdb" → "Tmdb".
    static func restoredKeys(_ d: [String: String]) -> [String: String] {
        Dictionary(d.map { ($0.key.prefix(1).uppercased() + $0.key.dropFirst(), $0.value) }) { a, _ in a }
    }
}

// MARK: - Fetching

extension Emby {
    /// Library Stats answers right now (capability listed only while the setting is on).
    var libraryStatsOn: Bool { coveHelper?.libraryStatsOn == true }

    /// GET (or POST) a /CoveHelper/Stats path, at most `LibraryStatsPlan.timeout` seconds. nil = timed out.
    func libraryStatsCall(_ path: String, query: [String: String] = [:], method: String = "GET",
                          timeout: TimeInterval = LibraryStatsPlan.timeout) async -> (Data?, Int)? {
        let s = server
        var c = URLComponents(string: s + path)
        if !query.isEmpty { c?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let u = c?.url else { return (nil, 0) }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        r.httpMethod = method
        authorize(&r)
        let req = r
        return await withTaskGroup(of: (Data?, Int)??.self) { g in
            g.addTask {
                guard let (d, resp) = try? await Net.session.data(for: req) else { return .some((nil, 0)) }
                return .some((d, (resp as? HTTPURLResponse)?.statusCode ?? 0))
            }
            g.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return .some(nil)   // timed out
            }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first ?? nil
        }
    }

    /// Insights for one range from the server, or why Cove computes it itself. Admins only (Insights needs them anyway).
    func serverInsights(_ range: StatsRange, isAdmin: Bool) async -> (LibraryStatsPlan.Pick<InsightsData>, maxDataAge: Int?) {
        if let why = LibraryStatsPlan.precheck(isJellyfin: isJellyfin, capability: libraryStatsOn, endpoint: .insights, isAdmin: isAdmin) {
            return (.mac(why), nil)
        }
        guard let key = LibraryStatsPlan.rangeKey(range) else { return (.mac("range not offered"), nil) }
        let a = await libraryStatsCall("/CoveHelper/Stats/Insights", query: ["Range": key])
        let dto = a?.0.flatMap { LibraryStatsDTO.decode(LibraryStatsDTO.Insights.self, $0) }
        return (LibraryStatsPlan.insights(dto, range: range, timedOut: a == nil, status: a?.1), dto?.maxDataAge)
    }

    /// Year in review from the server (everyone: themselves; admins: anyone). Also returns the raw answer (years, users).
    func serverYear(userId: String, year: Int?, coveFull: Bool, isAdmin: Bool) async -> (LibraryStatsPlan.Pick<YearReview>, LibraryStatsDTO.Year?) {
        if let why = LibraryStatsPlan.precheck(isJellyfin: isJellyfin, capability: libraryStatsOn, endpoint: .yearInReview, isAdmin: isAdmin) {
            return (.mac(why), nil)
        }
        // Another user's year is admin-only on the server: a non-admin only ever asks for their own.
        if !isAdmin && StatsDecode.norm(userId) != StatsDecode.norm(self.userId) { return (.mac("not admin"), nil) }
        var q = ["UserId": userId]
        if let year { q["Year"] = String(year) }
        let a = await libraryStatsCall("/CoveHelper/Stats/YearInReview", query: q)
        let dto = a?.0.flatMap { LibraryStatsDTO.decode(LibraryStatsDTO.Year.self, $0) }
        let want = year ?? dto?.year ?? Calendar.current.component(.year, from: Date())
        return (LibraryStatsPlan.year(dto, year: want, coveFull: coveFull, timedOut: a == nil, status: a?.1), dto)
    }

    /// The whole Cleanup list from the server (admins only).
    func serverCleanup(libraryOrder: [String], isAdmin: Bool) async -> LibraryStatsPlan.Pick<[CleanupItem]> {
        if let why = LibraryStatsPlan.precheck(isJellyfin: isJellyfin, capability: libraryStatsOn, endpoint: .cleanup, isAdmin: isAdmin) {
            return .mac(why)
        }
        // A big list: a little more time than the other pages, still far less than reading every user.
        let a = await libraryStatsCall("/CoveHelper/Stats/Cleanup", timeout: 2 * LibraryStatsPlan.timeout)
        let dto = a?.0.flatMap { LibraryStatsDTO.decode(LibraryStatsDTO.Cleanup.self, $0) }
        return LibraryStatsPlan.cleanup(dto, libraryOrder: libraryOrder, timedOut: a == nil, status: a?.1)
    }
}

/// The admin "Refresh" next to a server-calculated page: POST Refresh, then poll Status until the run is done.
@MainActor
final class LibraryStatsRefresher: ObservableObject {
    static let shared = LibraryStatsRefresher()
    @Published private(set) var running = false
    /// Bumped after every finished refresh: pages reload when it changes.
    @Published private(set) var generation = 0
    var sleep: (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }

    /// `call`: (method, path) → (body, status). Returns nil when done, else the error text.
    func refresh(isAdmin: Bool, call: (String, String) async -> (Data?, Int), maxPolls: Int = 300) async -> String? {
        guard LibraryStatsPlan.allowed(.refresh, isAdmin: isAdmin) else { return "Admin rights needed." }
        guard !running else { return nil }
        running = true
        defer { running = false }
        let (d, st) = await call("POST", "/CoveHelper/Stats/Refresh")
        guard (200..<300).contains(st) else { return st == 0 ? "The server didn't answer." : "The server answered with error \(st)." }
        let before = d.flatMap(LibraryStatsStatus.decode)?.computedUtc
        var seenRunning = d.flatMap(LibraryStatsStatus.decode)?.running == true
        for _ in 0..<maxPolls {
            if Task.isCancelled { return nil }
            await sleep(2)
            let (sd, ss) = await call("GET", "/CoveHelper/Status")
            guard ss == 200, let sd, let s = CoveHelperStatus.decode(sd)?.libraryStats else { continue }
            if s.running == true { seenRunning = true; continue }
            if let e = s.errorText { return e }
            if seenRunning || s.computedUtc != before { break }
        }
        generation += 1
        DebugLog.write("stats: refreshed on the server")
        return nil
    }
}

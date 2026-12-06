import SwiftUI

/// Activity → Insights and Year in review: their state, kept while switching tabs. The plays come from
/// StatsModel's cached per-user day loader (the same requests as the Users tab), so no new raw-data paths.
@MainActor
final class InsightsModel: ObservableObject {
    /// Insights offers 30 days · 12 months · All (as Graphs).
    static let ranges: [StatsRange] = [.month, .year, .all]

    @Published var range: StatsRange = .month
    @Published var data: InsightsData?
    @Published var dataRange: StatsRange?
    @Published var loading = false
    @Published var maxDataAge: Int?             // months the plugin keeps (nil = unknown, -1 = everything)

    // Year in review
    @Published var users: [StatsServerUser] = []
    @Published var yearUserId: String = ""      // whose year (admins can pick; others: themselves)
    @Published var years: [Int] = []
    @Published var year: Int = Calendar.current.component(.year, from: Date())
    @Published var review: YearReview?
    @Published var reviewKey = ""               // "user|year" the review is for
    @Published var reviewLoading = false
    @Published var limited = false              // built from the normal API (no plugin data)
    /// Cove Helper Library Stats: where the shown Insights / review came from (nil = computed on the Mac).
    @Published var insightsSource: LibraryStatsSource?
    @Published var yearSource: LibraryStatsSource?
    /// Reviews the server sent along (prepareYear asks for the default year), by "user|year".
    private var serverReviews: [String: (YearReview, LibraryStatsSource)] = [:]
    /// Why the server's Year in review isn't used this session (nil = ask it): saves a second wait per year.
    private var yearServerOff: String?

    private var sessionKey = ""
    private var genreMap: [String: [String]] = [:]   // item id → genres (episodes: their series' genres)
    private var fallbackPlays: [StatsPlay]?
    private var retentionLoaded = false
    /// Genres are looked up for at most this many distinct played items per load (the most recent ones).
    static let genreLimit = 1500
    /// Bumped when Playback Reporting's cached rows got newer plays (the pages load again, keeping what's shown).
    @Published var revision = 0
    private var prObserver: NSObjectProtocol?

    init() {
        prObserver = NotificationCenter.default.addObserver(forName: PlaybackReportingStore.updated, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.playbackReportingUpdated() }
        }
    }

    /// Shown from the cache, then newer plays arrived: computed on the Mac pages load again (data stays visible).
    private func playbackReportingUpdated() {
        if insightsSource == nil && data != nil { insightsStale = true }
        if yearSource == nil && review != nil { yearStale = true }
        revision += 1
    }
    private var insightsStale = false
    private var yearStale = false

    private func reset(_ stats: StatsModel) {
        guard stats.currentSessionKey != sessionKey else { return }
        sessionKey = stats.currentSessionKey
        data = nil; dataRange = nil; maxDataAge = nil; retentionLoaded = false
        users = []; yearUserId = ""; years = []; review = nil; reviewKey = ""; limited = false
        genreMap = [:]; fallbackPlays = nil
        insightsSource = nil; yearSource = nil; serverReviews = [:]; yearServerOff = nil
    }

    /// After a server refresh (Library Stats): forget what was shown so the pages ask again.
    func reloadAfterRefresh() {
        // Playback Reporting's one-query cache is read in full again too
        if let server = sessionKey.split(separator: "|").first { PlaybackReportingStore.shared.invalidate(server: String(server)) }
        data = nil; dataRange = nil; insightsSource = nil
        review = nil; reviewKey = ""; yearSource = nil; serverReviews = [:]; yearServerOff = nil
    }

    /// Admin as far as Year in review knows (Policy via the profile, or Playback Reporting answering).
    private func yearAdmin(_ stats: StatsModel) -> Bool {
        ProfileModel.shared.admin == true || stats.availability == .available
    }

    // MARK: Insights

    func loadInsights(_ stats: StatsModel, _ emby: Emby) async {
        reset(stats)
        guard let service = stats.statsService, stats.availability == .available, dataRange != range || data == nil || insightsStale else { return }
        insightsStale = false
        let range = self.range
        loading = true
        defer { loading = false }
        // Cove Helper Library Stats: the server's pre-computed answer, else on the Mac exactly as before.
        let (pick, age) = await emby.serverInsights(range, isAdmin: true)   // available ⇒ admin
        DebugLog.write(pick.log("insights"))
        if let d = pick.value {
            if let age { maxDataAge = age; retentionLoaded = true } else { await loadRetention(service.fetch) }
            guard !Task.isCancelled, range == self.range else { return }
            data = d
            dataRange = range
            insightsSource = pick.source
            return
        }
        insightsSource = nil
        await loadRetention(service.fetch)
        if users.isEmpty, let u = try? await service.serverUsers() { users = u }
        stats.noteUserCount(users.count)
        let usage = (try? await service.activityAll(days: Insights.lookback(range))) ?? [:]
        let current = Set(StatsAggregate.days(range)), previous = Set(Insights.previousDays(range))
        var cur: [StatsPlay] = [], prev: [StatsPlay] = []
        for u in users {
            if Task.isCancelled { return }
            let days = StatsAggregate.activeDays(usage[StatsDecode.norm(u.id)] ?? [:])
            guard !days.isEmpty else { continue }
            let ps = await stats.cachedUserPlays(u.id, name: u.name, days: days)
            cur += ps.filter { current.contains($0.day) }
            prev += ps.filter { previous.contains($0.day) }
        }
        await loadGenres(cur, emby: emby, fetch: service.fetch)
        guard !Task.isCancelled, range == self.range else { return }
        let genres = genreMap, hasPrev = range != .all, c = cur, p = prev
        let out = await Task.detached(priority: .userInitiated) {
            Insights.data(current: c, previous: p, hasPrevious: hasPrev, genres: genres)
        }.value
        guard !Task.isCancelled, range == self.range else { return }
        data = out
        dataRange = range
    }

    /// The plugin's Max data age (admin only): Emby's named configuration, then Jellyfin's plugin configuration.
    private func loadRetention(_ fetch: StatsFetch) async {
        guard !retentionLoaded else { return }
        retentionLoaded = true
        if let r = await fetch("/System/Configuration/playback_reporting", [:]), (200..<300).contains(r.status),
           let m = InsightsRetention.maxDataAge(r.data) { maxDataAge = m; return }
        if let r = await fetch("/Plugins", [:]), (200..<300).contains(r.status), let id = InsightsRetention.pluginId(r.data),
           let c = await fetch("/Plugins/\(id)/Configuration", [:]), (200..<300).contains(c.status) {
            maxDataAge = InsightsRetention.maxDataAge(c.data)
        }
    }

    /// Item → genres for the played items not looked up yet (60 ids per request); episodes without genres of
    /// their own get their series' genres.
    private func loadGenres(_ plays: [StatsPlay], emby: Emby, fetch: StatsFetch) async {
        var want: [String] = [], seen = Set<String>()
        for p in plays.sorted(by: { $0.start > $1.start }) where genreMap[p.itemId] == nil && !p.itemId.isEmpty {
            if seen.insert(p.itemId).inserted { want.append(p.itemId) }
            if want.count == Self.genreLimit { break }
        }
        guard !want.isEmpty else { return }
        let uid = emby.userId
        let got = await Self.lookup(want, userId: uid, fetch: fetch)
        var series: [String: [String]] = [:]   // series id → episodes needing its genres
        for id in want {
            let g = got[id]
            if let g, !g.genres.isEmpty { genreMap[id] = g.genres }
            else if let s = g?.series { series[s, default: []].append(id) }
            else { genreMap[id] = [] }
        }
        if !series.isEmpty {
            let sg = await Self.lookup(Array(series.keys), userId: uid, fetch: fetch)
            for (s, eps) in series { for e in eps { genreMap[e] = sg[s]?.genres ?? [] } }
        }
    }

    private nonisolated static func lookup(_ ids: [String], userId: String, fetch: StatsFetch) async -> [String: (genres: [String], series: String?)] {
        var out: [String: (genres: [String], series: String?)] = [:]
        for start in stride(from: 0, to: ids.count, by: 60) {
            if Task.isCancelled { break }
            let c = ids[start..<min(start + 60, ids.count)]
            let q = ["Ids": c.joined(separator: ","), "Fields": "Genres", "EnableImages": "false", "EnableUserData": "false"]
            if let r = await fetch("/Users/\(userId)/Items", q), (200..<300).contains(r.status) {
                out.merge(InsightsDecode.genres(r.data)) { a, _ in a }
            }
        }
        return out
    }

    // MARK: Year in review

    var yearKey: String { yearUserId + "|\(year)" }

    /// Admins with the plugin: the users to pick from and the years with data; everyone else: themselves.
    func prepareYear(_ stats: StatsModel, _ emby: Emby) async {
        reset(stats)
        if yearUserId.isEmpty { yearUserId = emby.userId }
        guard years.isEmpty else { return }
        let full = stats.availability == .available
        let (pick, dto) = await emby.serverYear(userId: yearUserId, year: nil, coveFull: full, isAdmin: yearAdmin(stats))
        if let r = pick.value, let src = pick.source, let ys = dto?.years, !ys.isEmpty {
            if full {
                if let m = dto?.maxDataAge { maxDataAge = m; retentionLoaded = true }
                if users.isEmpty { users = LibraryStatsMap.users(dto?.users) }
                if users.isEmpty, let u = try? await stats.statsService?.serverUsers() { users = u }
            }
            years = ys
            serverReviews[yearUserId + "|\(r.year)"] = (r, src)
            if !years.contains(year), let y = years.first { year = y }
            return
        }
        if case .mac(let why) = pick {
            DebugLog.write(pick.log("year in review"))
            if why != "not ready" { yearServerOff = why }
        }
        if full, let service = stats.statsService {
            await loadRetention(service.fetch)
            if users.isEmpty, let u = try? await service.serverUsers() { users = u }
            let usage = (try? await service.activity(userId: yearUserId, days: StatsRange.all.days)) ?? [:]
            years = YearAggregate.years(days: StatsAggregate.activeDays(usage))
        } else {
            let ps = await fallback(emby)
            years = YearAggregate.years(days: ps.map(\.day))
        }
        if !years.contains(year), let y = years.first { year = y }
    }

    func loadYear(_ stats: StatsModel, _ emby: Emby) async {
        reset(stats)
        let key = yearKey, year = self.year, uid = yearUserId
        guard !uid.isEmpty, reviewKey != key || review == nil || yearStale else { return }
        yearStale = false
        reviewLoading = true
        defer { reviewLoading = false }
        // Cove Helper Library Stats first (the same review, pre-computed); on the Mac exactly as before otherwise.
        let full = stats.availability == .available
        var got = serverReviews[key]
        if let why = yearServerOff {
            DebugLog.write("stats: year in review on Mac (\(why))")
        } else if got == nil {
            let (pick, _) = await emby.serverYear(userId: uid, year: year, coveFull: full, isAdmin: yearAdmin(stats))
            DebugLog.write(pick.log("year in review"))
            if let r = pick.value, let s = pick.source { got = (r, s) }
        } else if let s = got?.1 {
            DebugLog.write("stats: year in review from server (computed \(s.age()))")
        }
        if let g = got {
            let (r, s) = g
            guard !Task.isCancelled, key == yearKey else { return }
            limited = !full
            review = r
            reviewKey = key
            yearSource = s
            return
        }
        yearSource = nil
        let plays: [StatsPlay]
        if stats.availability == .available, let service = stats.statsService {
            limited = false
            let days = YearAggregate.days(year)
            guard let last = days.last.flatMap({ StatsDecode.dayFormat.date(from: $0) }) else { return }
            let usage = (try? await service.activity(userId: uid, days: days.count, end: last)) ?? [:]
            let active = Set(days)
            let want = StatsAggregate.activeDays(usage).filter { active.contains($0) }
            let name = users.first { $0.id == uid }?.name ?? ""
            plays = await stats.cachedUserPlays(uid, name: name, days: want)
            await loadGenres(plays, emby: emby, fetch: service.fetch)
        } else {
            limited = true
            plays = await fallback(emby)
        }
        guard !Task.isCancelled, key == yearKey else { return }
        let genres = genreMap, all = plays
        let out = await Task.detached(priority: .userInitiated) { YearAggregate.review(all, year: year, genres: genres) }.value
        guard !Task.isCancelled, key == yearKey else { return }
        review = out
        reviewKey = key
    }

    /// Non-admins: played movies and episodes from the normal API (one entry per item, its last play date).
    private func fallback(_ emby: Emby) async -> [StatsPlay] {
        if let fallbackPlays { return fallbackPlays }
        let q = ["Filters": "IsPlayed", "Recursive": "true", "IncludeItemTypes": "Movie,Episode", "SortBy": "DatePlayed",
                 "SortOrder": "Descending", "Limit": "5000", "Fields": "Genres,RunTimeTicks,UserData", "EnableImages": "false"]
        var out: [StatsPlay] = []
        if let r = await emby.statsFetcher()("/Users/\(emby.userId)/Items", q), (200..<300).contains(r.status) {
            let d = InsightsDecode.playedItems(r.data)
            out = d.plays
            genreMap.merge(d.genres) { a, _ in a }
        }
        fallbackPlays = out
        return out
    }
}

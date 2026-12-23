import SwiftUI

/// Activity → History with search and filters: the plays of the chosen user (or every user) in the chosen
/// period, from StatsModel's cached per-user day loader (Playback Reporting's one-query rows when allowed).
/// Filtering itself is pure (HistoryFilter).
@MainActor
final class StatsHistoryModel: ObservableObject {
    @Published var filter = HistoryFilter() { didSet { if filter != oldValue { saveFilter() } } }
    @Published private(set) var plays: [StatsPlay] = []
    @Published private(set) var loadedKey = ""
    @Published private(set) var loading = false
    @Published private(set) var users: [StatsServerUser] = []
    @Published private(set) var years: [String: Int] = [:]
    /// Day cards shown (7 at a time, "Show more" adds the next ones).
    @Published var shownDays = StatsModel.historyPage

    private var sessionKey = ""
    private var server = ""
    private var myId = ""
    /// Years are looked up for at most this many distinct played items per load (the most recent ones).
    static let yearLimit = 1500

    var loadKey: String { "\(filter.period)|\(filter.user)" }

    /// The signed-in user: what History showed before the filters (default of the User pill).
    var defaultUser: String { myId }

    func prepare(_ stats: StatsModel, _ emby: Emby) {
        guard stats.currentSessionKey != sessionKey else { return }
        sessionKey = stats.currentSessionKey
        server = emby.server
        myId = emby.userId
        plays = []; loadedKey = ""; users = []; years = [:]; shownDays = StatsModel.historyPage
        var f = HistoryFilter.load(server: server) ?? HistoryFilter(user: emby.userId)
        f.query = ""
        filter = f
    }

    private func saveFilter() {
        guard !server.isEmpty else { return }
        filter.save(server: server)
    }

    /// The filtered plays, newest first.
    var filtered: [StatsPlay] { filter.apply(plays, years: years) }

    /// Device · app values seen in the loaded plays (the Device pill).
    var devices: [String] { HistoryFilter.devices(plays) }

    func userName(_ id: String) -> String? {
        users.first { StatsDecode.norm($0.id) == StatsDecode.norm(id) }?.name
    }

    func load(_ stats: StatsModel, _ emby: Emby, force: Bool = false) async {
        prepare(stats, emby)
        guard let service = stats.statsService, stats.availability == .available else { return }
        let key = loadKey
        guard force || key != loadedKey else { return }
        loading = true
        defer { loading = false }
        if users.isEmpty, let u = try? await service.serverUsers() { users = u; stats.noteUserCount(u.count) }
        let range = filter.range, want = filter.user
        let usage = (try? await service.activityAll(days: range.days)) ?? [:]
        var list = users.filter { want.isEmpty || StatsDecode.norm($0.id) == StatsDecode.norm(want) }
        if list.isEmpty, !want.isEmpty {   // not in the user list (yet): still that user's plays
            list = [StatsServerUser(id: want, name: want == emby.userId ? (emby.currentServer?.user ?? "") : "", lastActivity: nil, imageTag: nil)]
        }
        var out: [StatsPlay] = []
        for u in list {
            if Task.isCancelled { return }
            let days = StatsAggregate.activeDays(usage[StatsDecode.norm(u.id)] ?? [:])
            guard !days.isEmpty else { continue }
            out += await stats.cachedUserPlays(u.id, name: u.name, days: days)
        }
        guard !Task.isCancelled, key == loadKey else { return }
        plays = out
        loadedKey = key
        shownDays = StatsModel.historyPage
        await loadYears(out, userId: emby.userId, fetch: service.fetch)
    }

    /// Item → ProductionYear for the played items not looked up yet (60 ids per request), so "2019" finds a film.
    private func loadYears(_ plays: [StatsPlay], userId: String, fetch: @escaping StatsFetch) async {
        var want: [String] = [], seen = Set<String>()
        for p in plays.sorted(by: { $0.start > $1.start }) where years[p.itemId] == nil && !p.itemId.isEmpty {
            if seen.insert(p.itemId).inserted { want.append(p.itemId) }
            if want.count == Self.yearLimit { break }
        }
        guard !want.isEmpty else { return }
        let got = await Self.lookupYears(want, userId: userId, fetch: fetch)
        guard !Task.isCancelled else { return }
        years.merge(got) { a, _ in a }
    }

    private nonisolated static func lookupYears(_ ids: [String], userId: String, fetch: StatsFetch) async -> [String: Int] {
        var out: [String: Int] = [:]
        for start in stride(from: 0, to: ids.count, by: 60) {
            if Task.isCancelled { break }
            let c = ids[start..<min(start + 60, ids.count)]
            let q = ["Ids": c.joined(separator: ","), "Fields": "ProductionYear", "EnableImages": "false", "EnableUserData": "false"]
            if let r = await fetch("/Users/\(userId)/Items", q), (200..<300).contains(r.status) {
                out.merge(HistoryFilter.years(r.data)) { a, _ in a }
            }
        }
        return out
    }
}

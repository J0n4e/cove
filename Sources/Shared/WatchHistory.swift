import Foundation

// Detail page → Watch history: "✓ Watched N×" in the info line under the title (movies and episodes; shows:
// "34 of 52 episodes watched") opens a glass panel with every viewing, newest first.
// Sources: Trakt (`/sync/history/{movies|episodes|shows}/{trakt id}`, signed in), Playback Reporting
// (admins, Emby and Jellyfin, the same client as Insights) and, without it, the server's own play count and
// last played date. ONE source at a time: a "Trakt | Emby" switch at the top of the panel (only with Trakt
// connected; remembered), never merged rows. The pill's count follows the selected source. Only the Trakt view
// can delete plays. Pure rules here (tested in Tests/WatchHistoryTests.swift); the loader is
// WatchHistoryStore below; the view is Classic/Glass3DWatchHistory.swift.

/// One Trakt play (`/sync/history/...` entry).
struct WatchHistoryTraktPlay: Equatable, Sendable {
    let historyId: Int64
    let date: Date
    /// "s1e2" for episodes (shows list several), "" for movies.
    var key: String = ""
    var label: String? = nil
}

/// One Playback Reporting play, or the server's last played date when there is no plugin.
struct WatchHistoryEmbyPlay: Equatable, Sendable {
    let date: Date
    var userId: String = ""
    var userName: String = ""
    var key: String = ""
    var label: String? = nil
    var seconds: Int = 0
}

/// The panel's source: Trakt's plays or the server's (Emby/Jellyfin) record. Never mixed.
enum WatchHistorySource: String, CaseIterable, Sendable {
    case trakt, emby
}

struct WatchHistoryRow: Identifiable, Equatable, Sendable {
    let id: String
    let date: Date
    /// Trakt's history id: the only thing that can be removed.
    var traktHistoryId: Int64?
    /// All users: whose play it is (empty = you).
    var userName = ""
    /// Episode label on a show's panel ("S1:E2 · Title").
    var label: String?
    /// The server only knows the last date (no Playback Reporting): shown as "Last watched".
    var lastPlayedOnly = false
    var canDelete: Bool { traktHistoryId != nil }
}

/// Where the server side of the list comes from.
enum WatchHistoryEmbyMode: Equatable, Sendable {
    /// Admin with Playback Reporting: every play.
    case playbackReporting
    /// Not admin / no plugin: play count + last played date only.
    case lastPlayedOnly
}

/// What the server says about the item for the signed-in user.
struct WatchHistoryUserData: Equatable, Sendable {
    var played = false
    var playCount = 0
    var lastPlayed: Date?
    var type = ""
    var name = ""
    var providerIds: [String: String] = [:]
}

struct WatchHistoryData: Equatable, Sendable {
    /// The server's count (PlayCount, else 1 when played); Trakt's is `traktPlays.count`.
    var count = 0
    /// false = the server says watched but the number of viewings is unknown (Jellyfin: no qualifying
    /// Playback Reporting watch, or no plugin): the pill reads "✓ Watched" without a number.
    var countExact = true
    var traktConnected = false
    var traktPlays: [WatchHistoryTraktPlay] = []
    var user = WatchHistoryUserData()
    /// Shows: (watched, total) episodes.
    var episodes: (watched: Int, total: Int)?
    /// The Emby view's rows (filled when the panel opens).
    var rows: [WatchHistoryRow] = []
    var allUsersRows: [WatchHistoryRow]?
    var mode: WatchHistoryEmbyMode = .lastPlayedOnly
    var isAdmin = false
    var detailsLoaded = false

    static func == (a: Self, b: Self) -> Bool {
        a.count == b.count && a.countExact == b.countExact && a.traktConnected == b.traktConnected && a.traktPlays == b.traktPlays && a.user == b.user
            && a.episodes?.watched == b.episodes?.watched && a.episodes?.total == b.episodes?.total
            && a.rows == b.rows && a.allUsersRows == b.allUsersRows && a.mode == b.mode && a.isAdmin == b.isAdmin
            && a.detailsLoaded == b.detailsLoaded
    }
}

enum WatchHistory {
    /// UserDefaults key of the last chosen source ("trakt" / "emby").
    static let sourceKey = "watchHistorySource"
    /// Playback Reporting: how far back, and at most how many days are fetched (newest days with plays first).
    static let reportingDays = 365
    static let maxDayRequests = 60
    static let maxTraktPages = 5

    // MARK: Count and texts

    // MARK: Source (one at a time)

    /// The "Trakt | Emby" switch: only when Trakt is connected.
    static func showsSourceSwitch(traktConnected: Bool) -> Bool { traktConnected }

    /// Without Trakt always the server; with Trakt the remembered choice, else Trakt.
    static func defaultSource(traktConnected: Bool, stored: String?) -> WatchHistorySource {
        guard traktConnected else { return .emby }
        return stored.flatMap(WatchHistorySource.init(rawValue:)) ?? .trakt
    }

    /// The pill's number for one source: Trakt's plays, or the server's PlayCount (else 1 when marked played).
    static func count(source: WatchHistorySource, traktPlays: Int, embyPlayCount: Int, embyPlayed: Bool) -> Int {
        switch source {
        case .trakt: return traktPlays
        case .emby: return embyPlayCount > 0 ? embyPlayCount : (embyPlayed ? 1 : 0)
        }
    }

    /// The source the pill shows and the panel opens on: the chosen one, unless it has nothing while the other
    /// has plays (so the label never disappears just because Trakt doesn't know the title). The stored choice
    /// is not changed by this.
    static func shownSource(_ chosen: WatchHistorySource, traktConnected: Bool, traktCount: Int, embyCount: Int) -> WatchHistorySource {
        guard traktConnected else { return .emby }
        let c = chosen == .trakt ? traktCount : embyCount, other = chosen == .trakt ? embyCount : traktCount
        return c == 0 && other > 0 ? (chosen == .trakt ? .emby : .trakt) : chosen
    }

    /// Shows: watched episodes per source (Trakt: distinct episodes in its history).
    static func seriesWatched(source: WatchHistorySource, traktPlays: [WatchHistoryTraktPlay], serverWatched: Int) -> Int {
        source == .trakt ? Set(traktPlays.map(\.key).filter { !$0.isEmpty }).count : serverWatched
    }

    /// The 🗑 button: Trakt view only.
    static func canDelete(_ r: WatchHistoryRow, source: WatchHistorySource) -> Bool { source == .trakt && r.canDelete }

    /// "All users" and "Mark as unwatched" belong to the server view only.
    static func showsServerControls(_ source: WatchHistorySource) -> Bool { source == .emby }

    /// A click on the pill right after the popover closed itself (that same mouse-down dismissed it) must not
    /// reopen it: one click always toggles.
    static func pillClickOpens(isOpen: Bool, closedAt: Date?, now: Date = Date()) -> Bool {
        if isOpen { return false }
        if let c = closedAt, now.timeIntervalSince(c) < 0.3 { return false }
        return true
    }

    /// "✓ Watched 3×"; nil when never watched (nothing shows).
    static func infoText(_ n: Int, exact: Bool = true) -> String? {
        guard n > 0 else { return nil }
        return exact ? "✓ Watched \(n)×" : "✓ Watched"
    }

    /// "34 of 52 episodes watched"; nil when no episode is watched or the count is unknown.
    static func seriesText(watched: Int, total: Int) -> String? {
        guard total > 0, watched > 0 else { return nil }
        return "\(min(watched, total)) of \(total) episode\(total == 1 ? "" : "s") watched"
    }

    static func mode(isAdmin: Bool, pluginAvailable: Bool) -> WatchHistoryEmbyMode {
        isAdmin && pluginAvailable ? .playbackReporting : .lastPlayedOnly
    }

    /// The "All users" switch: admins with Playback Reporting only.
    static func showsAllUsersToggle(isAdmin: Bool, mode: WatchHistoryEmbyMode) -> Bool {
        isAdmin && mode == .playbackReporting
    }

    /// "Mark as unwatched" in the footer: when the server counts it as played.
    static func showsMarkUnwatched(_ u: WatchHistoryUserData, episodes: (watched: Int, total: Int)?) -> Bool {
        if let e = episodes { return e.watched > 0 }
        return u.played || u.playCount > 0
    }

    /// "movies" / "episodes" / "shows" for Trakt paths; nil for anything else.
    static func traktType(_ itemType: String) -> String? {
        switch itemType {
        case "Movie": return "movies"
        case "Episode": return "episodes"
        case "Series": return "shows"
        default: return nil
        }
    }

    static func historyPath(type: String, traktId: Int64, page: Int) -> String {
        "/sync/history/\(type)/\(traktId)?limit=100&page=\(page)"
    }

    static func removeBody(_ historyId: Int64) -> [String: Any] { ["ids": [historyId]] }

    /// "s1e2"
    static func episodeKey(season: Int?, number: Int?) -> String {
        guard let s = season, let n = number else { return "" }
        return "s\(s)e\(n)"
    }

    // MARK: Rows

    /// Trakt view: its plays, newest first, each deletable.
    static func traktRows(_ trakt: [WatchHistoryTraktPlay]) -> [WatchHistoryRow] {
        trakt.map { WatchHistoryRow(id: "t\($0.historyId)", date: $0.date, traktHistoryId: $0.historyId, label: $0.label) }
            .sorted { $0.date > $1.date }
    }

    /// Emby view: the server's plays (other users show their name), newest first, never deletable. Without
    /// Playback Reporting the last played date is one "Last watched" row.
    static func embyRows(_ emby: [WatchHistoryEmbyPlay], currentUserId: String, lastPlayedOnly: Bool = false) -> [WatchHistoryRow] {
        let me = StatsDecode.norm(currentUserId)
        return emby.enumerated().map { i, e in
            let mine = e.userId.isEmpty || StatsDecode.norm(e.userId) == me
            return WatchHistoryRow(id: "e\(i)-\(Int(e.date.timeIntervalSince1970))", date: e.date,
                                   userName: mine ? "" : e.userName, label: e.label, lastPlayedOnly: lastPlayedOnly)
        }.sorted { $0.date > $1.date }
    }

    /// Playback Reporting rows that belong to the item: the same id (movies, episodes) or, for a show, its
    /// episodes by series name.
    static func plays(_ all: [StatsPlay], itemId: String, seriesName: String?) -> [WatchHistoryEmbyPlay] {
        let want = StatsDecode.norm(itemId)
        return all.compactMap { p in
            if let s = seriesName {
                guard let e = p.episode, e.series.caseInsensitiveCompare(s) == .orderedSame else { return nil }
                return WatchHistoryEmbyPlay(date: p.start, userId: p.userId, userName: p.userName,
                                            key: episodeKey(season: e.season, number: e.number),
                                            label: p.displaySubtitle, seconds: p.seconds)
            }
            guard StatsDecode.norm(p.itemId) == want else { return nil }
            return WatchHistoryEmbyPlay(date: p.start, userId: p.userId, userName: p.userName, seconds: p.seconds)
        }
    }

    /// Days with plays (PlayActivity), newest first, capped.
    static func daysWithPlays(_ usage: [String: Int], cap: Int = maxDayRequests) -> [String] {
        Array(usage.filter { $0.value > 0 }.keys.sorted(by: >).prefix(cap))
    }

    // MARK: Decoding

    /// ISO dates from Trakt ("2024-05-01T20:15:00.000Z") and the servers (7-digit fractions).
    static func date(_ s: String?) -> Date? {
        guard let s, s.count >= 19 else { return nil }
        return ISO8601DateFormatter().date(from: String(s.prefix(19)) + "Z")
    }

    /// `/sync/history/...` → plays.
    static func traktPlays(_ data: Data) -> [WatchHistoryTraktPlay] {
        guard let a = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return a.compactMap { o in
            guard let id = (o["id"] as? NSNumber)?.int64Value, let d = date(o["watched_at"] as? String) else { return nil }
            if let e = o["episode"] as? [String: Any] {
                let s = (e["season"] as? NSNumber)?.intValue, n = (e["number"] as? NSNumber)?.intValue
                var label: String?
                if let s, let n { label = "S\(s):E\(n)" + ((e["title"] as? String).map { " · " + $0 } ?? "") }
                return WatchHistoryTraktPlay(historyId: id, date: d, key: episodeKey(season: s, number: n), label: label)
            }
            return WatchHistoryTraktPlay(historyId: id, date: d)
        }
    }

    /// `/search/{imdb|tmdb|tvdb}/{id}?type=…` → the Trakt id.
    static func traktId(_ data: Data, kind: String) -> Int64? {
        guard let a = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        for o in a {
            if let m = o[kind] as? [String: Any], let ids = m["ids"] as? [String: Any],
               let t = (ids["trakt"] as? NSNumber)?.int64Value { return t }
        }
        return nil
    }

    /// `/Users/{u}/Items?Ids=…` (or a single item) → the user's data.
    static func userData(_ data: Data) -> WatchHistoryUserData? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        guard let it = (o["Items"] as? [[String: Any]])?.first ?? (o["Id"] != nil ? o : nil) else { return nil }
        let ud = it["UserData"] as? [String: Any] ?? [:]
        var u = WatchHistoryUserData()
        u.played = WatchActivity.bool(ud["Played"]) ?? false
        u.playCount = (ud["PlayCount"] as? NSNumber)?.intValue ?? 0
        u.lastPlayed = date(ud["LastPlayedDate"] as? String)
        u.type = it["Type"] as? String ?? ""
        u.name = it["Name"] as? String ?? ""
        u.providerIds = it["ProviderIds"] as? [String: String] ?? [:]
        return u
    }

    static func totalCount(_ data: Data) -> Int? {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["TotalRecordCount"].flatMap { ($0 as? NSNumber)?.intValue }
    }
}

// MARK: - Loader

/// Per item for the app session; dropped when a playback stops (the count may have changed).
@MainActor
final class WatchHistoryStore: ObservableObject {
    static let shared = WatchHistoryStore()
    @Published private(set) var data: [String: WatchHistoryData] = [:]
    /// Bumped when a playback stops, so pills on screen load again.
    @Published private(set) var generation = 0
    private var traktIds: [String: Int64] = [:]
    private var stopWatch: PlaybackStopWatch?

    private init() {
        stopWatch = PlaybackStopWatch { [weak self] _, _ in
            self?.data.removeAll()
            self?.generation += 1
        }
        // A watched / unwatched mark changes "x of y episodes watched" and the ✓ counts: load them again
        playedWatch = PlayedChangeWatch { [weak self] _, _ in
            self?.data.removeAll()
            self?.generation += 1
        }
    }
    private var playedWatch: PlayedChangeWatch?

    func key(_ emby: Emby, _ itemId: String) -> String { emby.server.lowercased() + "|" + emby.userId + "|" + itemId }

    /// The count line (cheap): server user data, show episode counts, Trakt plays.
    func load(_ emby: Emby, item: Item, force: Bool = false) async {
        let k = key(emby, item.id)
        if !force, data[k] != nil { return }
        let fetch = emby.statsFetcher(), uid = emby.userId
        var d = data[k] ?? WatchHistoryData()
        d.detailsLoaded = false
        let fields = "ProviderIds,UserDataPlayCount,UserDataLastPlayedDate"
        if let r = await fetch("/Users/\(uid)/Items", ["Ids": item.id, "Fields": fields, "EnableImages": "false"]),
           (200..<300).contains(r.status), let u = WatchHistory.userData(r.data) {
            d.user = u
        } else {
            DebugLog.write("history: user data failed for \(item.id)")
        }
        if d.user.type.isEmpty { d.user.type = item.`Type` ?? "" }
        if d.user.providerIds.isEmpty { d.user.providerIds = item.ProviderIds ?? [:] }
        if item.isSeries {
            let q = ["ParentId": item.id, "Recursive": "true", "IncludeItemTypes": "Episode", "IsMissing": "false",
                     "Limit": "0", "EnableImages": "false"]
            var played = q; played["Filters"] = "IsPlayed"
            if let a = await fetch("/Users/\(uid)/Items", q), let total = WatchHistory.totalCount(a.data),
               let b = await fetch("/Users/\(uid)/Items", played), let w = WatchHistory.totalCount(b.data) {
                d.episodes = (w, total)
            } else {
                DebugLog.write("history: episode counts failed for \(item.id)")
            }
        }
        let trakt = Trakt.shared
        d.traktConnected = trakt.isConnected
        d.traktPlays = d.traktConnected ? await traktPlays(d.user, itemId: item.id) : []
        d.count = WatchHistory.count(source: .emby, traktPlays: d.traktPlays.count,
                                     embyPlayCount: d.user.playCount, embyPlayed: d.user.played)
        d.countExact = true
        if emby.isJellyfin, !item.isSeries {
            // Jellyfin's PlayCount rises at every playback start: count real watches from Playback Reporting.
            var watches: Int?
            if await reportingAvailable(emby), let plays = await reportingPlays(emby, item: item, allUsers: false) {
                let rt = WatchGrouping.seconds(ticks: item.RunTimeTicks)
                let w = WatchGrouping.watches(plays) { _ in rt }
                DebugLog.write("history: \(plays.count) plays -> \(w.count) watches")
                watches = w.count
            }
            let c = WatchGrouping.jellyfinCount(watches: watches, played: d.user.played, playCount: d.user.playCount)
            d.count = c.count; d.countExact = c.exact
        }
        data[k] = d
    }

    /// Admin with Playback Reporting (cached per server and user).
    private func reportingAvailable(_ emby: Emby) async -> Bool {
        guard ProfileModel.shared.admin == true else { return false }
        let uid = emby.userId, ck = StatsAvailabilityCache.key(server: emby.server, userId: uid)
        if let a = StatsAvailabilityCache.results[ck] { return a == .available }
        let a = await StatsServices.detect(userId: uid, fetch: emby.statsFetcher())
        StatsAvailabilityCache.results[ck] = a
        return a == .available
    }

    /// Everyone's plays of a film or episode, for Watch activity; nil when they can't be read in one request.
    func playsOfEveryone(_ emby: Emby, itemId: String) async -> [WatchHistoryEmbyPlay]? {
        guard await reportingAvailable(emby),
              let all = await PlaybackReportingPlays.shared.allPlays(PlaybackReportingPlays.source(emby), userId: nil) else { return nil }
        return WatchHistory.plays(all, itemId: itemId, seriesName: nil)
    }

    /// Jellyfin on a show: "s1e2" → runtime seconds of every episode (nil runtimes are left out).
    private func episodeRuntimes(_ emby: Emby, seriesId: String) async -> [String: TimeInterval] {
        let q = ["ParentId": seriesId, "Recursive": "true", "IncludeItemTypes": "Episode", "IsMissing": "false",
                 "Fields": "RunTimeTicks", "EnableImages": "false", "EnableUserData": "false"]
        guard let r = await emby.statsFetcher()("/Users/\(emby.userId)/Items", q), (200..<300).contains(r.status) else { return [:] }
        return WatchGrouping.episodeRuntimes(r.data)
    }

    /// The item's Playback Reporting plays (you, or everyone with names); nil when reading them failed.
    private func reportingPlays(_ emby: Emby, item: Item, allUsers: Bool) async -> [WatchHistoryEmbyPlay]? {
        let fetch = emby.statsFetcher(), uid = emby.userId
        let series = item.isSeries ? item.Name : nil
        let service = StatsServices.make(isJellyfin: emby.isJellyfin, fetch: fetch)
        var emb: [WatchHistoryEmbyPlay] = []
        // Playback Reporting in one request (every play, no day caps); the per-day requests otherwise
        let src = PlaybackReportingPlays.source(emby)
        let one = await PlaybackReportingPlays.shared.allPlays(src, userId: allUsers ? nil : uid)
        do {
            if let one, allUsers {
                let users = try await service.serverUsers()
                let byId = Dictionary(users.map { (StatsDecode.norm($0.id), $0) }, uniquingKeysWith: { a, _ in a })
                let ps = one.compactMap { p -> StatsPlay? in
                    guard let u = byId[StatsDecode.norm(p.userId)] else { return nil }
                    var p = p; p.userId = u.id; p.userName = u.name; return p
                }
                emb = WatchHistory.plays(ps, itemId: item.id, seriesName: series)
            } else if let one {
                let ps = one.map { p in var p = p; p.userId = uid; p.userName = ""; return p }
                emb = WatchHistory.plays(ps, itemId: item.id, seriesName: series)
            } else if allUsers {
                let users = try await service.serverUsers()
                let act = try await service.activityAll(days: WatchHistory.reportingDays)
                var budget = WatchHistory.maxDayRequests * 2
                for u in users where budget > 0 {
                    let days = WatchHistory.daysWithPlays(act[StatsDecode.norm(u.id)] ?? [:], cap: budget)
                    budget -= days.count
                    var ps = await service.plays(userId: u.id, days: days)
                    for i in ps.indices { ps[i].userId = u.id; ps[i].userName = u.name }
                    emb += WatchHistory.plays(ps, itemId: item.id, seriesName: series)
                }
            } else {
                let act = try await service.activity(userId: uid, days: WatchHistory.reportingDays, dataType: "count")
                var ps = await service.plays(userId: uid, days: WatchHistory.daysWithPlays(act))
                for i in ps.indices { ps[i].userId = uid }
                emb = WatchHistory.plays(ps, itemId: item.id, seriesName: series)
            }
        } catch {
            DebugLog.write("history: playback reporting failed: \(error)")
            return nil
        }
        return emb
    }

    /// The Emby view's rows: Playback Reporting for admins, else the last played date.
    func loadDetails(_ emby: Emby, item: Item, allUsers: Bool) async {
        let k = key(emby, item.id)
        if data[k] == nil { await load(emby, item: item) }
        guard var d = data[k] else { return }
        let uid = emby.userId
        let admin = ProfileModel.shared.admin == true
        let available = await reportingAvailable(emby)
        d.isAdmin = admin
        d.mode = WatchHistory.mode(isAdmin: admin, pluginAvailable: available)
        var emb: [WatchHistoryEmbyPlay] = []
        if d.mode == .playbackReporting {
            if let plays = await reportingPlays(emby, item: item, allUsers: allUsers) {
                if emby.isJellyfin {
                    // Real watches (grouped sittings), not one row per playback start.
                    let rt = WatchGrouping.seconds(ticks: item.RunTimeTicks)
                    var eps: [String: TimeInterval] = [:]
                    if item.isSeries { eps = await episodeRuntimes(emby, seriesId: item.id) }
                    emb = WatchGrouping.watches(plays) { key in item.isSeries ? eps[key] : rt }
                    DebugLog.write("history: \(plays.count) plays -> \(emb.count) watches")
                } else {
                    emb = plays
                }
            } else {
                d.mode = .lastPlayedOnly
            }
        }
        if d.mode == .lastPlayedOnly, let l = d.user.lastPlayed {
            emb = [WatchHistoryEmbyPlay(date: l, userId: uid)]
        }
        let rows = WatchHistory.embyRows(emb, currentUserId: uid, lastPlayedOnly: d.mode == .lastPlayedOnly)
        if allUsers { d.allUsersRows = rows } else { d.rows = rows }
        d.detailsLoaded = true
        data[k] = d
    }

    /// Removes one Trakt play, then reloads the count and the list.
    func removeTraktPlay(_ historyId: Int64, emby: Emby, item: Item, allUsers: Bool) async {
        do {
            _ = try await Trakt.shared.call("/sync/history/remove", method: "POST", json: WatchHistory.removeBody(historyId))
        } catch {
            DebugLog.write("history: remove failed: \(error)")
            emby.toast = Emby.Toast(text: "Couldn't remove the play from Trakt", icon: "exclamationmark.triangle.fill")
            return
        }
        await load(emby, item: item, force: true)
        await loadDetails(emby, item: item, allUsers: allUsers)
    }

    /// Clears the server's watched mark (the history stays), then reloads.
    func markUnwatched(emby: Emby, item: Item, allUsers: Bool) async {
        await emby.setPlayed(item.id, false, name: item.Name)
        await load(emby, item: item, force: true)
        await loadDetails(emby, item: item, allUsers: allUsers)
    }

    private func traktPlays(_ u: WatchHistoryUserData, itemId: String) async -> [WatchHistoryTraktPlay] {
        guard let type = WatchHistory.traktType(u.type) else { return [] }
        let ids = Trakt.ids(u.providerIds)
        guard !ids.isEmpty else { return [] }
        let kind = type == "movies" ? "movie" : type == "episodes" ? "episode" : "show"
        let idKey = kind + "|" + Trakt.keys(kind: kind, ids: ids).joined(separator: ",")
        var tid = traktIds[idKey]
        if tid == nil {
            for p in ["imdb", "tmdb", "tvdb"] {
                guard let v = ids[p], let d = try? await Trakt.shared.call("/search/\(p)/\(v)?type=\(kind)") else { continue }
                if let t = WatchHistory.traktId(d, kind: kind) { tid = t; break }
            }
            if let tid { traktIds[idKey] = tid }
        }
        guard let tid else { DebugLog.write("history: no Trakt match for \(itemId)"); return [] }
        var out: [WatchHistoryTraktPlay] = []
        for page in 1...WatchHistory.maxTraktPages {
            do {
                let d = try await Trakt.shared.call(WatchHistory.historyPath(type: type, traktId: tid, page: page))
                let list = WatchHistory.traktPlays(d)
                out += list
                if list.count < 100 { break }
            } catch {
                DebugLog.write("history: Trakt history failed: \(error)")
                break
            }
        }
        return out
    }
}


/// The detail info line's two pills (👁 Watch activity, ✓ Watched): hovering or opening one closes the other's
/// popover, so the neighbour's hover-opened panel can't swallow the click meant for this pill.
@MainActor
final class DetailInfoPopovers: ObservableObject {
    static let shared = DetailInfoPopovers()
    /// "history" while the pointer is on the ✓ Watched pill or its panel is open.
    @Published var historyActive = false
}

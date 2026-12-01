import Foundation

// Detail page → Watch history: "✓ Watched N×" in the info line under the title (movies and episodes; shows:
// "34 of 52 episodes watched") opens a glass panel with every viewing, newest first.
// Sources: Trakt (`/sync/history/{movies|episodes|shows}/{trakt id}`, signed in), Playback Reporting
// (admins, Emby and Jellyfin, the same client as Insights) and, without it, the server's own play count and
// last played date. A Trakt play and a Playback Reporting play of the same item within ±3 h are one row.
// Only Trakt rows can be deleted. Pure rules here (tested in Tests/WatchHistoryTests.swift); the loader is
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

struct WatchHistoryRow: Identifiable, Equatable, Sendable {
    let id: String
    let date: Date
    var trakt = false
    var emby = false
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
    var count = 0
    var traktConnected = false
    var traktPlays: [WatchHistoryTraktPlay] = []
    var user = WatchHistoryUserData()
    /// Shows: (watched, total) episodes.
    var episodes: (watched: Int, total: Int)?
    /// The panel's rows (filled when it opens).
    var rows: [WatchHistoryRow] = []
    var allUsersRows: [WatchHistoryRow]?
    var mode: WatchHistoryEmbyMode = .lastPlayedOnly
    var isAdmin = false
    var detailsLoaded = false

    static func == (a: Self, b: Self) -> Bool {
        a.count == b.count && a.traktConnected == b.traktConnected && a.traktPlays == b.traktPlays && a.user == b.user
            && a.episodes?.watched == b.episodes?.watched && a.episodes?.total == b.episodes?.total
            && a.rows == b.rows && a.allUsersRows == b.allUsersRows && a.mode == b.mode && a.isAdmin == b.isAdmin
            && a.detailsLoaded == b.detailsLoaded
    }
}

enum WatchHistory {
    /// A Trakt play and a server play closer than this are the same viewing.
    static let mergeWindow: TimeInterval = 3 * 3600
    /// Playback Reporting: how far back, and at most how many days are fetched (newest days with plays first).
    static let reportingDays = 365
    static let maxDayRequests = 60
    static let maxTraktPages = 5

    // MARK: Count and texts

    /// N for "Watched N×": Trakt's plays when connected and Trakt has any; else the server's PlayCount; else 1 when
    /// the server marks it played.
    static func count(traktConnected: Bool, traktPlays: Int?, embyPlayCount: Int, embyPlayed: Bool) -> Int {
        if traktConnected, let t = traktPlays, t > 0 { return t }
        if embyPlayCount > 0 { return embyPlayCount }
        return embyPlayed ? 1 : 0
    }

    /// "✓ Watched 3×"; nil when never watched (nothing shows).
    static func infoText(_ n: Int) -> String? { n > 0 ? "✓ Watched \(n)×" : nil }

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

    /// Newest first. Your server plays merge with a Trakt play of the same item within ±3 h (closest first, each
    /// play used once); other users' plays never merge. Without Playback Reporting, the last played date is one
    /// "last watched" row, merged the same way.
    static func merge(trakt: [WatchHistoryTraktPlay], emby: [WatchHistoryEmbyPlay], currentUserId: String,
                      lastPlayedOnly: Bool = false) -> [WatchHistoryRow] {
        let me = StatsDecode.norm(currentUserId)
        func isMine(_ p: WatchHistoryEmbyPlay) -> Bool { p.userId.isEmpty || StatsDecode.norm(p.userId) == me }
        var used = Set<Int>()
        var rows: [WatchHistoryRow] = []
        for t in trakt {
            var best: (Int, TimeInterval)?
            for (i, e) in emby.enumerated() where !used.contains(i) && isMine(e) && e.key == t.key {
                let d = abs(e.date.timeIntervalSince(t.date))
                if d <= mergeWindow && (best == nil || d < best!.1) { best = (i, d) }
            }
            var r = WatchHistoryRow(id: "t\(t.historyId)", date: t.date, trakt: true, traktHistoryId: t.historyId, label: t.label)
            if let (i, _) = best { used.insert(i); r.emby = true; r.label = r.label ?? emby[i].label }
            rows.append(r)
        }
        for (i, e) in emby.enumerated() where !used.contains(i) {
            rows.append(WatchHistoryRow(id: "e\(i)-\(Int(e.date.timeIntervalSince1970))", date: e.date, emby: true,
                                        userName: isMine(e) ? "" : e.userName, label: e.label,
                                        lastPlayedOnly: lastPlayedOnly))
        }
        return rows.sorted { $0.date > $1.date }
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
    }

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
        d.count = WatchHistory.count(traktConnected: d.traktConnected, traktPlays: d.traktPlays.count,
                                     embyPlayCount: d.user.playCount, embyPlayed: d.user.played)
        data[k] = d
    }

    /// The panel's rows: Playback Reporting for admins, else the last played date.
    func loadDetails(_ emby: Emby, item: Item, allUsers: Bool) async {
        let k = key(emby, item.id)
        if data[k] == nil { await load(emby, item: item) }
        guard var d = data[k] else { return }
        let fetch = emby.statsFetcher(), uid = emby.userId
        let admin = ProfileModel.shared.admin == true
        var available = false
        if admin {
            let ck = StatsAvailabilityCache.key(server: emby.server, userId: uid)
            if let a = StatsAvailabilityCache.results[ck] { available = a == .available }
            else {
                let a = await StatsServices.detect(userId: uid, fetch: fetch)
                StatsAvailabilityCache.results[ck] = a
                available = a == .available
            }
        }
        d.isAdmin = admin
        d.mode = WatchHistory.mode(isAdmin: admin, pluginAvailable: available)
        let series = item.isSeries ? item.Name : nil
        var emb: [WatchHistoryEmbyPlay] = []
        if d.mode == .playbackReporting {
            let service = StatsServices.make(isJellyfin: emby.isJellyfin, fetch: fetch)
            do {
                if allUsers {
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
                d.mode = .lastPlayedOnly
            }
        }
        if d.mode == .lastPlayedOnly, let l = d.user.lastPlayed {
            emb = [WatchHistoryEmbyPlay(date: l, userId: uid)]
        }
        let rows = WatchHistory.merge(trakt: d.traktPlays, emby: emb, currentUserId: uid,
                                      lastPlayedOnly: d.mode == .lastPlayedOnly)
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

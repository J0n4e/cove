import CryptoKit
import Foundation

// Playback Reporting in ONE request: the plugin's admin-only `POST user_usage_stats/submit_custom_query` (Emby and
// Jellyfin) returns every raw play row at once, instead of one `{user}/{day}/GetItems` request per active day per
// user. Cove only ever sends the fixed, parameterless SELECTs built here (fixed column list; the only values in the
// SQL are dates formatted by Cove and ids validated as hex/digits), never text from the server or the user.
// The rows are mapped into the SAME `StatsPlay` values the per-day path produces (same day bucketing, same time,
// same type filter, same 60 s minimum, same ids), so every computation on top stays unchanged. When the query is
// unavailable (not admin, 401/403/404/500, an error message, an unreadable answer, missing columns) Cove uses the
// per-day requests exactly as before and remembers that for the server + session.
// The rows are kept on this Mac (Application Support/Cove/PlaybackReportingCache/<server-hash>.json); the next
// load only asks for rows newer than the newest one it has. Pure rules here (tested in
// Tests/PlaybackReportingQueryTests.swift); the loader is PlaybackReportingStore / PlaybackReportingPlays below.

/// A POST to the signed-in server with a JSON body: (body, status), nil when there was no answer.
typealias StatsPost = @Sendable (_ path: String, _ body: Data) async -> (data: Data, status: Int)?

/// One raw PlaybackActivity row, as the custom query sent it (strings parsed where needed).
struct PRRow: Codable, Hashable, Sendable {
    var date: String          // DateCreated as stored: the SERVER's local time ("2026-11-30 22:34:33.4432858", copied rows with a Z)
    var userId: String        // normalised: no dashes, lower case
    var itemId: String
    var itemType: String
    var itemName: String
    var method: String
    var client: String
    var device: String
    var play: Int             // PlayDuration (seconds)
    var pause: Int?           // PauseDuration (Emby only)
    var remote: String?       // RemoteAddress (Emby only)
    var rowId: String?
    /// When it really started (seconds since 1970), worked out by the server; nil: unknown, `date` is read as UTC
    var start: Int? = nil

    /// The plugin's own identity of a play (it updates a row by DateCreated + UserId + ItemId).
    var key: String { date + "|" + userId + "|" + itemId.lowercased() }
}

enum PRFailure: Error, Equatable, Sendable {
    case notAdmin, noAnswer, status(Int), message(String), decode, missingColumns([String]), invalidInput

    var reason: String {
        switch self {
        case .notAdmin: return "not admin"
        case .noAnswer: return "no answer"
        case .status(let s): return "HTTP \(s)"
        case .message(let m): return "server message: " + String(m.prefix(80))
        case .decode: return "unreadable answer"
        case .missingColumns(let c): return "missing columns " + c.joined(separator: ",")
        case .invalidInput: return "invalid input"
        }
    }
    /// A failure that means the endpoint doesn't work here (remember it for the session); a missing answer
    /// (offline, timeout) is tried again next time.
    var isPermanent: Bool { self != .noAnswer }
}

enum PlaybackReportingQuery {
    static let path = "/user_usage_stats/submit_custom_query"
    /// The columns both plugins have (verified on Emby and Jellyfin).
    static let baseColumns = ["DateCreated", "UserId", "ItemId", "ItemType", "ItemName", "PlaybackMethod",
                              "ClientName", "DeviceName", "PlayDuration"]
    /// Emby only: GetItems reports PlayDuration − PauseDuration and sends RemoteAddress.
    static let embyColumns = ["PauseDuration", "RemoteAddress"]

    /// Both plugins store DateCreated in the server's local time (DateTime.Now). SQLite on the server turns it into
    /// UTC with the server's own time zone, summer time included. (Owner: history showed every play 2 h late.)
    static let startColumn = "StartUTC"
    static let startSQL = "strftime('%s', replace(DateCreated, 'Z', ''), 'utc') AS " + startColumn

    static func columns(isJellyfin: Bool) -> [String] { ["rowid"] + baseColumns + (isJellyfin ? [] : embyColumns) }

    // MARK: Validation (the only values ever put into the SQL)

    /// A user id as both plugins store it: 32 hex digits, no dashes. nil for anything else.
    static func validUserId(_ s: String) -> String? {
        let n = StatsDecode.norm(s)
        guard n.count == 32, n.allSatisfy({ "0123456789abcdef".contains($0) }) else { return nil }
        return n
    }

    /// "yyyy-MM-dd HH:mm:ss", the counterpart of `instant` (compared as text with DateCreated).
    static func sqlDate(_ d: Date) -> String { sqlFormat.string(from: d) }
    private static let sqlFormat: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()

    /// The SELECT: every play (or those since `since`, optionally one user's), oldest first.
    /// Throws `.invalidInput` for a user id that isn't 32 hex digits, so nothing else can reach the SQL.
    static func sql(isJellyfin: Bool, since: Date? = nil, userId: String? = nil) throws -> String {
        var s = "SELECT " + columns(isJellyfin: isJellyfin).joined(separator: ", ") + ", " + startSQL + " FROM PlaybackActivity"
        var cond: [String] = []
        if let since { cond.append("DateCreated >= '\(sqlDate(since))'") }
        if let userId {
            guard let id = validUserId(userId) else { throw PRFailure.invalidInput }
            cond.append("UserId = '\(id)'")
        }
        if !cond.isEmpty { s += " WHERE " + cond.joined(separator: " AND ") }
        return s + " ORDER BY DateCreated"
    }

    /// The cheap check before trusting the cache: how many plays the server holds (fixed SQL, no values).
    static let countSQL = "SELECT COUNT(*) FROM PlaybackActivity"

    /// `{"colums":["COUNT(*)"],"results":[["7960"]]}` → 7960; nil for anything else.
    static func decodeCount(_ data: Data) -> Int? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = o["results"] as? [Any], let first = rows.first as? [Any], let v = first.first else { return nil }
        let s = StatsDecode.string(v).trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, let n = Int(s), n >= 0 else { return nil }
        return n
    }

    static func body(_ sql: String) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["CustomQueryString": sql, "ReplaceUserId": false])) ?? Data()
    }

    // MARK: Decoding

    /// `{"colums":[...],"results":[[...]],"message":"..."}` (sic: "colums"). Every value is a string.
    static func decode(_ data: Data, isJellyfin: Bool) -> Result<[PRRow], PRFailure> {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .failure(.decode) }
        let message = StatsDecode.string(o["message"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let cols = ((o["colums"] ?? o["columns"]) as? [Any])?.map { StatsDecode.string($0).lowercased() } ?? []
        let results = o["results"] as? [Any] ?? []
        let lm = message.lowercased()
        if lm.contains("error") || lm.contains("exception") { return .failure(.message(message)) }
        // No rows: both plugins send no columns and "Query executed, no data returned."
        if cols.isEmpty && results.isEmpty {
            return message.isEmpty || lm.hasPrefix("query executed") ? .success([]) : .failure(.message(message))
        }
        let required = (isJellyfin ? baseColumns : baseColumns + ["PauseDuration"]).map { $0.lowercased() }
        let missing = required.filter { !cols.contains($0) }
        if !missing.isEmpty { return .failure(.missingColumns(missing)) }
        func idx(_ c: String) -> Int? { cols.firstIndex(of: c.lowercased()) }
        let iDate = idx("DateCreated")!, iUser = idx("UserId")!, iItem = idx("ItemId")!, iType = idx("ItemType")!,
            iName = idx("ItemName")!, iMethod = idx("PlaybackMethod")!, iClient = idx("ClientName")!,
            iDevice = idx("DeviceName")!, iPlay = idx("PlayDuration")!
        let iPause = idx("PauseDuration"), iRemote = idx("RemoteAddress"), iRow = idx("rowid"), iStart = idx(startColumn)
        var out: [PRRow] = []
        out.reserveCapacity(results.count)
        for case let r as [Any] in results {
            func v(_ i: Int?) -> String? { guard let i, i < r.count else { return nil }; return StatsDecode.string(r[i]) }
            guard let date = v(iDate), !date.isEmpty else { continue }
            out.append(PRRow(date: date, userId: StatsDecode.norm(v(iUser) ?? ""), itemId: v(iItem) ?? "",
                             itemType: v(iType) ?? "", itemName: v(iName) ?? "", method: v(iMethod) ?? "",
                             client: v(iClient) ?? "", device: v(iDevice) ?? "", play: StatsDecode.int(v(iPlay)),
                             pause: iPause == nil ? nil : StatsDecode.int(v(iPause)), remote: v(iRemote),
                             rowId: v(iRow).flatMap { $0.isEmpty ? nil : $0 }, start: v(iStart).flatMap { Int($0) }))
        }
        if out.isEmpty && !results.isEmpty { return .failure(.decode) }
        return .success(out)
    }

    /// DateCreated read as UTC (only right when the server's clock is; see `PRRow.start`), "2026-11-30 22:34:33.4432858", with or without "Z", "T" or fraction.
    static func instant(_ s: String) -> Date? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("Z") || t.hasSuffix("z") { t.removeLast() }
        t = t.replacingOccurrences(of: "T", with: " ")
        guard t.count >= 19 else { return nil }
        return sqlFormat.date(from: String(t.prefix(19)))
    }

    // MARK: Mapping into the per-day path's values

    /// What GetItems would have sent for these rows: Emby buckets by DateCreated's own (UTC) date and shows the
    /// server's local time; Jellyfin shifts by the client's timezone offset (what Cove sends) for both.
    /// A row with its real start (`start`) gets day and time on this Mac's clock instead, on both servers.
    /// Then the same rules as `dayPlays`: the plugin's type filter, Emby's "ignore shorter than", Cove's 60 s.
    static func plays(_ rows: [PRRow], isJellyfin: Bool, types: Set<String>, ignoreSmallerThan: Int = 0,
                      offsetSeconds: Int = TimeZone.current.secondsFromGMT(), calendar: Calendar = .current) -> [StatsPlay] {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        var out: [StatsPlay] = []
        out.reserveCapacity(rows.count)
        for (i, r) in rows.enumerated() {
            guard types.contains(r.itemType), let at = instant(r.date) else { continue }
            guard !r.itemId.isEmpty || !r.itemName.isEmpty else { continue }
            let seconds = isJellyfin ? r.play : r.play - (r.pause ?? 0)
            if !isJellyfin && ignoreSmallerThan > 0 && seconds <= ignoreSmallerThan { continue }
            let day: String, hm: DateComponents
            if let s = r.start {
                let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(s)))
                day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
                hm = c
            } else if isJellyfin {
                let shifted = at.addingTimeInterval(TimeInterval(offsetSeconds))
                let c = utc.dateComponents([.year, .month, .day, .hour, .minute], from: shifted)
                day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
                hm = c
            } else {
                day = String(r.date.prefix(10))
                hm = calendar.dateComponents([.hour, .minute], from: at)
            }
            let time = String(format: "%02d:%02d", hm.hour ?? 0, hm.minute ?? 0)
            let id = r.rowId.map { "\(day)-\($0)" } ?? "\(day)-\(i)-\(r.itemId)"
            out.append(StatsPlay(id: id, start: StatsDecode.time(time, day: day, calendar: calendar) ?? Date.distantPast,
                                 day: day, itemId: r.itemId, name: r.itemName.isEmpty ? "Unknown" : r.itemName,
                                 type: r.itemType, client: r.client, device: r.device, method: r.method,
                                 seconds: seconds, remoteAddress: isJellyfin ? "" : (r.remote ?? ""), userId: r.userId))
        }
        return StatsAggregate.filtered(out)
    }

    /// Raw rows per (normalised) user.
    static func rowsPerUser(_ rows: [PRRow]) -> [String: Int] {
        rows.reduce(into: [:]) { $0[StatsDecode.norm($1.userId), default: 0] += 1 }
    }

    /// The type list as `typeFilter()` returns it ("Movie,Episode,…").
    static func typeSet(_ filter: String) -> Set<String> {
        Set(filter.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// Emby's plugin option (`/System/Configuration/playback_reporting` → IgnoreSmallerThan); 0 when unknown.
    static func ignoreSmallerThan(_ data: Data) -> Int {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return 0 }
        return max(0, StatsDecode.int(o["IgnoreSmallerThan"]))
    }
}

// MARK: - Cache file (pure rules)

struct PRCache: Codable, Equatable, Sendable {
    var version = PRCache.currentVersion
    var server: String
    var isJellyfin: Bool
    var userCount: Int?
    var maxDate: String
    var lastFull: Date
    var rows: [PRRow]
    /// Rows the last full read got that merged into another one (same DateCreated + user + item): the server's
    /// COUNT(*) is compared with `rows.count + duplicates`, so such rows don't cause a full read on every load.
    var duplicates: Int?

    /// 2: rows carry their real start
    static let currentVersion = 2
    /// A full re-read at least this often (rows the plugin's Max data age removed disappear again).
    static let fullAge: TimeInterval = 24 * 3600
    /// Incremental reads start this far before the newest row: a play still running when it was read gets its
    /// final duration (the plugin updates the row in place).
    static let overlap: TimeInterval = 24 * 3600

    /// Rows by their identity; a newer read wins (updated durations). Oldest first.
    static func merge(_ old: [PRRow], _ new: [PRRow]) -> [PRRow] {
        var byKey: [String: PRRow] = [:]
        byKey.reserveCapacity(old.count + new.count)
        for r in old { byKey[r.key] = r }
        for r in new { byKey[r.key] = r }
        return byKey.values.sorted { ($0.date, $0.key) < ($1.date, $1.key) }
    }

    static func mismatchLog(server: Int, cache: Int) -> String {
        "stats: count mismatch (server \(server), cache \(cache)) -> full reload"
    }

    static func maxDate(_ rows: [PRRow]) -> String { rows.map(\.date).max() ?? "" }

    /// How many merged rows weren't there before (new plays; updated durations don't count).
    static func added(old: [PRRow], merged: [PRRow]) -> Int {
        let keys = Set(old.map(\.key))
        return merged.filter { !keys.contains($0.key) }.count
    }

    /// Whether a load must read everything again instead of only newer rows.
    static func needsFull(_ c: PRCache?, server: String, isJellyfin: Bool, userCount: Int?, force: Bool,
                          now: Date = Date()) -> Bool {
        guard let c, !force, c.version == currentVersion else { return true }
        if c.server.lowercased() != server.lowercased() || c.isJellyfin != isJellyfin { return true }
        if let u = userCount, let cu = c.userCount, u != cu { return true }
        if now.timeIntervalSince(c.lastFull) > fullAge { return true }
        return PlaybackReportingQuery.instant(c.maxDate) == nil && !c.rows.isEmpty
    }

    /// The `since` date of an incremental read.
    static func since(_ c: PRCache) -> Date? {
        PlaybackReportingQuery.instant(c.maxDate).map { $0.addingTimeInterval(-overlap) }
    }

    /// Whether the server's play count says the cache is missing (or still holds) rows an incremental read can't
    /// see: plays copied in with old dates (another server's history imported), rows the plugin removed.
    static func countMismatch(server: Int, cache: PRCache) -> Bool {
        server != cache.rows.count + (cache.duplicates ?? 0)
    }

    static func fileName(server: String) -> String {
        let h = SHA256.hash(data: Data(server.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        return String(h.prefix(32)) + ".json"
    }
}

/// Whether to use the one-query path, before asking the server (pure, tested).
enum PRPathChoice {
    static func use(isAdmin: Bool?, available: Bool, rememberedFailure: String?) -> Bool {
        isAdmin != false && available && rememberedFailure == nil
    }
}

// MARK: - Store (disk + memory, one read at a time per server)

@MainActor
final class PlaybackReportingStore {
    static let shared = PlaybackReportingStore()
    static let updated = Notification.Name("PlaybackReportingStoreUpdated")
    /// Within this many seconds of the last read, the rows are used as they are.
    static let freshFor: TimeInterval = 30

    nonisolated static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Cove", isDirectory: true)
            .appendingPathComponent("PlaybackReportingCache", isDirectory: true)
    }

    private var memory: [String: PRCache] = [:]            // server (lower case) → cache
    private var lastSync: [String: Date] = [:]
    private var forceFull: Set<String> = []
    private var running: [String: Task<PRCache?, Never>] = [:]
    /// Server + session → why the custom query isn't used (remembered so it isn't asked again).
    private(set) var unavailable: [String: String] = [:]
    private(set) var revision = 0
    /// Bumped by Clear / server removal: a read still running then doesn't put the old rows back.
    private var generation = 0

    struct Context: Sendable {
        let server: String
        let sessionKey: String
        let isJellyfin: Bool
        let post: StatsPost
        var userCount: Int?
    }

    func failure(_ sessionKey: String) -> String? { unavailable[sessionKey] }

    /// Every cached row of the server: the cache at once when there is one (a newer read follows in the
    /// background and posts `updated` when it found new plays), else one read now. nil = use the per-day path.
    func rows(_ c: Context) async -> PRCache? {
        let s = c.server.lowercased()
        if unavailable[c.sessionKey] != nil { return nil }
        if memory[s] == nil, let disk = Self.read(server: s), disk.server.lowercased() == s, disk.isJellyfin == c.isJellyfin {
            memory[s] = disk
        }
        let force = forceFull.contains(s)
        if let have = memory[s], !force {
            if let t = lastSync[s], Date().timeIntervalSince(t) < Self.freshFor { return have }
            if running[s] == nil { running[s] = Task { await self.sync(c) } }
            return have
        }
        if let t = running[s] {
            let r = await t.value
            if !forceFull.contains(s) || unavailable[c.sessionKey] != nil { return r }
        }
        let task = Task { await self.sync(c) }
        running[s] = task
        return await task.value
    }

    /// Next read of this server is a full one (Refresh).
    func invalidate(server: String) {
        let s = server.lowercased()
        forceFull.insert(s); lastSync[s] = nil
    }

    /// The next load reads newer rows again instead of using the last read as it is (tests).
    func markStale(server: String) { lastSync[server.lowercased()] = nil }

    /// Waits for a read of this server still running in the background (tests).
    func settle(server: String) async {
        if let t = running[server.lowercased()] { _ = await t.value }
    }

    /// Forget a remembered failure (tests / a new session).
    func clearFailures() { unavailable = [:] }

    private func sync(_ c: Context) async -> PRCache? {
        let s = c.server.lowercased()
        let gen = generation
        defer { if generation == gen { running[s] = nil } }
        let old = memory[s]
        var full = PRCache.needsFull(old, server: s, isJellyfin: c.isJellyfin, userCount: c.userCount,
                                     force: forceFull.contains(s))
        let since = full ? nil : old.flatMap(PRCache.since)
        guard let sql = try? PlaybackReportingQuery.sql(isJellyfin: c.isJellyfin, since: since) else { return old }
        let t0 = Date()
        var got = await Self.run(sql, isJellyfin: c.isJellyfin, post: c.post)
        guard generation == gen else { return nil }   // cleared meanwhile
        // After an incremental read: does the server hold as many plays as the cache? Plays copied in with old
        // dates (or rows the plugin removed) never show up in "newer than" reads, so a different count reads all.
        if !full, case .success(let new) = got, let o = old,
           let n = await Self.count(isJellyfin: c.isJellyfin, post: c.post) {
            guard generation == gen else { return nil }
            var probe = o
            probe.rows = PRCache.merge(o.rows, new)
            if PRCache.countMismatch(server: n, cache: probe), let all = try? PlaybackReportingQuery.sql(isJellyfin: c.isJellyfin) {
                DebugLog.write(PRCache.mismatchLog(server: n, cache: probe.rows.count + (probe.duplicates ?? 0)))
                full = true
                got = await Self.run(all, isJellyfin: c.isJellyfin, post: c.post)
                guard generation == gen else { return nil }
            }
        }
        let secs = String(format: "%.1f", Date().timeIntervalSince(t0))
        switch got {
        case .failure(let f):
            if f.isPermanent {
                unavailable[c.sessionKey] = f.reason
                DebugLog.write("stats: per-day fallback (\(f.reason))")
                return nil
            }
            DebugLog.write("stats: playback reporting query: no answer, using \(old == nil ? "per-day" : "the cache")")
            return old
        case .success(let new):
            var cache: PRCache
            if full || old == nil {
                let rows = PRCache.merge([], new)
                cache = PRCache(server: s, isJellyfin: c.isJellyfin, userCount: c.userCount ?? old?.userCount,
                                maxDate: PRCache.maxDate(new), lastFull: Date(), rows: rows,
                                duplicates: max(0, new.count - rows.count))
                DebugLog.write("stats: playback reporting one query (\(new.count) rows, \(secs)s)")
            } else {
                cache = old!
                let merged = PRCache.merge(cache.rows, new)
                let added = PRCache.added(old: cache.rows, merged: merged)
                cache.rows = merged
                cache.maxDate = PRCache.maxDate(merged)
                if let u = c.userCount { cache.userCount = u }
                DebugLog.write("stats: cache hit (\(cache.rows.count) rows, +\(added) new)")
            }
            let changed = cache.rows != old?.rows
            forceFull.remove(s)
            lastSync[s] = Date()
            memory[s] = cache
            Self.write(cache)
            if changed {
                revision += 1
                if old != nil { NotificationCenter.default.post(name: Self.updated, object: s) }
            }
            return cache
        }
    }

    /// The server's COUNT(*); nil when it didn't answer readably (then the cache is kept as it is).
    private nonisolated static func count(isJellyfin: Bool, post: StatsPost) async -> Int? {
        guard let r = await post(PlaybackReportingQuery.path, PlaybackReportingQuery.body(PlaybackReportingQuery.countSQL)),
              (200..<300).contains(r.status) else { return nil }
        return PlaybackReportingQuery.decodeCount(r.data)
    }

    private nonisolated static func run(_ sql: String, isJellyfin: Bool, post: StatsPost) async -> Result<[PRRow], PRFailure> {
        guard let r = await post(PlaybackReportingQuery.path, PlaybackReportingQuery.body(sql)) else { return .failure(.noAnswer) }
        guard (200..<300).contains(r.status) else { return .failure(r.status == 401 || r.status == 403 ? .notAdmin : .status(r.status)) }
        let data = r.data
        return await Task.detached(priority: .userInitiated) { PlaybackReportingQuery.decode(data, isJellyfin: isJellyfin) }.value
    }

    // MARK: Disk

    nonisolated static func url(server: String) -> URL {
        directory.appendingPathComponent(PRCache.fileName(server: server))
    }

    nonisolated static func read(server: String) -> PRCache? {
        guard let d = try? Data(contentsOf: url(server: server)),
              let c = try? JSONDecoder().decode(PRCache.self, from: d), c.version == PRCache.currentVersion else { return nil }
        return c
    }

    nonisolated static func write(_ c: PRCache) {
        let u = url(server: c.server)
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: PlaybackReportingStore.directory, withIntermediateDirectories: true)
            if let d = try? JSONEncoder().encode(c) { try? d.write(to: u, options: .atomic) }
        }
    }

    /// Sign-out / server removed: its rows go.
    func removeServer(_ server: String) {
        let s = server.lowercased()
        memory[s] = nil; lastSync[s] = nil; running[s] = nil
        generation += 1; revision += 1
        try? FileManager.default.removeItem(at: Self.url(server: s))
    }

    /// Settings → Maintenance → Storage → Clear.
    func clear() {
        memory = [:]; lastSync = [:]; running = [:]
        generation += 1; revision += 1   // a read still running doesn't write the old rows back
        try? FileManager.default.removeItem(at: Self.directory)
        NotificationCenter.default.post(name: Self.updated, object: nil)   // open Stats pages forget what they computed
    }

    nonisolated static func totalBytes() -> Int {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Files of servers not read for 90 days go (servers no longer used).
    nonisolated static func prune(now: Date = Date()) {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for f in files {
            let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            if now.timeIntervalSince(m) > 90 * 24 * 3600 { try? fm.removeItem(at: f) }
        }
    }
}

// MARK: - Plays for the Stats consumers

/// The one-query plays of a server, mapped like the per-day path, grouped by (normalised) user and day.
@MainActor
final class PlaybackReportingPlays {
    static let shared = PlaybackReportingPlays()

    private var types: [String: Set<String>] = [:]        // session → type filter
    private var ignore: [String: Int] = [:]               // session → Emby IgnoreSmallerThan
    private var mapped: [String: (revision: Int, count: Int, byUser: [String: [String: [StatsPlay]]])] = [:]
    /// server → user (normalised) → raw cached rows (before the type filter / 60 s rule), for the debug log.
    private(set) var rowCounts: [String: [String: Int]] = [:]

    func rowCount(server: String, userId: String) -> Int? { rowCounts[server.lowercased()]?[StatsDecode.norm(userId)] }

    struct Source: Sendable {
        let server: String
        let sessionKey: String
        let isJellyfin: Bool
        let fetch: StatsFetch
        let post: StatsPost
    }

    static func source(_ emby: Emby) -> Source {
        Source(server: emby.server, sessionKey: StatsAvailabilityCache.key(server: emby.server, userId: emby.userId),
               isJellyfin: emby.isJellyfin, fetch: emby.statsFetcher(), post: emby.statsPoster())
    }

    /// user (normalised) → day → plays; nil = use the per-day path.
    func byUser(_ src: Source, userCount: Int? = nil) async -> [String: [String: [StatsPlay]]]? {
        let store = PlaybackReportingStore.shared
        let admin = ProfileModel.shared.admin
        guard PRPathChoice.use(isAdmin: admin, available: true, rememberedFailure: store.failure(src.sessionKey)) else {
            return nil
        }
        let ctx = PlaybackReportingStore.Context(server: src.server, sessionKey: src.sessionKey, isJellyfin: src.isJellyfin,
                                                 post: src.post, userCount: userCount)
        guard let cache = await store.rows(ctx) else { return nil }
        let s = src.server.lowercased()
        if let m = mapped[s], m.revision == store.revision, m.count == cache.rows.count { return m.byUser }
        if types[src.sessionKey] == nil {
            let service = StatsServices.make(isJellyfin: src.isJellyfin, fetch: src.fetch)
            types[src.sessionKey] = PlaybackReportingQuery.typeSet(await service.typeFilter())
        }
        if ignore[src.sessionKey] == nil {
            var n = 0
            if !src.isJellyfin, let r = await src.fetch("/System/Configuration/playback_reporting", [:]),
               (200..<300).contains(r.status) { n = PlaybackReportingQuery.ignoreSmallerThan(r.data) }
            ignore[src.sessionKey] = n
        }
        let rows = cache.rows, jf = src.isJellyfin, t = types[src.sessionKey] ?? [], ig = ignore[src.sessionKey] ?? 0
        let grouped = await Task.detached(priority: .userInitiated) { () -> [String: [String: [StatsPlay]]] in
            let ps = PlaybackReportingQuery.plays(rows, isJellyfin: jf, types: t, ignoreSmallerThan: ig)
            return Dictionary(grouping: ps, by: \.userId).mapValues { Dictionary(grouping: $0, by: \.day) }
        }.value
        mapped[s] = (store.revision, cache.rows.count, grouped)
        rowCounts[s] = PlaybackReportingQuery.rowsPerUser(rows)
        return grouped
    }

    /// One user's plays on these days (nil = per-day path), shaped like `service.plays(userId:days:)`.
    func plays(_ src: Source, userId: String, days: [String], userCount: Int? = nil) async -> [StatsPlay]? {
        guard let all = await byUser(src, userCount: userCount) else { return nil }
        let u = all[StatsDecode.norm(userId)] ?? [:]
        return days.flatMap { u[$0] ?? [] }.map { p in var p = p; p.userId = ""; p.userName = ""; return p }
    }

    /// user (normalised) → day → seconds for the `days` days ending `end`, from the same rows as `plays`: the server's
    /// own PlayActivity counts days on its clock, so a play near midnight would be looked up on the wrong day.
    func usage(_ src: Source, days: Int, end: Date = Date(), userCount: Int? = nil) async -> [String: [String: Int]]? {
        guard let all = await byUser(src, userCount: userCount) else { return nil }
        return Self.usage(all, days: days, end: end)
    }

    nonisolated static func usage(_ all: [String: [String: [StatsPlay]]], days: Int, end: Date,
                                  calendar: Calendar = .current) -> [String: [String: Int]] {
        let first = StatsDecode.dayFormat.string(from: calendar.date(byAdding: .day, value: -(max(1, days) - 1), to: end) ?? end)
        let last = StatsDecode.dayFormat.string(from: end)
        return all.mapValues { byDay in
            byDay.filter { $0.key >= first && $0.key <= last }.mapValues { $0.reduce(0) { $0 + $1.seconds } }
        }
    }

    /// Every play of one user (or all users), all dates (Watch history).
    func allPlays(_ src: Source, userId: String?) async -> [StatsPlay]? {
        guard let all = await byUser(src) else { return nil }
        if let userId { return (all[StatsDecode.norm(userId)] ?? [:]).values.flatMap { $0 } }
        return all.values.flatMap { $0.values.flatMap { $0 } }
    }
}

extension Emby {
    /// A POST for the Stats page (the custom query): the signed-in token, JSON body, a 120 s timeout.
    func statsPoster() -> StatsPost {
        let server = self.server
        var auth = URLRequest(url: URL(string: "http://localhost")!)
        authorize(&auth)
        let headers = auth.allHTTPHeaderFields ?? [:]
        return { path, body in
            guard let u = URL(string: server + path) else { return nil }
            var r = URLRequest(url: u, timeoutInterval: 120)
            r.httpMethod = "POST"
            for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body
            do {
                let (d, resp) = try await Net.session.data(for: r)
                return (d, (resp as? HTTPURLResponse)?.statusCode ?? 0)
            } catch {
                if !(error is CancellationError) { coveLog.error("Stats POST \(path, privacy: .public) failed: \(String(describing: error), privacy: .public)") }
                return nil
            }
        }
    }
}

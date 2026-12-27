import Foundation

/// Activity → History: search, filters and CSV export (pure; tested in HistoryFilterB6Tests).
/// Search matches title, series and episode name, words in any order, case/accent-insensitive, year included.
struct HistoryFilter: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case all, movies, episodes
        var title: String { [.all: "All types", .movies: "Movies", .episodes: "Episodes"][self] ?? "" }
    }
    enum Method: String, Codable, CaseIterable, Sendable {
        case all, directPlay, directStream, transcode
        var title: String {
            [.all: "All play methods", .directPlay: "Direct play", .directStream: "Direct stream", .transcode: "Transcode"][self] ?? ""
        }
    }
    /// The page's periods (raw values of StatsRange).
    static let periods: [StatsRange] = [.week, .month, .year, .all]

    var query = ""          // not remembered
    var user = ""           // "" = all users
    var kind = Kind.all
    var method = Method.all
    var device = ""         // "" = all devices/apps, else `deviceKey`
    var period = StatsRange.month.rawValue

    enum CodingKeys: String, CodingKey { case user, kind, method, device, period }

    var range: StatsRange { StatsRange(rawValue: period) ?? .month }

    /// True when anything narrows the list beyond the period.
    func narrows(defaultUser: String) -> Bool {
        !HistoryFilter.words(query).isEmpty || user != defaultUser || kind != .all || method != .all || !device.isEmpty
    }

    /// The same filter with search, type, method and device cleared (user and period stay).
    var cleared: HistoryFilter { var f = self; f.query = ""; f.kind = .all; f.method = .all; f.device = ""; return f }

    // MARK: Matching

    /// Lowercased, accents removed ("Ștefan" → "stefan").
    static func normalise(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Search words: split on anything that isn't a letter or digit.
    static func words(_ s: String) -> [String] {
        normalise(s).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Every query word is a prefix of some word of the title, series, episode name or year.
    static func matches(_ play: StatsPlay, query: String, year: Int? = nil) -> Bool {
        let q = words(query)
        guard !q.isEmpty else { return true }
        var text = play.name
        if let e = play.episode { text += " " + e.series + " " + e.title }
        if let year { text += " \(year)" }
        let hay = words(text)
        return q.allSatisfy { w in hay.contains { $0.hasPrefix(w) } }
    }

    static func kindMatches(_ play: StatsPlay, _ k: Kind) -> Bool {
        switch k {
        case .all: return true
        case .movies: return play.isMovie
        case .episodes: return play.isEpisode
        }
    }

    static func methodMatches(_ play: StatsPlay, _ m: Method) -> Bool {
        switch m {
        case .all: return true
        case .directPlay: return StatsUsersAggregate.methodKind(play.method) == .directPlay
        case .directStream: return StatsUsersAggregate.methodKind(play.method) == .directStream
        case .transcode: return StatsUsersAggregate.methodKind(play.method) == .transcode
        }
    }

    /// "Cove · Mac" (app · device); the device pill's values.
    static func deviceKey(_ play: StatsPlay) -> String {
        [play.client, play.device].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Every app · device seen in these plays, sorted.
    static func devices(_ plays: [StatsPlay]) -> [String] {
        Array(Set(plays.map(deviceKey).filter { !$0.isEmpty })).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The plays this filter keeps (period by day, as the other Stats pages), newest first.
    func apply(_ plays: [StatsPlay], years: [String: Int] = [:], now: Date = Date(), calendar: Calendar = .current) -> [StatsPlay] {
        let inPeriod = range == .all ? plays : StatsAggregate.inRange(plays, range, now: now, calendar: calendar)
        return inPeriod.filter { p in
            (user.isEmpty || StatsDecode.norm(p.userId) == StatsDecode.norm(user))
                && HistoryFilter.kindMatches(p, kind)
                && HistoryFilter.methodMatches(p, method)
                && (device.isEmpty || HistoryFilter.deviceKey(p) == device)
                && HistoryFilter.matches(p, query: query, year: years[p.itemId])
        }
        .sorted { $0.start > $1.start }
    }

    // MARK: Prefs (per server)

    static func prefsKey(server: String) -> String { "historyFilter-" + server.lowercased() }

    static func load(server: String, defaults: UserDefaults = .standard) -> HistoryFilter? {
        guard let d = defaults.data(forKey: prefsKey(server: server)) else { return nil }
        return try? JSONDecoder().decode(HistoryFilter.self, from: d)
    }

    func save(server: String, defaults: UserDefaults = .standard) {
        if let d = try? JSONEncoder().encode(self) { defaults.set(d, forKey: HistoryFilter.prefsKey(server: server)) }
    }

    // MARK: Years (for search)

    /// Item id → ProductionYear from a `/Users/{id}/Items` answer.
    static func years(_ data: Data) -> [String: Int] {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = o["Items"] as? [[String: Any]] else { return [:] }
        var out: [String: Int] = [:]
        for i in items {
            guard let id = i["Id"] as? String else { continue }
            if let y = i["ProductionYear"] as? Int { out[id] = y }
            else if let y = (i["ProductionYear"] as? NSNumber)?.intValue { out[id] = y }
        }
        return out
    }
}

/// History → Export CSV…: one row per play (not collapsed), RFC 4180, UTF-8 with BOM.
enum HistoryCSV {
    static let header = ["Date", "Time", "User", "Title", "Series", "Season", "Episode", "Type",
                         "Duration (minutes)", "Play method", "Device", "App"]

    /// "Cove History <server> <yyyy-MM-dd>.csv" (characters a file name can't hold become "-").
    static func fileName(server: String, date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "yyyy-MM-dd"
        let s = server.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "Cove History \(s) \(f.string(from: date)).csv"
    }

    /// A field quoted when it holds a comma, quote, CR or LF (quotes doubled).
    static func field(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func row(_ p: StatsPlay, timeZone: TimeZone = .current) -> [String] {
        let d = DateFormatter(), t = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = timeZone; d.dateFormat = "yyyy-MM-dd"
        t.locale = Locale(identifier: "en_US_POSIX"); t.timeZone = timeZone; t.dateFormat = "HH:mm"
        let e = p.episode
        return [d.string(from: p.start), t.string(from: p.start), p.userName,
                (e.map(\.title) ?? "").isEmpty ? p.name : (e?.title ?? p.name), e?.series ?? "", e.map { "\($0.season)" } ?? "", e.map { "\($0.number)" } ?? "",
                p.type, "\((p.seconds + 30) / 60)", StatsAggregate.methodText(p.method), p.device, p.client]
    }

    /// The whole file as text, starting with the BOM; lines end in CRLF.
    static func text(_ plays: [StatsPlay], timeZone: TimeZone = .current) -> String {
        var lines = [header.map(field).joined(separator: ",")]
        for p in plays { lines.append(row(p, timeZone: timeZone).map(field).joined(separator: ",")) }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
    }

    static func data(_ plays: [StatsPlay], timeZone: TimeZone = .current) -> Data {
        Data(text(plays, timeZone: timeZone).utf8)
    }

    /// "Exported 3 plays" / "Exported 1 play".
    static func toastText(_ n: Int) -> String { "Exported \(n) play\(n == 1 ? "" : "s")" }
}

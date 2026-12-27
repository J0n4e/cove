import Foundation

// Detail page look, beta 4 (owner-approved mock-up): a plain facts line, one ratings line, the picker row and the
// actions row; Cast & Crew as two rows (crew, then cast); the weekly ratings refresh. Pure logic, tested in
// Tests/DetailLookB4Tests.swift; the views live in Sources/Classic/Glass3DDetailText.swift and
// Sources/Classic/Glass3DCastCrewRows.swift.

/// Which badge the ratings line shows before the community rating.
enum RatingSource: Equatable {
    case imdb, tmdb

    var title: String { self == .imdb ? "IMDb" : "TMDB" }

    /// A critic rating only comes from OMDb (= IMDb data), so with it AND an IMDb id the community rating is IMDb's;
    /// otherwise it's the TMDB value (as before).
    static func label(critic: Double?, imdbId: String?) -> RatingSource {
        let id = imdbId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return critic != nil && !id.isEmpty ? .imdb : .tmdb
    }

    /// The IMDb id from a provider-id dictionary (servers send "Imdb", some "IMDB").
    static func imdbId(_ ids: [String: String]?) -> String? {
        ids?.first { $0.key.lowercased() == "imdb" }?.value
    }
}

/// The plain facts line under the title: normal case, no genre, joined with " · ".
enum DetailFacts {
    static let separator = " · "

    /// Movie: "2014 · PG-13 · 1h 54m · 1080p SDR".
    static func movie(year: Int?, officialRating: String?, runTimeTicks: Int64?, quality: String?) -> [String] {
        var out: [String] = []
        if let y = year, y > 0 { out.append(String(y)) }
        if let r = clean(officialRating) { out.append(r) }
        if let t = runtime(runTimeTicks) { out.append(t) }
        if let q = clean(quality) { out.append(q) }
        return out
    }

    /// Series: "1989–1998 · TV-PG · 9 Seasons · 180 Episodes".
    static func series(year: Int?, endYear: Int?, continuing: Bool, officialRating: String?,
                       seasons: Int?, episodes: Int?) -> [String] {
        var out: [String] = []
        if let y = DetailTextBlock.yearRange(year: year, endYear: endYear, continuing: continuing) { out.append(y) }
        if let r = clean(officialRating) { out.append(r) }
        if let s = seasons, s > 0 { out.append("\(s) " + (s == 1 ? "Season" : "Seasons")) }
        if let e = episodes, e > 0 { out.append("\(e) " + (e == 1 ? "Episode" : "Episodes")) }
        return out
    }

    /// Collection: "2001–2011 · PG-13 · 8 Films · 19h 39m" (no genre).
    static func collection(_ films: [CollectionFilm]) -> [String] {
        guard !films.isEmpty else { return [] }
        var out: [String] = []
        if let y = CollectionTextBlock.yearRange(films) { out.append(y) }
        if let r = CollectionTextBlock.mostCommon(films.compactMap { clean($0.OfficialRating) }) { out.append(r) }
        out.append("\(films.count) " + (films.count == 1 ? "Film" : "Films"))
        if let t = runtime(CollectionTextBlock.totalTicks(films)) { out.append(t) }
        return out
    }

    /// "1h 54m" / "48m" / "2h".
    static func runtime(_ ticks: Int64?) -> String? {
        guard let t = ticks, t > 0 else { return nil }
        let minutes = Int((Double(t) / 10_000_000 / 60).rounded())
        guard minutes > 0 else { return nil }
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    /// "1080p SDR", "4K HDR", "4K DV", "720p"; nil when the resolution is unknown.
    static func quality(resolution: String?, hdr: String?, videoRange: String? = nil) -> String? {
        guard let r = clean(resolution) else { return nil }
        if let h = clean(hdr) { return r + (h.lowercased().contains("dolby vision") ? " DV" : " HDR") }
        return clean(videoRange)?.lowercased() == "sdr" ? r + " SDR" : r
    }

    /// The grey tail: "Average of 8 films · Ends at 22:14 · Added 2 Dec 2026".
    static func grey(note: String?, endsAt: String?, added: String?) -> String {
        [note, endsAt.map { "Ends at " + $0 }, added.map { "Added " + $0 }].compactMap(clean).joined(separator: separator)
    }

    static func line(_ facts: [String]) -> String { facts.compactMap(clean).joined(separator: separator) }

    private static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

/// Cast & Crew as two rows: crew (directors, then writers) and cast. A director who also acts shows as "Director"
/// in the crew row AND with their role in the cast row.
enum DetailCrew {
    enum Group: Equatable { case directors, writers, cast
        var label: String {
            switch self { case .directors: return "DIRECTOR"; case .writers: return "WRITERS"; case .cast: return "CAST" }
        }
    }

    struct Entry {
        let person: Full.Person
        let group: Group
        /// First card of its group: the small vertical label goes before it
        let startsGroup: Bool
    }

    struct Rows {
        let crew: [Entry]
        let cast: [Entry]
        var isEmpty: Bool { crew.isEmpty && cast.isEmpty }
    }

    static let castLimit = 30

    static func split(_ people: [Full.Person], castLimit: Int = castLimit) -> Rows {
        var directors: [Full.Person] = [], writers: [Full.Person] = [], cast: [Full.Person] = []
        var crewSeen = Set<String>(), castSeen = Set<String>()
        for p in people {
            switch p.`Type`?.lowercased() {
            case "director":
                if crewSeen.insert(p.Id).inserted {
                    directors.append(Full.Person(Id: p.Id, Name: p.Name, Role: "Director", Type: "Director"))
                }
            case "writer", "creator":
                break   // after all directors: a director who also wrote stays under Director
            default:
                if castSeen.insert(p.Id).inserted, cast.count < castLimit { cast.append(p) }
            }
        }
        for p in people where ["writer", "creator"].contains(p.`Type`?.lowercased() ?? "") && crewSeen.insert(p.Id).inserted {
            let role = p.`Type`?.lowercased() == "creator" ? "Creator" : "Writer"
            writers.append(Full.Person(Id: p.Id, Name: p.Name, Role: role, Type: p.`Type`))
        }
        func entries(_ list: [Full.Person], _ g: Group) -> [Entry] {
            list.enumerated().map { Entry(person: $0.element, group: g, startsGroup: $0.offset == 0) }
        }
        return Rows(crew: entries(directors, .directors) + entries(writers, .writers), cast: entries(cast, .cast))
    }

    /// Collections: the aggregated row (CollectionTextBlock.castEntries) split into the two rows.
    static func split(collection entries: [DetailTextBlock.CastEntry<Full.Person>]) -> Rows {
        func group(_ g: DetailTextBlock.CastGroup) -> Group { g == .directors ? .directors : g == .writers ? .writers : .cast }
        var crew: [Entry] = [], cast: [Entry] = []
        for e in entries {
            let g = group(e.group)
            if g == .cast { cast.append(Entry(person: e.person, group: g, startsGroup: cast.isEmpty)) }
            else { crew.append(Entry(person: e.person, group: g, startsGroup: crew.last?.group != g)) }
        }
        return Rows(crew: crew, cast: cast)
    }
}

/// Weekly ratings refresh (admins, Settings → Integrations, default on): once a week per server, the movies added in
/// the last 60 days get a metadata refresh so their ratings catch up.
enum RatingsRefreshPlan {
    static let enabledKey = "weeklyRatingsRefresh"
    static let lastRunKey = "ratingsRefreshLastRun"   // [server: seconds since 1970]
    static let interval: TimeInterval = 7 * 86_400
    static let windowDays = 60
    static let batchSize = 3

    /// Default ON: a missing key counts as on.
    static func enabled(_ stored: Any?) -> Bool { (stored as? Bool) ?? true }

    static func isDue(enabled: Bool, admin: Bool?, playing: Bool, lastRun: Date?, now: Date = Date()) -> Bool {
        guard enabled, admin == true, !playing else { return false }
        guard let last = lastRun else { return true }
        return now.timeIntervalSince(last) >= interval || last > now.addingTimeInterval(86_400)   // clock moved back
    }

    /// Ids of the items added within the window (unknown date = left out).
    static func candidates(_ items: [(id: String, added: Date?)], now: Date = Date()) -> [String] {
        let cutoff = now.addingTimeInterval(-Double(windowDays) * 86_400)
        return items.filter { ($0.added ?? .distantPast) >= cutoff }.map(\.id)
    }

    static func batches(_ ids: [String], size: Int = batchSize) -> [[String]] {
        let n = max(1, size)
        return stride(from: 0, to: ids.count, by: n).map { Array(ids[$0..<min($0 + n, ids.count)]) }
    }

    static func path(itemId: String) -> String {
        let id = itemId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? itemId
        return "/Items/\(id)/Refresh?MetadataRefreshMode=FullRefresh&ImageRefreshMode=Default&ReplaceAllMetadata=true&ReplaceAllImages=false"
    }

    static func lastRun(server: String, in store: [String: Double]) -> Date? {
        store[server.lowercased()].map { Date(timeIntervalSince1970: $0) }
    }

    static func recording(server: String, at date: Date, in store: [String: Double]) -> [String: Double] {
        var s = store
        s[server.lowercased()] = date.timeIntervalSince1970
        return s
    }
}

/// ⌘. in the main window opens Manage server (admins only; never over a sheet or modal, where ⌘. means Cancel).
extension MainKeys {
    static func cmdPeriodOpensManage(admin: Bool?, modal: Bool, sheet: Bool) -> Bool {
        admin == true && !modal && !sheet
    }
}

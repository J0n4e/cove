import Foundation

/// A server item as the taste loader reads it (both servers send these field names). Light by default: the list
/// calls ask only for UserData; Genres / People / Studios / Tags arrive from the batched metadata call.
struct TasteWire: Decodable, Hashable, Sendable {
    var Id: String
    var Name: String? = nil
    var `Type`: String? = nil
    var SeriesId: String? = nil
    var SeriesName: String? = nil
    var Genres: [String]? = nil
    var People: [Person]? = nil
    var Studios: [Named]? = nil
    var ProductionYear: Int? = nil
    var Tags: [String]? = nil
    var RunTimeTicks: Int64? = nil
    var CommunityRating: Double? = nil
    var CriticRating: Double? = nil
    var PremiereDate: String? = nil
    var UserData: UD? = nil

    struct Person: Decodable, Hashable, Sendable { var Id: String? = nil; var Name: String? = nil; var `Type`: String? = nil }
    /// Only the name: Emby sends studio ids as numbers, Jellyfin as strings.
    struct Named: Decodable, Hashable, Sendable { var Name: String }
    struct UD: Decodable, Hashable, Sendable {
        var Played: Bool? = nil
        var PlayCount: Int? = nil
        var LastPlayedDate: String? = nil
        var IsFavorite: Bool? = nil
        var PlaybackPositionTicks: Int64? = nil
        var PlayedPercentage: Double? = nil
    }

    var played: Bool { UserData?.Played ?? false }
    var position: Int { Int((UserData?.PlaybackPositionTicks ?? 0) / 10_000_000) }
    var runtime: Int { Int((RunTimeTicks ?? 0) / 10_000_000) }
    var inProgress: Bool { (UserData?.PlaybackPositionTicks ?? 0) > 0 && !played }
    /// A series the user has started (some episodes watched): not "unwatched", so never recommended.
    var partlyWatched: Bool { (UserData?.PlayedPercentage ?? 0) > 0 }

    /// The facts kept for the profile (actors top-billed, at most 5, plus directors).
    func facts(peopleLoaded: Bool) -> TasteFacts {
        var actors = 0
        var people: [TastePersonRef] = []
        for p in People ?? [] {
            guard let id = p.Id, !id.isEmpty, let name = p.Name else { continue }
            let director = p.`Type` == "Director"
            if !director {
                guard p.`Type` == nil || p.`Type` == "Actor", actors < TasteFacts.maxActors else { continue }
                actors += 1
            }
            people.append(TastePersonRef(id: id, name: name, director: director))
        }
        return TasteFacts(id: Id, name: Name ?? "", type: `Type` ?? "Movie", genres: Genres ?? [], people: people,
                          studios: (Studios ?? []).map(\.Name), year: ProductionYear,
                          tags: Array((Tags ?? []).prefix(TasteFacts.maxTags)), runtime: runtime, peopleLoaded: peopleLoaded,
                          community: CommunityRating, critic: CriticRating, premiere: TasteAssemble.serverDate(PremiereDate))
    }
}
struct TasteWireList: Decodable { var Items: [TasteWire] }

/// One Playback Reporting play of this user (from Cove's local stats cache).
struct TastePRPlay: Equatable, Sendable {
    var itemId: String
    var date: Date?
    var seconds: Int
}

enum TasteAssemble {
    /// A resume point younger than this is still "being watched", not abandoned (no early-stop penalty yet).
    static let abandonDays = 3.0

    /// Server dates ("2026-12-05T23:30:25.0555689Z" / ".000Z"): the seconds part, as UTC.
    nonisolated static func serverDate(_ s: String?) -> Date? {
        guard let s, s.count >= 19 else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: String(s.prefix(19)) + "Z")
    }

    /// Playback Reporting dates ("2026-11-30 22:34:33.4432858", Jellyfin with a trailing Z).
    nonisolated static func reportingDate(_ s: String) -> Date? {
        guard s.count >= 19 else { return nil }
        return serverDate(String(s.prefix(10)) + "T" + String(s.dropFirst(11).prefix(8)))
    }

    /// Playback Reporting ids have no dashes and are lower case.
    nonisolated static func plainId(_ s: String) -> String { s.replacingOccurrences(of: "-", with: "").lowercased() }

    /// The plays of one movie or episode: Playback Reporting's when it has some (each with its duration), else
    /// the server's own Played / PlayCount / LastPlayedDate / resume point.
    nonisolated static func plays(_ w: TasteWire, reporting: [TastePRPlay], now: Date) -> [TastePlay] {
        let rt = w.runtime
        if !reporting.isEmpty {
            var out = reporting.map { r -> TastePlay in
                let f = rt > 0 ? Double(r.seconds) / Double(rt) : nil
                return TastePlay(date: r.date, fraction: f, seconds: r.seconds, finished: (f ?? 0) >= TasteSignal.finishedFraction)
            }
            // The server says watched but no play reached 90 % (skipped credits): the latest play finished it
            if w.played, !out.contains(where: \.finished), let i = out.indices.max(by: { (out[$0].date ?? .distantPast) < (out[$1].date ?? .distantPast) }) {
                out[i].finished = true
            }
            return out
        }
        let last = serverDate(w.UserData?.LastPlayedDate)
        if w.played {
            return Array(repeating: TastePlay(date: last, fraction: 1, seconds: rt, finished: true), count: max(1, w.UserData?.PlayCount ?? 1))
        }
        let pos = w.position
        guard pos > 0 else { return [] }
        let f = rt > 0 ? Double(pos) / Double(rt) : nil
        // Too fresh to call it abandoned: a neutral play (it still marks the title as seen)
        if let last, now.timeIntervalSince(last) / 86_400 < abandonDays { return [TastePlay(date: last, fraction: nil, seconds: pos, finished: false)] }
        return [TastePlay(date: last, fraction: f, seconds: pos, finished: false)]
    }

    /// Movies and series with all their plays. `items` are the played / resumable movies and episodes (each id
    /// once is enough; later copies are ignored), `reporting` this user's Playback Reporting plays, and `episodes`
    /// the episode → series map for reporting plays whose episode isn't in `items`.
    nonisolated static func subjects(items: [TasteWire], favourites: [TasteWire], reporting: [TastePRPlay],
                                     known: [String: TasteWire] = [:], now: Date) -> [TasteSubject] {
        var byItem: [String: TasteWire] = known
        for w in items { byItem[w.Id] = w }
        var prByItem: [String: [TastePRPlay]] = [:]
        for r in reporting { prByItem[plainId(r.itemId), default: []].append(r) }
        var subjects: [String: TasteSubject] = [:]
        var order: [String] = []
        func add(_ id: String, name: String, series: Bool, plays: [TastePlay], fav: Bool) {
            if subjects[id] == nil { subjects[id] = TasteSubject(id: id, name: name, isSeries: series); order.append(id) }
            subjects[id]!.plays += plays
            if fav { subjects[id]!.favourite = true }
        }
        for w in byItem.values.sorted(by: { $0.Id < $1.Id }) {
            let pr = prByItem.removeValue(forKey: plainId(w.Id)) ?? []
            let ps = plays(w, reporting: pr, now: now)
            guard !ps.isEmpty else { continue }
            if w.`Type` == "Episode" {
                guard let sid = w.SeriesId else { continue }
                add(sid, name: w.SeriesName ?? "", series: true, plays: ps, fav: false)
            } else if w.`Type` == "Movie" {
                add(w.Id, name: w.Name ?? "", series: false, plays: ps, fav: w.UserData?.IsFavorite ?? false)
            }
        }
        for f in favourites where f.`Type` == "Movie" || f.`Type` == "Series" {
            add(f.Id, name: f.Name ?? "", series: f.`Type` == "Series", plays: [], fav: true)
        }
        return order.compactMap { subjects[$0] }
    }
}

import Foundation

// Discover (watch suggestions): what Cove learns about one user's taste from the SERVER's own data only — played
// titles (UserData Played / PlayCount / LastPlayedDate), ♡ favourites, their genres, people and studios. Pure and
// deterministic (no network, no clock of its own), so the scorer and the row builders are unit-tested on fixtures.
// Emby and Jellyfin send the same field names here; the differences that matter are noted where they are read
// (Emby leaves LastPlayedDate / PlayCount empty for titles only marked watched; its Studios carry numeric ids).

/// The facts Discover reads from a server item (asked for with `DiscoverQuery.fields`). Every field is optional:
/// a server that leaves one out simply scores lower on it.
struct DiscoverFacts: Decodable, Hashable, Sendable {
    var Id: String
    var Name: String? = nil
    var `Type`: String? = nil
    var Genres: [String]? = nil
    var People: [Person]? = nil
    var Studios: [Named]? = nil
    var CommunityRating: Double? = nil
    var CriticRating: Double? = nil
    var RunTimeTicks: Int64? = nil
    var DateCreated: String? = nil
    var SeriesId: String? = nil
    var SeriesName: String? = nil
    var UserData: UD? = nil

    struct Person: Decodable, Hashable, Sendable {
        var Id: String? = nil
        var Name: String
        var `Type`: String? = nil
    }
    /// Only the name: Emby sends studio ids as numbers, Jellyfin as strings.
    struct Named: Decodable, Hashable, Sendable { var Name: String }
    struct UD: Decodable, Hashable, Sendable {
        var Played: Bool? = nil
        var PlayCount: Int? = nil
        var LastPlayedDate: String? = nil
        var IsFavorite: Bool? = nil
        var PlaybackPositionTicks: Int64? = nil
        /// How much of a series is watched (0…100; both servers send it in a series' UserData).
        var PlayedPercentage: Double? = nil
        /// Episodes of a series still unwatched (0 = fully watched).
        var UnplayedItemCount: Int? = nil
    }

    var played: Bool { UserData?.Played ?? false }
    var started: Bool { (UserData?.PlaybackPositionTicks ?? 0) > 0 }
    var favourite: Bool { UserData?.IsFavorite ?? false }
    var title: String { Name ?? "" }
    /// Minutes of running time (nil when the server doesn't know).
    var minutes: Int? {
        guard let t = RunTimeTicks, t > 0 else { return nil }
        return Int((Double(t) / 600_000_000).rounded())
    }
}

/// A server item decoded twice from the same JSON: the app's `Item` (cards, pages, playback) and its Discover facts.
struct DiscoverEntry: Decodable {
    let item: Item
    let facts: DiscoverFacts
    init(from decoder: Decoder) throws {
        item = try Item(from: decoder)
        facts = try DiscoverFacts(from: decoder)
    }
}
struct DiscoverEntryList: Decodable { let Items: [DiscoverEntry] }

enum DiscoverDate {
    /// Server dates: "2026-12-05T23:30:25.0555689Z" (Jellyfin, 7 fraction digits) or "2026-12-05T23:30:25.000Z"
    /// (Emby). Only the seconds part is read, as UTC.
    nonisolated static func parse(_ s: String?) -> Date? {
        guard let s, s.count >= 19 else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: String(s.prefix(19)) + "Z")
    }

    nonisolated static func days(since d: Date, now: Date) -> Double { max(0, now.timeIntervalSince(d) / 86_400) }
}

/// A title the user liked, used to seed "Because you watched X".
struct TasteSeed: Equatable, Sendable {
    let id: String
    let name: String
    let weight: Double
}

/// One person the user watches a lot.
struct TastePerson: Equatable, Sendable {
    let id: String
    let name: String
    let director: Bool
    let weight: Double
}

struct TasteProfile: Equatable, Sendable {
    /// Genre, person (by id) and studio weights, each scaled so the strongest is 1.
    var genres: [String: Double] = [:]
    var people: [String: Double] = [:]
    var studios: [String: Double] = [:]
    /// How many watched/favourite titles each person appears in, their names and whether they directed.
    var personCount: [String: Int] = [:]
    var personName: [String: String] = [:]
    var personDirects: Set<String> = []
    /// Titles (and series) the user has watched or started: never suggested again.
    var seen: Set<String> = []
    /// Liked titles, strongest first (favourites and recent finishes).
    var seeds: [TasteSeed] = []
    /// Distinct titles the profile was built from.
    var historyCount = 0

    /// Below this many titles the taste rows (Because you watched, people) stay hidden and gems fall back to
    /// well-rated recent additions.
    static let minHistory = 3
    var hasHistory: Bool { historyCount >= Self.minHistory }

    // MARK: Weights (see DiscoverScorer for how they are combined)

    /// Most-recent-first position bonus when the server sent no LastPlayedDate (Emby for marked-watched titles):
    /// the history is asked for sorted by DatePlayed, so its first entries are the most recent.
    static let positionBonusCount = 20

    /// How strongly one title counts: 1, + 0.5 per extra play (at most +1.5), + up to 1 for a play in the last
    /// 90 days (or for being among the first `positionBonusCount` of the history), + 2 for a ♡.
    nonisolated static func weight(_ f: DiscoverFacts, favourite: Bool, position: Int?, now: Date) -> Double {
        var w = 1.0
        let plays = f.UserData?.PlayCount ?? 0
        if plays > 1 { w += min(Double(plays - 1), 3) * 0.5 }
        if let d = DiscoverDate.parse(f.UserData?.LastPlayedDate) {
            let days = DiscoverDate.days(since: d, now: now)
            if days < 90 { w += 1 - days / 90 }
        } else if let p = position, p < positionBonusCount {
            w += 1 - Double(p) / Double(positionBonusCount)
        }
        if favourite || f.favourite { w += 2 }
        return w
    }

    /// Builds the profile. `history` is in the server's DatePlayed order (newest first); `favourites` are ♡ titles;
    /// `watchedSeriesIds` are series with at least one played episode (never suggested again).
    nonisolated static func build(history: [DiscoverFacts], favourites: [DiscoverFacts], watchedSeriesIds: [String] = [],
                                  now: Date) -> TasteProfile {
        var p = TasteProfile()
        var weights: [(DiscoverFacts, Double)] = []
        var done = Set<String>()
        let favIds = Set(favourites.map(\.Id))
        for (i, f) in history.enumerated() where !done.contains(f.Id) {
            done.insert(f.Id)
            weights.append((f, weight(f, favourite: favIds.contains(f.Id), position: i, now: now)))
        }
        for f in favourites where !done.contains(f.Id) {
            done.insert(f.Id)
            weights.append((f, weight(f, favourite: true, position: nil, now: now)))
        }
        for (f, w) in weights {
            for g in f.Genres ?? [] { p.genres[g, default: 0] += w }
            for s in (f.Studios ?? []).prefix(2) { p.studios[s.Name, default: 0] += w * 0.5 }
            var actors = 0
            for person in f.People ?? [] {
                guard let id = person.Id, !id.isEmpty else { continue }
                let director = person.`Type` == "Director"
                if !director {
                    guard person.`Type` == nil || person.`Type` == "Actor" || person.`Type` == "GuestStar", actors < 5 else { continue }
                    actors += 1
                }
                p.people[id, default: 0] += director ? w * 1.5 : w
                p.personCount[id, default: 0] += 1
                p.personName[id] = person.Name
                if director { p.personDirects.insert(id) }
            }
            if f.played || f.started { p.seen.insert(f.Id) }
        }
        p.genres = normalised(p.genres)
        p.people = normalised(p.people)
        p.studios = normalised(p.studios)
        p.seen.formUnion(watchedSeriesIds)
        p.historyCount = weights.count
        p.seeds = weights.filter { $0.0.`Type` == "Movie" || $0.0.`Type` == "Series" }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title < $1.0.title }
            .prefix(6).map { TasteSeed(id: $0.0.Id, name: $0.0.title, weight: $0.1) }
        return p
    }

    /// Each value divided by the largest (an empty dictionary stays empty).
    nonisolated static func normalised(_ d: [String: Double]) -> [String: Double] {
        guard let m = d.values.max(), m > 0 else { return [:] }
        return d.mapValues { $0 / m }
    }

    /// The people seen in at least two titles, strongest first (ties: name).
    func topPeople(_ n: Int) -> [TastePerson] {
        people.filter { (personCount[$0.key] ?? 0) >= 2 }
            .map { TastePerson(id: $0.key, name: personName[$0.key] ?? "", director: personDirects.contains($0.key), weight: $0.value) }
            .sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.name < $1.name }
            .prefix(n).map { $0 }
    }

    /// The genres the user watches most, strongest first.
    func topGenres(_ n: Int) -> [String] {
        genres.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(n).map(\.key)
    }
}

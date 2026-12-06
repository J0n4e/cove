import Foundation

/// Discover's score: a simple weighted sum, deterministic and unit-tested.
///   score = genre match × 3 + people match × 2 + studio match × 0.5 + similar-to-liked × 2.5
///         + rating × 1.5 + freshness (added in the last 30 days) × 0.5
/// Watched, started (except in the rows that continue something), Not interested and already-used titles are
/// filtered out before scoring, never just scored lower.
enum DiscoverScorer {
    struct Weights: Equatable, Sendable {
        var genre = 3.0
        var people = 2.0
        var studio = 0.5
        var similar = 2.5
        var rating = 1.5
        var fresh = 0.5
    }
    static let weights = Weights()
    /// Days a newly added title gets the freshness bonus (full on day 0, none after).
    static let freshDays = 30.0

    /// The server's rating on 0…1: community rating 5→0 … 10→1, else critic rating 50→0 … 100→1.
    nonisolated static func rating(_ f: DiscoverFacts) -> Double {
        if let c = f.CommunityRating, c > 0 { return clamp((c - 5) / 5) }
        if let r = f.CriticRating, r > 0 { return clamp((r - 50) / 50) }
        return 0
    }

    /// Mean of the user's weights for the title's three best-matching genres (0…1).
    nonisolated static func genreMatch(_ f: DiscoverFacts, _ p: TasteProfile) -> Double {
        let v = (f.Genres ?? []).map { p.genres[$0] ?? 0 }.sorted(by: >).prefix(3)
        return v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count)
    }

    /// Sum of the user's weights for the title's first ten people, capped at 1.
    nonisolated static func peopleMatch(_ f: DiscoverFacts, _ p: TasteProfile) -> Double {
        clamp((f.People ?? []).prefix(10).compactMap { $0.Id }.reduce(0.0) { $0 + (p.people[$1] ?? 0) })
    }

    nonisolated static func studioMatch(_ f: DiscoverFacts, _ p: TasteProfile) -> Double {
        (f.Studios ?? []).map { p.studios[$0.Name] ?? 0 }.max() ?? 0
    }

    /// 1 on the day it was added, falling to 0 after `freshDays`; 0 when the date is unknown.
    nonisolated static func freshness(_ f: DiscoverFacts, now: Date) -> Double {
        guard let d = DiscoverDate.parse(f.DateCreated) else { return 0 }
        return clamp(1 - DiscoverDate.days(since: d, now: now) / freshDays)
    }

    nonisolated static func score(_ f: DiscoverFacts, profile p: TasteProfile, similar: Bool = false, now: Date,
                                  weights w: Weights = DiscoverScorer.weights) -> Double {
        w.genre * genreMatch(f, p) + w.people * peopleMatch(f, p) + w.studio * studioMatch(f, p)
            + (similar ? w.similar : 0) + w.rating * rating(f) + w.fresh * freshness(f, now: now)
    }

    /// Never suggested: watched (by the server's mark or the profile), a watched series, a series' episode whose
    /// series is watched, and — unless `allowStarted` — anything with a resume point.
    nonisolated static func isSeen(_ f: DiscoverFacts, profile p: TasteProfile, allowStarted: Bool = false) -> Bool {
        if f.played || p.seen.contains(f.Id) { return true }
        if !allowStarted && f.started { return true }
        return false
    }

    /// Candidates that may be suggested, best first (ties: name, then id), each title once.
    nonisolated static func rank(_ candidates: [DiscoverFacts], profile p: TasteProfile, excluded: Set<String>,
                                 similar: Bool = false, length: DiscoverLength = .any, now: Date) -> [(DiscoverFacts, Double)] {
        var seenIds = Set<String>()
        var out: [(DiscoverFacts, Double)] = []
        for f in candidates where !seenIds.contains(f.Id) {
            seenIds.insert(f.Id)
            guard !excluded.contains(f.Id), !isSeen(f, profile: p), length.allows(f),
                  f.`Type` != "Episode", f.`Type` != "BoxSet" else { continue }
            out.append((f, score(f, profile: p, similar: similar, now: now)))
        }
        return out.sorted { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            if a.0.title != b.0.title { return a.0.title < b.0.title }
            return a.0.Id < b.0.Id
        }
    }

    nonisolated static func clamp(_ v: Double) -> Double { min(1, max(0, v)) }
}

/// The time chips at the top of Discover: Any length · Under 1h30 · An episode or two. Applied on the Mac: both
/// servers ignore MaxRunTimeTicks on /Items (measured read-only: same TotalRecordCount with and without it).
enum DiscoverLength: String, CaseIterable, Sendable {
    case any, short, episodes

    static let key = "discoverLength"
    /// Longest running time for "Under 1h30" (and per episode for "An episode or two").
    static let maxMinutes = 90

    var title: String {
        switch self {
        case .any: return "Any length"
        case .short: return "Under 1h30"
        case .episodes: return "An episode or two"
        }
    }

    init(raw: String) { self = DiscoverLength(rawValue: raw) ?? .any }

    /// Under 1h30: films / shows whose (episode) running time is known and at most 90 min (unknown = left out).
    /// An episode or two: TV shows and episodes only, with episodes up to 90 min (unknown kept).
    func allows(_ f: DiscoverFacts) -> Bool {
        switch self {
        case .any:
            return true
        case .short:
            guard f.`Type` != "BoxSet", let m = f.minutes else { return false }
            return m <= Self.maxMinutes
        case .episodes:
            guard f.`Type` == "Series" || f.`Type` == "Episode" else { return false }
            return (f.minutes ?? 0) <= Self.maxMinutes
        }
    }
}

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

/// The chips at the top of Discover: Any length · Rewatch · An episode or two. Length is applied on the Mac: both
/// servers ignore MaxRunTimeTicks on /Items (measured read-only: same TotalRecordCount with and without it).
/// Rewatch is a mode, not a length: the page shows titles the user finished and liked instead of unwatched ones.
enum DiscoverLength: String, CaseIterable, Sendable {
    case any, rewatch, episodes

    static let key = "discoverLength"
    /// The old "Under 1h30" chip's stored value: read as Any length (and rewritten once, `migrated(_:)`).
    static let legacyShort = "short"
    /// Longest running time per episode for "An episode or two".
    static let maxMinutes = 90

    var title: String {
        switch self {
        case .any: return "Any length"
        case .rewatch: return "Rewatch"
        case .episodes: return "An episode or two"
        }
    }

    init(raw: String) { self = DiscoverLength(rawValue: raw) ?? .any }

    /// The stored value to keep: the retired "short" (and anything unknown) becomes "any".
    nonisolated static func migrated(_ raw: String) -> String { DiscoverLength(raw: raw).rawValue }

    /// An episode or two: TV shows and episodes only, with episodes up to 90 min (unknown kept). Any length and
    /// Rewatch keep every length.
    func allows(_ f: DiscoverFacts) -> Bool {
        switch self {
        case .any, .rewatch:
            return true
        case .episodes:
            guard f.`Type` == "Series" || f.`Type` == "Episode" else { return false }
            return (f.minutes ?? 0) <= Self.maxMinutes
        }
    }
}

/// Rewatch: titles the user fully watched and liked, not played for a long time.
///   liked = ♡ favourite, or played at least twice, or a high server rating (community ≥ 8 / critics ≥ 80)
///   finished = Played; a series only when fully watched (Played, or UnplayedItemCount == 0): a show still being
///              watched (Next Up, a resume point, an episode played in the last 182 days) is never a rewatch
///   old enough = last played ≥ 182 days ago, or unknown (Emby often leaves LastPlayedDate out)
///   never: anything with a resume point, episodes, collections, ✕ hidden titles
///   score = favourite × 3 + played twice × 2 + rating × 1.5 + years since played (max 3) × 0.5 + genre match
enum DiscoverRewatch {
    static let minDays = 182.0
    static let minPlays = 2
    static let highCommunity = 8.0
    static let highCritic = 80.0

    nonisolated static func finished(_ f: DiscoverFacts) -> Bool {
        if f.played { return true }
        return f.`Type` == "Series" && f.UserData?.UnplayedItemCount == 0
    }
    nonisolated static func playedOften(_ f: DiscoverFacts) -> Bool { (f.UserData?.PlayCount ?? 0) >= minPlays }
    nonisolated static func highlyRated(_ f: DiscoverFacts) -> Bool {
        (f.CommunityRating ?? 0) >= highCommunity || (f.CriticRating ?? 0) >= highCritic
    }
    nonisolated static func liked(_ f: DiscoverFacts) -> Bool { f.favourite || playedOften(f) || highlyRated(f) }
    nonisolated static func lastPlayed(_ f: DiscoverFacts) -> Date? { DiscoverDate.parse(f.UserData?.LastPlayedDate) }
    nonisolated static func oldEnough(_ f: DiscoverFacts, now: Date) -> Bool {
        guard let d = lastPlayed(f) else { return true }
        return DiscoverDate.days(since: d, now: now) >= minDays
    }

    nonisolated static func isCandidate(_ f: DiscoverFacts, now: Date) -> Bool {
        (f.`Type` == "Movie" || f.`Type` == "Series") && !f.started && finished(f) && liked(f) && oldEnough(f, now: now)
    }

    nonisolated static func score(_ f: DiscoverFacts, profile p: TasteProfile, now: Date) -> Double {
        let years = lastPlayed(f).map { min(3, DiscoverDate.days(since: $0, now: now) / 365) } ?? 1
        return (f.favourite ? 3 : 0) + (playedOften(f) ? 2 : 0) + 1.5 * DiscoverScorer.rating(f) + 0.5 * years
            + DiscoverScorer.genreMatch(f, p)
    }

    /// Candidates, best first (ties: name, then id), each title once.
    nonisolated static func rank(_ all: [DiscoverFacts], profile p: TasteProfile, excluded: Set<String>,
                                 now: Date, activeSeries: Set<String> = []) -> [(DiscoverFacts, Double)] {
        var seen = Set<String>()
        var out: [(DiscoverFacts, Double)] = []
        for f in all where seen.insert(f.Id).inserted {
            guard !excluded.contains(f.Id), !activeSeries.contains(f.Id), isCandidate(f, now: now) else { continue }
            out.append((f, score(f, profile: p, now: now)))
        }
        return out.sorted { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            if a.0.title != b.0.title { return a.0.title < b.0.title }
            return a.0.Id < b.0.Id
        }
    }

    /// "You loved it · last watched 2 years ago", "Watched 3 times", "Rated 8.4 · last watched 8 months ago".
    nonisolated static func reason(_ f: DiscoverFacts, now: Date) -> String {
        var parts: [String] = []
        if f.favourite { parts.append("You loved it") }
        else if let n = f.UserData?.PlayCount, n >= minPlays { parts.append("Watched \(n) times") }
        else if let r = f.CommunityRating, r > 0 { parts.append("Rated " + String(format: "%.1f", r)) }
        else { parts.append("You watched it") }
        if let d = lastPlayed(f) { parts.append("last watched " + longAgo(d, now: now)) }
        return parts.joined(separator: " · ")
    }

    /// "8 months ago", "1 year ago", "3 years ago".
    nonisolated static func longAgo(_ d: Date, now: Date) -> String {
        let days = Int(DiscoverDate.days(since: d, now: now))
        if days < 365 { return DiscoverRows.ago(d, now: now) }
        let y = days / 365
        return y == 1 ? "1 year ago" : "\(y) years ago"
    }
}

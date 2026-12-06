import Foundation

// Discover's rows, built from what DiscoverModel fetched (pure: the same input always gives the same page).
// Top to bottom: Tonight's pick (+ Shuffle through `picks`), Continue the story, Because you watched X (1–2 rows),
// More from people you like, Unwatched gems. An empty row is not shown. Each title appears in one row only (the
// first that takes it); watched titles never appear; titles with a resume point only in Continue the story.

/// One suggestion: the item id, its one-line reason (grey text under the title) and what ✕ Not interested hides
/// (a next episode hides its whole show).
struct DiscoverCard: Equatable, Identifiable, Sendable {
    let id: String
    let reason: String
    var hideId: String
    var score: Double = 0
}

enum DiscoverRowKind: String, Sendable { case continueStory, because, people, gems, rewatchFavourites, rewatchOften, rewatchOld }

struct DiscoverRow: Equatable, Identifiable, Sendable {
    let kind: DiscoverRowKind
    let title: String
    let cards: [DiscoverCard]
    /// Stable between rebuilds (kind + seed), so SwiftUI updates a row in place.
    let id: String
    /// New suggestions draw the row from these (best first, up to poolFactor × rowLimit; empty = `cards`).
    var pool: [DiscoverCard] = []
}

struct DiscoverPage: Equatable, Sendable {
    /// Tonight's pick candidates, best first; Shuffle moves to the next one.
    var picks: [DiscoverCard] = []
    var rows: [DiscoverRow] = []
    var isEmpty: Bool { picks.isEmpty && rows.isEmpty }
    var allIds: [String] { picks.map(\.id) + rows.flatMap { $0.cards.map(\.id) } }
}

/// A collection or show the user stopped part-way: the next title to watch, why, and when it was last touched.
struct DiscoverContinue: Equatable, Sendable {
    let facts: DiscoverFacts
    let reason: String
    /// What ✕ hides: the series for a next episode, the film itself for a collection's next film.
    let hideId: String
    let activity: Date?
}

/// Everything the rows are built from (fetched by DiscoverModel; fixtures in the tests).
struct DiscoverInput: Equatable, Sendable {
    var history: [DiscoverFacts] = []
    var favourites: [DiscoverFacts] = []
    var watchedSeriesIds: [String] = []
    var continueStory: [DiscoverContinue] = []
    /// Seed id → the server's similar titles (/Items/{id}/Similar).
    var similar: [String: [DiscoverFacts]] = [:]
    /// Person id → their titles in the user's libraries.
    var people: [String: [DiscoverFacts]] = [:]
    /// Unwatched, well-rated titles (MinCommunityRating).
    var gems: [DiscoverFacts] = []
    /// Unwatched recent additions (the gems row's fallback with little history).
    var recent: [DiscoverFacts] = []
    /// Watched titles played longest ago (Rewatch's candidates beyond the recent history and favourites).
    var playedLongAgo: [DiscoverFacts] = []
    /// Shows still being watched (Next Up, an episode with a resume point or played in the last 182 days): never
    /// a rewatch.
    var activeSeriesIds: [String] = []
}

enum DiscoverRows {
    static let rowLimit = 20
    /// Each row's candidate pool for New suggestions (× rowLimit).
    static let poolFactor = 3
    nonisolated static var poolLimit: Int { rowLimit * poolFactor }
    static let pickLimit = 10
    /// A taste row needs at least this many titles, or it isn't shown.
    static let minRow = 3
    static let becauseRows = 2
    static let peopleCount = 3
    /// Continue-the-story titles get this on top of their score when they compete for Tonight's pick.
    static let continueBonus = 1.0
    /// Fallback gems (little history): only recent additions rated at least this (community rating).
    static let fallbackMinRating = 6.5
    /// A show counts as "left for a while" after this many days without a play (unknown date: counts).
    static let stalledDays = 7.0

    static let continueTitle = "Continue the story"
    static let peopleTitle = "More from people you like"
    static let gemsTitle = "Unwatched gems"
    static let rewatchFavouritesTitle = "Favourites worth a rewatch"
    static let rewatchOftenTitle = "Watched more than once"
    static let rewatchOldTitle = "Not seen in a long time"
    nonisolated static func becauseTitle(_ seed: String) -> String { "Because you watched \(seed)" }

    nonisolated static func build(_ input: DiscoverInput, profile p: TasteProfile, hidden: Set<String>,
                                  length: DiscoverLength, now: Date, seed: UInt64 = 0) -> DiscoverPage {
        let page = unshuffled(input, profile: p, hidden: hidden, length: length, now: now)
        return seed == 0 ? page : DiscoverShuffle.apply(page, seed: seed)
    }

    nonisolated static func unshuffled(_ input: DiscoverInput, profile p: TasteProfile, hidden: Set<String>,
                                       length: DiscoverLength, now: Date) -> DiscoverPage {
        if length == .rewatch { return rewatch(input, profile: p, hidden: hidden, now: now) }
        var page = DiscoverPage()
        var used = Set<String>()
        var pickPool: [DiscoverCard] = []
        func excluded() -> Set<String> { used.union(hidden) }

        // 1. Continue the story
        var cont: [DiscoverCard] = []
        for c in input.continueStory where cont.count < rowLimit {
            let f = c.facts
            guard !hidden.contains(c.hideId), !hidden.contains(f.Id), !used.contains(f.Id), !f.played,
                  length.allows(f) else { continue }
            used.insert(f.Id)
            let s = DiscoverScorer.score(f, profile: p, now: now) + continueBonus
            cont.append(DiscoverCard(id: f.Id, reason: c.reason, hideId: c.hideId, score: s))
        }
        if !cont.isEmpty {
            page.rows.append(DiscoverRow(kind: .continueStory, title: continueTitle, cards: cont, id: "continue"))
            pickPool += cont
        }

        // 2. Because you watched X (1–2 rows), only with some history
        if p.hasHistory {
            var made = 0
            for seed in p.seeds where made < becauseRows {
                let ranked = DiscoverScorer.rank(input.similar[seed.id] ?? [], profile: p, excluded: excluded().union([seed.id]),
                                                 similar: true, length: length, now: now).prefix(poolLimit)
                guard ranked.count >= minRow else { continue }
                let pool = ranked.map { DiscoverCard(id: $0.0.Id, reason: "Similar to \(seed.name)", hideId: $0.0.Id, score: $0.1) }
                let cards = Array(pool.prefix(rowLimit))
                page.rows.append(DiscoverRow(kind: .because, title: becauseTitle(seed.name), cards: cards, id: "because:" + seed.id,
                                             pool: pool))
                used.formUnion(cards.map(\.id))
                pickPool += cards.map { DiscoverCard(id: $0.id, reason: "Because you liked \(seed.name)", hideId: $0.hideId, score: $0.score) }
                made += 1
            }
        }

        // 3. More from people you like
        if p.hasHistory {
            var reasons: [String: String] = [:]
            var all: [DiscoverFacts] = []
            for person in p.topPeople(peopleCount) {
                for f in input.people[person.id] ?? [] where reasons[f.Id] == nil {
                    reasons[f.Id] = person.director ? "Directed by \(person.name)" : "With \(person.name)"
                    all.append(f)
                }
            }
            let ranked = DiscoverScorer.rank(all, profile: p, excluded: excluded(), length: length, now: now).prefix(poolLimit)
            if ranked.count >= minRow {
                let pool = ranked.map { DiscoverCard(id: $0.0.Id, reason: reasons[$0.0.Id] ?? "", hideId: $0.0.Id, score: $0.1) }
                let cards = Array(pool.prefix(rowLimit))
                page.rows.append(DiscoverRow(kind: .people, title: peopleTitle, cards: cards, id: "people", pool: pool))
                used.formUnion(cards.map(\.id))
                pickPool += cards
            }
        }

        // 4. Unwatched gems; with little history: well-rated recent additions
        let gemPool: [DiscoverCard]
        if p.hasHistory {
            gemPool = DiscoverScorer.rank(input.gems, profile: p, excluded: excluded(), length: length, now: now).prefix(poolLimit)
                .map { DiscoverCard(id: $0.0.Id, reason: gemReason($0.0, profile: p), hideId: $0.0.Id, score: $0.1) }
        } else {
            let recent = input.recent.filter { ($0.CommunityRating ?? 0) >= fallbackMinRating }
            gemPool = DiscoverScorer.rank(recent, profile: p, excluded: excluded(), length: length, now: now).prefix(poolLimit)
                .map { DiscoverCard(id: $0.0.Id, reason: newReason($0.0), hideId: $0.0.Id, score: $0.1) }
        }
        let gems = Array(gemPool.prefix(rowLimit))
        if !gems.isEmpty {
            page.rows.append(DiscoverRow(kind: .gems, title: gemsTitle, cards: gems, id: "gems", pool: gemPool))
            used.formUnion(gems.map(\.id))
            pickPool += gems
        }

        // Tonight's pick: the best of everything above (each title once)
        var seenPick = Set<String>()
        page.picks = pickPool.enumerated()
            .sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }
            .map(\.element)
            .filter { seenPick.insert($0.id).inserted }
            .prefix(pickLimit).map { $0 }
        return page
    }

    /// Rewatch mode: Tonight's pick is the best rewatch; rows Favourites worth a rewatch, Watched more than once,
    /// Not seen in a long time (each title once; no Continue the story / taste / gems rows).
    nonisolated static func rewatch(_ input: DiscoverInput, profile p: TasteProfile, hidden: Set<String>,
                                    now: Date) -> DiscoverPage {
        let all = input.favourites + input.history + input.playedLongAgo
        let ranked = DiscoverRewatch.rank(all, profile: p, excluded: hidden, now: now,
                                          activeSeries: Set(input.activeSeriesIds))
        let cards = ranked.map { DiscoverCard(id: $0.0.Id, reason: DiscoverRewatch.reason($0.0, now: now), hideId: $0.0.Id, score: $0.1) }
        var page = DiscoverPage()
        page.picks = Array(cards.prefix(pickLimit))
        var fav: [DiscoverCard] = [], often: [DiscoverCard] = [], old: [DiscoverCard] = []
        for (c, (f, _)) in zip(cards, ranked) {
            if f.favourite { if fav.count < poolLimit { fav.append(c) } }
            else if DiscoverRewatch.playedOften(f) { if often.count < poolLimit { often.append(c) } }
            else if old.count < poolLimit { old.append(c) }
        }
        for (kind, title, list) in [(DiscoverRowKind.rewatchFavourites, rewatchFavouritesTitle, fav),
                                    (.rewatchOften, rewatchOftenTitle, often), (.rewatchOld, rewatchOldTitle, old)]
            where !list.isEmpty {
            page.rows.append(DiscoverRow(kind: kind, title: title, cards: Array(list.prefix(rowLimit)), id: kind.rawValue, pool: list))
        }
        return page
    }

    /// "Rated 8.1 · Drama": the server's rating and the title's genre the user watches most.
    nonisolated static func gemReason(_ f: DiscoverFacts, profile p: TasteProfile) -> String {
        var parts: [String] = []
        if let r = f.CommunityRating, r > 0 { parts.append("Rated " + String(format: "%.1f", r)) }
        let genres = f.Genres ?? []
        if let g = genres.max(by: { (p.genres[$0] ?? 0, $1) < (p.genres[$1] ?? 0, $0) }) { parts.append(g) }
        return parts.isEmpty ? "Unwatched" : parts.joined(separator: " · ")
    }

    /// "New · rated 7.4" (the fallback with little history).
    nonisolated static func newReason(_ f: DiscoverFacts) -> String {
        guard let r = f.CommunityRating, r > 0 else { return "Recently added" }
        return "New · rated " + String(format: "%.1f", r)
    }

    // MARK: Continue the story

    /// A show is "left for a while" when its last play is at least `stalledDays` old, or unknown (Emby leaves
    /// LastPlayedDate out for titles only marked watched).
    nonisolated static func stalled(lastPlayed: Date?, now: Date) -> Bool {
        guard let d = lastPlayed else { return true }
        return DiscoverDate.days(since: d, now: now) >= stalledDays
    }

    /// "3 days ago", "2 weeks ago", "4 months ago".
    nonisolated static func ago(_ d: Date, now: Date) -> String {
        let days = Int(DiscoverDate.days(since: d, now: now))
        if days < 14 { return days == 1 ? "1 day ago" : "\(days) days ago" }
        if days < 60 { return "\(days / 7) weeks ago" }
        let m = days / 30
        return m == 1 ? "1 month ago" : "\(m) months ago"
    }

    /// A show's next episode: "S2·E3 · left 3 weeks ago" (or "S2·E3 · next episode" when the date is unknown).
    nonisolated static func episodeReason(season: Int?, episode: Int?, lastPlayed: Date?, now: Date) -> String {
        let se = "S\(season ?? 0)·E\(episode ?? 0)"
        guard let d = lastPlayed else { return se + " · next episode" }
        return se + " · left " + ago(d, now: now)
    }

    nonisolated static func collectionReason(_ name: String) -> String { "Next in \(name)" }

    /// The next film of a collection: the first unwatched film after at least one watched one (in the collection's
    /// order); nil when none is watched yet or all are.
    nonisolated static func nextInCollection(_ films: [DiscoverFacts]) -> DiscoverFacts? {
        let movies = films.filter { $0.`Type` == "Movie" }
        guard movies.contains(where: { $0.played }) else { return nil }
        return movies.first { !$0.played }
    }

    /// Continue-the-story entries, newest activity first (unknown dates last, in their original order).
    nonisolated static func sortedByActivity(_ list: [DiscoverContinue]) -> [DiscoverContinue] {
        list.enumerated().sorted { a, b in
            switch (a.element.activity, b.element.activity) {
            case let (x?, y?): return x != y ? x > y : a.offset < b.offset
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }
}

/// New suggestions: a seeded, score-weighted draw so each press shows different picks and row orders, stable for
/// the same seed (no reshuffle on redraw). Each row is drawn from its larger candidate pool (poolFactor × rowLimit),
/// so a press shows mostly different titles; pools hold only titles the rows allow (never watched / hidden /
/// in progress), and a title already shown in an earlier row is skipped, so no title is in two rows.
enum DiscoverShuffle {
    /// Tonight's pick is drawn from the best `poolFactor` × pickLimit candidates.
    static let poolFactor = 3

    /// SplitMix64: tiny, deterministic, the same on every Mac.
    struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    }

    /// Up to `limit` cards from the best `pool` (by order), weighted by score (higher = likelier), without
    /// repeats. The same seed always gives the same result.
    nonisolated static func pick(_ cards: [DiscoverCard], limit: Int, pool: Int, seed: UInt64) -> [DiscoverCard] {
        var rest = Array(cards.prefix(max(pool, limit)))
        var rng = Rng(state: seed)
        let low = rest.map(\.score).min() ?? 0
        var out: [DiscoverCard] = []
        while out.count < limit, !rest.isEmpty {
            let w = rest.map { $0.score - low + 1 }
            var r = rng.unit() * w.reduce(0, +)
            var i = 0
            while i < w.count - 1, r >= w[i] { r -= w[i]; i += 1 }
            out.append(rest.remove(at: i))
        }
        return out
    }

    nonisolated static func apply(_ page: DiscoverPage, seed: UInt64) -> DiscoverPage {
        var p = page
        var shown = Set<String>()
        p.rows = page.rows.enumerated().compactMap { i, row in
            let source = (row.pool.isEmpty ? row.cards : row.pool).filter { !shown.contains($0.id) }
            let cards = pick(source, limit: DiscoverRows.rowLimit, pool: source.count, seed: seed &+ UInt64(i + 1))
            guard !cards.isEmpty else { return nil }
            shown.formUnion(cards.map(\.id))
            return DiscoverRow(kind: row.kind, title: row.title, cards: cards, id: row.id, pool: row.pool)
        }
        p.picks = p.picks.isEmpty ? [] : pick(allCards(p), limit: DiscoverRows.pickLimit,
                                              pool: DiscoverRows.pickLimit * poolFactor, seed: seed)
        return p
    }

    /// The pick candidates (best first) followed by every row card not among them, each title once.
    nonisolated static func allCards(_ page: DiscoverPage) -> [DiscoverCard] {
        var seen = Set<String>()
        let rest = page.rows.flatMap(\.cards).sorted { $0.score > $1.score }
        return (page.picks + rest).filter { seen.insert($0.id).inserted }
    }
}

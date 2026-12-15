import Foundation

// Home → "For you", "Because you watched …", "More with …": recommendations from the user's OWN taste on this
// server, learned on this Mac (never a global chart, nothing sent anywhere). Pure and deterministic here (no
// network, no clock of its own), so the weights, the scorer and the row rules are unit-tested on fixtures.
// The loader (TasteHomeService.swift) feeds it the server's play data (UserData), Cove's Playback Reporting cache
// when there is one (per-play durations: early stops, rewatches), ♡ favourites and batched item metadata.
// Separate from Discover's TasteProfile on purpose: that one is rebuilt per page load and never stored.

/// The facts a title contributes to the profile (cached on this Mac so metadata is only fetched once).
struct TasteFacts: Codable, Hashable, Sendable {
    var id: String
    var name: String = ""
    /// Movie / Series (episodes are folded into their series before they get here).
    var type: String = "Movie"
    var genres: [String] = []
    /// Top-billed actors (at most `TasteFacts.maxActors`) and directors.
    var people: [TastePersonRef] = []
    var studios: [String] = []
    var year: Int? = nil
    var tags: [String] = []
    /// Running time in seconds (0 = unknown).
    var runtime: Int = 0
    /// false = People were not asked for yet (candidates get them only when they reach the shortlist).
    var peopleLoaded = false
    /// Server ratings (CommunityRating 0…10, CriticRating 0…100) and release date; nil = not rated / unknown.
    var community: Double? = nil
    var critic: Double? = nil
    var premiere: Date? = nil

    static let maxActors = 5
    static let maxTags = 6

    var decade: Int? { year.map { ($0 / 10) * 10 } }
}

struct TastePersonRef: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var director: Bool = false
}

/// One viewing of a title (a movie, or one episode of a series).
struct TastePlay: Equatable, Sendable {
    var date: Date?
    /// Watched share of the running time (0…1; nil = unknown).
    var fraction: Double?
    /// Seconds watched (0 = unknown).
    var seconds: Int = 0
    var finished: Bool
}

/// Everything known about one movie or series the user touched.
struct TasteSubject: Equatable, Sendable {
    var id: String
    var name: String
    var isSeries = false
    var plays: [TastePlay] = []
    var favourite = false
}

/// A recently finished title: the seed of a "Because you watched" row.
struct TasteSeedTitle: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var date: Date?
}

/// What Cove learned for one server + user. Raw (signed) sums per feature key; the scorer normalises per kind.
struct HomeTasteProfile: Codable, Equatable, Sendable {
    var version = HomeTasteProfile.currentVersion
    /// "g:<genre>", "p:<person id>", "s:<studio>", "d:<decade>", "c:<collection id>", "t:<tag>".
    var weights: [String: Double] = [:]
    var personNames: [String: String] = [:]
    /// Titles each person appears in (a person row needs at least two).
    var personTitles: [String: Int] = [:]
    /// Titles with a real signal (anything but zero).
    var signals = 0
    /// Movies finished and series with a finished episode.
    var finished = 0
    /// Newest finished movies / series first.
    var recentFinished: [TasteSeedTitle] = []
    /// Titles the user watched, finished or started: never recommended.
    var seen: Set<String> = []

    static let currentVersion = 1

    func weight(_ key: String) -> Double { weights[key] ?? 0 }

    /// The strongest genres (positive only), best first.
    func topGenres(_ n: Int) -> [String] {
        weights.filter { $0.key.hasPrefix("g:") && $0.value > 0 }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(n).map { String($0.key.dropFirst(2)) }
    }

    /// The person with the strongest positive weight seen in at least two titles.
    func topPerson() -> TastePersonRef? {
        let best = weights.filter { $0.key.hasPrefix("p:") && $0.value > 0 && (personTitles[String($0.key.dropFirst(2))] ?? 0) >= 2 }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.first
        guard let best else { return nil }
        let id = String(best.key.dropFirst(2))
        return TastePersonRef(id: id, name: personNames[id] ?? "")
    }
}

// MARK: - Signals

enum TasteSignal {
    static let finished = 3.0
    static let overHalf = 2.0
    static let favourite = 3.0
    static let rewatch = 1.0
    static let earlyStop = -2.0
    /// A play counts as an early stop below this share of the running time …
    static let earlyStopFraction = 0.15
    /// … when it also ended within the first 20 minutes.
    static let earlyStopSeconds = 20 * 60
    /// Finished at this share (or the server's Played mark).
    static let finishedFraction = 0.9
    /// Recent plays weigh more: a play's value halves every 90 days.
    static let halfLifeDays = 90.0
    /// A play without a date counts like one ~90 days old.
    static let undatedFactor = 0.5
    /// One episode counts a third of a film; a series' total stays within these bounds.
    static let episodeScale = 1.0 / 3.0
    static let subjectMax = 9.0
    static let subjectMin = -4.0

    /// 1 today, 0.5 after 90 days, 0.25 after 180 …
    nonisolated static func decay(_ date: Date?, now: Date) -> Double {
        guard let date else { return undatedFactor }
        let days = max(0, now.timeIntervalSince(date) / 86_400)
        return pow(0.5, days / halfLifeDays)
    }

    nonisolated static func isEarlyStop(_ p: TastePlay) -> Bool {
        guard !p.finished, let f = p.fraction else { return false }
        return f < earlyStopFraction && p.seconds > 0 && p.seconds < earlyStopSeconds
    }

    /// The signed value of one title: plays (first finish +3, every further finish +1, past half +2, early stop
    /// −2), each times its recency decay; a ♡ adds +3. Series: per-episode values × 1/3. Clamped to [−4, 9].
    nonisolated static func value(_ s: TasteSubject, now: Date) -> Double {
        var v = 0.0
        var finishedOnce = false
        // Oldest first, so the FIRST finish is the +3 and later ones are rewatches
        let plays = s.plays.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
        for p in plays {
            let d = decay(p.date, now: now)
            var pv = 0.0
            if p.finished {
                pv = (finishedOnce && !s.isSeries) ? rewatch : finished
                finishedOnce = true
            } else if let f = p.fraction, f > 0.5 {
                pv = overHalf
            } else if isEarlyStop(p) {
                pv = earlyStop
            }
            v += pv * d * (s.isSeries ? episodeScale : 1)
        }
        if s.favourite { v += favourite }
        return min(subjectMax, max(subjectMin, v))
    }

    nonisolated static func hasFinished(_ s: TasteSubject) -> Bool { s.plays.contains { $0.finished } }
}

// MARK: - Profile

enum TasteBuilder {
    /// How much one title's value reaches each feature kind.
    static let genreShare = 1.0
    static let actorShare = 0.6
    static let directorShare = 0.8
    static let studioShare = 0.4
    static let decadeShare = 0.5
    static let collectionShare = 1.0
    static let tagShare = 0.3
    static let seedCount = 5

    /// Builds the whole profile from the subjects (cheap: run again on every refresh, so decay stays current).
    /// `facts` are keyed by movie / series id; `collections` maps a movie id to its collection (box set) id.
    nonisolated static func build(_ subjects: [TasteSubject], facts: [String: TasteFacts],
                                  collections: [String: String] = [:], now: Date) -> HomeTasteProfile {
        var p = HomeTasteProfile()
        var seeds: [TasteSeedTitle] = []
        for s in subjects {
            if !s.plays.isEmpty { p.seen.insert(s.id) }
            let v = TasteSignal.value(s, now: now)
            if TasteSignal.hasFinished(s) {
                p.finished += 1
                let last = s.plays.filter(\.finished).compactMap(\.date).max()
                seeds.append(TasteSeedTitle(id: s.id, name: s.name, date: last))
            }
            guard v != 0 else { continue }
            p.signals += 1
            guard let f = facts[s.id] else { continue }
            for g in f.genres { p.weights["g:" + g, default: 0] += v * genreShare }
            for st in f.studios.prefix(2) { p.weights["s:" + st, default: 0] += v * studioShare }
            if let d = f.decade { p.weights["d:\(d)", default: 0] += v * decadeShare }
            for t in f.tags.prefix(TasteFacts.maxTags) { p.weights["t:" + t, default: 0] += v * tagShare }
            if let c = collections[s.id] { p.weights["c:" + c, default: 0] += v * collectionShare }
            for person in f.people {
                p.weights["p:" + person.id, default: 0] += v * (person.director ? directorShare : actorShare)
                p.personNames[person.id] = person.name
                p.personTitles[person.id, default: 0] += 1
            }
        }
        // Newest finish first; undated ones last, by name
        p.recentFinished = Array(seeds.sorted { a, b in
            switch (a.date, b.date) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.name < b.name
            }
        }.prefix(seedCount))
        return p
    }
}

// MARK: - Scoring

/// One title that may be recommended.
struct TasteCandidate: Sendable {
    var facts: TasteFacts
    var played = false
    var inProgress = false
    /// The library it was found in (nil = unknown, e.g. a Similar answer).
    var libraryId: String? = nil
    var collectionId: String? = nil
}

enum TasteScorer {
    /// score = genres × 0.35 + people × 0.25 + studio × 0.1 + decade × 0.1 + collection × 0.1 + tags × 0.1,
    /// each part from the profile's weights divided by the strongest of that kind (−1…1).
    struct Weights: Equatable, Sendable {
        var genre = 0.35, people = 0.25, studio = 0.1, decade = 0.1, collection = 0.1, tag = 0.1
    }
    static let weights = Weights()
    static let forYouCount = 20
    /// At most this many titles of one collection in a row.
    static let maxPerCollection = 2

    /// The profile divided per kind by its strongest absolute weight, so every kind runs −1…1.
    struct Normalised: Sendable {
        let w: [String: Double]
        init(_ p: HomeTasteProfile) {
            var maxAbs: [Character: Double] = [:]
            for (k, v) in p.weights { if let c = k.first { maxAbs[c] = max(maxAbs[c] ?? 0, abs(v)) } }
            var out: [String: Double] = [:]
            out.reserveCapacity(p.weights.count)
            for (k, v) in p.weights { if let c = k.first, let m = maxAbs[c], m > 0 { out[k] = v / m } }
            w = out
        }
        subscript(_ k: String) -> Double { w[k] ?? 0 }
    }

    nonisolated static func raw(_ f: TasteFacts, collection: String?, _ n: Normalised, weights x: Weights = TasteScorer.weights) -> Double {
        let g = f.genres.map { n["g:" + $0] }.sorted(by: >).prefix(3)
        let genre = g.isEmpty ? 0 : g.reduce(0, +) / Double(g.count)
        let people = min(1, max(-1, f.people.prefix(10).reduce(0.0) { $0 + n["p:" + $1.id] }))
        let studio = f.studios.map { n["s:" + $0] }.max() ?? 0
        let decade = f.decade.map { n["d:\($0)"] } ?? 0
        let coll = collection.map { n["c:" + $0] } ?? 0
        let t = f.tags.map { n["t:" + $0] }.sorted(by: >).prefix(3)
        let tag = t.isEmpty ? 0 : t.reduce(0, +) / Double(t.count)
        return x.genre * genre + x.people * people + x.studio * studio + x.decade * decade + x.collection * coll + x.tag * tag
    }

    /// Never recommended: watched (server mark or profile), started (Continue Watching has it), in a hidden
    /// library, or excluded by the caller (e.g. on screen already).
    nonisolated static func allowed(_ c: TasteCandidate, profile p: HomeTasteProfile, hidden: Set<String>, excluded: Set<String>) -> Bool {
        if c.played || c.inProgress { return false }
        if p.seen.contains(c.facts.id) || excluded.contains(c.facts.id) { return false }
        if let l = c.libraryId, hidden.contains(l) { return false }
        return c.facts.type == "Movie" || c.facts.type == "Series"
    }

    /// Allowed candidates with their score normalised to 0…1 over the set, best first (ties: name, then id).
    nonisolated static func rank(_ cs: [TasteCandidate], profile p: HomeTasteProfile, hidden: Set<String> = [],
                                 excluded: Set<String> = []) -> [(TasteCandidate, Double)] {
        let n = Normalised(p)
        var seen = Set<String>()
        var out: [(TasteCandidate, Double)] = []
        out.reserveCapacity(cs.count)
        for c in cs where seen.insert(c.facts.id).inserted && allowed(c, profile: p, hidden: hidden, excluded: excluded) {
            out.append((c, raw(c.facts, collection: c.collectionId, n)))
        }
        if let lo = out.map(\.1).min(), let hi = out.map(\.1).max(), hi > lo {
            out = out.map { ($0.0, ($0.1 - lo) / (hi - lo)) }
        } else {
            out = out.map { ($0.0, 0) }
        }
        return out.sorted { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            if a.0.facts.name != b.0.facts.name { return a.0.facts.name < b.0.facts.name }
            return a.0.facts.id < b.0.facts.id
        }
    }

    /// Picks `count` from a ranked list: at most two per collection, and no first genre more than a third of the
    /// row while other titles are left (those wait for a second pass), so the row mixes genres.
    nonisolated static func diversify(_ ranked: [(TasteCandidate, Double)], count: Int) -> [TasteCandidate] {
        let genreCap = max(2, count / 3)
        var out: [TasteCandidate] = []
        var perColl: [String: Int] = [:]
        var perGenre: [String: Int] = [:]
        var waiting: [TasteCandidate] = []
        for (c, _) in ranked where out.count < count {
            if let col = c.collectionId, perColl[col, default: 0] >= maxPerCollection { continue }
            if let g = c.facts.genres.first, perGenre[g, default: 0] >= genreCap { waiting.append(c); continue }
            out.append(c)
            if let col = c.collectionId { perColl[col, default: 0] += 1 }
            if let g = c.facts.genres.first { perGenre[g, default: 0] += 1 }
        }
        for c in waiting where out.count < count {
            if let col = c.collectionId, perColl[col, default: 0] >= maxPerCollection { continue }
            out.append(c)
            if let col = c.collectionId { perColl[col, default: 0] += 1 }
        }
        return out
    }
}

// MARK: - Quality

/// Rating-aware ordering of a taste row: well-rated titles first, very low-rated ones left out, unrated ones a
/// little lower, and only a few brand-new releases per row. All tunables are here.
enum TasteQuality {
    /// final = taste × tasteShare + quality × qualityShare (taste is the 0…1 rank score).
    static let tasteShare = 0.75
    static let qualityShare = 0.25
    /// quality = community/10 × communityShare + critic/100 × criticShare (only the one present if just one).
    static let communityShare = 0.7
    static let criticShare = 0.3
    /// Quality of a title without any rating (below average: ranks lower but stays).
    static let unratedQuality = 0.45
    /// Floors: community under 5.5, or (no community) critic under 35 %, are left out...
    static let minCommunity = 5.5
    static let minCritic = 35.0
    /// ...unless the row would have fewer than this many titles; then they go at its end.
    static let minRowBeforeLow = 8
    /// At most this many titles released within `recentDays` per row (the rest move after the older ones).
    static let maxRecent = 4
    static let recentDays = 365.0

    struct Stats: Equatable, Sendable {
        var dropped = 0, unrated = 0, recentCapped = 0
        mutating func add(_ o: Stats) { dropped += o.dropped; unrated += o.unrated; recentCapped += o.recentCapped }
    }

    /// 0…1, nil when the title has no rating.
    nonisolated static func quality(_ f: TasteFacts) -> Double? {
        let c = f.community.map { min(1, max(0, $0 / 10)) }
        let k = f.critic.map { min(1, max(0, $0 / 100)) }
        switch (c, k) {
        case let (c?, k?): return c * communityShare + k * criticShare
        case let (c?, nil): return c
        case let (nil, k?): return k
        default: return nil
        }
    }

    nonisolated static func isLow(_ f: TasteFacts) -> Bool {
        if let c = f.community { return c < minCommunity }
        if let k = f.critic { return k < minCritic }
        return false
    }

    nonisolated static func isRecent(_ f: TasteFacts, now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(-recentDays * 86_400)
        if let d = f.premiere { return d > cutoff }
        // Year only: taken as mid-year (1 July, UTC)
        guard let y = f.year else { return false }
        var c = DateComponents(); c.year = y; c.month = 7; c.day = 1
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        return (cal.date(from: c) ?? .distantPast) > cutoff
    }

    nonisolated static func blended(_ taste: Double, _ f: TasteFacts) -> Double {
        taste * tasteShare + (quality(f) ?? unratedQuality) * qualityShare
    }

    /// Taste-ranked candidates → the row: blended score, low-rated left out (or at the end of a short row),
    /// recent releases capped, optional diversity pass (collections / genres), `count` max.
    nonisolated static func arrange(_ ranked: [(TasteCandidate, Double)], count: Int, now: Date,
                                    diversify: Bool) -> (items: [TasteCandidate], stats: Stats) {
        var st = Stats()
        let scored = ranked.map { ($0.0, blended($0.1, $0.0.facts)) }.sorted { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            if a.0.facts.name != b.0.facts.name { return a.0.facts.name < b.0.facts.name }
            return a.0.facts.id < b.0.facts.id
        }
        let good = scored.filter { !isLow($0.0.facts) }
        let low = scored.filter { isLow($0.0.facts) }
        var main: [(TasteCandidate, Double)] = [], late: [(TasteCandidate, Double)] = []
        var recent = 0
        for e in good {
            if isRecent(e.0.facts, now: now) {
                if recent >= maxRecent { late.append(e); continue }
                recent += 1
            }
            main.append(e)
        }
        st.recentCapped = late.count
        var out = diversify ? TasteScorer.diversify(main + late, count: count) : Array((main + late).prefix(count).map(\.0))
        var lowUsed = 0
        if out.count < minRowBeforeLow {
            let ids = Set(out.map(\.facts.id))
            for (c, _) in low where out.count < count && !ids.contains(c.facts.id) { out.append(c); lowUsed += 1 }
        }
        st.dropped = low.count - lowUsed
        st.unrated = out.filter { quality($0.facts) == nil }.count
        return (out, st)
    }

    nonisolated static func logLine(_ s: Stats) -> String {
        "taste: quality filter dropped \(s.dropped), unrated \(s.unrated), recent capped \(s.recentCapped)"
    }
}

// MARK: - Rows

enum TasteRows {
    /// Rows appear only once the profile has this many finished titles.
    static let minFinished = 10
    static let maxBecause = 2
    static let minRowItems = 4
    static let rowLength = 20
    static let enabledKey = "tasteRecs"

    static let forYouTitle = "For you"
    nonisolated static func becauseTitle(_ name: String) -> String { "Because you watched \(name)" }
    nonisolated static func personTitle(_ name: String) -> String { "More with \(name)" }

    nonisolated static func enoughSignal(_ p: HomeTasteProfile) -> Bool { p.finished >= minFinished }

    /// Similar or person titles re-ranked by taste (no diversity pass: they're about one seed), `rowLength` max.
    nonisolated static func reranked(_ cs: [TasteCandidate], profile p: HomeTasteProfile, hidden: Set<String>,
                                     excluded: Set<String>, now: Date = Date()) -> [TasteCandidate] {
        rerankedWithStats(cs, profile: p, hidden: hidden, excluded: excluded, now: now).items
    }

    /// The same, with the quality pass's counts (rating blend, low-rated floor, recent cap).
    nonisolated static func rerankedWithStats(_ cs: [TasteCandidate], profile p: HomeTasteProfile, hidden: Set<String>,
                                              excluded: Set<String>, now: Date) -> (items: [TasteCandidate], stats: TasteQuality.Stats) {
        TasteQuality.arrange(TasteScorer.rank(cs, profile: p, hidden: hidden, excluded: excluded), count: rowLength,
                             now: now, diversify: false)
    }

    /// The debug line (titles / genres only, no ids or names of people beyond the row title).
    nonisolated static func logLine(_ p: HomeTasteProfile, forYou: Int, because: Int, person: Int) -> String {
        let g = p.topGenres(3)
        return "taste: profile \(p.signals) signals, \(p.finished) finished, top genres \(g.isEmpty ? "none" : g.joined(separator: ", "))"
            + "; rows for you \(forYou), because \(because), person \(person)"
    }
}

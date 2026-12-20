import SwiftUI

// Discover's data: what the page asks the server for (always as the signed-in user, so only titles the user may
// see), in two parallel rounds, then scoring and row building off the main thread (DiscoverRows). Results are kept
// for the session (server|user); a playback stop, a watched mark or a ♡ change marks them stale and they are read
// again (quietly when the page is on screen, else on its next open). ✕ and the chips (Rewatch included) only rebuild locally.
//
// Emby vs Jellyfin (measured read-only on both): the same endpoints and field names work on both — /Users/{u}/Items
// with Filters IsPlayed / IsUnplayed / IsFavorite, MinCommunityRating, PersonIds; /Items/{id}/Similar; /Shows/NextUp.
// Differences: neither applies MaxRunTimeTicks (so the time chips filter here); Emby sends Studios with numeric ids
// and leaves LastPlayedDate / PlayCount out for titles only marked watched (history order is used instead); Emby's
// collection UserData has no unwatched count, so partly watched collections are found from the user's recently
// watched films (collections(containing:) — ListItemIds on Emby, /Items/{id}/Collections on Jellyfin).

enum DiscoverQuery {
    /// Fields every Discover list asks for (Emby.get adds the year, provider ids, ChildCount and the image ratio).
    static let fields = "Overview,Genres,People,Studios,CommunityRating,CriticRating,DateCreated"
    static let historyLimit = 200
    static let favouritesLimit = 100
    static let episodesLimit = 300
    static let gemsLimit = 150
    static let recentLimit = 60
    static let nextUpLimit = 40
    static let similarLimit = 24
    static let personLimit = 24
    static let seedCount = 4
    static let collectionMovies = 8
    static let collectionCount = 6
    static let seriesCount = 30
    /// Gems: the server's community rating at least this.
    static let gemsMinRating = "7"

    nonisolated static func items(_ extra: [String: String], types: String = "Movie,Series") -> [String: String] {
        var q = ["Recursive": "true", "IncludeItemTypes": types, "Fields": fields]
        for (k, v) in extra { q[k] = v }
        return q
    }
    nonisolated static var history: [String: String] {
        items(["Filters": "IsPlayed", "SortBy": "DatePlayed", "SortOrder": "Descending", "Limit": "\(historyLimit)"])
    }
    static let playedLongAgoLimit = 150
    /// Rewatch: the watched titles played longest ago (history only reaches the latest 200).
    nonisolated static var playedLongAgo: [String: String] {
        items(["Filters": "IsPlayed", "SortBy": "DatePlayed", "SortOrder": "Ascending", "Limit": "\(playedLongAgoLimit)"])
    }
    nonisolated static var favourites: [String: String] { items(["Filters": "IsFavorite", "Limit": "\(favouritesLimit)"]) }
    nonisolated static var gems: [String: String] {
        items(["Filters": "IsUnplayed", "MinCommunityRating": gemsMinRating, "SortBy": "CommunityRating",
               "SortOrder": "Descending", "Limit": "\(gemsLimit)"])
    }
    nonisolated static var recent: [String: String] {
        items(["Filters": "IsUnplayed", "SortBy": "DateCreated", "SortOrder": "Descending", "Limit": "\(recentLimit)"])
    }
    nonisolated static var playedEpisodes: [String: String] {
        ["Recursive": "true", "IncludeItemTypes": "Episode", "Filters": "IsPlayed", "SortBy": "DatePlayed",
         "SortOrder": "Descending", "Limit": "\(episodesLimit)", "Fields": "Overview"]
    }
    /// Episodes with a resume point (their shows are still being watched: never a rewatch).
    nonisolated static var resumableEpisodes: [String: String] {
        ["Recursive": "true", "IncludeItemTypes": "Episode", "Filters": "IsResumable", "Limit": "\(episodesLimit)"]
    }
    nonisolated static func person(_ id: String) -> [String: String] {
        items(["PersonIds": id, "Filters": "IsUnplayed", "Limit": "\(personLimit)"])
    }
    nonisolated static func children(_ boxId: String) -> [String: String] {
        ["ParentId": boxId, "Fields": fields, "SortBy": "PremiereDate,ProductionYear,SortName", "SortOrder": "Ascending"]
    }
}

/// What one load brings back.
struct DiscoverFetched {
    var input = DiscoverInput()
    var items: [String: Item] = [:]
}

enum DiscoverFetch {
    @MainActor static func entries(_ emby: Emby, _ path: String, _ q: [String: String]) async -> [DiscoverEntry] {
        let r: DiscoverEntryList? = try? await emby.get(path, q)
        return r?.Items ?? []
    }

    @MainActor static func plain(_ emby: Emby, _ path: String, _ q: [String: String]) async -> [Item] {
        let r: ItemList? = try? await emby.get(path, q)
        return r?.Items ?? []
    }

    /// Both rounds. Round 1 (parallel): history, favourites, played episodes, Next Up, gems, recent additions.
    /// Round 2 (parallel, from round 1's taste): similar titles per seed, the top people's titles, collections of
    /// recently watched films and their films, and the facts of shows watched part-way.
    @MainActor static func run(_ emby: Emby, now: Date = Date()) async -> DiscoverFetched {
        let u = emby.userId
        guard !u.isEmpty else { return DiscoverFetched() }
        let usersItems = "/Users/\(u)/Items"
        async let historyL = entries(emby, usersItems, DiscoverQuery.history)
        async let favouritesL = entries(emby, usersItems, DiscoverQuery.favourites)
        async let episodesL = plain(emby, usersItems, DiscoverQuery.playedEpisodes)
        async let nextUpL = entries(emby, "/Shows/NextUp", ["UserId": u, "Fields": DiscoverQuery.fields,
                                                            "Limit": "\(DiscoverQuery.nextUpLimit)", "Legacynextup": "true"])
        async let gemsL = entries(emby, usersItems, DiscoverQuery.gems)
        async let recentL = entries(emby, usersItems, DiscoverQuery.recent)
        async let longAgoL = entries(emby, usersItems, DiscoverQuery.playedLongAgo)
        async let resumableL = plain(emby, usersItems, DiscoverQuery.resumableEpisodes)
        let resumable = await resumableL
        let longAgo = await longAgoL
        let history = await historyL, favourites = await favouritesL, episodes = await episodesL
        let nextUp = await nextUpL, gems = await gemsL, recent = await recentL
        guard !Task.isCancelled else { return DiscoverFetched() }

        var out = DiscoverFetched()
        for e in history + favourites + nextUp + gems + recent + longAgo { out.items[e.item.id] = e.item }
        // Shows with a played episode: never suggested again; their newest play dates the show
        var seriesLast: [String: Date] = [:]
        var seriesOrder: [String] = []
        for ep in episodes {
            guard let sid = ep.SeriesId else { continue }
            if !seriesOrder.contains(sid) { seriesOrder.append(sid) }
            if let d = DiscoverDate.parse(ep.UserData?.LastPlayedDate), d > (seriesLast[sid] ?? .distantPast) { seriesLast[sid] = d }
        }
        out.input.history = history.map(\.facts)
        out.input.favourites = favourites.map(\.facts)
        out.input.watchedSeriesIds = seriesOrder
        out.input.gems = gems.map(\.facts)
        out.input.recent = recent.map(\.facts)
        out.input.playedLongAgo = longAgo.map(\.facts)
        // Rewatch never offers a show still being watched: Next Up, a resume point, or an episode played recently
        var active: [String] = []
        func addActive(_ id: String?) { if let id, !active.contains(id) { active.append(id) } }
        for e in nextUp { addActive(e.item.SeriesId) }
        for ep in resumable { addActive(ep.SeriesId) }
        for sid in seriesOrder where DiscoverDate.days(since: seriesLast[sid] ?? .distantPast, now: now) < DiscoverRewatch.minDays {
            addActive(sid)
        }
        out.input.activeSeriesIds = active
        let profile = TasteProfile.build(history: out.input.history, favourites: out.input.favourites,
                                         watchedSeriesIds: seriesOrder, now: now)

        // Round 2
        let seeds = Array(profile.seeds.prefix(DiscoverQuery.seedCount))
        let people = profile.topPeople(DiscoverRows.peopleCount)
        let historyIds = Set(out.input.history.map(\.Id))
        let partSeries = seriesOrder.filter { !historyIds.contains($0) }.prefix(DiscoverQuery.seriesCount)
        let recentMovies = history.filter { $0.facts.`Type` == "Movie" }.prefix(DiscoverQuery.collectionMovies)
        async let similarL: [(String, [DiscoverEntry])] = withTaskGroup(of: (String, [DiscoverEntry]).self) { g in
            for s in seeds {
                let id = s.id
                g.addTask { await similarTo(emby, id, u) }
            }
            var r: [(String, [DiscoverEntry])] = []
            for await x in g { r.append(x) }
            return r
        }
        async let peopleL: [(String, [DiscoverEntry])] = withTaskGroup(of: (String, [DiscoverEntry]).self) { g in
            for p in people {
                let id = p.id
                g.addTask { await titlesWith(emby, id, usersItems) }
            }
            var r: [(String, [DiscoverEntry])] = []
            for await x in g { r.append(x) }
            return r
        }
        async let seriesL: [DiscoverEntry] = partSeries.isEmpty ? [] :
            entries(emby, usersItems, ["Ids": partSeries.joined(separator: ","), "Fields": DiscoverQuery.fields])
        async let storyL = collectionStory(emby, movies: Array(recentMovies))
        let similar = await similarL, peopleTitles = await peopleL, series = await seriesL, story = await storyL
        guard !Task.isCancelled else { return DiscoverFetched() }

        for (id, list) in similar {
            out.input.similar[id] = list.map(\.facts)
            for e in list { out.items[e.item.id] = e.item }
        }
        for (id, list) in peopleTitles {
            out.input.people[id] = list.map(\.facts)
            for e in list { out.items[e.item.id] = e.item }
        }
        // Shows watched part-way count for the taste too (after the finished titles)
        out.input.history += series.map(\.facts)

        // Continue the story: shows left for a while (their Next Up episode) and collections' next films
        var cont: [DiscoverContinue] = []
        for e in nextUp {
            let sid = e.item.SeriesId ?? e.item.id
            let last = seriesLast[sid]
            guard DiscoverRows.stalled(lastPlayed: last, now: now) else { continue }
            let reason = DiscoverRows.episodeReason(season: e.item.ParentIndexNumber, episode: e.item.IndexNumber,
                                                    lastPlayed: last, now: now)
            cont.append(DiscoverContinue(facts: e.facts, reason: reason, hideId: sid, activity: last))
        }
        for s in story {
            out.items[s.entry.item.id] = s.entry.item
            cont.append(DiscoverContinue(facts: s.entry.facts, reason: DiscoverRows.collectionReason(s.box),
                                         hideId: s.entry.item.id, activity: s.activity))
        }
        out.input.continueStory = DiscoverRows.sortedByActivity(cont)
        return out
    }

    // Child-task bodies of the groups above, as main-actor functions (the region checker can't follow
    // `@MainActor in` closures inside a task group)
    @MainActor static func similarTo(_ emby: Emby, _ id: String, _ u: String) async -> (String, [DiscoverEntry]) {
        (id, await entries(emby, "/Items/\(id)/Similar", ["UserId": u, "Limit": "\(DiscoverQuery.similarLimit)",
                                                         "Fields": DiscoverQuery.fields]))
    }
    @MainActor static func titlesWith(_ emby: Emby, _ id: String, _ usersItems: String) async -> (String, [DiscoverEntry]) {
        (id, await entries(emby, usersItems, DiscoverQuery.person(id)))
    }
    @MainActor static func collectionsOf(_ emby: Emby, _ i: Int, _ id: String) async -> (Int, [Item]) {
        (i, await emby.collections(containing: id))
    }
    @MainActor static func nextFilm(_ emby: Emby, _ i: Int, _ boxId: String, _ u: String) async -> (Int, DiscoverEntry?) {
        let films = await entries(emby, "/Users/\(u)/Items", DiscoverQuery.children(boxId))
        let n = DiscoverRows.nextInCollection(films.map(\.facts))
        return (i, n.flatMap { f in films.first { $0.facts.Id == f.Id } })
    }

    struct Story { let entry: DiscoverEntry; let box: String; let activity: Date? }

    /// The collections of the user's recently watched films, and each one's next unwatched film.
    @MainActor static func collectionStory(_ emby: Emby, movies: [DiscoverEntry]) async -> [Story] {
        guard !movies.isEmpty else { return [] }
        let found: [(Int, [Item])] = await withTaskGroup(of: (Int, [Item]).self) { g in
            for (i, m) in movies.enumerated() {
                let id = m.item.id
                g.addTask { await collectionsOf(emby, i, id) }
            }
            var r: [(Int, [Item])] = []
            for await x in g { r.append(x) }
            return r
        }
        // Each collection once, from the most recently watched film that belongs to it
        var boxes: [(Item, Date?)] = []
        for (i, list) in found.sorted(by: { $0.0 < $1.0 }) {
            let when = DiscoverDate.parse(movies[i].facts.UserData?.LastPlayedDate)
            for b in list where !boxes.contains(where: { $0.0.id == b.id }) { boxes.append((b, when)) }
        }
        let picked = Array(boxes.prefix(DiscoverQuery.collectionCount))
        let u = emby.userId
        let next: [(Int, DiscoverEntry?)] = await withTaskGroup(of: (Int, DiscoverEntry?).self) { g in
            for (i, b) in picked.enumerated() {
                let boxId = b.0.id
                g.addTask { await nextFilm(emby, i, boxId, u) }
            }
            var r: [(Int, DiscoverEntry?)] = []
            for await x in g { r.append(x) }
            return r
        }
        return next.sorted { $0.0 < $1.0 }.compactMap { i, e in
            e.map { Story(entry: $0, box: picked[i].0.Name, activity: picked[i].1) }
        }
    }
}

@MainActor
final class DiscoverModel: ObservableObject {
    static let shared = DiscoverModel()

    @Published private(set) var page = DiscoverPage()
    @Published private(set) var items: [String: Item] = [:]
    @Published private(set) var loading = false
    @Published private(set) var pickIndex = 0
    /// The server|user the page belongs to (nil: nothing loaded yet).
    private(set) var session: String?
    private(set) var stale = false
    private var input = DiscoverInput()
    private var hidden: Set<String> = []
    private var length: DiscoverLength = .any
    /// New suggestions' draw (0 = plain best-first order); changes only on a press, so redraws keep the result.
    private(set) var seed: UInt64 = 0
    private weak var emby: Emby?
    /// Discover pages on screen (a stale page reloads at once only while shown).
    private var shown = 0
    private let quietReload = TaskHolder()
    private var playedWatch: PlayedChangeWatch?
    private var stopWatch: PlaybackStopWatch?

    init() {
        playedWatch = PlayedChangeWatch { [weak self] _, _ in self?.markStale() }
        stopWatch = PlaybackStopWatch { [weak self] _, _ in self?.markStale() }
    }

    var pickCard: DiscoverCard? {
        guard !page.picks.isEmpty else { return nil }
        return page.picks[pickIndex % page.picks.count]
    }
    var pick: Item? { pickCard.flatMap { items[$0.id] } }

    /// Shuffle: the next best pick (wraps around).
    func shuffle() {
        guard page.picks.count > 1 else { return }
        pickIndex = (pickIndex + 1) % page.picks.count
    }

    /// Something was played, marked or ♡'d: read again now if the page is shown, else on its next open.
    func markStale() {
        stale = true
        guard shown > 0, let emby else { return }
        quietReload.task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(LiveRefresh.afterStopDelay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            await self.reload(emby, quiet: true)
        }
    }

    /// New suggestions: read everything again from the server and draw different picks (skeleton while loading).
    func refresh(_ emby: Emby) async {
        guard !loading else { return }
        seed = UInt64.random(in: 1...UInt64.max)
        page = DiscoverPage(); pickIndex = 0
        await reload(emby, quiet: false)
    }

    func appeared() { shown += 1 }
    func disappeared() { shown = max(0, shown - 1) }

    /// The page's task: loads once per server|user, again when stale; otherwise shows what it has at once.
    func show(_ emby: Emby, hidden: Set<String>, length: DiscoverLength) async {
        self.emby = emby
        self.hidden = hidden; self.length = length
        let key = HomeModel.sessionKey(server: emby.server, userId: emby.userId)
        if session != key {
            page = DiscoverPage(); items = [:]; pickIndex = 0; input = DiscoverInput()
            await reload(emby, quiet: false)
        } else if stale {
            await reload(emby, quiet: true)
        }
    }

    func reload(_ emby: Emby, quiet: Bool) async {
        let key = HomeModel.sessionKey(server: emby.server, userId: emby.userId)
        if !quiet { loading = true }
        stale = false
        let fetched = await DiscoverFetch.run(emby)
        // Overtaken (left the page mid-load, another server or user): keep nothing, load again next time
        guard !Task.isCancelled, key == HomeModel.sessionKey(server: emby.server, userId: emby.userId) else {
            if !quiet { loading = false }
            if session != key { stale = true }
            return
        }
        input = fetched.input
        items = fetched.items
        session = key
        await rebuild()
        loading = false
    }

    /// ✕ / undo or a time chip: rebuild from what was fetched (no server call).
    func update(hidden: Set<String>, length: DiscoverLength) async {
        guard hidden != self.hidden || length != self.length else { return }
        self.hidden = hidden; self.length = length
        await rebuild()
    }

    private func rebuild() async {
        let i = input, h = hidden, l = length, sd = seed, now = Date()
        let keep = pickCard?.id
        let built = await Task.detached(priority: .userInitiated) { () -> DiscoverPage in
            let p = TasteProfile.build(history: i.history, favourites: i.favourites, watchedSeriesIds: i.watchedSeriesIds, now: now)
            return DiscoverRows.build(i, profile: p, hidden: h, length: l, now: now, seed: sd)
        }.value
        page = built
        pickIndex = built.picks.firstIndex { $0.id == keep } ?? 0
    }
}

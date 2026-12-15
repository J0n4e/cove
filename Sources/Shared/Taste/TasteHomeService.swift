import Foundation

/// A server item decoded twice from the same JSON: the app's `Item` (cards, playback) and its taste wire facts.
struct TasteEntry: Decodable {
    let item: Item
    let wire: TasteWire
    init(from decoder: Decoder) throws {
        item = try Item(from: decoder)
        wire = try TasteWire(from: decoder)
    }
}
struct TasteEntryList: Decodable { let Items: [TasteEntry] }

/// What the server is asked (always as the signed-in user, so parental controls apply). Light lists, then one
/// batched metadata call for titles the local cache doesn't know yet — no full-library scan with People.
enum TasteQuery {
    static let playedLimit = 400
    static let favouritesLimit = 150
    static let resumeLimit = 100
    static let candidatesPerLibrary = 2500
    static let shortlist = 300
    static let batch = 40
    /// New titles whose metadata one refresh fetches at most (the rest come on the next refresh).
    static let maxNewFacts = 400
    static let similarLimit = 40
    static let personLimit = 40
    static let maxCollections = 80
    static let metaFields = "Genres,People,Studios,Tags,ProductionYear,CommunityRating,CriticRating,PremiereDate"
    /// Emby leaves play counts / dates out of list answers unless asked (Jellyfin ignores these).
    static let userDataFields = "UserDataPlayCount,UserDataLastPlayedDate"
    static let candidateFields = "Genres,Studios,Tags,ProductionYear,Overview,CommunityRating,CriticRating,PremiereDate"

    nonisolated static func list(_ extra: [String: String]) -> [String: String] {
        var q = ["Recursive": "true", "Fields": userDataFields]
        for (k, v) in extra { q[k] = v }
        return q
    }
}

/// Builds and caches the taste rows per server + user. Home asks `rows(for:)` (instant, cached) and starts
/// `refresh` in the background after it has shown its rows: launch, server/user switch and after a playback
/// finished. Never blocks Home; a failure keeps the last rows.
@MainActor
final class TasteHome {
    static let shared = TasteHome()
    static let changed = Notification.Name("coveTasteChanged")
    /// Without a playback in between, Home loads reuse the rows for this long.
    static let minInterval: TimeInterval = 10 * 60
    /// The candidate list (unwatched titles of the visible libraries) is read again after this long.
    static let candidatesMaxAge: TimeInterval = 6 * 3600

    private var cache: [String: [Row]] = [:]
    private var lastRefresh: [String: Date] = [:]
    private var candidates: [String: (read: Date, list: [TasteEntry])] = [:]
    private var running: [String: Task<[Row]?, Never>] = [:]
    let store: TasteStore

    init(store: TasteStore = .shared) { self.store = store }

    nonisolated static var enabled: Bool { UserDefaults.standard.object(forKey: TasteRows.enabledKey) as? Bool ?? true }

    /// The rows last built for this server + user (empty when switched off or not enough signal yet).
    func rows(for key: String) -> [Row] { Self.enabled ? (cache[key] ?? []) : [] }

    /// Settings → Reset what Cove learned.
    func reset(server: String, userId: String) {
        let key = TasteStore.key(server: server, userId: userId)
        store.reset(key)
        cache[key] = nil; lastRefresh[key] = nil
        running[key]?.cancel(); running[key] = nil
        DebugLog.write("taste: reset")
        NotificationCenter.default.post(name: Self.changed, object: key)
    }

    /// Builds the rows again (at most every `minInterval` unless `force`, one run at a time per key). nil = skipped
    /// or failed (keep what is shown).
    func refresh(_ emby: Emby, force: Bool = false) async -> [Row]? {
        guard Self.enabled, !emby.userId.isEmpty else { return nil }
        let key = TasteStore.key(server: emby.server, userId: emby.userId)
        if let t = running[key] { return await t.value }
        if !force, let last = lastRefresh[key], Date().timeIntervalSince(last) < Self.minInterval { return nil }
        let task = Task { await self.build(emby, key: key) }
        running[key] = task
        let rows = await task.value
        running[key] = nil
        if let rows {
            cache[key] = rows; lastRefresh[key] = Date()
            NotificationCenter.default.post(name: Self.changed, object: key)
        }
        return rows
    }

    // MARK: Building

    private func build(_ emby: Emby, key: String) async -> [Row]? {
        let u = emby.userId, server = emby.server
        let path = "/Users/\(u)/Items"
        let storeRef = store
        var file = await Task.detached(priority: .utility) { storeRef.load(key) }.value
        let now = Date()

        // 1. What the user watched, started and ♡ (light lists, in parallel), and the local stats cache
        async let playedL = wires(emby, path, TasteQuery.list(["IncludeItemTypes": "Movie,Episode", "Filters": "IsPlayed",
            "SortBy": "DatePlayed", "SortOrder": "Descending", "Limit": "\(TasteQuery.playedLimit)"]))
        async let resumeL = wires(emby, path, TasteQuery.list(["IncludeItemTypes": "Movie,Episode", "Filters": "IsResumable",
            "Limit": "\(TasteQuery.resumeLimit)"]))
        async let favL = wires(emby, path, TasteQuery.list(["IncludeItemTypes": "Movie,Series", "Filters": "IsFavorite",
            "Limit": "\(TasteQuery.favouritesLimit)"]))
        let plainUser = TasteAssemble.plainId(u)
        async let reportingL = Task.detached(priority: .utility) { () -> [TastePRPlay] in
            guard let c = PlaybackReportingStore.read(server: server) else { return [] }
            return c.rows.filter { $0.userId == plainUser && ($0.itemType == "Movie" || $0.itemType == "Episode") }
                .map { TastePRPlay(itemId: $0.itemId, date: TasteAssemble.reportingDate($0.date), seconds: $0.play) }
        }.value
        guard let played = await playedL, let resume = await resumeL, let favs = await favL else { return nil }
        let reporting = await reportingL
        guard !Task.isCancelled else { return nil }

        // 2. Reporting plays of titles not in those lists (e.g. stopped early, resume point cleared): one batched read
        let listed = Set((played + resume).map { TasteAssemble.plainId($0.Id) })
        let missingPR = Array(Set(reporting.map(\.itemId)).subtracting(listed)).sorted().prefix(TasteQuery.maxNewFacts)
        let known = await byIds(emby, Array(missingPR), fields: TasteQuery.userDataFields) ?? []
        let subjects = TasteAssemble.subjects(items: played + resume, favourites: favs, reporting: reporting,
                                              known: Dictionary(known.map { ($0.Id, $0) }, uniquingKeysWith: { a, _ in a }), now: now)

        // 3. Metadata only for titles the local cache doesn't know yet
        let need = subjects.map(\.id).filter { file.facts[$0] == nil }.prefix(TasteQuery.maxNewFacts)
        if let meta = await byIds(emby, Array(need), fields: TasteQuery.metaFields) {
            for w in meta { file.facts[w.Id] = w.facts(peopleLoaded: true) }
        }
        // 4. Collections (box sets): read again once a week
        if file.collectionsRead.map({ now.timeIntervalSince($0) > TasteStoreFile.collectionsMaxAge }) ?? true,
           let map = await collectionMap(emby, path) {
            file.collections = map; file.collectionsRead = now
        }
        guard !Task.isCancelled else { return nil }

        // 5. The profile (off the main thread)
        let facts = file.facts, colls = file.collections
        let profile = await Task.detached(priority: .utility) {
            TasteBuilder.build(subjects, facts: facts, collections: colls, now: now)
        }.value
        file.profile = profile; file.built = now
        file.trim(keep: profile.seen)
        let toSave = file
        Task.detached(priority: .utility) { storeRef.save(toSave, key: key) }
        guard TasteRows.enoughSignal(profile) else {
            DebugLog.write(TasteRows.logLine(profile, forYou: 0, because: 0, person: 0) + " (not enough yet: \(profile.finished)/\(TasteRows.minFinished) finished)")
            return []
        }
        return await rowsFor(emby, profile: profile, file: file, key: key, played: played, resume: resume)
    }

    private func rowsFor(_ emby: Emby, profile: HomeTasteProfile, file: TasteStoreFile, key: String,
                         played: [TasteWire], resume: [TasteWire]) async -> [Row]? {
        let u = emby.userId
        let path = "/Users/\(u)/Items"
        // Libraries hidden in Settings (and their titles) never show up; parental limits are the server's
        let visible = emby.libs.filter { $0.visible && ($0.kind == nil || $0.kind == "movies" || $0.kind == "tvshows" || $0.kind == "mixed") }
        let hidden = Set(emby.libs.filter { !$0.visible }.map(\.id))
        guard let pool = await candidatePool(emby, path, key: key, libs: visible.map(\.id)) else { return nil }
        let inProgress = Set(resume.map(\.Id) + resume.compactMap(\.SeriesId))
        let watchedSeries = Set(played.compactMap(\.SeriesId))
        let colls = file.collections
        var facts = file.facts
        func candidate(_ e: TasteEntry, lib: String?) -> TasteCandidate {
            var f = facts[e.wire.Id] ?? e.wire.facts(peopleLoaded: false)
            // Ratings and release date always from the live answer (cached facts may predate them)
            let live = e.wire.facts(peopleLoaded: false)
            f.community = live.community; f.critic = live.critic; f.premiere = live.premiere
            if f.year == nil { f.year = live.year }
            return TasteCandidate(facts: f, played: e.wire.played || e.wire.partlyWatched || watchedSeries.contains(e.wire.Id),
                                  inProgress: e.wire.inProgress || inProgress.contains(e.wire.Id), libraryId: lib,
                                  collectionId: colls[e.wire.Id])
        }
        let items = Dictionary(pool.map { ($0.item.Id, $0.item) }, uniquingKeysWith: { a, _ in a })
        let pre = pool.map { candidate($0, lib: nil) }

        // For you: score without People, fetch People for the shortlist only, score again
        let first = await Task.detached(priority: .utility) {
            TasteScorer.rank(pre, profile: profile, hidden: hidden).prefix(TasteQuery.shortlist).map(\.0.facts.id)
        }.value
        let needPeople = first.filter { facts[$0]?.peopleLoaded != true }
        if let meta = await byIds(emby, needPeople, fields: TasteQuery.metaFields) {
            for w in meta { facts[w.Id] = w.facts(peopleLoaded: true) }
        }
        let shortSet = Set(first)
        let short = pool.filter { shortSet.contains($0.item.Id) }.map { candidate($0, lib: nil) }
        let now = Date()
        var quality = TasteQuality.Stats()
        let arranged = await Task.detached(priority: .utility) {
            TasteQuality.arrange(TasteScorer.rank(short, profile: profile, hidden: hidden), count: TasteScorer.forYouCount,
                                 now: now, diversify: true)
        }.value
        let forYou = arranged.items
        quality.add(arranged.stats)
        var rows: [Row] = []
        if forYou.count >= TasteRows.minRowItems {
            rows.append(Row(title: TasteRows.forYouTitle, items: forYou.compactMap { items[$0.facts.id] }, taste: true))
        }
        let shown = Set(forYou.prefix(10).map(\.facts.id))
        let poolIds = Set(items.keys)

        // Because you watched: the server's Similar titles of the newest finishes, re-ranked by taste
        var because = 0
        for seed in profile.recentFinished where because < TasteRows.maxBecause {
            guard let sim = await entries(emby, "/Items/\(seed.id)/Similar", ["UserId": u, "Limit": "\(TasteQuery.similarLimit)",
                                                                             "Fields": TasteQuery.metaFields]) else { continue }
            // Only titles of the visible libraries' unwatched pool (hidden libraries and watched ones drop out)
            let cs = sim.filter { poolIds.contains($0.item.Id) }.map { e -> TasteCandidate in
                var c = candidate(e, lib: nil); c.facts = e.wire.facts(peopleLoaded: true); return c
            }
            let r = TasteRows.rerankedWithStats(cs, profile: profile, hidden: hidden, excluded: shown, now: now)
            let ranked = r.items
            quality.add(r.stats)
            guard ranked.count >= TasteRows.minRowItems else { continue }
            rows.append(Row(title: TasteRows.becauseTitle(seed.name), items: ranked.compactMap { items[$0.facts.id] }, taste: true))
            because += 1
        }

        // More with <person>: the strongest person, their unwatched titles
        var person = 0
        if let p = profile.topPerson(), !p.name.isEmpty,
           let list = await entries(emby, path, ["Recursive": "true", "PersonIds": p.id, "IncludeItemTypes": "Movie,Series",
                                                 "Filters": "IsUnplayed", "Limit": "\(TasteQuery.personLimit)", "Fields": TasteQuery.metaFields]) {
            let cs = list.filter { poolIds.contains($0.item.Id) }.map { e -> TasteCandidate in
                var c = candidate(e, lib: nil); c.facts = e.wire.facts(peopleLoaded: true); return c
            }
            let r = TasteRows.rerankedWithStats(cs, profile: profile, hidden: hidden, excluded: [], now: now)
            let ranked = r.items
            quality.add(r.stats)
            if ranked.count >= TasteRows.minRowItems {
                rows.append(Row(title: TasteRows.personTitle(p.name), items: ranked.compactMap { items[$0.facts.id] }, taste: true))
                person = 1
            }
        }
        DebugLog.write(TasteRows.logLine(profile, forYou: rows.first?.title == TasteRows.forYouTitle ? rows[0].items.count : 0,
                                         because: because, person: person))
        DebugLog.write(TasteQuality.logLine(quality))
        return rows
    }

    // MARK: Server calls

    /// The unwatched movies and shows of the visible libraries (no People), read again every 6 hours.
    private func candidatePool(_ emby: Emby, _ path: String, key: String, libs: [String]) async -> [TasteEntry]? {
        if let c = candidates[key], Date().timeIntervalSince(c.read) < Self.candidatesMaxAge { return c.list }
        var all: [TasteEntry] = []
        for lib in libs {
            guard let l = await entries(emby, path, ["ParentId": lib, "Recursive": "true", "IncludeItemTypes": "Movie,Series",
                                                     "Filters": "IsUnplayed", "Fields": TasteQuery.candidateFields,
                                                     "Limit": "\(TasteQuery.candidatesPerLibrary)"]) else { return nil }
            all += l
        }
        candidates[key] = (Date(), all)
        return all
    }

    /// Movie id → collection id, from the user's box sets (one light read per collection, 4 at a time).
    private func collectionMap(_ emby: Emby, _ path: String) async -> [String: String]? {
        guard let boxes = await wires(emby, path, ["Recursive": "true", "IncludeItemTypes": "BoxSet",
                                                  "Limit": "\(TasteQuery.maxCollections)"]) else { return nil }
        var map: [String: String] = [:]
        var i = 0
        while i < boxes.count {
            let chunk = boxes[i..<min(i + 4, boxes.count)]
            let got: [(String, [TasteWire])] = await withTaskGroup(of: (String, [TasteWire]).self) { g in
                for b in chunk { g.addTask { (b.Id, await self.wires(emby, path, ["ParentId": b.Id]) ?? []) } }
                var out: [(String, [TasteWire])] = []
                for await r in g { out.append(r) }
                return out
            }
            for (box, kids) in got.sorted(by: { $0.0 < $1.0 }) { for k in kids where map[k.Id] == nil { map[k.Id] = box } }
            i += 4
        }
        return map
    }

    /// Items by id in batches of 40 (nil when a batch failed).
    private func byIds(_ emby: Emby, _ ids: [String], fields: String) async -> [TasteWire]? {
        guard !ids.isEmpty else { return [] }
        var out: [TasteWire] = []
        var i = 0
        while i < ids.count {
            let chunk = ids[i..<min(i + TasteQuery.batch, ids.count)]
            guard let l = await wires(emby, "/Users/\(emby.userId)/Items",
                                      ["Ids": chunk.joined(separator: ","), "Fields": fields + "," + TasteQuery.userDataFields]) else { return nil }
            out += l
            i += TasteQuery.batch
        }
        return out
    }

    private func wires(_ emby: Emby, _ path: String, _ q: [String: String]) async -> [TasteWire]? {
        let r: TasteWireList? = try? await emby.get(path, q)
        return r?.Items
    }

    private func entries(_ emby: Emby, _ path: String, _ q: [String: String]) async -> [TasteEntry]? {
        let r: TasteEntryList? = try? await emby.get(path, q)
        return r?.Items
    }
}

/// Where the taste rows sit on Home: right after Continue Watching and Up Next, before the library rows.
enum TasteHomeRows {
    nonisolated static func merge(_ rows: [Row], taste: [Row]) -> [Row] {
        var base = rows.filter { !$0.taste }
        guard !taste.isEmpty else { return base }
        let at = base.firstIndex { $0.feed != .resume && $0.feed != .nextUp } ?? base.count
        base.insert(contentsOf: taste, at: at)
        return base
    }
}

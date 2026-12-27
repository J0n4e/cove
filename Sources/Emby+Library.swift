import Foundation
import os

extension Emby {
    /// Loads the libraries once per session: callers while a load runs (sign-in, Home, the root view) wait for
    /// that one instead of asking the server again. Does nothing when they are already loaded.
    func ensureLibs() async {
        guard libs.isEmpty else { return }
        try? await libsFlight.run { await self.loadLibs() }
    }

    func loadLibs() async {
        let s = server, u = userId
        guard let v: ItemList = try? await get("/Users/\(u)/Views"), server == s, userId == u else { return }
        var saved: [LibPref] = []
        if let data = d.data(forKey: "libs-\(userId)") {
            do { saved = try JSONDecoder().decode([LibPref].self, from: data) }
            catch { coveLog.error("Saved library order could not be read: \(String(describing: error), privacy: .public)") }
        }
        var out = saved.filter { s in v.Items.contains { $0.Id == s.id } }
        for l in v.Items where !out.contains(where: { $0.id == l.Id }) {
            out.append(LibPref(id: l.Id, name: l.Name, title: l.Name, kind: l.CollectionType))
        }
        for i in out.indices { out[i].kind = v.Items.first(where: { $0.Id == out[i].id })?.CollectionType }
        libs = out
    }

    func saveLibs() {
        d.set(try? JSONEncoder().encode(libs), forKey: "libs-\(userId)")
    }

    func libraryItems(_ lib: LibPref, limit: Int, start: Int = 0, sort: String? = nil, desc: Bool? = nil,
                      watch: String = "all", genre: String = "", letter: String = "", favorites: Bool = false,
                      types: String = "Movie,Series,BoxSet,Video,MusicVideo", groupCollections: Bool = false,
                      addedDays: Int = 0) async -> ItemList? {
        let types = Emby.libraryTypes(types, kind: lib.kind, jellyfin: isJellyfin)
        var q = ["ParentId": lib.id, "Fields": "Overview,Genres,EndDate,Status" + (addedDays > 0 ? ",DateCreated" : ""),
                 "Limit": String(limit), "StartIndex": String(start), "Recursive": "true", "IncludeItemTypes": types]
        var by = "DateCreated", down = true
        switch sort ?? lib.style {
        case "name", "az": by = "SortName"; down = false
        case "release": by = "PremiereDate,SortName"
        case "top": by = "CommunityRating"
        case "random": by = "Random"
        default: break
        }
        q["SortBy"] = by
        q["SortOrder"] = (desc ?? down) ? "Descending" : "Ascending"
        var f: [String] = []
        if watch == "unwatched" { f.append("IsUnplayed") }
        if watch == "watched" { f.append("IsPlayed") }
        if favorites { f.append("IsFavorite") }
        if !f.isEmpty { q["Filters"] = f.joined(separator: ",") }
        if !genre.isEmpty { q["Genres"] = genre }
        if letter == "#" { q["NameLessThan"] = "A" } else if !letter.isEmpty { q["NameStartsWith"] = letter }
        // Movies that belong to a collection are replaced by that collection (the server does the grouping)
        q.merge(Emby.groupParams(groupCollections, types: types, jellyfin: isJellyfin)) { $1 }
        // Added in the last N days (AddedWithin): Emby filters on the server (MinDateCreated)…
        q.merge(AddedWithin.serverParams(days: addedDays, jellyfin: isJellyfin)) { $1 }
        // …Jellyfin has no such parameter: read the library newest-first up to the cutoff and sort that here
        if AddedWithin.needsClientFilter(days: addedDays, jellyfin: isJellyfin) {
            return await recentlyAdded(q, days: addedDays, sort: sort ?? lib.style, desc: desc, start: start)
        }
        // nil when the request failed: the caller keeps what it has (an empty list would end paging for good)
        return try? await get("/Users/\(userId)/Items", q)
    }

    /// The item types to ask a library for. Jellyfin answers a request for ONE type 2 times faster than one for several,
    /// 4 to 6 times with grouping (measured on 12.4: 0.6 s instead of 1.3 s, 0.7 s instead of 2.9 s), with the same
    /// titles in the same order: a movie library holds only movies, a TV library only shows. Mixed and unknown libraries
    /// keep the whole list. So does Emby: it is as fast either way, and there the narrower request changed the results.
    nonisolated static func libraryTypes(_ types: String, kind: String?, jellyfin: Bool) -> String {
        guard jellyfin, let only = ["movies": "Movie", "tvshows": "Series", "boxsets": "BoxSet"][kind ?? ""],
              types.split(separator: ",").contains(where: { $0 == only }) else { return types }
        return only
    }

    /// "Group by Collection" query parameters. Emby reads GroupItemsIntoCollections; Jellyfin ignores it and
    /// uses CollapseBoxSetItems instead. Never both. BoxSet is among the types so collections show up; not for a
    /// Jellyfin movie library, whose answer is the same without it and 4 times faster (see libraryTypes).
    /// (Also applies to the Jellyfin "Added within" fallback, which reuses this query: a collection is then
    /// kept or dropped by its own DateCreated, not its newest film's.)
    nonisolated static func groupParams(_ on: Bool, types: String, jellyfin: Bool) -> [String: String] {
        guard on else { return [:] }
        var q = [jellyfin ? "CollapseBoxSetItems" : "GroupItemsIntoCollections": "true"]
        if !(jellyfin && types == "Movie"), !types.split(separator: ",").contains("BoxSet") { q["IncludeItemTypes"] = types + ",BoxSet" }
        return q
    }

    /// Jellyfin fallback of the "Added in the last N days" filter: the whole (recent) result in one answer, so the
    /// library page's paging ends after it. Next-page calls (start > 0) get nothing more.
    private func recentlyAdded(_ base: [String: String], days: Int, sort: String, desc: Bool?, start: Int) async -> ItemList? {
        if start > 0 { return ItemList(Items: [], TotalRecordCount: nil) }
        let now = Date()
        var q = base
        q["SortBy"] = "DateCreated"; q["SortOrder"] = "Descending"; q["Limit"] = String(AddedWithin.clientPage)
        var all: [Item] = []
        var at = 0
        while at < AddedWithin.clientCap {
            q["StartIndex"] = String(at)
            guard let page: ItemList = try? await get("/Users/\(userId)/Items", q) else { return nil }
            let step = AddedWithin.clientStep(page: page.Items, days: days, now: now)
            all += step.kept
            if !step.more { break }
            at += AddedWithin.clientPage
        }
        let out = sort == "random" ? all.shuffled() : AddedWithin.sortLocal(all, sort: sort, desc: desc)
        return ItemList(Items: out, TotalRecordCount: out.count)
    }

    /// Emby's "Latest" list for a library (what the Emby apps show in their Latest rows).
    func latest(_ lib: LibPref, limit: Int) async -> [Item] { await latestRow(lib, limit: limit) ?? [] }

    /// Nil when the request failed
    private func latestRow(_ lib: LibPref, limit: Int) async -> [Item]? {
        let r: [Item]? = try? await get("/Users/\(userId)/Items/Latest",
            ["ParentId": lib.id, "Limit": String(limit), "Fields": "Overview,Genres,EndDate,Status",
             // videos only: music libraries would otherwise put albums on Home (and in the banner)
             "IncludeItemTypes": "Movie,Series,Episode,BoxSet,Video,MusicVideo"])
        // Jellyfin ignores the type filter here, so drop albums, songs, books and photos ourselves
        let video: Set<String> = ["Movie", "Series", "Episode", "BoxSet", "Video", "MusicVideo"]
        return r?.filter { video.contains($0.`Type` ?? "") }
    }

    func genres(_ lib: LibPref) async -> [String] {
        let r: ItemList? = try? await get("/Genres", ["ParentId": lib.id, "UserId": userId, "SortBy": "SortName", "Recursive": "true"])
        return r?.Items.map { $0.Name } ?? []
    }

    func loadHome() async -> [Row] {
        lastFailure = nil
        homeFailed = []
        await ensureLibs()
        homeLibsFailed = libs.isEmpty && lastFailure != nil
        // Settings → Home & Libraries → Sections → Up Next row (on by default)
        let showUp = UserDefaults.standard.object(forKey: "showUpNextRow") as? Bool ?? true
        // Libraries and saved views in Settings → Home & Libraries' order (a view's Home box adds its row)
        let order = NavOrder.stored(server: server, libIds: libs.map(\.id))   // this server's order
        let views = SavedViewStore.load(from: SavedViewStore.defaultURL)
        let entries = SavedViewOrder.entries(order, libs: libs, views: views, server: server, home: true)
        // Every row is asked for at once; the rows are put back in their usual order afterwards
        async let resumeItems = homeResume()
        async let upItems = homeUpNext(showUp)
        let libItems: [[Item]] = await withTaskGroup(of: (Int, [Item]).self) { g in
            for (i, e) in entries.enumerated() { g.addTask { (i, await self.homeRowItems(e)) } }
            var got: [(Int, [Item])] = []
            for await r in g { got.append(r) }
            return Self.inOrder(got, count: entries.count, empty: [])
        }
        var rows: [Row] = []
        let resume = await resumeItems ?? failedRow(Feed.resume.rawValue)
        if !resume.isEmpty { rows.append(Row(title: "Continue Watching", items: resume, feed: .resume)) }
        // Up Next (Apple TV): the next episode of each show you're watching, minus ones already in Continue Watching
        let started = Set(resume.map { $0.id })
        let up = (await upItems ?? failedRow(Feed.nextUp.rawValue)).filter { !started.contains($0.id) }
        if !up.isEmpty { rows.append(Row(title: "Up Next", items: up, feed: .nextUp)) }
        for (i, e) in entries.enumerated() {
            let items = libItems[i]
            guard !items.isEmpty else { continue }
            switch e {
            case .library(let lib) where lib.visible && lib.onHome:
                rows.append(Row(title: lib.title, items: items, libId: lib.id))
            case .view(let v, _):
                rows.append(Row(title: v.name, items: items, libId: SavedViewNav.id(v)))
            default: break
            }
        }
        return rows
    }

    /// Results gathered in finishing order, put back in their starting order (a missing one gives `empty`).
    nonisolated static func inOrder<T>(_ got: [(Int, T)], count: Int, empty: T) -> [T] {
        var out = Array(repeating: empty, count: count)
        for (i, v) in got where out.indices.contains(i) { out[i] = v }
        return out
    }

    /// A Home row that couldn't be read: noted, so the one shown now stays (HomeModel.keepingFailed)
    private func failedRow(_ id: String) -> [Item] { homeFailed.insert(id); return [] }

    private func homeResume() async -> [Item]? {
        let fromServer: ItemList? = try? await get("/Users/\(userId)/Items/Resume",
            ["Fields": "Overview,Genres", "Limit": "20", "MediaTypes": "Video", "Recursive": "true"])
        guard let fromServer else { return nil }
        return Array(await withLocalResume(fromServer.Items).prefix(20))
    }

    private func homeUpNext(_ show: Bool) async -> [Item]? {
        guard show else { return [] }
        let r: ItemList? = try? await get("/Shows/NextUp", ["UserId": userId, "Fields": "Overview,Genres", "Limit": "20", "Legacynextup": "true"])
        return r?.Items
    }

    /// One Home library or saved-view row's titles (empty for an entry that has no Home row).
    private func homeRowItems(_ e: NavEntry) async -> [Item] {
        switch e {
        case .library(let lib) where lib.visible && lib.onHome:
            // "Latest" rows use Emby's own Latest list, like the Emby apps (newest titles, no collections,
            // new episodes grouped under their show)
            let items = lib.style == "latest" ? await latestRow(lib, limit: 20) : (await libraryItems(lib, limit: 20))?.Items
            return items ?? failedRow(lib.id)
        case .view(let v, let lib):
            // The view's own filters and sort; "›" opens the view
            let q = SavedViewQuery(v.filters, lib: lib)
            return (await libraryItems(lib, limit: 20, sort: q.sort, desc: q.desc, watch: q.watch, genre: q.genre,
                                       favorites: q.favorites, types: q.types, groupCollections: q.groupCollections,
                                       addedDays: q.addedDays))?.Items ?? failedRow(SavedViewNav.id(v))
        default: return []
        }
    }

    /// Continue Watching = the server's list + what Cove has a saved position for that the server leaves out
    /// (Emby lists an item only past its "Min resume percentage", 5 % by default; owner: a film stopped at 2:03
    /// showed Resume on its page but not on Home). Same rule as the Resume button; newest first.
    func withLocalResume(_ serverItems: [Item]) async -> [Item] {
        let have = Set(serverItems.map(\.id))
        let local = LocalResume.entries(server: server, user: userId).filter { !have.contains($0.id) }
        guard !local.isEmpty else { return serverItems }
        let r: ItemList? = try? await get("/Users/\(userId)/Items",
            ["Ids": local.map(\.id).joined(separator: ","), "Fields": "Overview,Genres"])
        let byId = Dictionary((r?.Items ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var merged: [(Date, Item)] = serverItems.map { (Date.distantPast, $0) }
        for e in local {
            guard let it = byId[e.id] else { DebugLog.write("resume: saved item \(e.id) not found on the server"); continue }
            guard showsResume(it) else { DebugLog.write("resume: saved \(it.Name) at \(Int(e.seconds)) s not resumable (runtime \(it.RunTimeTicks ?? 0))"); continue }
            merged.append((e.date, it))
        }
        // Local ones are recent (they were just played here): put them first, newest first; then the server's order
        let mine = merged.filter { $0.0 != .distantPast }.sorted { $0.0 > $1.0 }.map(\.1)
        return mine + serverItems
    }

    /// Items for a feed page (Continue Watching, Up Next, Recently Added).
    func feed(_ f: Feed, limit: Int = 100) async -> [Item] {
        let fields = "Overview,Genres"
        switch f {
        case .resume:
            let r: ItemList? = try? await get("/Users/\(userId)/Items/Resume",
                ["Fields": fields, "Limit": "\(limit)", "MediaTypes": "Video", "Recursive": "true"])
            return await withLocalResume(r?.Items ?? [])
        case .nextUp:
            let r: ItemList? = try? await get("/Shows/NextUp", ["UserId": userId, "Fields": fields, "Limit": "\(limit)", "Legacynextup": "true"])
            return r?.Items ?? []
        case .recent:
            let r: ItemList? = try? await get("/Users/\(userId)/Items",
                ["SortBy": "DateCreated", "SortOrder": "Descending", "IncludeItemTypes": "Movie,Series",
                 "Recursive": "true", "Fields": fields, "Limit": "\(limit)"])
            return r?.Items ?? []
        }
    }

    func episodes(_ seriesId: String) async -> [Item] {
        let r: ItemList? = try? await get("/Shows/\(seriesId)/Episodes", ["UserId": userId, "Fields": "Overview,UserDataLastPlayedDate"])
        return r?.Items ?? []
    }

    func seasons(_ seriesId: String) async -> [Item] {
        let r: ItemList? = try? await get("/Shows/\(seriesId)/Seasons", ["UserId": userId])
        return r?.Items ?? []
    }

    /// A collection's titles in release order, oldest first, so a series of films reads in the order they came out.
    func children(_ parentId: String) async -> [Item] {
        let r: ItemList? = try? await get("/Users/\(userId)/Items", ["ParentId": parentId, "Fields": "Overview",
                                                                    "SortBy": "PremiereDate,ProductionYear,SortName", "SortOrder": "Ascending"])
        return r?.Items ?? []
    }

    /// A collection's films with their people, genres, rating and length for the page's info block and Cast & Crew
    /// (CollectionTextBlock): ONE request, kept per user + collection for the session.
    func collectionFilms(_ boxId: String) async -> [CollectionFilm] {
        let key = userId + "|" + boxId
        if let hit = CollectionFilmsCache.store[key] { return hit }
        struct List: Decodable { let Items: [CollectionFilm] }
        let r: List? = try? await get("/Users/\(userId)/Items", ["ParentId": boxId,
                                                                   "Fields": "People,Genres,OfficialRating,ProductionYear,CommunityRating",
                                                                   "SortBy": "PremiereDate,ProductionYear,SortName", "SortOrder": "Ascending"])
        guard let films = r?.Items else { return [] }
        CollectionFilmsCache.store[key] = films
        DebugLog.write("collection \(boxId): \(films.count) films with people for the info block")
        return films
    }
}

/// Collection films with their people (Emby.collectionFilms), per user + collection, for this session.
@MainActor
enum CollectionFilmsCache {
    static var store: [String: [CollectionFilm]] = [:]
}

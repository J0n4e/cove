import Foundation
import os

extension Emby {
    /// Plays from Home; when playback ends, the item's page opens (see returnAfterPlay).
    /// `from`: start there (seconds) instead of the saved position (0 = from the beginning).
    func playFromHome(_ it: Item, from: Double? = nil) async {
        returnAfterPlay = it
        if let from, !it.isSeries, !it.isBox { playing = PlayRequest(item: it, start: from) } else { await play(it) }
        if playing == nil { returnAfterPlay = nil }   // nothing started
    }

    /// Opens an item's page: an episode opens its series on that episode's season, anything else its own page.
    func openPage(_ item: Item) {
        guard item.isEpisode, let sid = item.SeriesId else { openRequest = item; return }
        Task {
            if let series = await itemRecord(sid) {
                openSeason = item.ParentIndexNumber
                openRequest = series
            }
        }
    }

    func play(_ it: Item) async {
        if it.isSeries {
            let eps = await episodes(it.id)
            let next = await nextUp(it.id)
            if let p = SeriesPlayTarget.pick(episodes: eps, nextUp: next, resumeAt: { resumeAt($0) }, isPlayed: { isPlayed($0) }) {
                DebugLog.write(SeriesPlayTarget.logLine(p))
                playing = PlayRequest(item: p.item, start: resumeAt(p.item))
            }
        } else if it.isBox {
            if let f = await children(it.id).first { playing = PlayRequest(item: f) }
        } else { playing = PlayRequest(item: it, start: resumeAt(it)) }
    }

    /// Cinema mode: the trailers / pre-rolls the server plays before a movie (Emby and Jellyfin). Empty on failure.
    func intros(_ id: String) async -> [Item] {
        let r: ItemList? = try? await get("/Users/\(userId)/Items/\(id)/Intros")
        return r?.Items ?? []
    }

    func full(_ id: String) async -> Full? {
        try? await get("/Users/\(userId)/Items/\(id)", ["Fields": "Overview,People,Genres,Studios,MediaSources,MediaStreams,Taglines,DateCreated,ExternalUrls,RemoteTrailers,Chapters,ProviderIds"])
    }

    /// Collections (box sets) this movie or show belongs to, for "Included In". Jellyfin has its own call for
    /// it (newer servers; older ones answer with an error, so nothing shows) and ignores Emby's ListItemIds,
    /// which would return every collection. A long answer means the filter wasn't applied, so show nothing.
    func collections(containing id: String) async -> [Item] {
        let r: ItemList? = isJellyfin
            ? try? await get("/Items/\(id)/Collections", ["userId": userId])
            : try? await get("/Users/\(userId)/Items", ["Recursive": "true", "IncludeItemTypes": "BoxSet",
                                                        "ListItemIds": id, "Fields": "Overview"])
        let list = r?.Items ?? []
        return list.count > 10 ? [] : list
    }

    func similar(_ id: String) async -> [Item] {
        let r: ItemList? = try? await get("/Items/\(id)/Similar", ["UserId": userId, "Limit": "12", "Fields": "Overview"])
        return r?.Items ?? []
    }

    /// Movies and series the user marked as favorite, across all libraries.
    /// Movies and shows in the user's libraries featuring this person, newest first.
    func itemsWithPerson(_ personId: String) async -> [Item] {
        let r: ItemList? = try? await get("/Users/\(userId)/Items", ["PersonIds": personId, "Recursive": "true",
            "IncludeItemTypes": "Movie,Series", "SortBy": "ProductionYear,SortName", "SortOrder": "Descending",
            "Fields": "Overview,Genres"])
        return r?.Items ?? []
    }

    /// A person's own record (name, biography).
    func person(_ id: String) async -> Item? {
        try? await get("/Users/\(userId)/Items/\(id)", ["Fields": "Overview,ProductionLocations"])
    }

    /// Any item's record by id (used to find the series behind an episode).
    func itemRecord(_ id: String) async -> Item? {
        try? await get("/Users/\(userId)/Items/\(id)", ["Fields": "Overview"])
    }

    func favorites() async -> [Item] {
        let r: ItemList? = try? await get("/Users/\(userId)/Items", ["Filters": "IsFavorite", "Recursive": "true",
            "IncludeItemTypes": "Movie,Series,BoxSet,Episode", "SortBy": "SortName", "SortOrder": "Ascending",
            "Fields": "Overview,Genres,EndDate,Status"])
        return r?.Items ?? []
    }

    /// People (actors, directors) marked as favorite. `/Persons` takes IsFavorite on Emby and Jellyfin.
    func favoritePeople() async -> [Item] {
        let r: ItemList? = try? await get("/Persons", ["UserId": userId, "IsFavorite": "true", "SortBy": "SortName",
                                                        "SortOrder": "Ascending", "Recursive": "true"])
        if let r { favPeopleIds = Set(r.Items.map(\.Id)) }
        return r?.Items ?? []
    }

    func search(_ term: String) async -> [Item] {
        let r: ItemList? = try? await get("/Users/\(userId)/Items", ["SearchTerm": term, "Recursive": "true", "Limit": "60",
            "IncludeItemTypes": "Movie,Series,BoxSet,Video,MusicVideo,Episode", "Fields": "Overview"])
        return r?.Items ?? []
    }

    /// Actors, directors etc. matching the search, limited to people in the user's libraries.
    func searchPeople(_ term: String) async -> [Item] {
        let r: ItemList? = try? await get("/Persons", ["SearchTerm": term, "UserId": userId, "Limit": "24",
            "Recursive": "true", "Fields": "PrimaryImageAspectRatio"])
        return r?.Items ?? []
    }
}

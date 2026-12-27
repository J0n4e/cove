import AppKit
import Foundation

/// Bazarr's film / show lists, read once per session (paged) and kept in memory; refreshed entry by entry when
/// Bazarr announces a change. Also maps Cove titles to Bazarr (cached per media server + item).
@MainActor
final class BazarrStore: ObservableObject {
    static let shared = BazarrStore()

    private(set) var movies: [BazarrMovie]?
    private(set) var series: [BazarrSeries]?
    private var episodes: [Int: [BazarrEpisode]] = [:]
    /// "<server>|<itemId>" → the resolved Bazarr title (only successes are kept).
    private(set) var links: [String: BazarrAPI.Target] = [:]
    private var linkItems: [String: Item] = [:]
    private var loadingMovies: Task<Result<[BazarrMovie], BazarrFailure>, Never>?
    private var loadingSeries: Task<Result<[BazarrSeries], BazarrFailure>, Never>?

    func reset() {
        movies = nil; series = nil; episodes = [:]; links = [:]; linkItems = [:]
        loadingMovies?.cancel(); loadingSeries?.cancel(); loadingMovies = nil; loadingSeries = nil
    }

    private var conn: BazarrConnection { .shared }

    /// Every page of a list (250 per page).
    private func pages<T>(_ make: (Int, Int) -> BazarrAPI.Request, _ decode: (Data) -> [T]) async -> Result<[T], BazarrFailure> {
        var out: [T] = []
        var start = 0
        let length = 250
        while true {
            let (c, d) = await conn.send(make(start, length))
            if let m = BazarrAPI.message(status: c, action: .load, body: BazarrDecode.errorText(d)) { return .failure(BazarrFailure(m)) }
            let page = decode(d)
            out += page
            let total = BazarrDecode.total(d) ?? out.count
            if page.isEmpty || page.count < length || out.count >= total { break }
            start += length
            if Task.isCancelled { break }
        }
        return .success(out)
    }

    func allMovies(force: Bool = false) async -> Result<[BazarrMovie], BazarrFailure> {
        if !force, let movies { return .success(movies) }
        let t = loadingMovies ?? Task { [weak self] () -> Result<[BazarrMovie], BazarrFailure> in
            guard let self else { return .failure(BazarrFailure("Cancelled.")) }
            return await self.pages(BazarrAPI.moviesPage, BazarrDecode.movies)
        }
        loadingMovies = t
        let r = await t.value
        loadingMovies = nil
        if case .success(let l) = r { movies = l; DebugLog.write("bazarr: \(l.count) films") }
        return r
    }

    func allSeries(force: Bool = false) async -> Result<[BazarrSeries], BazarrFailure> {
        if !force, let series { return .success(series) }
        let t = loadingSeries ?? Task { [weak self] () -> Result<[BazarrSeries], BazarrFailure> in
            guard let self else { return .failure(BazarrFailure("Cancelled.")) }
            return await self.pages(BazarrAPI.seriesPage, BazarrDecode.series)
        }
        loadingSeries = t
        let r = await t.value
        loadingSeries = nil
        if case .success(let l) = r { series = l; DebugLog.write("bazarr: \(l.count) shows") }
        return r
    }

    func episodes(seriesId: Int, force: Bool = false) async -> Result<[BazarrEpisode], BazarrFailure> {
        if !force, let e = episodes[seriesId] { return .success(e) }
        let (c, d) = await conn.send(BazarrAPI.episodes(seriesId: seriesId))
        if let m = BazarrAPI.message(status: c, action: .load, body: BazarrDecode.errorText(d)) { return .failure(BazarrFailure(m)) }
        let l = BazarrDecode.episodes(d)
        episodes[seriesId] = l
        return .success(l)
    }

    /// Reads one film again (after an action / an event) and updates the cache.
    func refreshMovie(_ radarrId: Int) async -> BazarrMovie? {
        let (c, d) = await conn.send(BazarrAPI.movies(ids: [radarrId]))
        guard (200..<300).contains(c), let m = BazarrDecode.movies(d).first(where: { $0.radarrId == radarrId }) else { return nil }
        if var l = movies {
            if let i = l.firstIndex(where: { $0.radarrId == radarrId }) { l[i] = m } else { l.append(m) }
            movies = l
        }
        return m
    }

    func refreshEpisode(seriesId: Int, episodeId: Int) async -> BazarrEpisode? {
        let (c, d) = await conn.send(BazarrAPI.episodes(ids: [episodeId]))
        guard (200..<300).contains(c), let e = BazarrDecode.episodes(d).first(where: { $0.sonarrEpisodeId == episodeId }) else { return nil }
        if var l = episodes[seriesId] {
            if let i = l.firstIndex(where: { $0.sonarrEpisodeId == episodeId }) { l[i] = e } else { l.append(e) }
            episodes[seriesId] = l
        }
        return e
    }

    func forgetSeries(_ seriesId: Int) { episodes[seriesId] = nil }

    /// "Sync Bazarr now": the film / show lists are read again on the next match (Bazarr just synced its source).
    func forgetTitles(series: Bool) {
        if series { self.series = nil; episodes = [:]; loadingSeries?.cancel(); loadingSeries = nil }
        else { movies = nil; loadingMovies?.cancel(); loadingMovies = nil }
    }

    // MARK: Cove title → Bazarr

    /// The media server's record of an item (ids, path, season / episode), read fresh.
    func coveRef(_ itemId: String, emby: Emby) async -> BazarrCoveRef? {
        var ref: BazarrCoveRef?
        let path = "/Users/\(ItemAdminAPI.p(emby.userId))/Items/\(ItemAdminAPI.p(itemId))?Fields=ProviderIds,Path,MediaSources"
        _ = await ItemAdminService.send(.init(method: "GET", path: path), emby: emby, action: "read the title", timeout: 20) { d in
            if let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { ref = BazarrMatcher.coveRef(o) }
        }
        return ref
    }

    /// Finds the Bazarr film / episode of a Cove movie or episode.
    func match(_ item: Item, emby: Emby) async -> BazarrMatch {
        guard var ref = await coveRef(item.id, emby: emby) else {
            return .notFound("Couldn't read this title from the media server.")
        }
        if ref.type.isEmpty { ref.type = item.`Type` ?? "" }
        let result: BazarrMatch
        if ref.type == "Episode" {
            guard let sid = ref.seriesId ?? item.SeriesId, let show = await coveRef(sid, emby: emby) else {
                return .notFound("Couldn't read this episode's show from the media server.")
            }
            ref.seriesImdb = show.imdb; ref.seriesTvdb = show.tvdb
            switch await allSeries() {
            case .failure(let f): return .notFound(f.message)
            case .success(let list):
                guard let s = BazarrMatcher.series(tvdb: ref.seriesTvdb, imdb: ref.seriesImdb, in: list) else {
                    return .notFound(BazarrMatcher.seriesNotFound(ref))
                }
                switch await episodes(seriesId: s.sonarrSeriesId, force: true) {
                case .failure(let f): return .notFound(f.message)
                case .success(let eps):
                    guard let e = BazarrMatcher.episode(season: ref.season, episode: ref.episode, in: eps) else {
                        return .notFound(BazarrMatcher.episodeNotFound(ref))
                    }
                    result = .episode(e, s)
                }
            }
        } else {
            switch await allMovies() {
            case .failure(let f): return .notFound(f.message)
            case .success(let list):
                switch BazarrMatcher.movie(ref, in: list) {
                case .movie(let m): result = .movie(await refreshMovie(m.radarrId) ?? m)
                case let other: result = other
                }
            }
        }
        if let t = result.target { remember(item, t, emby: emby) }
        return result
    }

    func remember(_ item: Item, _ t: BazarrAPI.Target, emby: Emby) {
        let k = emby.server.lowercased() + "|" + item.id
        links[k] = t; linkItems[k] = item
    }

    func link(_ itemId: String, emby: Emby) -> BazarrAPI.Target? { links[emby.server.lowercased() + "|" + itemId] }

    /// Cove items of this server already linked to a Bazarr title the event is about.
    func items(for e: BazarrEvent, emby: Emby) -> [Item] {
        let prefix = emby.server.lowercased() + "|"
        return links.compactMap { k, t in
            guard k.hasPrefix(prefix), BazarrMatcher.concerns(e, t) else { return nil }
            return linkItems[k]
        }
    }

    /// Resolves only from what is cached (no list download): used for items that are playing.
    func quickLink(_ item: Item, emby: Emby) async -> BazarrAPI.Target? {
        if let t = link(item.id, emby: emby) { return t }
        guard movies != nil || series != nil else { return nil }
        if case let .movie(m) = await match(item, emby: emby) { return .movie(radarrId: m.radarrId) }
        return link(item.id, emby: emby)
    }
}

/// After every Bazarr action (and every change Bazarr announces for a title on screen): the same reload as
/// "Look for new subtitles" — the media server rescans the title, Cove forgets its saved cues for it, the page
/// reloads (keeping its picks) and a playing title reloads its subtitle in place. A deleted subtitle that is
/// showing in the player is switched off first.
@MainActor
enum BazarrReload {
    static func run(_ item: Item, emby: Emby, deleted: BazarrSubtitle? = nil, toast: String, onChange: @escaping () -> Void) async {
        if let deleted { await switchOff(deleted, itemId: item.id, emby: emby) }
        let r = await ItemAdminService.scanSubtitles(item, emby: emby)
        if let err = r.error {
            emby.toast = Emby.Toast(text: err, icon: "exclamationmark.triangle.fill")
            return
        }
        onChange()
        emby.toast = Emby.Toast(text: toast, icon: "checkmark.circle.fill")
    }

    /// The player shows the file that was deleted: subtitles off (the track is gone after the rescan).
    static func switchOff(_ s: BazarrSubtitle, itemId: String, emby: Emby) async {
        for p in PlayerModel.live.allObjects {
            guard p.currentRequest?.item.id == itemId, let idx = p.sub,
                  let st = p.streams.first(where: { $0.Index == idx }) else { continue }
            // By file name where the server gives one: another file of the same language stays on
            if BazarrMatcher.isSameFile(s, streamPath: st.Path, external: st.IsExternal)
                ?? BazarrMatcher.isShowing(s, streamLanguage: st.Language, external: st.IsExternal, forced: st.IsForced,
                                           hi: st.IsHearingImpaired) {
                DebugLog.write("bazarr: deleted subtitle was showing, switched off")
                await p.setSub(emby, nil)
            }
        }
    }

    /// The toast texts.
    nonisolated static func message(_ a: BazarrAPI.Action, name: String) -> String {
        let q = "\u{201C}\(name)\u{201D}"
        switch a {
        case .download: return "Subtitle downloaded for \(q)"
        case .sync: return "Subtitle synced for \(q)"
        case .translate: return "Subtitle translated for \(q)"
        case .delete: return "Subtitle deleted for \(q)"
        case .searchMissing: return "Bazarr searched for missing subtitles for \(q)"
        case .scanDisk: return "Bazarr scanned the disk for \(q)"
        default: return "Subtitles reloaded for \(q)"
        }
    }
    /// While Bazarr's job runs (Translate can take minutes with an AI translator).
    nonisolated static func workingMessage(_ a: BazarrAPI.Action, name: String, to language: String) -> String {
        let q = "\u{201C}\(name)\u{201D}"
        return a == .translate ? "Translating \(q) to \(language) in Bazarr\u{2026} this can take a few minutes"
                               : "Syncing the subtitle for \(q) in Bazarr\u{2026}"
    }
    nonisolated static func liveMessage(name: String) -> String { "Subtitles changed in Bazarr for \u{201C}\(name)\u{201D}" }
}

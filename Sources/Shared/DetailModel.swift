import Foundation
import Combine

/// An item page's data and decisions (the full item, a series' seasons and episodes, the chosen season, the
/// next episode, Included In, More Like This, the version/audio/subtitle/quality choices and what Play does),
/// shared by the Glass and Classic detail views; they keep only layout, styling and animation.
/// The views call `load` from `.task`, so SwiftUI still cancels it when the page goes away; a cancelled load
/// stops at its next step and writes nothing more.
@MainActor
final class DetailModel: ObservableObject {
    let item: Item
    @Published var full: Full?
    /// A series' episodes, or a collection's titles
    @Published var kids: [Item] = []
    /// A collection's films with people, genres, rating and length (CollectionTextBlock)
    @Published var collectionFilms: [CollectionFilm] = []
    @Published var seasonItems: [Item] = []
    /// Subtitle languages of the first episode (the Subtitles menu above a series' episodes)
    @Published var epLangs: [(code: String, name: String)] = []
    @Published var similar: [Item] = []
    @Published var includedIn: [Item] = []
    @Published var srcIdx = 0
    @Published var audioIdx = -1
    @Published var subIdx = -1
    @Published var quality: Int
    /// The season picked on the page (nil: the first one with something unwatched)
    @Published var season: Int? = nil
    @Published var nextEp: Item? = nil
    /// "Show all" / "Hide watched" in a season
    @Published var showAllEps = false

    private weak var source: DetailSource?
    private let defaults: UserDefaults

    init(item: Item, defaults: UserDefaults = .standard) {
        self.item = item
        self.defaults = defaults
        self.quality = defaults.integer(forKey: "defaultQuality")
        // An admin edit (pictures, metadata) of this item or one in its lists: swap in the new copies
        liveWatch = ItemChangeWatch { [weak self] fresh in self?.itemsChanged(fresh) }
        // A playback stopped: a series asks again for its next episode and the episodes' progress
        stopWatch = PlaybackStopWatch { [weak self] id, _ in self?.playbackStopped(id) }
        clearWatch = ResumeClearWatch { [weak self] id in self?.playbackStopped(id) }
        // Marked watched / unwatched (this show, a season or an episode): counts, ticks and Play follow at once
        playedWatch = PlayedChangeWatch { [weak self] id, v in self?.playedChanged(id, v) }
    }
    private var playedWatch: PlayedChangeWatch?
    private var liveWatch: ItemChangeWatch?
    private var stopWatch: PlaybackStopWatch?
    private var clearWatch: ResumeClearWatch?
    private let liveTask = TaskHolder()

    /// Lists on the page that hold a changed item get its new copy; the page's own item reloads its details.
    func itemsChanged(_ fresh: [String: Item]) {
        if let n = LiveRefresh.replacing(kids, with: fresh) { kids = n }
        if let n = LiveRefresh.replacing(seasonItems, with: fresh) { seasonItems = n }
        if let n = LiveRefresh.replacing(similar, with: fresh) { similar = n }
        if let n = LiveRefresh.replacing(includedIn, with: fresh) { includedIn = n }
        if let ep = nextEp, let n = fresh[ep.id] { nextEp = n }
        if fresh[item.id] != nil, let source {
            let id = item.id
            liveTask.task = Task { [weak self] in
                let f = await source.full(id)
                guard !Task.isCancelled, let self, let f else { return }
                self.full = f
            }
        }
    }

    /// After a stop the server needs a moment to save; then a series' episodes and Next Up are read again.
    func playbackStopped(_ id: String) {
        guard item.isSeries, source != nil else { return }
        liveTask.task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(LiveRefresh.afterStopDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.reloadSeriesState()
        }
    }

    /// The server took a watched / unwatched mark. For this show, one of its seasons or one of its episodes, the
    /// episodes (ticks, "x of y watched"), Next Up and the Play target are read again right away; a show or season
    /// mark first carries over to its episodes in the app's state, so no old tick survives until a relaunch.
    func playedChanged(_ id: String, _ v: Bool) {
        guard item.isSeries, let source else { return }
        let affected: [Item]
        if id == item.id { affected = kids }
        else if let s = seasonItems.first(where: { $0.id == id }) {
            affected = kids.filter { ($0.ParentIndexNumber ?? -1) == (s.IndexNumber ?? -2) }
        } else if kids.contains(where: { $0.id == id }) { affected = [] }
        else { return }
        source.notePlayed(affected.map(\.id), v)
        DebugLog.write("series page: watched mark on \(id == item.id ? "show" : affected.isEmpty ? "episode" : "season") -> reload")
        liveTask.task = Task { [weak self] in await self?.reloadSeriesState() }
    }

    /// Episodes, seasons (unwatched counts), Next Up and the Play target, read again.
    func reloadSeriesState() async {
        guard item.isSeries, let source else { return }
        let sid = item.id
        async let e = source.episodes(sid)
        async let s = source.seasons(sid)
        let eps = await e, ss = await s
        let next = await source.nextUp(sid)
        guard !Task.isCancelled else { return }
        if !eps.isEmpty { kids = eps }
        if !ss.isEmpty { seasonItems = ss }
        choosePlayTarget(next)
    }

    /// The series' Play target: an episode in progress (even a re-watch of a watched one), else Next Up, else the
    /// first episode (SeriesPlayTarget).
    private func choosePlayTarget(_ next: Item?) {
        guard let source else { return }
        let p = SeriesPlayTarget.pick(episodes: kids, nextUp: next, resumeAt: { source.resumeAt($0) }, isPlayed: { source.isPlayed($0) })
        if let p { DebugLog.write(SeriesPlayTarget.logLine(p)) }
        nextEp = p?.item
    }

    func bind(_ source: DetailSource) { self.source = source }

    private func isPlayed(_ it: Item) -> Bool { source?.isPlayed(it) ?? false }

    // MARK: Loading

    /// The same requests as the pages always made, now started together: the item, (series) episodes, seasons and
    /// the next episode, (collection) its titles, Included In and More Like This. The first episode's subtitle
    /// languages follow as soon as the episodes arrive. The results are written in the usual order, and a
    /// cancelled load writes nothing more.
    func load() async {
        guard let source else { return }
        let id = item.id
        let series = item.isSeries, box = item.isBox, episode = item.isEpisode
        async let fullR = source.full(id)
        async let epsR: [Item] = Self.when(series, []) { await source.episodes(id) }
        async let ssR: [Item] = Self.when(series, []) { await source.seasons(id) }
        async let nextR: Item? = Self.when(series, nil) { await source.nextUp(id) }
        async let kidsR: [Item] = Self.when(box, []) { await source.children(id) }
        async let filmsR: [CollectionFilm] = Self.when(box, []) { await source.collectionFilms(id) }
        async let inR: [Item] = Self.when(!episode && !box, []) { await source.collections(containing: id) }
        async let simR: [Item] = Self.when(!episode, []) { await source.similar(id) }
        let f = await fullR
        guard !Task.isCancelled else { return }
        full = f
        audioIdx = defaultAudio
        applyPreferredSub()
        if series {
            let e = await epsR
            guard !Task.isCancelled else { return }
            kids = e
            // The first episode's subtitle languages: asked for now, while the rest still arrives
            let firstId = kids.first?.id
            async let langR: Full? = Self.when(firstId != nil, nil) { await source.full(firstId ?? "") }
            let s = await ssR
            guard !Task.isCancelled else { return }
            seasonItems = s
            if let s = source.openSeason { season = s; source.openSeason = nil }
            let next = await nextR
            guard !Task.isCancelled else { return }
            choosePlayTarget(next)
            let ff = await langR
            guard !Task.isCancelled else { return }
            if firstId != nil { epLangs = Self.subLangs(ff) }
        }
        else if box {
            let c = await kidsR
            guard !Task.isCancelled else { return }
            kids = c
            source.noteCollection(id, c)
            let f = await filmsR
            guard !Task.isCancelled else { return }
            collectionFilms = f
        }
        let c = await inR
        guard !Task.isCancelled else { return }
        if !episode && !box { includedIn = c }
        let sim = await simR
        guard !Task.isCancelled else { return }
        if !episode { similar = sim }
    }

    /// Reload after an admin change, keeping the version, audio, subtitle and season picked on the page (each only
    /// when it still exists in the fresh item).
    func reloadKeepingChoices() async {
        let keepSrc = src?.Id, keepAudio = audioIdx, keepSub = subIdx, keepSeason = season
        await load()
        guard !Task.isCancelled else { return }
        if let keepSrc, let i = sources.firstIndex(where: { $0.Id == keepSrc }) { srcIdx = i }
        if streams("Audio").contains(where: { $0.Index == keepAudio }) { audioIdx = keepAudio }
        if keepSub < 0 || streams("Subtitle").contains(where: { $0.Index == keepSub }) { subIdx = keepSub }
        if let keepSeason { season = keepSeason }
    }

    /// `run()` when `go`, else `empty` (a request a page of this kind doesn't make).
    nonisolated static func when<T>(_ go: Bool, _ empty: T, _ run: () async -> T) async -> T {
        if go { return await run() }
        return empty
    }

    /// Fresh watch state for the episodes (after a playback ends), without reloading the whole page.
    func refreshEpisodes() async {
        guard item.isSeries, let source else { return }
        let e = await source.episodes(item.id)
        guard !Task.isCancelled, !e.isEmpty else { return }
        kids = e
    }

    /// Another version was picked: its default audio, no subtitle (or the preferred language).
    func sourceChanged() { audioIdx = defaultAudio; subIdx = -1; applyPreferredSub() }

    /// A new season shows its unwatched episodes again.
    func seasonChanged() { showAllEps = false }

    // MARK: Versions and streams

    var sources: [MSource] { full?.MediaSources ?? [] }
    var src: MSource? { sources.indices.contains(srcIdx) ? sources[srcIdx] : nil }
    func streams(_ t: String) -> [MStream] { (src?.MediaStreams ?? []).filter { $0.`Type` == t } }
    var defaultAudio: Int {
        let a = streams("Audio")
        // Settings → Audio language first (nil when not set or not in the file), else the file's default
        if let p = AudioLanguage.pick(streams: a, preferred: AudioLanguage.preferred) { return p }
        return (a.first(where: { $0.IsDefault == true }) ?? a.first)?.Index ?? -1
    }
    /// Series and collections: no pickers, Play hands the whole item over
    var simple: Bool { item.isSeries || item.isBox }

    /// Pre-selects the preferred subtitle language when "Always load" is on.
    func applyPreferredSub() {
        guard defaults.bool(forKey: "subAlways"), let lang = defaults.string(forKey: "subLang"), !lang.isEmpty,
              let idx = preferredSub(src?.MediaStreams ?? [], lang: lang) else { return }
        subIdx = idx
    }

    // MARK: Play / resume

    /// `from` nil means resume where it was left off; 0 starts over.
    func playNow(from: Double? = nil) {
        guard let source else { return }
        if item.isSeries, let ep = nextEp { playEpisode(ep, from: from); return }
        if simple { Task { await source.play(item) }; return }
        let audioChanged = audioIdx >= 0 && audioIdx != defaultAudio
        source.playing = PlayRequest(item: item, sourceId: src?.Id,
                                     audio: audioChanged ? audioIdx : nil,
                                     sub: subIdx >= 0 ? subIdx : nil,
                                     maxBitrate: quality > 0 ? quality : nil,
                                     start: from ?? source.resumeAt(item),
                                     noSub: subIdx < 0)
    }

    /// The item the big Play button acts on (next-up episode for a series).
    var playTarget: Item? { item.isSeries ? nextEp : (simple ? nil : item) }

    /// Where the Play target was left off (0 = not started); when > 0 a Resume button shows beside Play.
    var resumePoint: Double { playTarget.map { source?.resumeAt($0) ?? 0 } ?? 0 }

    /// The Play button starts from the beginning when there is a resume point (Resume sits next to it).
    var playLabel: String {
        if item.isSeries, let ep = nextEp { return "Play S\(ep.ParentIndexNumber ?? 0):E\(ep.IndexNumber ?? 0)" }
        return "Play"
    }

    /// Plays an episode with the subtitle language chosen for episodes (text formats like SRT preferred).
    /// `from` nil means resume where it was left off.
    func playEpisode(_ ep: Item, from: Double? = nil) {
        guard let source else { return }
        let q = defaults.integer(forKey: "defaultQuality")
        let maxBitrate: Int? = q > 0 ? q : nil
        let start: Double = from ?? source.resumeAt(ep)
        // Subtitles menu: "off" = explicitly none; empty = the default (the preferred language from Settings when
        // "Always load preferred subtitle language" is on, ignoring what was remembered for the series); else a language
        let epSubLang = defaults.string(forKey: "episodeSubLang") ?? ""
        if epSubLang == "off" { source.playing = PlayRequest(item: ep, maxBitrate: maxBitrate, start: start, noSub: true); return }
        let preferred: String = defaults.bool(forKey: "subAlways") ? (defaults.string(forKey: "subLang") ?? "").lowercased() : ""
        let wanted: String = epSubLang.isEmpty ? preferred : epSubLang
        if wanted.isEmpty { source.playing = PlayRequest(item: ep, maxBitrate: maxBitrate, start: start); return }
        Task {
            let f = await source.full(ep.id)
            let src = f?.MediaSources?.first
            let all = src?.MediaStreams ?? []
            let subs = all.filter { $0.`Type` == "Subtitle" && subLangName($0).lowercased() == wanted }
            var pick = bestTextSub(subs)?.Index
            if pick == nil { pick = preferredSub(all, lang: wanted) }
            source.playing = PlayRequest(item: ep, sourceId: src?.Id, sub: pick, maxBitrate: maxBitrate, start: start)
        }
    }

    /// Subtitle languages found in an item, keyed by language code.
    static func subLangs(_ f: Full?) -> [(code: String, name: String)] {
        var out: [(code: String, name: String)] = []
        for st in f?.MediaSources?.first?.MediaStreams ?? [] where st.`Type` == "Subtitle" {
            let name = subLangName(st)
            if out.contains(where: { $0.code == name.lowercased() }) { continue }
            out.append((name.lowercased(), name))
        }
        return out
    }

    // MARK: Seasons and episodes

    /// Season numbers in order, Specials (0) last.
    var seasonNumbers: [Int] {
        let set = Set(kids.map { $0.ParentIndexNumber ?? 0 })
        return set.sorted { (a: Int, b: Int) -> Bool in
            if a == 0 { return false }
            if b == 0 { return true }
            return a < b
        }
    }

    var currentSeason: Int {
        if let season { return season }
        if let firstUnwatched = kids.first(where: { !isPlayed($0) })?.ParentIndexNumber { return firstUnwatched }
        return seasonNumbers.first ?? 0
    }

    func seasonTitle(_ n: Int) -> String {
        if n == 0 { return "Specials" }
        return seasonItem(n)?.Name ?? "Season \(n)"
    }

    func seasonItem(_ n: Int) -> Item? { seasonItems.first { ($0.IndexNumber ?? 0) == n } }

    func episodes(inSeason n: Int) -> [Item] { kids.filter { ($0.ParentIndexNumber ?? 0) == n } }

    /// All episodes of the season being shown.
    /// currentSeason is worked out once: inside the filter it re-scanned every episode for each episode,
    /// which made every redraw of a long series slow (switching back to Cove, leaving full screen).
    var seasonEpisodes: [Item] { episodes(inSeason: currentSeason) }

    /// The season has both watched and unwatched episodes, so "hide watched" makes sense.
    var canFilterWatched: Bool {
        let all: [Item] = seasonEpisodes
        let open: Int = all.filter { !isPlayed($0) }.count
        return open > 0 && open < all.count
    }

    /// Unwatched episodes (plus any in progress, also a re-watch of a watched one), unless the season is fully
    /// watched / fully unwatched or "Show all" is on (SeriesPlayTarget.visibleEpisodes).
    var shownEpisodes: [Item] {
        let src = source
        return SeriesPlayTarget.visibleEpisodes(seasonEpisodes, hideWatched: canFilterWatched && !showAllEps,
                                                resumeAt: { src?.resumeAt($0) ?? 0 }, isPlayed: { src?.isPlayed($0) ?? false })
    }

    /// The shown episode in progress the row scrolls to on appear (nil = the row starts at its first episode).
    var startEpisodeId: String? {
        let src = source
        return SeriesPlayTarget.startEpisode(shownEpisodes, resumeAt: { src?.resumeAt($0) ?? 0 })?.id
    }

    /// Unwatched episodes in a season (nil while episodes are loading).
    func unwatched(_ n: Int) -> Int? {
        let eps = episodes(inSeason: n)
        return eps.isEmpty ? nil : eps.filter { !isPlayed($0) }.count
    }

    /// A collection's movies in release order (by year, then date), for Classic's banner deck.
    var boxMovies: [Item] {
        kids.sorted { ($0.ProductionYear ?? 9999, $0.PremiereDate ?? "") < ($1.ProductionYear ?? 9999, $1.PremiereDate ?? "") }
    }
}

import SwiftUI

/// Home's rows and banner items, shared by the Glass and Classic views (they keep only layout and styling).
@MainActor
final class HomeModel: ObservableObject {
    @Published var rows: [Row] = []
    @Published var loading = true
    /// Bumped by the error state's Try again; part of the view's reload key.
    @Published var retryCount = 0
    /// Glass starts downloading the first pictures of every row right after loading; Classic doesn't (it never did).
    let prefetchRows: Bool

    /// The rows on screen are older: the last read of Home failed
    @Published private(set) var refreshFailed = false

    /// The saved rows are being read from the disk: a moment without a skeleton
    @Published private(set) var opening: Bool

    private weak var emby: Emby?
    private let store: SavedLists?
    private let loader: (() async -> [Row])?
    /// Settings → Home & Libraries → Banner shows: the banner's own titles (nil = use the rows). Tests stub both closures.
    private let heroLoader: ((BannerSource) async -> [Item]?)?
    private let sourceProvider: () -> BannerSource
    @Published private(set) var heroSource: BannerSource
    @Published private(set) var heroFetched: [Item]?
    private let defaultsObserver = ObserverToken()

    // Settings → Home & Libraries → Banner → Refresh banner: a fresh set every N minutes while Cove stays open.
    /// Which rotation of the Home rows the banner shows ("From Home rows"; 0 = today's first two per row).
    @Published private(set) var heroRound = 0
    /// Bumped whenever a refresh swaps the banner's set; the banner views use it as their id, so the new
    /// set crossfades in and starts at slide 1.
    @Published private(set) var heroGeneration = 0
    private let intervalProvider: () -> Int
    private let visibleProvider: @MainActor () -> Bool
    private let playingProvider: @MainActor () -> Bool
    private let clock: () -> Date
    private(set) var heroInterval = 0
    private(set) var lastHeroRefresh = Date()
    private let refreshHolder = TaskHolder()
    /// The banner's picture width (window width × 2, at most 2560), so a refresh prefetches the same URLs it shows.
    static var bannerImageWidth = 2560

    init(prefetchRows: Bool, load: (() async -> [Row])? = nil,
         heroLoad: ((BannerSource) async -> [Item]?)? = nil, source: (() -> BannerSource)? = nil,
         refreshEvery: (() -> Int)? = nil, visible: (@MainActor () -> Bool)? = nil,
         playing: (@MainActor () -> Bool)? = nil, now: (() -> Date)? = nil) {
        self.prefetchRows = prefetchRows
        self.store = load == nil ? SavedLists.shared : nil
        self.opening = load == nil
        self.loader = load
        self.heroLoader = heroLoad
        let provider = source ?? { BannerSource.current }
        self.sourceProvider = provider
        self.heroSource = provider()
        self.intervalProvider = refreshEvery ?? { BannerRefresh.current }
        self.visibleProvider = visible ?? { AppVisibility.isVisible }
        self.playingProvider = playing ?? { PlaybackFlag.shared.active }
        self.clock = now ?? { Date() }
        // Changing the setting reloads the banner at once (Settings is another window)
        defaultsObserver.token = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                                  queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.intervalProvider() != self.heroInterval, !self.loading { self.restartRefreshTimer() }
                self.tasteSettingChanged()
                await self.sourceChanged()
            }
        }
        tasteObserver.token = NotificationCenter.default.addObserver(forName: TasteHome.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.applyTaste() }
        }
        liveWatch = ItemChangeWatch { [weak self] fresh in self?.itemsChanged(fresh) }
        stopWatch = PlaybackStopWatch { [weak self] id, _ in self?.playbackStopped(id) }
        clearWatch = ResumeClearWatch { [weak self] id in self?.resumeCleared(id) }
    }

    // MARK: Live updates

    private var liveWatch: ItemChangeWatch?
    private var stopWatch: PlaybackStopWatch?
    private var clearWatch: ResumeClearWatch?
    private let stopReload = TaskHolder()
    /// How many quiet reloads after a stop have landed (tests)
    private(set) var stopReloads = 0

    /// An admin edit: the rows and the banner show the item as read again (new name, pictures).
    func itemsChanged(_ fresh: [String: Item]) {
        if let n = LiveRefresh.replacing(rows: rows, with: fresh) { rows = n }
        if let h = heroFetched, let n = LiveRefresh.replacing(h, with: fresh) { heroFetched = n }
    }

    /// A playback stopped: Continue Watching puts it first at once, then (once the server has saved the
    /// position) the rows are read again in the background, so a new title appears there and Next Up moves on.
    func playbackStopped(_ id: String) {
        guard !loading else { return }
        if let n = LiveRefresh.movingToFront(id, in: rows) { rows = n }
        reloadQuietly()
    }

    /// A resume point was cleared: the title leaves Continue Watching at once, then the rows are read again.
    func resumeCleared(_ id: String) {
        guard !loading else { return }
        if let n = ClearResume.removing(id, from: rows) { rows = n }
        reloadQuietly()
    }

    private func reloadQuietly() {
        stopReload.task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(LiveRefresh.afterStopDelay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            let asked = Date(), key = self.homeKey
            let new: [Row]
            if let loader = self.loader { new = await loader() } else if let emby = self.emby { new = await emby.loadHome() } else { return }
            guard !Task.isCancelled, !new.isEmpty, !self.loading else { return }
            self.rows = TasteHomeRows.merge(self.withKept(new), taste: self.tasteRows)
            self.saveHome(new, asked: asked, key: key)
            self.stopReloads += 1
            // A playback finished: what Cove learned may have changed (quietly, in the background)
            self.refreshTaste(force: true)
        }
    }

    // MARK: Taste rows (For you, Because you watched, More with)

    private let tasteObserver = ObserverToken()
    private let tasteHolder = TaskHolder()
    private var tasteShown = TasteHome.enabled

    /// The cached taste rows of the signed-in server + user (none in tests without a server).
    private var tasteRows: [Row] {
        guard let emby, !emby.userId.isEmpty else { return [] }
        return TasteHome.shared.rows(for: TasteStore.key(server: emby.server, userId: emby.userId))
    }

    /// Puts the current taste rows into Home (or takes them out), never touching the other rows.
    func applyTaste() {
        guard !loading else { return }
        rows = TasteHomeRows.merge(rows, taste: tasteRows)
    }

    /// Builds the taste rows in the background; Home keeps showing what it has meanwhile.
    func refreshTaste(force: Bool = false) {
        guard let emby, TasteHome.enabled else { return }
        tasteHolder.task = Task { [weak self] in
            _ = await TasteHome.shared.refresh(emby, force: force)
            guard !Task.isCancelled else { return }
            self?.applyTaste()
        }
    }

    /// Settings → Recommendations from your taste switched: rows go at once, or are built again.
    private func tasteSettingChanged() {
        let on = TasteHome.enabled
        guard on != tasteShown else { return }
        tasteShown = on
        applyTaste()
        if on { refreshTaste(force: true) }
    }

    /// (Re)starts the refresh loop with the current setting; the next refresh is a full interval from now.
    /// Called after every Home load (also a server switch) and when the setting changes.
    func restartRefreshTimer() {
        heroInterval = intervalProvider()
        lastHeroRefresh = clock()
        guard heroInterval > 0 else { refreshHolder.task = nil; return }
        refreshHolder.task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: BannerRefresh.tick)
                guard !Task.isCancelled, let self else { return }
                await self.refreshBannerIfDue()
            }
        }
    }

    /// One check of the loop: refreshes when the interval has passed, the app is visible and no player is
    /// open. A refresh missed while hidden or playing happens once, on the first check after that.
    @discardableResult
    func refreshBannerIfDue() async -> Bool {
        guard !loading, BannerRefresh.isDue(minutes: heroInterval, last: lastHeroRefresh, now: clock(),
                                            visible: visibleProvider(), playing: playingProvider()) else { return false }
        await refreshBanner()
        return true
    }

    /// A fresh banner set from the banner's source only (the rows stay): the rows' next titles, a new
    /// newest query, or a new random/favorites pick that avoids the set on screen. The new backdrops are
    /// downloaded before the swap, so no slide shows up blank.
    func refreshBanner() async {
        lastHeroRefresh = clock()
        let previous = heroItems
        let s = heroSource
        if s == .rows {
            let round = heroRound + 1
            await prefetchBackdrops(BannerRefresh.rotatedRows(rows.filter { !$0.taste }.map(\.items), round: round))
            guard !Task.isCancelled, heroSource == s else { return }
            heroRound = round
        } else {
            guard let fetched = await fetchHero(s), !Task.isCancelled, heroSource == s else { return }
            let ordered = s == .newest ? fetched : BannerRefresh.avoidingPrevious(fetched, previous: previous)
            let picked = BannerSource.pick(ordered)
            if picked.isEmpty {
                // Nothing found this time: the rows' next titles, like the banner's fallback
                heroRound += 1
            } else {
                await prefetchBackdrops(picked)
                guard !Task.isCancelled, heroSource == s else { return }
            }
            heroFetched = ordered
        }
        heroGeneration += 1
    }

    private func prefetchBackdrops(_ items: [Item]) async {
        guard let emby else { return }
        let w = Self.bannerImageWidth
        let urls = items.compactMap { emby.image($0.backdropId ?? $0.Id, "Backdrop", width: w) }
        await withTaskGroup(of: Void.self) { g in
            for u in urls { g.addTask { _ = await ImageCache.shared.image(u) } }
        }
    }

    /// Re-reads the setting; a new value fetches that source's titles (the rows stay as they are).
    func sourceChanged() async {
        let s = sourceProvider()
        guard s != heroSource else { return }
        heroSource = s; heroFetched = nil; heroRound = 0
        let fetched = await fetchHero(s)
        if heroSource == s { heroFetched = fetched }
    }

    private func fetchHero(_ s: BannerSource) async -> [Item]? {
        guard s != .rows else { return nil }
        if let heroLoader { return await heroLoader(s) }
        return await emby?.bannerItems(s)
    }

    func bind(_ emby: Emby) { self.emby = emby }

    /// The `.task(id:)` key: a new reload token, a retry or another server/user (`session`) loads again.
    /// A session change from the Home server pill keeps Home on screen, so the key is what reloads it
    /// (SwiftUI cancels the old load when the key changes).
    func taskKey(_ reloadToken: Int, session: String = "") -> String {
        session.isEmpty ? "\(reloadToken)-\(retryCount)" : "\(reloadToken)-\(retryCount)-\(session)"
    }

    /// The server|user the rows on screen belong to.
    private(set) var loadedSession: String?

    /// Identifies a server and user (`emby.server + "|" + emby.userId`).
    nonisolated static func sessionKey(server: String, userId: String) -> String { server + "|" + userId }

    func retry() { loading = rows.isEmpty; retryCount += 1 }

    // MARK: Saved copy (SavedLists)

    /// Where Home is saved: server, user and every setting that decides its rows.
    private var homeKey: SavedLists.Key? {
        guard store != nil, let emby, let a = emby.listAccount else { return nil }
        let d = UserDefaults.standard
        let views = SavedViewStore.load(from: SavedViewStore.defaultURL).filter(\.onHome)
            .map { "\($0.id),\($0.name),\($0.filters),\($0.order)" }
        return SavedLists.homeKey(a, settings: ["\(d.object(forKey: "showUpNextRow") as? Bool ?? true)",
                                                d.string(forKey: NavOrder.serverKey(emby.server)) ?? "",
                                                String(decoding: d.data(forKey: "libs-\(emby.userId)") ?? Data(), as: UTF8.self)] + views)
    }

    /// Rows to save: not the ones in random order, not the taste rows (they have their own cache).
    nonisolated static func rowsToSave(_ rows: [Row], random: Set<String>) -> [SavedLists.SavedRow] {
        rows.filter { !$0.taste && !random.contains($0.id) }
            .map { .init(title: $0.title, feed: $0.feed?.rawValue, libId: $0.libId, items: $0.items) }
    }

    /// The banner's own titles, saved next to the rows ("Newest" only: the other sources come in random order)
    nonisolated static let bannerFeed = "banner"

    nonisolated static func rows(from saved: [SavedLists.SavedRow]) -> [Row] {
        saved.filter { $0.feed != bannerFeed }.map { Row(title: $0.title, items: $0.items, feed: $0.feed.flatMap(Feed.init(rawValue:)), libId: $0.libId) }
    }

    /// `new` plus the rows shown now that couldn't be read this time (`failed`: row ids), each after the row it followed.
    nonisolated static func keepingFailed(_ new: [Row], shown: [Row], failed: Set<String>) -> [Row] {
        var out = new
        for (i, r) in shown.enumerated() where failed.contains(r.id) && !out.contains(where: { $0.id == r.id }) {
            let before = shown[..<i].reversed().first { b in out.contains { $0.id == b.id } }
            let at = before.flatMap { b in out.firstIndex { $0.id == b.id } }.map { $0 + 1 } ?? 0
            out.insert(r, at: at)
        }
        return out
    }

    /// The rows the last read couldn't get; every library's when the libraries themselves couldn't be read.
    private var failedRows: Set<String> {
        guard loader == nil, let emby else { return [] }
        return emby.homeLibsFailed ? emby.homeFailed.union(rows.filter { $0.libId != nil && !$0.taste }.map(\.id)) : emby.homeFailed
    }

    private func withKept(_ new: [Row]) -> [Row] { Self.keepingFailed(new, shown: rows, failed: failedRows) }

    private func saveHome(_ new: [Row], asked: Date, key: SavedLists.Key?) {
        guard let store, let key, let emby, key == homeKey, !new.isEmpty, failedRows.isEmpty else { return }
        var out = Self.rowsToSave(new, random: Set(emby.libs.filter { $0.style == "random" }.map(\.id)))
        if heroSource == .newest, let h = heroFetched { out.append(.init(title: "", feed: Self.bannerFeed, items: h)) }
        store.write(key, rows: out, total: 0, asked: asked)
    }

    /// Nothing on screen yet: Home as it was last time, until the server has answered.
    private func showSaved() async -> Bool {
        guard rows.isEmpty, let store, let key = homeKey, let s = await store.read(key), !Task.isCancelled, rows.isEmpty,
              key == homeKey, s.rows.contains(where: { !$0.items.isEmpty }) else { return false }
        let old = Self.rows(from: s.rows)
        for r in old { Emby.remember(r.items, saved: true) }
        rows = TasteHomeRows.merge(old, taste: tasteRows)
        if heroSource == .newest, let h = s.rows.first(where: { $0.feed == Self.bannerFeed })?.items {
            Emby.remember(h, saved: true)
            heroFetched = h
        }
        loading = false
        return true
    }

    func load(session: String? = nil) async {
        // Another server or user: drop the old server's rows at once (spinner) instead of showing them meanwhile
        if let session, loadedSession != nil, session != loadedSession { rows = []; loading = true }
        if let session, loadedSession != nil, session != loadedSession { heroFetched = nil }
        let src = sourceProvider()
        let key = homeKey
        let fromSaved = await showSaved()
        if opening { opening = false }
        let bannerBefore = heroItems.map(\.id), asked = Date()
        // The banner's own titles load alongside the rows (a new random pick on every Home load)
        async let hero = fetchHero(src)
        let new: [Row]
        if let loader { new = await loader() } else if let emby { new = await emby.loadHome() } else { new = [] }
        let fetched = await hero
        // A load overtaken by a newer one (key changed: server switch, reload) must not overwrite its rows
        guard !Task.isCancelled else { return }
        let failed = failedRows
        refreshFailed = !rows.isEmpty && (!failed.isEmpty || (new.isEmpty && emby?.lastFailure != nil))
        rows = TasteHomeRows.merge(withKept(new), taste: tasteRows)
        heroSource = src; heroFetched = fetched; heroRound = 0
        saveHome(new, asked: asked, key: key)
        // The saved Home's banner gives way to the new one with a crossfade, from its first slide
        if fromSaved, heroItems.map(\.id) != bannerBefore { heroGeneration += 1 }
        if let session { loadedSession = session }
        loading = false
        restartRefreshTimer()
        // Taste rows: the cached ones are already in; a fresh build runs in the background (launch, switch)
        refreshTaste()
        guard prefetchRows, let emby else { return }
        // Look ahead: the first pictures of every row start downloading right away (low priority)
        var urls: [URL?] = []
        for row in rows {
            for it in row.items.prefix(10) {
                if row.feed == .resume || row.feed == .nextUp {
                    urls.append(it.isEpisode ? emby.episodeImage(it, width: 520)
                                             : emby.image(it.backdropId ?? it.Id, "Backdrop", width: 520))
                } else {
                    urls.append(emby.image(it.posterId, width: 360))
                }
            }
        }
        ImageCache.shared.prefetch(urls)
    }

    /// Same as `BannerSource.resolve`, with the Home rows rotated by the refreshes so far.
    var heroItems: [Item] {
        if heroSource != .rows, let heroFetched {
            let p = BannerSource.pick(heroFetched)
            if !p.isEmpty { return p }
        }
        return BannerRefresh.rotatedRows(rows.filter { !$0.taste }.map(\.items), round: heroRound)
    }

    /// The banner: up to two items with a backdrop from each row, one per title, eight at most.
    nonisolated static func heroItems(_ rows: [[Item]]) -> [Item] {
        var seen = Set<String>()
        var out: [Item] = []
        for items in rows {
            for it in items.filter({ $0.backdropId != nil }).prefix(2) where !seen.contains(it.heroTitle) {
                seen.insert(it.heroTitle); out.append(it)
            }
        }
        return Array(out.prefix(8))
    }
}

/// Removes a NotificationCenter observer when its owner goes away.
final class ObserverToken {
    var token: NSObjectProtocol?
    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}

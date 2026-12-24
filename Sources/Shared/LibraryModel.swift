import SwiftUI
import Combine

/// The Library page's state and paging, shared by the Glass and Classic views (they keep only layout and styling).
/// Filters and sort are remembered per library under "lf-<library id>", as before.
@MainActor
final class LibraryModel: ObservableObject {
    /// One page request: start index, page size and sort ("random" for Shuffle). nil means the request failed.
    typealias Fetch = (_ start: Int, _ limit: Int, _ sort: String) async -> ItemList?

    nonisolated static let pageSize = 100
    /// Libraries up to this size are loaded whole, page after page, with their posters prefetched.
    nonisolated static let smallLibrary = 300

    let lib: LibPref
    @Published var tab = 0
    @Published var items: [Item] = []
    @Published var total = 0
    @Published var loading = false
    @Published var loadFailed = false
    @Published var sort: String
    @Published var desc: Bool
    @Published var watch: String
    @Published var genre: String
    @Published var genres: [String] = []
    @Published var letter = ""
    @Published var layout: String
    @Published var groupCol: Bool
    /// "Added in the last N days" (0 = any time), see AddedWithin
    @Published var addedDays: Int
    /// The saved view this page shows (nil = the library itself). Its filters can be changed for the session;
    /// they are not saved under the library's own "lf-" choices.
    @Published private(set) var view: SavedView?
    /// Bumped by every load; a load whose generation is no longer current drops its result.
    private(set) var gen = 0
    /// The saved copy is being read, before anything is on screen: neither a skeleton nor "Nothing here"
    @Published private(set) var opening = false
    /// `items` came from the saved copy or a failed refresh: the next page waits, retry() reads the list again
    @Published private(set) var stale = false
    /// The list on screen is being read again in the background
    private(set) var refreshing = false
    /// The filters `items` belong to, and where they are saved (with the account they came from)
    private var shownKey: String?
    private var shownListKey: SavedLists.Key?
    private var quietTask: Task<Void, Never>?
    /// The end of the list was reached meanwhile: the next page follows the refresh
    private var wantsMore = false
    /// When the server was asked for `items`
    private var asked = Date.distantPast
    private let store: SavedLists?
    private let testAccount: SavedLists.Account?
    /// The one next-page load in flight (see loadMore).
    private(set) var pageTask: Task<Void, Never>?

    /// Emby's local watched state (`emby.played`), mirrored so a film finished or marked from its page leaves an
    /// Unwatched/Watched library at once, without a server request or a scroll jump.
    @Published var played: [String: Bool] = [:]
    private var playedSub: AnyCancellable?

    private weak var emby: Emby?
    /// Injected in tests; nil uses the server with the current filters.
    private let fetcher: Fetch?

    /// `store`, `account`: tests; the app uses the shared store and the signed-in user.
    init(lib: LibPref, view: SavedView? = nil, defaults: UserDefaults = .standard, store: SavedLists? = nil,
         account: SavedLists.Account? = nil, fetch: Fetch? = nil) {
        self.lib = lib
        self.store = store ?? (fetch == nil ? SavedLists.shared : nil)
        self.testAccount = account
        opening = self.store != nil   // until the first load has looked for a saved copy
        self.fetcher = fetch
        self.view = view
        let d = defaults.dictionary(forKey: "lf-" + lib.id) ?? [:]
        sort = d["sort"] as? String ?? "name"
        desc = d["desc"] as? Bool ?? false
        watch = d["watch"] as? String ?? "all"
        genre = d["genre"] as? String ?? ""
        groupCol = d["groupCollections"] as? Bool ?? false
        addedDays = AddedWithin.clamp(d["addedDays"] as? Int ?? 0)
        layout = d["layout"] as? String ?? defaults.string(forKey: "defaultLibraryLayout") ?? "grid"
        if let view { apply(view.filters) }
        // An admin edit (pictures, metadata): swap in the item as read again
        liveWatch = ItemChangeWatch { [weak self] fresh in
            guard let self, let n = LiveRefresh.replacing(self.items, with: fresh) else { return }
            self.items = n
        }
    }
    private var liveWatch: ItemChangeWatch?

    /// The view hands over its Emby (an environment object, so not there at init).
    func bind(_ emby: Emby) {
        self.emby = emby
        if playedSub == nil {
            playedSub = emby.$played.receive(on: DispatchQueue.main).sink { [weak self] in self?.played = $0 }
        }
    }

    // MARK: Local watched filter (pure, so it can be tested)

    /// The loaded items the watch filter still admits, by the local state (the item's own UserData when there's
    /// none, as Emby.isPlayed does). "all" shows everything.
    static func visible(_ items: [Item], watch: String, played: [String: Bool]) -> [Item] {
        guard watch == "unwatched" || watch == "watched" else { return items }
        let want = watch == "watched"
        return items.filter { (played[$0.id] ?? $0.UserData?.Played ?? false) == want }
    }

    /// Where the next page starts in the server's list: the loaded items, less those hidden locally (the server's
    /// filtered list no longer has them).
    static func nextStart(loaded: Int, hidden: Int) -> Int { max(0, loaded - max(0, hidden)) }

    /// A new page added to what's shown, without repeating an item already there.
    static func appendPage(_ shown: [Item], _ page: [Item]) -> [Item] {
        var seen = Set(shown.map(\.id))
        return shown + page.filter { seen.insert($0.id).inserted }
    }

    /// The header's count: the server's total less the loaded items hidden locally.
    static func visibleTotal(total: Int, loaded: Int, visible: Int) -> Int { max(0, total - (loaded - visible)) }

    /// What the views show. Paging still counts every loaded item (`items`) for the server offset.
    var visibleItems: [Item] { Self.visible(items, watch: watch, played: played) }
    var visibleCount: Int { Self.visibleTotal(total: total, loaded: items.count, visible: visibleItems.count) }

    var key: String { "\(tab)|\(sort)|\(desc)|\(watch)|\(genre)|\(letter)|\(grouping)|\(addedDays)" }
    /// What's saved; a change of it calls save().
    var savedKey: String { "\(sort)|\(desc)|\(watch)|\(genre)|\(layout)|\(groupCol)|\(addedDays)" }
    /// "Group by Collection" applies to the main tab of movie libraries.
    var canGroup: Bool { lib.kind == "movies" && tab == 0 }
    var grouping: Bool { canGroup && groupCol }
    var filtered: Bool { watch != "all" || !genre.isEmpty || addedDays > 0 }
    var types: String { (tab == 1 || lib.kind == "boxsets") ? "BoxSet" : "Movie,Series,Video,MusicVideo" }
    var sortLabel: String {
        switch sort {
        case "latest": return "Recently Added"
        case "release": return "Release Date"
        case "top": return "Rating"
        default: return "Name"
        }
    }

    func save(_ defaults: UserDefaults = .standard) {
        guard view == nil else { return }   // a saved view's changes stay in the session until Update view
        let d: [String: Any] = ["sort": sort, "desc": desc, "watch": watch, "genre": genre, "layout": layout,
                                "groupCollections": groupCol, "addedDays": addedDays]
        defaults.set(d, forKey: "lf-" + lib.id)
    }

    // MARK: Saved views

    /// The page's current choices, as a saved view stores them.
    var filters: LibraryFilters {
        LibraryFilters(tab: tab == 2 ? 0 : tab, sort: sort, desc: desc, watch: watch, genre: genre, addedDays: addedDays,
                       groupCollections: groupCol, layout: layout)
    }

    /// Puts a view's choices on the page (the order comes with them: no `sortChanged` reset).
    func apply(_ f: LibraryFilters) {
        tab = f.tab == 2 ? 0 : f.tab
        sort = f.sort; desc = f.desc; watch = f.watch; genre = f.genre
        addedDays = AddedWithin.clamp(f.addedDays); groupCol = f.groupCollections; layout = f.layout
    }

    /// A view whose filters were changed on the page: offer Update view / Revert.
    var viewChanged: Bool { view.map { $0.filters != filters } ?? false }

    /// Update view: the page's current choices become the view's.
    func updateView(_ store: SavedViewStore) {
        guard var v = view else { return }
        v.filters = filters
        store.update(v)
        view = v
    }

    /// Revert: back to the view's saved choices.
    func revertView() { if let v = view { apply(v.filters) } }

    /// The view was edited elsewhere (Edit…): take its new name / icon / filters.
    func viewEdited(_ v: SavedView) { view = v; apply(v.filters) }

    /// A new sort starts descending, except Name.
    func sortChanged() { desc = (sort != "name") }

    /// The Sort menu: a new sort field starts in its usual order (applying a saved view keeps the view's order).
    func pickSort(_ s: String) {
        guard s != sort else { return }
        sort = s; sortChanged()
    }

    func loadGenres() async {
        if let emby { genres = await emby.genres(lib) }
    }

    func fetch(start: Int, limit: Int, sort s: String) async -> ItemList? {
        if let fetcher { return await fetcher(start, limit, s) }
        guard let emby else { return nil }
        return await emby.libraryItems(lib, limit: limit, start: start, sort: s, desc: s == sort ? desc : nil,
                                       watch: watch, genre: genre, letter: letter, favorites: tab == 3, types: types,
                                       groupCollections: grouping, addedDays: addedDays)
    }

    // MARK: Paging decisions (pure, so they can be tested)

    /// Grid: a cell about to show asks for the next page 30 before the end, and at the very end.
    static func gridTriggers(index i: Int, count: Int) -> Bool { i == count - 30 || i == count - 1 }

    /// List: the row 30 before the end (only once there are more than 30) and the last row ask for the next page.
    static func listTriggers(id: String, ids: [String]) -> Bool {
        let at = ids.count > 30 ? ids[ids.count - 30] : nil
        return id == at || id == ids.last
    }

    /// Whether a load may start: a reset always may; a next page only when none is loading, the last one didn't
    /// fail (that waits for Retry) and there's more to get.
    static func mayLoad(reset: Bool, loading: Bool, failed: Bool, count: Int, total: Int) -> Bool {
        reset || !(loading || failed || count >= total)
    }

    // MARK: Paging

    /// The list view's row `id` appeared.
    func listRowAppeared(_ id: String) {
        if Self.listTriggers(id: id, ids: visibleItems.map(\.id)) { loadMore() }
    }

    /// The grid's cell `i` is about to show.
    func cellWillShow(_ i: Int) {
        if Self.gridTriggers(index: i, count: visibleItems.count) { loadMore() }
    }

    /// Next page from a scroll trigger: one task at a time, cancelled on reset and when the page goes away,
    /// instead of a new Task for every cell that scrolls past the trigger.
    func loadMore() {
        if refreshing { wantsMore = true; return }   // the first page may be another one in a moment
        guard pageTask == nil else { return }
        pageTask = Task { await load(reset: false); pageTask = nil }
    }

    /// The page went away: stop the next-page load.
    func cancel() { pageTask?.cancel(); pageTask = nil; quietTask?.cancel(); quietTask = nil }

    /// "Load more failed" → Try again. A list that couldn't be refreshed is read again from the start.
    func retry() {
        loadFailed = false
        Task { await load(reset: stale) }
    }

    /// Refresh, or the error state's Try again: from the start.
    func reload() { Task { await load(reset: true) } }

    func load(reset: Bool) async {
        if reset { await refresh(); return }
        guard !refreshing, !stale else { return }
        // Items hidden locally (watched since they loaded, in an Unwatched library) are already gone from the
        // server's filtered list, so the next page starts that many places earlier, or it would skip items
        let kept = visibleItems
        let next = Self.nextStart(loaded: items.count, hidden: items.count - kept.count)
        if !Self.mayLoad(reset: false, loading: loading, failed: loadFailed, count: next, total: total) { return }
        gen += 1
        let my = gen
        loading = true; loadFailed = false
        let r = await fetch(start: next, limit: Self.pageSize, sort: sort)
        guard my == gen else { return }
        loading = false
        // A failed page keeps what's already shown and offers to try again (it used to end paging for good)
        guard let r else { loadFailed = true; return }
        // After a page, the list matches the server again: hidden items are dropped (the new total no longer
        // counts them), and nothing already shown is added twice
        items = Self.appendPage(Self.visible(items, watch: watch, played: played), r.Items)
        total = r.TotalRecordCount ?? items.count
        await landed(r.Items)
    }

    /// From the start. What this Mac saved for these filters is shown first; the server's answer then takes its place in
    /// one step, as long as what is on screen, so nothing jumps. If it fails the list stays and can be tried again.
    private func refresh() async {
        pageTask?.cancel(); pageTask = nil
        quietTask?.cancel(); quietTask = nil
        gen += 1
        let my = gen
        loadFailed = false; wantsMore = false; refreshing = true
        let shows = key, saveKey = listKey
        if shownKey != shows {
            stale = false
            if let store, let saveKey {
                if items.isEmpty { opening = true }
                let s = await store.read(saveKey)
                guard my == gen else { return }
                if let s, !s.items.isEmpty {
                    Emby.remember(s.items, saved: true)
                    items = s.items; total = s.total
                    shownKey = shows; shownListKey = saveKey; stale = true; asked = s.asked
                    loading = false
                    prefetch(items)
                }
            }
        }
        // Read again behind the list on screen, as much of it as is shown
        let quiet = shownKey == shows && !items.isEmpty
        let want = quiet ? items.count : 0
        loading = !quiet
        opening = false
        let began = Date()
        var fresh: [Item] = [], all = 0
        repeat {
            let r = await fetch(start: fresh.count, limit: Self.refreshLimit(want: want, have: fresh.count), sort: sort)
            guard my == gen else { return }
            guard let r else {
                refreshing = false; loading = false
                // (the page was closed meanwhile: not a failure, the next visit reads it again)
                stale = !items.isEmpty
                if !(quiet && Task.isCancelled) { loadFailed = true }
                return
            }
            let before = fresh.count
            fresh = Self.appendPage(fresh, r.Items)
            all = r.TotalRecordCount ?? fresh.count
            if fresh.count == before { break }
        } while fresh.count < min(want, all)
        refreshing = false; loading = false; stale = false
        shownKey = shows; shownListKey = saveKey; asked = began
        if items != fresh { items = fresh }
        if total != all { total = all }
        await landed(fresh)
        if wantsMore { wantsMore = false; loadMore() }
    }

    /// How many to ask for: a page, or in one go what a longer list on screen needs (whole pages, at most 500).
    nonisolated static func refreshLimit(want: Int, have: Int) -> Int {
        let pages = (max(0, want - have) + pageSize - 1) / pageSize
        return min(500, max(1, pages) * pageSize)
    }

    /// New items are on screen: their posters, the copy on disk, the rest of a small library.
    private func landed(_ new: [Item]) async {
        let small = total <= Self.smallLibrary
        prefetch(new)
        saveList()
        if small && items.count < total { await load(reset: false) } else { startQuietPrefetch() }
    }

    /// Posters start downloading now, before they scroll into view. A small library (Collections, up to 300) is loaded
    /// and fetched whole, so no poster has to load while you scroll through it.
    private func prefetch(_ new: [Item]) {
        guard let emby else { return }
        ImageCache.shared.prefetch(new.prefix(total <= Self.smallLibrary ? Self.smallLibrary : 40).map { emby.image($0.posterId, width: 360) })
    }

    /// Posters of the rest of a big library, saved in the background while its page is open: at most this many
    nonisolated static let quietLimit = 1500
    /// How far that got, per list (this session)
    private static var quietDone: [String: Int] = [:]

    private func startQuietPrefetch() {
        guard fetcher == nil, quietTask == nil, let emby, let k = listKey, !filtered, letter.isEmpty, total > items.count else { return }
        let from = max(items.count, Self.quietDone[k.text] ?? 0), end = min(total, Self.quietLimit)
        guard from < end else { return }
        quietTask = Task { [weak self] in
            var at = from
            while at < end {
                // One page at a time, after what is wanted now and never during a film
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                if PlaybackFlag.shared.active || CastSession.shared.isCasting || ImageCache.shared.prefetchWaiting > 20 { continue }
                guard let self, let r = await self.fetch(start: at, limit: Self.pageSize, sort: self.sort), !r.Items.isEmpty,
                      !Task.isCancelled, self.listKey == k else { return }
                ImageCache.shared.prefetchQuietly(r.Items.map { emby.image($0.posterId, width: 360) })
                at += r.Items.count
                Self.quietDone[k.text] = at
            }
            DebugLog.write("images: posters up to \(end) of a library are saved ahead")
        }
    }

    // MARK: Saved copy

    private var account: SavedLists.Account? { testAccount ?? emby?.listAccount }

    /// Where this list is saved: server, user, library and every choice that changes it.
    var listKey: SavedLists.Key? {
        guard let account, tab != 2 else { return nil }
        return SavedLists.libraryKey(account, lib: lib.id, types: types, sort: sort, desc: desc, watch: watch, genre: genre,
                                     letter: letter, favorites: tab == 3, grouping: grouping, addedDays: addedDays)
    }

    /// A small library whole, else its first page.
    nonisolated static func savedCount(items: Int, total: Int) -> Int { total <= smallLibrary ? items : min(items, pageSize) }

    private func saveList() {
        guard let store, let k = listKey, k == shownListKey else { return }   // (not after a filter or account change)
        store.write(k, rows: [.init(title: lib.title, items: Array(items.prefix(Self.savedCount(items: items.count, total: total))))],
                    total: total, asked: asked)
    }

    func shuffle() async {
        let r = await fetch(start: 0, limit: 1, sort: "random")
        if let f = r?.Items.first { await emby?.play(f) }
    }

    func playFirst() async {
        if let f = items.first { await emby?.play(f) }
    }
}

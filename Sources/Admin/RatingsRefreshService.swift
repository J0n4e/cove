import Foundation

/// Weekly ratings refresh (RatingsRefreshPlan + RatingsWriteBack.swift hold the rules): admins only, once a week per
/// server, the movies added in the last 60 days, three at a time, never while something plays. Ratings ONLY: each
/// film is saved, refreshed with ReplaceAllMetadata=true (otherwise Jellyfin keeps an existing rating), and the saved
/// copy is posted back through the metadata editor's save with just the new CommunityRating/CriticRating.
/// Emby and Jellyfin alike.
@MainActor
enum RatingsRefreshService {
    private static var running = false

    static func runIfDue(_ emby: Emby) async {
        let d = UserDefaults.standard
        let store = d.dictionary(forKey: RatingsRefreshPlan.lastRunKey) as? [String: Double] ?? [:]
        let server = emby.server
        guard !running, emby.loggedIn, !server.isEmpty,
              RatingsRefreshPlan.isDue(enabled: RatingsRefreshPlan.enabled(d.object(forKey: RatingsRefreshPlan.enabledKey)),
                                       admin: ProfileModel.shared.admin, playing: emby.playing != nil,
                                       lastRun: RatingsRefreshPlan.lastRun(server: server, in: store)) else { return }
        running = true
        defer { running = false }
        let q = ["Recursive": "true", "IncludeItemTypes": "Movie", "SortBy": "DateCreated", "SortOrder": "Descending",
                 "Limit": "300", "Fields": "DateCreated"]
        guard let list: ItemList = try? await emby.get("/Users/\(emby.userId)/Items", q) else {
            DebugLog.write("ratings refresh: couldn't list recent movies")
            return
        }
        let ids = RatingsRefreshPlan.candidates(list.Items.map { (id: $0.Id, added: AddedWithin.date($0.DateCreated)) })
        // Remembered before the requests, so a failing server isn't asked again at every launch this week
        d.set(RatingsRefreshPlan.recording(server: server, at: Date(), in: store), forKey: RatingsRefreshPlan.lastRunKey)
        var done = 0, changed = 0
        for batch in RatingsRefreshPlan.batches(ids) {
            if emby.playing != nil || emby.server != server { break }
            let results = await withTaskGroup(of: Bool?.self) { group -> [Bool?] in
                for id in batch { group.addTask { await one(id, server: server, emby: emby) } }
                var out: [Bool?] = []
                for await r in group { out.append(r) }
                return out
            }
            for r in results { if let r { done += 1; if r { changed += 1 } } }
        }
        DebugLog.write("ratings refresh: \(done) films, \(changed) changed")
    }

    /// The raw item JSON (nil = unreadable).
    private static func read(_ id: String, emby: Emby) async -> [String: Any]? {
        var out: [String: Any]?
        let path = RatingsRefreshPlan.itemPath(itemId: id, userId: emby.userId, jellyfin: emby.isJellyfin)
        _ = await ItemAdminService.send(.init(method: "GET", path: path), emby: emby, action: "read the item", timeout: 30) { d in
            out = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        }
        return out
    }

    /// One film. nil = skipped or failed, else whether a rating changed. Once the refresh is sent the saved copy
    /// is always written back (even if playback starts meanwhile), so a film never keeps replaced metadata.
    static func one(_ id: String, server: String, emby: Emby) async -> Bool? {
        guard emby.server == server, let saved = await read(id, emby: emby) else { return nil }
        if RatingsRefreshPlan.isLocked(saved) { return nil }
        let stamp = saved["DateLastRefreshed"]
        let req = ItemAdminAPI.Request(method: "POST", path: RatingsRefreshPlan.path(itemId: id))
        guard await ItemAdminService.send(req, emby: emby, action: "refresh ratings") == nil else { return nil }
        var refreshed = saved
        for _ in 0..<RatingsRefreshPlan.pollSteps {
            try? await Task.sleep(for: .seconds(RatingsRefreshPlan.pollSeconds))
            guard emby.server == server else { break }
            if let now = await read(id, emby: emby) {
                refreshed = now
                if RatingsRefreshPlan.refreshDone(before: stamp, now: now["DateLastRefreshed"]) { break }
            }
        }
        try? await Task.sleep(for: .seconds(RatingsRefreshPlan.pollSeconds))
        guard emby.server == server else {
            DebugLog.write("ratings refresh: server changed before an item could be written back")
            return nil
        }
        if let now = await read(id, emby: emby) { refreshed = now }
        let written = RatingsRefreshPlan.writeBack(saved: saved, refreshed: refreshed)
        guard let save = MetadataEditorAPI.save(itemId: id, item: written),
              await ItemAdminService.send(save, emby: emby, action: "save the ratings") == nil else {
            DebugLog.write("ratings refresh: couldn't write an item back")
            return nil
        }
        if let check = await read(id, emby: emby) {
            let diff = RatingsRefreshPlan.mismatches(saved: saved, check: check)
            if !diff.isEmpty { DebugLog.write("ratings refresh: kept fields differ after write-back: \(diff.joined(separator: ","))") }
        }
        return RatingsRefreshPlan.ratingsChanged(saved: saved, written: written)
    }

    /// Beta 6: the same ratings-only refresh for every movie of ONE library, right after its metadata order changed
    /// (Manage server → Libraries → Options…). Three at a time; `stopped` is checked between batches.
    static func refreshLibrary(_ libraryId: String, emby: Emby, progress: @escaping @MainActor (Int, Int) -> Void,
                               stopped: @escaping @MainActor () -> Bool) async -> (done: Int, changed: Int, total: Int)? {
        let server = emby.server
        let q = ["Recursive": "true", "IncludeItemTypes": "Movie", "ParentId": libraryId, "Fields": "DateCreated"]
        guard let list: ItemList = try? await emby.get("/Users/\(emby.userId)/Items", q) else { return nil }
        let ids = list.Items.map(\.Id)
        var done = 0, changed = 0, seen = 0
        progress(0, ids.count)
        for batch in RatingsRefreshPlan.batches(ids) {
            if stopped() || emby.server != server { break }
            let results = await withTaskGroup(of: Bool?.self) { group -> [Bool?] in
                for id in batch { group.addTask { await one(id, server: server, emby: emby) } }
                var out: [Bool?] = []
                for await r in group { out.append(r) }
                return out
            }
            for r in results { seen += 1; if let r { done += 1; if r { changed += 1 } } }
            progress(seen, ids.count)
        }
        DebugLog.write("library ratings refresh: \(done) films, \(changed) changed")
        return (done, changed, ids.count)
    }
}

/// The one running library ratings refresh (survives closing the options window; a toast reports the end).
@MainActor
final class LibraryRatingsRun: ObservableObject {
    static let shared = LibraryRatingsRun()
    @Published private(set) var libraryId: String?
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    private var stopFlag = false

    var running: Bool { libraryId != nil }

    func start(libraryId: String, name: String, emby: Emby) {
        guard self.libraryId == nil else { return }
        self.libraryId = libraryId; done = 0; total = 0; stopFlag = false
        Task { @MainActor in
            let r = await RatingsRefreshService.refreshLibrary(libraryId, emby: emby,
                                                               progress: { [weak self] d, t in self?.done = d; self?.total = t },
                                                               stopped: { [weak self] in self?.stopFlag ?? true })
            let stopped = stopFlag
            self.libraryId = nil
            if let r {
                let n = r.changed == 1 ? "1 movie" : "\(r.changed) movies"
                emby.toast = Emby.Toast(text: "Ratings of \u{201C}\(name)\u{201D}\(stopped ? " (stopped)" : ""): \(n) changed",
                                        icon: "star.circle.fill")
            } else {
                emby.toast = Emby.Toast(text: "Couldn't list the movies of \u{201C}\(name)\u{201D}.", icon: "exclamationmark.triangle.fill")
            }
        }
    }

    func stop() { stopFlag = true }
}

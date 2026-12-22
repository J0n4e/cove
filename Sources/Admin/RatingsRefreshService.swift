import Foundation

/// Weekly ratings refresh (RatingsRefreshPlan holds the rules): admins only, once a week per server, the movies added
/// in the last 60 days get `POST /Items/{id}/Refresh` (metadata only, nothing replaced), three at a time, never
/// while something plays. With ReplaceAllMetadata=false a Jellyfin server may keep an existing rating.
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
        var sent = 0
        for batch in RatingsRefreshPlan.batches(ids) {
            if emby.playing != nil || emby.server != server { break }
            for id in batch {
                let req = ItemAdminAPI.Request(method: "POST", path: RatingsRefreshPlan.path(itemId: id))
                if await ItemAdminService.send(req, emby: emby, action: "refresh ratings") == nil { sent += 1 }
            }
            try? await Task.sleep(for: .seconds(2))
        }
        DebugLog.write("ratings refresh: \(sent) films")
    }
}

import Foundation
import os

extension Emby {
    // MARK: Watched / favorites / play

    /// The server took a watched / unwatched mark on a whole show or season: its episodes follow it here too, and
    /// their saved positions go (the server clears them), so old ticks or a Resume ring can't outlive the mark.
    func notePlayed(_ ids: [String], _ v: Bool) {
        guard !ids.isEmpty else { return }
        var p = played
        for i in ids { p[i] = v; positions[i] = 0 }
        played = p
    }

    func isPlayed(_ it: Item) -> Bool {
        if let p = played[it.id] { return p }
        // Collections: the server often doesn't keep a BoxSet's own Played; its unwatched count tells
        if it.isBox, let d = CollectionWatched.fromUserData(it) { return d }
        return it.UserData?.Played ?? false
    }
    /// A position Cove knows better than the item's UserData: this session's, else one Cove saved earlier (kept
    /// across launches) when the server has none, e.g. stopped below Emby's min resume % (owner: "it forgot my
    /// progress"). Nil: use the server's.
    func knownPosition(_ it: Item) -> Double? {
        if let p = positions[it.id] { return p }
        guard (it.UserData?.PlaybackPositionTicks ?? 0) == 0 else { return nil }
        return LocalResume.position(server: server, user: userId, id: it.id)
    }

    /// Where to resume an item from, in seconds (0 = start). Ignores the first 30 s.
    /// A saved position wins even if the item is marked watched (e.g. re-watching a movie);
    /// finishing an item or marking it watched in the app clears the position.
    func resumeAt(_ it: Item) -> Double {
        let t = knownPosition(it) ?? Double(it.UserData?.PlaybackPositionTicks ?? 0) / 10_000_000
        return t > 30 ? t : 0
    }

    /// Whether the card shows the Resume ring: exactly the Resume button's rule — a saved position (past the first
    /// 30 s), even when the item is also marked watched (re-watching), and not finished (owner).
    func showsResume(_ it: Item) -> Bool {
        let f = progressFraction(it)
        return resumeAt(it) > 0 && f > 0 && f < 1
    }

    /// How far into an item you got (0...1) for the progress line and Resume ring: a position saved in this
    /// session (a playback just stopped) wins over the item's own UserData, which is only as new as its last load.
    func progressFraction(_ it: Item) -> Double {
        // The server's own position counts too when it sent no percentage, as Continue Watching does (owner)
        Self.progressFraction(position: knownPosition(it), runtimeTicks: it.RunTimeTicks,
                              playedPercentage: it.UserData?.PlayedPercentage,
                              serverPositionTicks: it.UserData?.PlaybackPositionTicks)
    }

    /// Where you stopped, in ticks (for “42m left”), with the same session-first rule.
    func positionTicks(_ it: Item) -> Int64 {
        if let p = knownPosition(it) { return Int64(max(0, p) * 10_000_000) }
        return it.UserData?.PlaybackPositionTicks ?? 0
    }

    nonisolated static func progressFraction(position: Double?, runtimeTicks: Int64?, playedPercentage: Double?,
                                             serverPositionTicks: Int64? = nil) -> Double {
        if let position {
            guard position > 0, let rt = runtimeTicks, rt > 0 else { return 0 }
            return min(1, max(0, position * 10_000_000 / Double(rt)))
        }
        // Always our own maths from the saved position and the length (as Resume and Continue Watching);
        // the server's percentage only when the length is unknown (owner)
        if let rt = runtimeTicks, rt > 0 {
            if let t = serverPositionTicks { return min(1, max(0, Double(max(0, t)) / Double(rt))) }
            return min(1, max(0, (playedPercentage ?? 0) / 100))
        }
        return min(1, max(0, (playedPercentage ?? 0) / 100))
    }

    /// Next episode to watch for a series (in progress or first unwatched), as the server sees it.
    func nextUp(_ seriesId: String) async -> Item? {
        let r: ItemList? = try? await get("/Shows/NextUp", ["SeriesId": seriesId, "UserId": userId, "Fields": "Overview", "Limit": "1"])
        return r?.Items.first
    }

    func isFav(_ it: Item) -> Bool { faved[it.id] ?? it.UserData?.IsFavorite ?? false }

    func send(_ method: String, _ path: String, on s: PlaySession? = nil) async {
        await sendChecked(method, path, on: s)
    }
    /// As `send`, but reports whether the server accepted it (HTTP 2xx). v1.19.0: the poster badges roll back on false.
    @discardableResult
    func sendChecked(_ method: String, _ path: String, on s: PlaySession? = nil) async -> Bool {
        guard let url = URL(string: (s?.server ?? server) + path) else { return false }
        var r = URLRequest(url: url)
        r.httpMethod = method
        authorize(&r, token: s?.token)
        guard let res = try? await Net.session.data(for: r) else { return false }
        return BadgeRollback.accepted((res.1 as? HTTPURLResponse)?.statusCode)
    }
    /// `children`: episodes shown under this season or show. The server marks them itself; this updates their
    /// ticks and the unwatched count on screen right away.
    /// `name`: when given (a click, not the player finishing), a toast confirms the change.
    func setPlayed(_ id: String, _ v: Bool, children: [Item] = [], name: String? = nil) async {
        await setPlayedChecked(id, v, children: children, name: name, rollback: false)
    }
    /// setPlayed that reports the server's answer. With `rollback` (the badges), a refusal or no answer puts the
    /// ticks back as they were and shows "Couldn't update — try again".
    @discardableResult
    func setPlayedChecked(_ id: String, _ v: Bool, children: [Item] = [], name: String? = nil, rollback: Bool = true) async -> Bool {
        if let name { toast = Toast(text: "Marked \u{201C}\(name)\u{201D} as \(v ? "watched" : "unwatched")", icon: v ? "checkmark.circle.fill" : "circle") }
        let ids = [id] + children.map { $0.id }
        let before = ids.map { (played[$0], positions[$0]) }
        played[id] = v
        positions[id] = 0
        for c in children { played[c.id] = v; positions[c.id] = 0 }
        let ok = await sendChecked(v ? "POST" : "DELETE", "/Users/\(userId)/PlayedItems/\(id)")
        if !ok && rollback {
            for (i, k) in ids.enumerated() { played[k] = before[i].0; positions[k] = before[i].1 }
            toast = BadgeRollback.failureToast
            return false
        }
        // Pages showing this item (or its show/season) read their episodes, counts and Play target again
        if ok { NotificationCenter.default.post(name: .covePlayedChanged, object: nil, userInfo: ["id": id, "played": v]) }
        if name != nil { await Trakt.shared.setWatched(itemId: id, v, emby: self) }   // a click, not the player or a sync
        return ok
    }

    /// The movie or episode with one of these Trakt ids (imdb / tmdb / tvdb) in this library, for watched sync.
    func findByProviderIds(_ ids: [String: String], episode: Bool) async -> Item? {
        for (p, v) in ids.sorted(by: { $0.key < $1.key }) {
            let r: ItemList? = try? await get("/Users/\(userId)/Items", [
                "Recursive": "true", "IncludeItemTypes": episode ? "Episode" : "Movie",
                "AnyProviderIdEquals": "\(p).\(v)", "Fields": "ProviderIds", "Limit": "5"])
            // Servers that don't know the filter answer with everything: only take an item that really has the id
            if let it = r?.Items.first(where: { Trakt.ids($0.ProviderIds)[p] == v }) { return it }
        }
        return nil
    }
    /// `children`: a season's episodes. Favorites don't carry down on the server, so each episode is sent too.
    func setFav(_ id: String, _ v: Bool, children: [Item] = [], name: String? = nil) async {
        await setFavChecked(id, v, children: children, name: name, rollback: false)
    }
    /// setFav that reports the server's answer (for the item itself). With `rollback` (the badges), a refusal or no
    /// answer puts the hearts back as they were and shows "Couldn't update — try again".
    @discardableResult
    func setFavChecked(_ id: String, _ v: Bool, children: [Item] = [], name: String? = nil, rollback: Bool = true) async -> Bool {
        if let name { toast = Toast(text: v ? "Added \u{201C}\(name)\u{201D} to Favorites" : "Removed \u{201C}\(name)\u{201D} from Favorites", icon: v ? "heart.fill" : "heart.slash") }
        let ids = [id] + children.map { $0.id }
        let before = ids.map { faved[$0] }
        faved[id] = v
        for c in children { faved[c.id] = v }
        let ok = await sendChecked(v ? "POST" : "DELETE", "/Users/\(userId)/FavoriteItems/\(id)")
        if !ok && rollback {
            for (i, k) in ids.enumerated() { faved[k] = before[i] }
            toast = BadgeRollback.failureToast
            favRevision += 1
            return false
        }
        for c in children { await send(v ? "POST" : "DELETE", "/Users/\(userId)/FavoriteItems/\(c.id)") }
        favRevision += 1
        return ok
    }
}

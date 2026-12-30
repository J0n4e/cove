import Foundation

// ✕ on a title's progress line and on the thumbnails with a Resume ring: forgets where you stopped, in Cove and on the
// server. Watched mark, rating, favourite and history stay. The message offers Undo.

extension Notification.Name {
    /// A resume point was cleared; userInfo "id" (String).
    static let coveResumeCleared = Notification.Name("coveResumeCleared")
}

/// Calls `apply` (item id) after a resume point was cleared. Main actor only.
@MainActor
final class ResumeClearWatch {
    private let token = ObserverToken()
    init(_ apply: @escaping @MainActor @Sendable (String) -> Void) {
        token.token = NotificationCenter.default.addObserver(forName: .coveResumeCleared, object: nil, queue: .main) { n in
            let id = n.userInfo?["id"] as? String ?? ""
            MainActor.assumeIsolated { apply(id) }
        }
    }
}

enum ClearResume {
    /// Jellyfin changes only what it is sent. Emby takes the body as the whole record and would drop the watched mark,
    /// so there the item's own UserData goes back with the new position. nil: Emby's record is missing, so don't send.
    static func body(isJellyfin: Bool, record: [String: Any]?, ticks: Int64) -> [String: Any]? {
        if isJellyfin { return ["PlaybackPositionTicks": ticks] }
        guard var b = record, b["Played"] != nil else { return nil }
        b["PlaybackPositionTicks"] = ticks
        b["PlayedPercentage"] = nil
        return b
    }

    static func path(isJellyfin: Bool, userId: String, itemId: String) -> String {
        let (u, i) = (ItemAdminAPI.p(userId), ItemAdminAPI.p(itemId))
        return isJellyfin ? "/UserItems/\(i)/UserData?userId=\(u)" : "/Users/\(u)/Items/\(i)/UserData"
    }

    /// Continue Watching without the title; an emptied row goes away. nil: it wasn't there.
    static func removing(_ id: String, from rows: [Row]) -> [Row]? {
        guard let i = rows.firstIndex(where: { $0.feed == .resume }), rows[i].items.contains(where: { $0.id == id }) else { return nil }
        var out = rows
        out[i].items.removeAll { $0.id == id }
        if out[i].items.isEmpty { out.remove(at: i) }
        return out
    }
}

extension Emby {
    func clearResume(_ it: Item) {
        let id = it.id, seconds = resumeAt(it)
        guard seconds > 0 else { return }
        let (address, user) = (server, userId)
        setLocalPosition(id, 0)
        NotificationCenter.default.post(name: .coveResumeCleared, object: nil, userInfo: ["id": id])
        Task { @MainActor in
            let ok = await sendPosition(id, 0)
            guard server == address, userId == user else { return }
            guard ok else {
                restoreResume(id, seconds)
                toast = BadgeRollback.failureToast
                return
            }
            toast = Toast(text: "Resume point cleared", icon: "xmark.circle", undo: ToastUndo { [weak self] in
                guard let self, self.server == address, self.userId == user else { return }
                self.restoreResume(id, seconds)
                Task { @MainActor in
                    if await !self.sendPosition(id, seconds) { self.toast = BadgeRollback.failureToast }
                }
            })
        }
    }

    private func setLocalPosition(_ id: String, _ seconds: Double) {
        positions[id] = seconds
        LocalResume.record(server: server, user: userId, id: id, seconds: seconds)
    }

    /// Back as it was; Home and the pages read their lists again, as after a stop.
    private func restoreResume(_ id: String, _ seconds: Double) {
        setLocalPosition(id, seconds)
        NotificationCenter.default.post(name: .covePlaybackStopped, object: nil, userInfo: ["id": id, "finished": false])
    }

    private func sendPosition(_ id: String, _ seconds: Double) async -> Bool {
        var record: [String: Any]?
        if !isJellyfin {
            let (d, _) = await adminCall("GET", "/Users/\(ItemAdminAPI.p(userId))/Items/\(ItemAdminAPI.p(id))")
            record = d.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["UserData"] as? [String: Any]
        }
        guard let b = ClearResume.body(isJellyfin: isJellyfin, record: record, ticks: Int64(max(0, seconds) * 10_000_000)),
              let data = try? JSONSerialization.data(withJSONObject: b) else { return false }
        let (_, status) = await adminCall("POST", ClearResume.path(isJellyfin: isJellyfin, userId: userId, itemId: id), body: data)
        return BadgeRollback.accepted(status)
    }
}

import Foundation

// ✕ Not interested on Discover: remembered per server and user, on this Mac only (Application Support/Cove/
// NotInterested.json, keyed "<server>|<user id>" with the server normalised like the nav order). Cleared for a
// server on sign-out and when the server is removed, like the other per-server stores. Nothing is sent to the server.

struct NotInterestedData: Codable, Equatable, Sendable {
    /// "<server>|<user>" → hidden item ids, oldest first.
    var byUser: [String: [String]] = [:]

    /// Most ids kept per user (the oldest are dropped first).
    static let limit = 2000

    nonisolated static func key(server: String, user: String) -> String { NavOrder.serverId(server) + "|" + user }

    func ids(server: String, user: String) -> Set<String> {
        Set(byUser[Self.key(server: server, user: user)] ?? [])
    }

    func adding(_ id: String, server: String, user: String) -> NotInterestedData {
        var d = self
        let k = Self.key(server: server, user: user)
        var list = (d.byUser[k] ?? []).filter { $0 != id }
        list.append(id)
        if list.count > Self.limit { list.removeFirst(list.count - Self.limit) }
        d.byUser[k] = list
        return d
    }

    func removing(_ id: String, server: String, user: String) -> NotInterestedData {
        var d = self
        let k = Self.key(server: server, user: user)
        let list = (d.byUser[k] ?? []).filter { $0 != id }
        d.byUser[k] = list.isEmpty ? nil : list
        return d
    }

    /// Drops every user's list for this server.
    func removingServer(_ server: String) -> NotInterestedData {
        var d = self
        let prefix = NavOrder.serverId(server) + "|"
        for k in d.byUser.keys where k.hasPrefix(prefix) { d.byUser[k] = nil }
        return d
    }
}

@MainActor
final class NotInterestedStore: ObservableObject {
    static let shared = NotInterestedStore()
    @Published private(set) var data: NotInterestedData
    let url: URL

    init(url: URL? = nil) {
        self.url = url ?? Self.defaultURL
        data = Self.load(from: self.url)
    }

    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Cove", isDirectory: true).appendingPathComponent("NotInterested.json")
    }

    nonisolated static func load(from url: URL) -> NotInterestedData {
        guard let d = try? Data(contentsOf: url) else { return NotInterestedData() }
        return (try? JSONDecoder().decode(NotInterestedData.self, from: d)) ?? NotInterestedData()
    }

    func ids(server: String, user: String) -> Set<String> { data.ids(server: server, user: user) }

    func hide(_ id: String, server: String, user: String) { set(data.adding(id, server: server, user: user)) }
    func unhide(_ id: String, server: String, user: String) { set(data.removing(id, server: server, user: user)) }
    func removeServer(_ server: String) {
        let n = data.removingServer(server)
        if n != data { set(n) }
    }

    private func set(_ n: NotInterestedData) {
        data = n
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        if let d = try? e.encode(n) { try? d.write(to: url, options: .atomic) }
    }
}

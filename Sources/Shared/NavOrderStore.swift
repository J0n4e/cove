import Foundation
import Combine

// Settings → Home & Libraries' order (libraries, Favorites/Activity, saved views) is kept PER SERVER, under
// "navOrder.<server>" where <server> is the server address lowercased without trailing "/" (the same identity
// SavedServer.id and SavedViewMatch.sameServer use). Before this the order was one global "navOrder" string shared
// by every server: sections are anchored after the library above them, and Emby and Jellyfin library ids differ,
// so on the other server the anchor was missing and Activity/Favorites jumped to the top or the end.
//
// Migration: the first launch with this code records which servers were known (saved list + active one) and which
// was active. The first time one of those servers' order is read with its libraries loaded, its key is seeded from
// the legacy string: the active server keeps exactly the order it showed; on the others, a section placed after a
// library of another server falls back to its usual place (Favorites first, Activity last). A server added later is
// seeded from the active server's sections that sit at the top; the rest take their usual place.
// The legacy "navOrder" key is left untouched (rollback); NavOrder.moveActivityLastOnce only ever edits it.

extension NavOrder {
    static let serverPrefix = "navOrder."
    static let migratedFlag = "navOrderPerServer1"
    static let legacyServersKey = "navOrderLegacyServers"
    static let legacyActiveKey = "navOrderLegacyActive"
    static let lastServerKey = "navOrderLastServer"

    /// Stable identity of a server: its address lowercased, trimmed, no trailing slashes.
    static func serverId(_ server: String) -> String {
        var t = server.trimmingCharacters(in: .whitespaces).lowercased()
        while t.hasSuffix("/") { t.removeLast() }
        return t
    }

    static func serverKey(_ server: String) -> String { serverPrefix + serverId(server) }

    private static func split(_ s: String) -> [String] { s.split(separator: ",").map(String.init) }
    private static func isLib(_ id: String) -> Bool { !sections.contains(id) && SavedViewNav.viewId(id) == nil }

    /// Once per Mac: remember which servers the legacy order belonged to and which one was showing it.
    static func recordLegacyOnce(_ d: UserDefaults = .standard) {
        guard !d.bool(forKey: migratedFlag) else { return }
        d.set(true, forKey: migratedFlag)
        guard let legacy = d.string(forKey: key), !legacy.isEmpty else { return }
        var ids: [String] = []
        if let data = d.data(forKey: ServerStore.listKey), let list = try? JSONDecoder().decode([SavedServer].self, from: data) {
            ids = list.map { serverId($0.url) }
        }
        let active = serverId(d.string(forKey: "server") ?? "")
        if !active.isEmpty, !ids.contains(active) { ids.append(active) }
        d.set(ids, forKey: legacyServersKey)
        d.set(active, forKey: legacyActiveKey)
    }

    /// The legacy order for one server. Other servers' library ids are dropped (they never affected this server).
    /// `visible` true (the server that was showing it) keeps every section where it was shown; otherwise a section
    /// that followed only another server's libraries is dropped, so it takes its usual place.
    static func seed(legacy: String, libIds: [String], visible: Bool) -> String {
        var out: [String] = [], sawOwn = false, sawForeign = false
        for id in split(legacy) {
            if sections.contains(id) {
                if visible || sawOwn || !sawForeign { out.append(id) }
            } else if libIds.contains(id) {
                sawOwn = true; out.append(id)
            } else if SavedViewNav.viewId(id) != nil {
                out.append(id)
            } else {
                sawForeign = true
            }
        }
        return out.joined(separator: ",")
    }

    /// A new server: the active server's sections that sit above every library stay on top; the others take
    /// their usual place (Favorites first, Activity last).
    static func seed(fromActive active: String) -> String {
        split(active).prefix { !isLib($0) }.filter { sections.contains($0) }.joined(separator: ",")
    }

    /// The order for this server, seeding its key the first time (only once its libraries are known).
    static func stored(server: String, libIds: [String], defaults d: UserDefaults = .standard) -> String {
        let sid = serverId(server)
        guard !sid.isEmpty else { return d.string(forKey: key) ?? "" }
        let k = serverKey(server)
        if let s = d.string(forKey: k) {
            if d.string(forKey: lastServerKey) != sid { d.set(sid, forKey: lastServerKey) }
            return s
        }
        let legacy = d.string(forKey: key) ?? ""
        let known = d.stringArray(forKey: legacyServersKey) ?? []
        let migrate = !legacy.isEmpty && known.contains(sid)
        let value: String
        if migrate {
            value = seed(legacy: legacy, libIds: libIds, visible: d.string(forKey: legacyActiveKey) == sid)
        } else {
            let last = d.string(forKey: lastServerKey).flatMap { d.string(forKey: serverPrefix + $0) } ?? ""
            value = seed(fromActive: last)
        }
        guard !libIds.isEmpty else { return value }   // libraries not loaded yet: don't persist a guess
        d.set(value, forKey: k)
        d.set(sid, forKey: lastServerKey)
        log(server, value, migrate ? "migrated" : "seeded")
        return value
    }

    static func save(_ order: String, server: String, defaults d: UserDefaults = .standard) {
        let sid = serverId(server)
        guard !sid.isEmpty else { return }
        d.set(order, forKey: serverKey(server))
        d.set(sid, forKey: lastServerKey)
        log(server, order, "saved")
    }

    /// Removes an entry (a deleted saved view) from every server's order and the legacy one.
    static func removeEverywhere(_ id: String, defaults d: UserDefaults = .standard) {
        let keys = d.dictionaryRepresentation().keys.filter { $0 == key || $0.hasPrefix(serverPrefix) }
        for k in keys {
            guard let s = d.string(forKey: k) else { continue }
            let kept = split(s).filter { $0 != id }
            if kept.count != split(s).count { d.set(kept.joined(separator: ","), forKey: k) }
        }
    }

    private static func log(_ server: String, _ order: String, _ what: String) {
        let host = URL(string: server)?.host ?? serverId(server)
        DebugLog.write("nav order: server \(host) (\(split(order).count) entries, \(what))")
    }
}

/// The one place views read and write the nav order. Views read `order(server:libIds:)` with the ACTIVE server
/// (they already observe `Emby.server`, so a switch re-renders them); `save` notifies every observer.
@MainActor
final class NavOrderStore: ObservableObject {
    static let shared = NavOrderStore()
    let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func order(server: String, libIds: [String]) -> String {
        NavOrder.stored(server: server, libIds: libIds, defaults: defaults)
    }

    func save(_ order: String, server: String) {
        objectWillChange.send()
        NavOrder.save(order, server: server, defaults: defaults)
    }
}

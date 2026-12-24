import CryptoKit
import Foundation

/// The last list of every library and of Home, saved on this Mac, so a page opened before shows it at once while the
/// server is asked again (LibraryModel, HomeModel). One JSON file per server, user and list, in
/// ~/Library/Caches/<app>/Lists/<server>/<user>/; the names are hashes, and each file repeats its full key, which is
/// checked on reading. The files hold what the server sent about the titles: no token, no key.
final class SavedLists: Sendable {
    static let shared = SavedLists()

    struct Account: Equatable, Hashable, Sendable {
        let server: String, user: String
        /// Nil without a server or a signed-in user: nothing is read or saved then
        init?(server: String, user: String) {
            guard !server.isEmpty, !user.isEmpty else { return nil }
            self.server = server.lowercased(); self.user = user
        }
    }

    struct Key: Equatable, Hashable, Sendable {
        let account: Account
        let list: String
        var text: String { account.server + "|" + account.user + "|" + list }
    }

    struct SavedRow: Codable, Sendable {
        var title: String
        var feed: String?
        var libId: String?
        var items: [Item]
    }

    struct Saved: Codable, Sendable {
        var version = SavedLists.version
        var key: String
        /// When the server was asked for it
        var asked: Date
        /// The server's total (libraries)
        var total: Int
        var rows: [SavedRow]
        var items: [Item] { rows.first?.items ?? [] }
    }

    /// What was changed on this Mac after a list was saved: wins over the saved copy.
    struct Local: Codable, Equatable, Sendable {
        var played: Bool?
        var favorite: Bool?
        var seconds: Double?
        var at: Date
    }

    static let version = 1
    static let maxBytes = 50 * 1024 * 1024
    static let maxAge: TimeInterval = 30 * 86400
    static let maxLocal = 500

    let dir: URL
    /// Every read, write and delete in order: a clear is never followed by an older write
    private let queue = DispatchQueue(label: "eu.jonae.cove.savedlists", qos: .userInitiated)
    private let lastPrune = Locked<Date>(.distantPast)

    init(dir: URL? = nil) {
        self.dir = dir ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "eu.jonae.cove", isDirectory: true)
            .appendingPathComponent("Lists", isDirectory: true)
    }

    // MARK: Keys

    /// A library page's list. Nil for a random order, which is never saved.
    static func libraryKey(_ a: Account, lib: String, types: String, sort: String, desc: Bool, watch: String, genre: String,
                           letter: String, favorites: Bool, grouping: Bool, addedDays: Int) -> Key? {
        guard sort != "random" else { return nil }
        let parts = ["library", lib, types, sort, desc ? "down" : "up", watch, letter, favorites ? "favorites" : "",
                     grouping ? "grouped" : "", String(addedDays), genre]
        return Key(account: a, list: parts.joined(separator: "|"))
    }

    /// Home. `settings`: everything that decides which rows it has.
    static func homeKey(_ a: Account, settings: [String]) -> Key {
        Key(account: a, list: "home|" + hash(settings.joined(separator: "|")))
    }

    static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func folder(server: String) -> URL { dir.appendingPathComponent(Self.hash(server.lowercased()), isDirectory: true) }
    private func folder(_ a: Account) -> URL { folder(server: a.server).appendingPathComponent(Self.hash(a.user), isDirectory: true) }
    func file(_ k: Key) -> URL { folder(k.account).appendingPathComponent(Self.hash(k.text) + ".json") }
    private func localFile(_ a: Account) -> URL { folder(a).appendingPathComponent("local.json") }

    // MARK: Read, write

    /// The saved list with this Mac's later changes applied; nil: none, too old, or not this key's.
    func read(_ k: Key, now: Date = Date()) async -> Saved? {
        await withCheckedContinuation { c in queue.async { c.resume(returning: self.load(k, now: now)) } }
    }

    func write(_ k: Key, rows: [SavedRow], total: Int, asked: Date) {
        queue.async {
            let s = Saved(key: k.text, asked: asked, total: total, rows: rows)
            guard let d = try? JSONEncoder().encode(s) else { return }
            self.put(d, self.file(k))
            self.pruneIfDue()
        }
    }

    /// Waits until everything asked for so far is done (tests).
    func settle() async { await withCheckedContinuation { c in queue.async { c.resume() } } }

    private func put(_ d: Data, _ f: URL) {
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: f, options: .atomic)
    }

    private func load(_ k: Key, now: Date) -> Saved? {
        guard let d = try? Data(contentsOf: file(k)), var s = try? JSONDecoder().decode(Saved.self, from: d),
              s.version == Self.version, s.key == k.text, now.timeIntervalSince(s.asked) < Self.maxAge else { return nil }
        let changes = locals(k.account)
        if !changes.isEmpty {
            for i in s.rows.indices { s.rows[i].items = Self.applying(changes, to: s.rows[i].items, asked: s.asked) }
        }
        return s
    }

    // MARK: Local changes

    private func locals(_ a: Account) -> [String: Local] {
        guard let d = try? Data(contentsOf: localFile(a)) else { return [:] }
        return (try? JSONDecoder().decode([String: Local].self, from: d)) ?? [:]
    }

    /// Watched, favourite or position changed on this Mac: kept for lists saved before now.
    func note(_ a: Account?, played: [String: Bool] = [:], favorite: [String: Bool] = [:], seconds: [String: Double] = [:],
              at: Date = Date()) {
        guard let a, !(played.isEmpty && favorite.isEmpty && seconds.isEmpty) else { return }
        queue.async {
            var all = self.locals(a)
            func set(_ id: String, _ f: (inout Local) -> Void) { var l = all[id] ?? Local(at: at); f(&l); l.at = at; all[id] = l }
            for (id, v) in played { set(id) { $0.played = v } }
            for (id, v) in favorite { set(id) { $0.favorite = v } }
            for (id, v) in seconds { set(id) { $0.seconds = v } }
            if all.count > Self.maxLocal {
                all = Dictionary(uniqueKeysWithValues: all.sorted { $0.value.at > $1.value.at }.prefix(Self.maxLocal).map { ($0.key, $0.value) })
            }
            if let d = try? JSONEncoder().encode(all) { self.put(d, self.localFile(a)) }
        }
    }

    /// What differs between two states of one of Emby's session maps. An emptied map is a new session, not a change.
    static func changed<V: Equatable>(_ old: [String: V], _ new: [String: V]) -> [String: V] {
        new.isEmpty ? [:] : new.filter { old[$0.key] != $0.value }
    }

    /// Items as this Mac left them, where it changed them after the list was asked for.
    static func applying(_ changes: [String: Local], to items: [Item], asked: Date) -> [Item] {
        items.map { it in
            guard let c = changes[it.Id], c.at > asked else { return it }
            let u = it.UserData
            var out = it
            out.UserData = Item.UD(Played: c.played ?? u?.Played, IsFavorite: c.favorite ?? u?.IsFavorite,
                                   PlayedPercentage: c.seconds == nil ? u?.PlayedPercentage : nil,
                                   UnplayedItemCount: c.played == nil ? u?.UnplayedItemCount : nil,
                                   PlaybackPositionTicks: c.seconds.map { Int64(max(0, $0) * 10_000_000) } ?? u?.PlaybackPositionTicks,
                                   LastPlayedDate: u?.LastPlayedDate)
            return out
        }
    }

    // MARK: Size, clear

    private func files() -> [(url: URL, size: Int, date: Date)] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey, .contentModificationDateKey]
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: Array(keys)) else { return [] }
        return en.compactMap { x in
            guard let u = x as? URL, let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true else { return nil }
            return (u, v.totalFileAllocatedSize ?? v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }
    }

    func totalBytes() -> Int { files().reduce(0) { $0 + $1.size } }

    func clear() { queue.sync { try? FileManager.default.removeItem(at: dir) } }

    /// Everything saved from this server, for all its users (sign out, server removed).
    func removeServer(_ server: String) { queue.sync { try? FileManager.default.removeItem(at: folder(server: server)) } }

    private func pruneIfDue() {
        let go = lastPrune.withLock { last -> Bool in
            guard Date().timeIntervalSince(last) > 60 else { return false }
            last = Date(); return true
        }
        if go { prune() }
    }

    /// Too old goes, then the ones refreshed longest ago until the rest fits.
    func prune(maxBytes: Int = SavedLists.maxBytes, maxAge: TimeInterval = SavedLists.maxAge, now: Date = Date()) {
        let all = files()
        let drop = Self.toPrune(all.map { ($0.size, $0.date) }, maxBytes: maxBytes, maxAge: maxAge, now: now)
        for i in drop { try? FileManager.default.removeItem(at: all[i].url) }
    }

    static func toPrune(_ files: [(size: Int, date: Date)], maxBytes: Int, maxAge: TimeInterval, now: Date) -> [Int] {
        var drop: [Int] = [], total = 0
        for i in files.indices.sorted(by: { files[$0].date > files[$1].date }) {
            total += files[i].size
            if now.timeIntervalSince(files[i].date) > maxAge || total > maxBytes { drop.append(i) }
        }
        return drop
    }
}

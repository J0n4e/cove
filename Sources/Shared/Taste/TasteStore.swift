import Foundation

/// What Cove keeps on this Mac for one server + user: the profile and the metadata cache it was built from, so a
/// refresh only asks the server about titles it hasn't seen yet. Lives in
/// ~/Library/Application Support/Cove/Taste/<key>.json — NOT in UserDefaults, so the settings export never
/// carries it. Switching server or user switches the file.
struct TasteStoreFile: Codable, Equatable, Sendable {
    var version = TasteStoreFile.currentVersion
    var profile = HomeTasteProfile()
    /// Movie / series id → facts (bounded, newest kept).
    var facts: [String: TasteFacts] = [:]
    /// Movie id → collection (box set) id, and when that map was last read.
    var collections: [String: String] = [:]
    var collectionsRead: Date? = nil
    var built: Date? = nil

    static let currentVersion = 1
    static let maxFacts = 6000
    /// The collection map is read again after this long.
    static let collectionsMaxAge: TimeInterval = 7 * 86_400

    /// Drops facts beyond `maxFacts`, keeping the ones the profile uses (seen titles) first.
    mutating func trim(keep: Set<String>) {
        guard facts.count > Self.maxFacts else { return }
        let extra = facts.keys.filter { !keep.contains($0) }.sorted()
        for k in extra.prefix(facts.count - Self.maxFacts) { facts[k] = nil }
    }
}

final class TasteStore: @unchecked Sendable {
    static let shared = TasteStore(directory: TasteStore.defaultDirectory)
    let directory: URL
    private let lock = NSLock()

    init(directory: URL) { self.directory = directory }

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Cove", isDirectory: true).appendingPathComponent("Taste", isDirectory: true)
    }

    /// One server + user (the server address in lower case, so http/case variants don't split the profile).
    nonisolated static func key(server: String, userId: String) -> String { server.lowercased() + "|" + userId.lowercased() }

    /// A file name safe for any server address (base64, "/" → "_").
    nonisolated static func fileName(_ key: String) -> String {
        Data(key.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_") + ".json"
    }

    func url(_ key: String) -> URL { directory.appendingPathComponent(Self.fileName(key)) }

    func load(_ key: String) -> TasteStoreFile {
        lock.lock(); defer { lock.unlock() }
        guard let d = try? Data(contentsOf: url(key)),
              let f = try? JSONDecoder().decode(TasteStoreFile.self, from: d), f.version == TasteStoreFile.currentVersion,
              f.profile.version == HomeTasteProfile.currentVersion else { return TasteStoreFile() }
        return f
    }

    func save(_ file: TasteStoreFile, key: String) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(file) { try? d.write(to: url(key), options: .atomic) }
    }

    /// Settings → Reset what Cove learned: this server + user starts from nothing.
    func reset(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url(key))
    }

    func exists(_ key: String) -> Bool { FileManager.default.fileExists(atPath: url(key).path) }
}

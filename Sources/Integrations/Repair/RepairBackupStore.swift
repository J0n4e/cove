import CryptoKit
import Foundation

// Subtitle Repair's backup: the ORIGINAL text of a repaired subtitle, kept on this Mac only
// (Application Support/Cove/SubtitleBackups/<hash>.json, readable only by you), so no extra file ever sits on
// the server. One backup per subtitle file (server + title + language + forced + HI); a second repair of the
// same file keeps the FIRST original. Undo uploads it back through Bazarr; "Repair looks good — delete backup"
// removes it. Tested in Tests/SubtitleRepairTests.swift with its own folder.

struct RepairBackup: Codable, Equatable, Sendable {
    var server: String
    var itemId: String
    var itemName: String
    var code2: String
    var forced: Bool
    var hi: Bool
    var fileName: String
    var created: Date
    var text: String
    /// How the saved repair added the diacritics ("Repaired with Gemini"). nil = an older backup or only
    /// Bazarr's fixes: the file then says plain "Repaired".
    var method: RepairMethod? = nil
    /// Server Repair (Jellyfin, no Bazarr): true = Undo re-uploads to the media server, not through Bazarr.
    var viaServer: Bool? = nil
    /// Server Repair: the repaired file's path on the server (Undo deletes it once the original is back).
    var serverPath: String? = nil

    var key: String { RepairBackupStore.key(server: server, itemId: itemId, code2: code2, forced: forced, hi: hi) }
    /// "Romanian HI" style label for the list.
    func label(_ languageName: String) -> String { languageName + (hi ? " HI" : "") + (forced ? " forced" : "") }
}

struct RepairBackupStore: Sendable {
    let dir: URL

    static let shared = RepairBackupStore(dir: {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Cove/SubtitleBackups", isDirectory: true)
    }())

    nonisolated static func key(server: String, itemId: String, code2: String, forced: Bool, hi: Bool) -> String {
        let s = [server.lowercased(), itemId, code2.lowercased(), forced ? "forced" : "", hi ? "hi" : ""].joined(separator: "|")
        return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func file(_ key: String) -> URL { dir.appendingPathComponent(key + ".json") }

    func load(_ key: String) -> RepairBackup? {
        guard let d = try? Data(contentsOf: file(key)) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(RepairBackup.self, from: d)
    }

    /// Keeps an existing backup of the same file (the oldest original wins). Returns false when nothing was written.
    @discardableResult
    func saveIfNew(_ b: RepairBackup) -> Bool {
        if load(b.key) != nil { return false }
        return write(b)
    }

    /// After a Save: the backup notes how this repair was done (the latest repair of the file).
    func setMethod(_ key: String, _ method: RepairMethod?) {
        guard var b = load(key), b.method != method else { return }
        b.method = method
        write(b)
    }

    /// Server Repair: after a Save the backup follows the NEW file (its path and name; the old file is deleted)
    /// and notes the method ("Repaired with Gemini · backup kept"). The key never contains a path, so Undo and
    /// the label keep working. path nil (new file not listed yet): the old path stays.
    func setServerResult(_ key: String, path: String?, method: RepairMethod?) {
        guard var b = load(key) else { return }
        if let path {
            b.serverPath = path
            b.fileName = SubtitleFilesAPI.fileName(path)
        }
        b.method = method
        write(b)
    }

    /// The server-repair backup for a file listed on the server (matched by its path), for the row badge.
    nonisolated static func serverBackup(for path: String, in backups: [RepairBackup]) -> RepairBackup? {
        backups.first { $0.viaServer == true && $0.serverPath?.lowercased() == path.lowercased() }
    }

    @discardableResult
    private func write(_ b: RepairBackup) -> Bool {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            let url = file(b.key)
            try enc.encode(b).write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            DebugLog.write("repair: backup could not be written (\((error as NSError).code))")
            return false
        }
    }

    func delete(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }

    func all() -> [RepairBackup] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { load($0.deletingPathExtension().lastPathComponent) }
            .sorted { $0.created < $1.created }
    }

    func forItem(server: String, itemId: String) -> [RepairBackup] {
        all().filter { $0.itemId == itemId && $0.server.lowercased() == server.lowercased() }
    }
}

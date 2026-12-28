import CryptoKit
import Foundation

/// The subtitle check: reads the Romanian files four at a time, waits while someone watches, and keeps the last result on
/// this Mac. It never changes a file. Goes on when the window closes; Stop ends it.
@MainActor
final class SubtitleCheckStore: ObservableObject {
    static let shared = SubtitleCheckStore()

    struct Saved: Codable, Equatable, Sendable {
        var date: Date
        var checked: Int
        var unread: Int
        var rows: [SubtitleCheckRow]
    }

    @Published private(set) var saved: Saved?
    @Published private(set) var found: [SubtitleCheckRow] = []
    @Published private(set) var running = false
    @Published private(set) var waiting = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var error: String?
    private var server = ""
    private var task: Task<Void, Never>?
    private var run = 0

    var rows: [SubtitleCheckRow] { running ? found : saved?.rows ?? [] }

    private static func file(_ server: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let name = SHA256.hash(data: Data(server.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        return base.appendingPathComponent("Cove/SubtitleCheck/\(name).json")
    }

    func open(_ emby: Emby) async {
        guard server != emby.server else { return }
        stop()
        server = emby.server; saved = nil; error = nil
        let (u, s) = (Self.file(server), server)
        let old = await Task.detached { (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } }.value
        if server == s, saved == nil { saved = old }
    }

    private func keep() {
        guard let s = saved else { return }
        let u = Self.file(server)
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(s).write(to: u, options: .atomic)
        }
    }

    func stop() {
        run += 1
        task?.cancel(); task = nil
        running = false; waiting = false
    }

    func start(_ emby: Emby) {
        guard !running else { return }
        run += 1
        let mine = run, address = emby.server
        server = address
        running = true; waiting = false; error = nil; found = []; done = 0; total = 0
        task = Task { @MainActor in
            @MainActor func live() -> Bool {
                guard !Task.isCancelled, run == mine else { return false }
                return emby.server == address
            }
            var files: [SubtitleCheckFile] = [], start = 0
            while true {
                let (d, st) = await emby.adminCall("GET", SubtitleCheck.listPath(userId: emby.userId, start: start))
                guard live() else { finish(mine, nil); return }
                guard st == 200, let d, let p = await Task.detached(operation: { SubtitleCheck.decode(d) }).value else {
                    finish(mine, "The server didn't send its list of titles. Try again in a minute."); return
                }
                files += p.files
                start += p.items
                if p.items == 0 || start >= p.total { break }
            }
            guard live() else { finish(mine, nil); return }
            total = files.count
            var unread = 0, i = 0
            while i < files.count {
                if i % 40 == 0 {
                    while live(), await Self.someoneWatches(emby) {
                        waiting = true
                        try? await Task.sleep(for: .seconds(30))
                    }
                    if run == mine { waiting = false }
                }
                guard live() else { finish(mine, nil); return }
                let part = Array(files[i..<min(i + 4, files.count)])
                let results = await Self.judge(part, emby)
                guard live() else { finish(mine, nil); return }
                for r in results { if r.read { if let row = r.row { found.append(row) } } else { unread += 1 } }
                i += part.count
                done = i
            }
            saved = Saved(date: Date(), checked: files.count - unread, unread: unread, rows: Self.sorted(found))
            DebugLog.write("subtitle check: \(files.count) files, \(found.count) with a problem, \(unread) not readable")
            keep()
            finish(mine, nil)
        }
    }

    private func finish(_ mine: Int, _ message: String?) {
        guard run == mine else { return }
        running = false; waiting = false; task = nil; error = message
    }

    /// After a repair, sync or delete in the title's window: only this title again.
    func recheck(_ itemId: String, _ emby: Emby) async {
        guard !running, server == emby.server, saved != nil else { return }
        let (d, st) = await emby.adminCall("GET", SubtitleFilesAPI.itemPath(itemId: itemId, userId: emby.userId))
        guard st == 200, let d, let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
        let results = await Self.judge(SubtitleCheck.files(o), emby)
        guard !running, server == emby.server, var s = saved, results.allSatisfy(\.read) else { return }
        s.rows = Self.sorted(s.rows.filter { $0.itemId != itemId } + results.compactMap(\.row))
        saved = s
        keep()
    }

    nonisolated static func sorted(_ r: [SubtitleCheckRow]) -> [SubtitleCheckRow] {
        let order = SubtitleProblem.allCases
        return r.sorted {
            let (a, b) = (order.firstIndex(of: $0.problem) ?? 0, order.firstIndex(of: $1.problem) ?? 0)
            return a != b ? a < b : $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    private static func someoneWatches(_ emby: Emby) async -> Bool {
        let (d, _) = await emby.adminCall("GET", "/Sessions")
        return (d.flatMap(ServerAdminSessions.activeStreams) ?? 0) > 0
    }

    struct Judged: Sendable { var read: Bool; var row: SubtitleCheckRow? }

    private static func request(_ f: SubtitleCheckFile, _ index: Int, _ emby: Emby) -> URLRequest? {
        guard let u = URL(string: Emby.subtitleStreamPath(server: emby.server, itemId: f.itemId, sourceId: f.sourceId, index: index, upTo: nil))
        else { return nil }
        var r = URLRequest(url: u, timeoutInterval: 60)
        emby.authorize(&r)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        return r
    }

    private static func judge(_ files: [SubtitleCheckFile], _ emby: Emby) async -> [Judged] {
        let jobs = files.map { f in (f, request(f, f.index, emby), f.otherIndex.flatMap { request(f, $0, emby) }) }
        return await withTaskGroup(of: Judged.self) { g in
            for (f, own, other) in jobs {
                g.addTask(priority: .utility) {
                    guard let own, let d = await read(own) else { return Judged(read: false, row: nil) }
                    var second: String?
                    if let other, let o = await read(other) { second = RepairEncoding.decode(o).text }
                    let p = SubtitleCheck.problem(RepairEncoding.decode(d), runtime: f.runtime, other: second)
                    return Judged(read: true, row: p.map { SubtitleCheckRow(itemId: f.itemId, title: f.title, fileName: f.fileName, problem: $0) })
                }
            }
            var out: [Judged] = []
            for await r in g { out.append(r) }
            return out
        }
    }

    nonisolated private static func read(_ r: URLRequest) async -> Data? {
        guard let (d, resp) = try? await Net.session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }
}

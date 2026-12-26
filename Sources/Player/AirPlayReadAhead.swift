import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Which video segments the AirPlay relay loads before the TV asks for them. One at a time over a fresh connection
/// was slower than the film with 4K originals (owner's log: 198 s of film delivered in 234 s).
struct AirPlayReadAheadPlan {
    /// Segments loaded beyond the one asked for. Well inside the distance at which Jellyfin starts a new encode.
    static let ahead = 5
    /// Downloads at the same time
    static let parallel = 3
    /// No further segment is started while this much is held
    static let maxBytes = 160 << 20

    private var lists: [[String]] = []
    private var place: [String: (list: Int, index: Int)] = [:]

    /// `ids`: a media playlist's relay ids in playing order. Playlists, subtitles and init files are left out.
    mutating func add(_ ids: [String]) {
        let seg = ids.filter { id in
            let e = id.lowercased().components(separatedBy: ".").last ?? ""
            return ["ts", "m4s", "mp4"].contains(e) && place[id] == nil
        }
        guard seg.count > 1 else { return }
        for (i, id) in seg.enumerated() { place[id] = (lists.count, i) }
        lists.append(seg)
    }

    /// The segment asked for and the ones after it; empty: not a known segment.
    func window(from id: String) -> [String] {
        guard let p = place[id] else { return [] }
        let l = lists[p.list]
        return Array(l[p.index..<min(l.count, p.index + 1 + Self.ahead)])
    }

    /// What to start now: in playing order, never more than `parallel` at once; the one asked for always counts.
    static func toStart(window: [String], known: Set<String>, running: Int, held: Int) -> [String] {
        var out: [String] = []
        for (i, id) in window.enumerated() where !known.contains(id) {
            if i > 0, running + out.count >= parallel || held >= maxBytes { break }
            out.append(id)
        }
        return out
    }
}

/// Loads segments ahead over one session whose connections stay open. Everything runs on the relay server's queue.
// @unchecked: all mutable state is touched only on `queue`
final class AirPlayReadAhead: @unchecked Sendable {
    struct Piece { let status: Int; let headers: [String: String]; let body: Data }

    private let queue: DispatchQueue
    private let plan: AirPlayReadAheadPlan
    private let request: (String) -> URLRequest?
    private let session: URLSession
    private var tasks: [String: URLSessionDataTask] = [:]
    private var pieces: [String: Piece] = [:]
    private var waiting: [String: [(Piece?) -> Void]] = [:]
    private var window: [String] = []
    private var stopped = false
    /// Which download belongs to a segment now
    private var turns: [String: Int] = [:]
    private var turn = 0

    /// `request(id)`: the server request behind a relay id.
    init(queue: DispatchQueue, plan: AirPlayReadAheadPlan, request: @escaping (String) -> URLRequest?) {
        self.queue = queue; self.plan = plan; self.request = request
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 30
        cfg.httpMaximumConnectionsPerHost = AirPlayReadAheadPlan.parallel + 1
        session = URLSession(configuration: cfg, delegate: SameHostRedirects(), delegateQueue: nil)
    }

    func covers(_ id: String) -> Bool { !stopped && !plan.window(from: id).isEmpty }

    /// `reply` runs on the queue: the whole segment, or nil when it couldn't be loaded (the caller streams it then).
    func get(_ id: String, reply: @escaping (Piece?) -> Void) {
        window = plan.window(from: id)
        let keep = Set(window)
        // Far from what is asked now (a jump): dropped, unless somebody still waits for it
        for (k, t) in tasks where !keep.contains(k) && waiting[k] == nil { t.cancel(); tasks[k] = nil }
        pieces = pieces.filter { keep.contains($0.key) }
        if let p = pieces[id] { reply(p) } else { waiting[id, default: []].append(reply) }
        fill()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        session.invalidateAndCancel()
        let w = waiting.values.flatMap { $0 }
        tasks = [:]; pieces = [:]; waiting = [:]; window = []
        for r in w { r(nil) }
    }

    private func fill() {
        guard !stopped else { return }
        let held = pieces.values.reduce(0) { $0 + $1.body.count }
        let known = Set(tasks.keys).union(pieces.keys)
        for id in AirPlayReadAheadPlan.toStart(window: window, known: known, running: tasks.count, held: held) { load(id) }
    }

    private func load(_ id: String) {
        guard let r = request(id) else { finish(id, nil); return }
        turn += 1
        let mine = turn
        turns[id] = mine
        let t = session.dataTask(with: r) { [weak self] data, resp, _ in
            var p: Piece?
            if let http = resp as? HTTPURLResponse, http.statusCode == 200, let data, !data.isEmpty {
                var h: [String: String] = [:]
                for (k, v) in http.allHeaderFields { if let k = k as? String, let v = v as? String { h[k] = v } }
                p = Piece(status: 200, headers: h, body: data)
            }
            let piece = p
            self?.queue.async { [weak self] in
                // A task dropped by a jump must not end a newer one for the same segment
                guard let self, self.tasks[id] != nil, self.turns[id] == mine else { return }
                self.finish(id, piece)
            }
        }
        tasks[id] = t
        t.resume()
    }

    private func finish(_ id: String, _ p: Piece?) {
        guard !stopped else { return }
        tasks[id] = nil; turns[id] = nil
        if let p, window.contains(id) { pieces[id] = p }
        let w = waiting.removeValue(forKey: id) ?? []
        for r in w { r(p) }
        // After a failure nothing new is started here: the next request does (no retry loop)
        if p != nil { fill() }
    }
}

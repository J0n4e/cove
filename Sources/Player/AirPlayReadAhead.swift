import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Which video segments the AirPlay relay loads before the TV asks for them, one after the other over connections that
/// stay open. Two at once halved the speed of the one the TV was waiting for (owner's log: 39 of 77 Mbps, film 64 Mbps).
struct AirPlayReadAheadPlan {
    /// Segments loaded beyond the one asked for. Well inside the distance at which Jellyfin starts a new encode.
    static let ahead = 5
    /// Downloads at the same time. One with no more than `nearlyDone` bytes left doesn't count: the next starts then, so
    /// the line is never idle in between.
    static let parallel = 1
    static let nearlyDone = 3 << 20
    /// Seconds after which a segment gets a log line
    static let slow: TimeInterval = 4
    /// Seconds without a single byte after which a download is taken for stuck and asked again on a new connection (the
    /// server had the segment ready, nothing came for 15 s and the TV gave up: owner's log), and how often.
    static let stuckAfter: TimeInterval = 4
    static let retries = 2
    /// No further segment is started while this much is held
    static let maxBytes = 256 << 20

    private var lists: [[String]] = []
    private var place: [String: (list: Int, index: Int)] = [:]

    /// `ids`: a media playlist's relay ids in playing order. Playlists and subtitles are left out. `initFile`: the
    /// playlist's EXT-X-MAP, known but with nothing loaded after it (it belongs to no place in the film).
    mutating func add(_ ids: [String], initFile: String? = nil) {
        if let initFile, place[initFile] == nil { place[initFile] = (lists.count, 0); lists.append([initFile]) }
        let seg = ids.filter { id in
            let e = id.lowercased().components(separatedBy: ".").last ?? ""
            return ["ts", "m4s", "mp4"].contains(e) && place[id] == nil
        }
        guard seg.count > 1 else { return }
        for (i, id) in seg.enumerated() { place[id] = (lists.count, i) }
        lists.append(seg)
    }

    /// The segment's number in its playlist (0 for the init file); nil: not known.
    func index(of id: String) -> Int? { place[id]?.index }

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

/// Loads segments ahead over one session whose connections stay open, and passes on what is there while the rest still
/// arrives: the TV drops a request that gets no byte for about 5 s (owner's log). Everything runs on the relay's queue.
// @unchecked: all mutable state is touched only on `queue` (the URLSession delegate queue too)
final class AirPlayReadAhead: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Event {
        case head(status: Int, headers: [String: String], length: Int?)
        case data(Data)
        case end
        /// `started`: the head was already passed on
        case failed(started: Bool)
    }

    private final class Load {
        let id: String
        var task: URLSessionDataTask?
        var status = 0
        var headers: [String: String]?
        var length: Int?
        var body = Data()
        var done = false
        var lastByte = Date()
        let started = Date()
        var nearlyDone = false
        var retries = 0
        /// The play session it was asked from (AirPlayServerJobs; nil: the stream's own)
        var playSession: String?
        /// Bytes of a repeated answer that are there already
        var skip = 0
        var readers: [(key: ObjectIdentifier, to: (Event) -> Void)] = []
        init(_ id: String) { self.id = id }
    }

    private let queue: DispatchQueue
    private let plan: AirPlayReadAheadPlan
    private let request: (String) -> URLRequest?
    private let log: (String) -> Void
    private let redirects = SameHostRedirects()
    private var session: URLSession?
    private var loads: [String: Load] = [:]
    private var byTask: [ObjectIdentifier: Load] = [:]
    private var window: [String] = []
    private var stopped = false
    /// The TV has asked for a segment at the start position (before that it may look at the film's beginning)
    private var reached = false
    private var jobs: AirPlayServerJobs?
    private let ended: ([String]) -> Void
    // The server's speed, for the log: bytes and seconds while something was loading
    private var finishedCount = 0, speedBytes = 0, busySeconds = 0.0
    private var busySince: Date?

    /// `request(id)`: the server request behind a relay id.
    /// `jobs`: every place in the film from its own encode (Jellyfin); `ended` gets the extra play sessions at the end.
    init(queue: DispatchQueue, plan: AirPlayReadAheadPlan, jobs: AirPlayServerJobs? = nil,
         ended: @escaping ([String]) -> Void = { _ in }, log: @escaping (String) -> Void = { _ in },
         request: @escaping (String) -> URLRequest?) {
        self.queue = queue; self.plan = plan; self.request = request; self.log = log
        self.jobs = jobs; self.ended = ended
        super.init()
        session = newSession()
    }

    private func newSession() -> URLSession {
        let q = OperationQueue()
        q.underlyingQueue = queue
        q.maxConcurrentOperationCount = 1
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 30
        cfg.httpMaximumConnectionsPerHost = 3
        return URLSession(configuration: cfg, delegate: self, delegateQueue: q)
    }

    /// Looks once a second whether a segment still gets bytes.
    private func watch(_ id: String, _ task: ObjectIdentifier) {
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.stopped, let l = self.byTask[task], l.id == id, !l.done else { return }
            let quiet = Date().timeIntervalSince(l.lastByte)
            guard quiet >= AirPlayReadAheadPlan.stuckAfter, l.retries < AirPlayReadAheadPlan.retries else { self.watch(id, task); return }
            self.askAgain(l, quiet: quiet)
        }
    }

    /// The same segment once more on a new connection; what already came is kept and skipped in the new answer.
    private func askAgain(_ l: Load, quiet: TimeInterval) {
        guard var r = request(l.id) else { return }
        // Nothing came at all: from another encode. A half segment is only continued from the same one.
        var how = "on a new connection"
        if l.body.isEmpty, l.headers == nil, let i = plan.index(of: l.id), let j = jobs?.replace(l.playSession, for: i) {
            l.playSession = j.session
            how = "from a new encode"
        }
        if let u = r.url { r.url = AirPlayServerJobs.link(u, session: l.playSession) }
        log("no data for \(String(format: "%.0f", quiet)) s (\(l.body.count) bytes there): asking again \(how)")
        if let t = l.task { byTask[ObjectIdentifier(t)] = nil; t.cancel() }
        session?.finishTasksAndInvalidate()   // others still loading on it may finish
        let fresh = newSession()
        session = fresh
        l.retries += 1
        l.skip = l.body.count
        l.lastByte = Date()
        let t = fresh.dataTask(with: r)
        l.task = t
        byTask[ObjectIdentifier(t)] = l
        t.resume()
        watch(l.id, ObjectIdentifier(t))
    }

    func covers(_ id: String) -> Bool { !stopped && !plan.window(from: id).isEmpty }

    /// Everything of the segment that is there already, then the rest as it arrives.
    func get(_ id: String, key: ObjectIdentifier, to: @escaping (Event) -> Void) {
        if !reached, let s = jobs?.jobs.first?.start, let i = plan.index(of: id), i < s {
            // A look at the beginning before playback starts: only this one, and what is loaded for the start stays
            if loads[id] == nil { begin(id); noteBusy() }
            answer(id, key, to)
            return
        }
        reached = true
        window = plan.window(from: id)
        let keep = Set(window)
        // Far from what is asked now (a jump): dropped, unless somebody still reads it
        for (k, l) in loads where !keep.contains(k) && l.readers.isEmpty { forget(l) }
        fill()
        answer(id, key, to)
    }

    private func answer(_ id: String, _ key: ObjectIdentifier, _ to: @escaping (Event) -> Void) {
        guard let l = loads[id] else { to(.failed(started: false)); return }
        if let h = l.headers { to(.head(status: l.status, headers: h, length: l.length)) }
        if !l.body.isEmpty { to(.data(l.body)) }
        if l.done { to(.end) } else { l.readers.append((key, to)) }
    }

    /// The TV gave up on this request. The download goes on: it asks for the same segment again.
    /// Except a look at the beginning: it would only take the line away.
    func drop(_ key: ObjectIdentifier) {
        for l in loads.values where l.readers.contains(where: { $0.key == key }) {
            l.readers.removeAll { $0.key == key }
            if l.readers.isEmpty, !l.done, !window.contains(l.id) { forget(l); fill() }
        }
    }

    /// Loads from the start position on before the TV asks.
    func warm(_ id: String) { window = plan.window(from: id); fill() }

    /// Segments from the start position on that are complete, in a row.
    var ready: Int { window.prefix { loads[$0]?.done == true }.count }

    func stop() {
        guard !stopped else { return }
        stopped = true
        for l in loads.values where !l.done { l.task?.cancel() }
        session?.invalidateAndCancel(); session = nil
        loads = [:]; byTask = [:]; window = []
        if let x = jobs?.extra, !x.isEmpty { ended(x) }
    }

    private func forget(_ l: Load) {
        if let t = l.task { byTask[ObjectIdentifier(t)] = nil; if !l.done { t.cancel() } }
        loads[l.id] = nil
        noteBusy()
    }

    private func fill() {
        guard !stopped else { return }
        let held = loads.values.reduce(0) { $0 + $1.body.count }
        let running = loads.values.filter { !$0.done && !$0.nearlyDone }.count
        for id in AirPlayReadAheadPlan.toStart(window: window, known: Set(loads.keys), running: running, held: held) { begin(id) }
        noteBusy()
    }

    private func begin(_ id: String) {
        guard var r = request(id) else { return }
        let known = jobs?.jobs.count
        let ps = plan.index(of: id).flatMap { jobs?.job(for: $0).session }
        if let i = plan.index(of: id), let n = jobs?.jobs.count, n != known { log("segment \(i) of the film from an encode of its own") }
        if let u = r.url { r.url = AirPlayServerJobs.link(u, session: ps) }
        guard let t = session?.dataTask(with: r) else { return }
        let l = Load(id)
        l.playSession = ps
        l.task = t
        loads[id] = l; byTask[ObjectIdentifier(t)] = l
        t.resume()
        watch(id, ObjectIdentifier(t))
    }

    private func noteBusy() {
        let busy = loads.values.contains { !$0.done }
        if busy, busySince == nil { busySince = Date() }
        if !busy, let s = busySince { busySeconds += Date().timeIntervalSince(s); busySince = nil }
    }

    private func failed(_ l: Load) {
        let r = l.readers
        l.readers = []
        forget(l)
        for x in r { x.to(.failed(started: l.headers != nil)) }
    }

    // MARK: URLSession (on `queue`)

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request,
                             completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let l = byTask[ObjectIdentifier(dataTask)] else { completionHandler(.cancel); return }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            completionHandler(.cancel); failed(l); return
        }
        var h: [String: String] = [:]
        for (k, v) in http.allHeaderFields { if let k = k as? String, let v = v as? String { h[k] = v } }
        // (a compressed body arrives decompressed: its length is unknown, the end of the connection ends it)
        let encoded = h.keys.contains { $0.lowercased() == "content-encoding" }
        l.lastByte = Date()
        // A repeated answer: the head went out already
        if l.headers != nil { completionHandler(.allow); return }
        l.status = http.statusCode; l.headers = h
        l.length = http.expectedContentLength >= 0 && !encoded ? Int(http.expectedContentLength) : nil
        for x in l.readers { x.to(.head(status: l.status, headers: h, length: l.length)) }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let l = byTask[ObjectIdentifier(dataTask)] else { return }
        l.lastByte = Date()
        speedBytes += data.count
        let known = min(l.skip, data.count)
        l.skip -= known
        guard known < data.count else { return }
        let new = Data(data.dropFirst(known))
        l.body.append(new)
        for x in l.readers { x.to(.data(new)) }
        if !l.nearlyDone, let n = l.length, n - l.body.count <= AirPlayReadAheadPlan.nearlyDone { l.nearlyDone = true; fill() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !stopped, let l = byTask[ObjectIdentifier(task)] else { return }
        // After a failure nothing new is started here: the next request does (no retry loop)
        guard error == nil, l.headers != nil else { failed(l); return }
        byTask[ObjectIdentifier(task)] = nil
        l.done = true
        let took = Date().timeIntervalSince(l.started)
        if took > AirPlayReadAheadPlan.slow, let i = plan.index(of: l.id) {
            log("segment \(i) of the film: \(l.body.count / 1_000_000) MB from the server in \(String(format: "%.1f", took)) s "
                + "(\(String(format: "%.0f", Double(l.body.count) * 8 / took / 1_000_000)) Mbps), \(l.readers.isEmpty ? "ahead of the TV" : "the TV was waiting")")
        }
        let r = l.readers
        l.readers = []
        for x in r { x.to(.end) }
        finishedCount += 1
        noteBusy()
        if finishedCount == 5 || finishedCount % 20 == 0 { logSpeed() }
        fill()
    }

    private func logSpeed() {
        let s = busySeconds + (busySince.map { Date().timeIntervalSince($0) } ?? 0)
        guard s > 0 else { return }
        let ahead = window.dropFirst().filter { loads[$0]?.done == true }.count
        log("the server delivers \(String(format: "%.1f", Double(speedBytes) * 8 / s / 1_000_000)) Mbps "
            + "(\(speedBytes / 1_000_000) MB in \(String(format: "%.1f", s)) s), \(ahead) of \(max(0, window.count - 1)) next segments ready")
        speedBytes = 0; busySeconds = 0
        if busySince != nil { busySince = Date() }
    }
}

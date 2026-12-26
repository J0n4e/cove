import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Which video segments the AirPlay relay loads before the TV asks for them. One at a time over a fresh connection
/// was slower than the film with 4K originals (owner's log: 198 s of film delivered in 234 s).
struct AirPlayReadAheadPlan {
    /// Segments loaded beyond the one asked for. Well inside the distance at which Jellyfin starts a new encode.
    static let ahead = 5
    /// Downloads at the same time: the one asked for and the next. More would take the line away from the one asked for.
    static let parallel = 2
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
    private var byTask: [Int: Load] = [:]
    private var window: [String] = []
    private var stopped = false
    // The server's speed, for the log: bytes and seconds while something was loading
    private var finishedCount = 0, speedBytes = 0, busySeconds = 0.0
    private var busySince: Date?

    /// `request(id)`: the server request behind a relay id.
    init(queue: DispatchQueue, plan: AirPlayReadAheadPlan, log: @escaping (String) -> Void = { _ in },
         request: @escaping (String) -> URLRequest?) {
        self.queue = queue; self.plan = plan; self.request = request; self.log = log
        super.init()
        let q = OperationQueue()
        q.underlyingQueue = queue
        q.maxConcurrentOperationCount = 1
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 30
        cfg.httpMaximumConnectionsPerHost = AirPlayReadAheadPlan.parallel + 1
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: q)
    }

    func covers(_ id: String) -> Bool { !stopped && !plan.window(from: id).isEmpty }

    /// Everything of the segment that is there already, then the rest as it arrives.
    func get(_ id: String, key: ObjectIdentifier, to: @escaping (Event) -> Void) {
        window = plan.window(from: id)
        let keep = Set(window)
        // Far from what is asked now (a jump): dropped, unless somebody still reads it
        for (k, l) in loads where !keep.contains(k) && l.readers.isEmpty { forget(l) }
        fill()
        guard let l = loads[id] else { to(.failed(started: false)); return }
        if let h = l.headers { to(.head(status: l.status, headers: h, length: l.length)) }
        if !l.body.isEmpty { to(.data(l.body)) }
        if l.done { to(.end) } else { l.readers.append((key, to)) }
    }

    /// The TV gave up on this request. The download goes on: it asks for the same segment again.
    func drop(_ key: ObjectIdentifier) { for l in loads.values { l.readers.removeAll { $0.key == key } } }

    func stop() {
        guard !stopped else { return }
        stopped = true
        session?.invalidateAndCancel(); session = nil
        loads = [:]; byTask = [:]; window = []
    }

    private func forget(_ l: Load) {
        if let t = l.task { byTask[t.taskIdentifier] = nil; if !l.done { t.cancel() } }
        loads[l.id] = nil
        noteBusy()
    }

    private func fill() {
        guard !stopped else { return }
        let held = loads.values.reduce(0) { $0 + $1.body.count }
        let running = loads.values.filter { !$0.done }.count
        for id in AirPlayReadAheadPlan.toStart(window: window, known: Set(loads.keys), running: running, held: held) {
            guard let r = request(id), let t = session?.dataTask(with: r) else { continue }
            let l = Load(id)
            l.task = t
            loads[id] = l; byTask[t.taskIdentifier] = l
            t.resume()
        }
        noteBusy()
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
        guard let l = byTask[dataTask.taskIdentifier] else { completionHandler(.cancel); return }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            completionHandler(.cancel); failed(l); return
        }
        var h: [String: String] = [:]
        for (k, v) in http.allHeaderFields { if let k = k as? String, let v = v as? String { h[k] = v } }
        // (a compressed body arrives decompressed: its length is unknown, the end of the connection ends it)
        let encoded = h.keys.contains { $0.lowercased() == "content-encoding" }
        l.status = http.statusCode; l.headers = h
        l.length = http.expectedContentLength >= 0 && !encoded ? Int(http.expectedContentLength) : nil
        for x in l.readers { x.to(.head(status: l.status, headers: h, length: l.length)) }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let l = byTask[dataTask.taskIdentifier] else { return }
        l.body.append(data)
        speedBytes += data.count
        for x in l.readers { x.to(.data(data)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !stopped, let l = byTask[task.taskIdentifier] else { return }
        // After a failure nothing new is started here: the next request does (no retry loop)
        guard error == nil, l.headers != nil else { failed(l); return }
        byTask[task.taskIdentifier] = nil
        l.done = true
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

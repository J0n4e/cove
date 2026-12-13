import Foundation

// AirPlay relay: while AirPlay runs, the Apple TV never gets a link with the sign-in token. Every playlist, variant,
// segment, subtitle and Direct Play file is handed out as `http://<lan-ip>:<port>/<session code>/r/<opaque id>`;
// a per-session table (in memory only) maps each id to the real server link, and Cove fetches it with the token in
// the request HEADERS, streaming the body to the TV (CastSubtitleServer serves it). Playlists are rewritten on the
// way through, so nested playlists are relayed too. Pure parts below are unit-tested in Tests/AirPlayRelayTests.swift.

enum AirPlayRelay {
    /// Query names that carry the token in server links (removed before Cove fetches; the token goes in headers).
    nonisolated static let keyNames: Set<String> = ["api_key", "apikey", "x-emby-token", "x-mediabrowser-token"]

    /// A random 128-bit code (32 hex characters) for one relay session.
    nonisolated static func newCode() -> String { CastHTTP.newToken() }

    /// The per-session map: opaque id ↔ real server link. Same link → same id (playlists are fetched again and again).
    struct Table {
        let code: String
        private(set) var byId: [String: URL] = [:]
        private var byURL: [String: String] = [:]

        init(code: String) { self.code = code }

        var count: Int { byId.count }

        /// The id for `url` (new random one on first sight). The id keeps the link's extension (`.m3u8`, `.ts`, `.mp4`)
        /// so players that look at it see the right kind.
        mutating func id(for url: URL) -> String {
            let key = url.absoluteString
            if let i = byURL[key] { return i }
            var i: String
            repeat {
                i = (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
                let ext = url.pathExtension.lowercased()
                if !ext.isEmpty, ext.count <= 5, ext.allSatisfy({ $0.isLetter || $0.isNumber }) { i += "." + ext }
            } while byId[i] != nil
            byId[i] = url; byURL[key] = i
            return i
        }

        func url(for id: String) -> URL? { byId[id] }

        /// The local link for `url` under `base` ("http://<ip>:<port>").
        mutating func link(_ url: URL, base: String) -> String { "\(base)/\(code)/r/\(id(for: url))" }
    }

    /// The opaque id in a relay path `/<code>/r/<id>`; nil when the code or the shape doesn't match (→ 404).
    nonisolated static func relayId(_ path: String, code: String) -> String? {
        guard !code.isEmpty else { return nil }
        let p = "/\(code)/r/"
        guard path.hasPrefix(p) else { return nil }
        let id = String(path.dropFirst(p.count))
        guard !id.isEmpty, !id.contains("/") else { return nil }
        return id
    }

    /// The status for a relay path: 404 for an unknown code or id, 200 (proxied) when the table has it.
    nonisolated static func lookup(_ path: String, table: Table?) -> URL? {
        guard let t = table, let id = relayId(path, code: t.code) else { return nil }
        return t.url(for: id)
    }

    // MARK: Playlist rewriting

    /// Every URI in an HLS playlist (lines and URI="…" attributes, e.g. EXT-X-MEDIA, EXT-X-I-FRAME-STREAM-INF,
    /// EXT-X-MAP, EXT-X-KEY) resolved against `base` and replaced by `link(absoluteURL)`. Already-local links
    /// (`keep`) are left alone.
    nonisolated static func rewrite(_ playlist: String, base: URL, keep: (String) -> Bool = { _ in false },
                                    link: (URL) -> String) -> String {
        func map(_ uri: String) -> String {
            if keep(uri) { return uri }
            // A link that can't be resolved is never passed on raw when it carries a key (no token to the TV)
            guard let u = URL(string: uri, relativeTo: base)?.absoluteURL else { return carriesKey(uri) ? "" : uri }
            return link(u)
        }
        let lines = playlist.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        var out: [String] = []
        out.reserveCapacity(lines.count)
        for raw in lines {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty { out.append(l); continue }
            if l.hasPrefix("#") {
                if l.hasPrefix("#EXT"), let u = AirPlayHLS.attr(l, "URI") {
                    out.append(AirPlayHLS.setAttr(l, "URI", AirPlayHLS.quoted(map(u))))
                } else {
                    out.append(l)
                }
                continue
            }
            out.append(map(l))
        }
        return out.joined(separator: "\n")
    }

    /// True when `text` names one of the token's query parameters (`api_key=`, `ApiKey=`, …).
    nonisolated static func carriesKey(_ text: String) -> Bool {
        let l = text.lowercased()
        return keyNames.contains { l.contains($0 + "=") }
    }

    // MARK: Playlist shapes

    enum PlaylistKind: String, Equatable { case master = "master playlist", media = "media playlist" }

    /// What an HLS text is: a master (variants, EXT-X-STREAM-INF) or a media playlist (segments); nil: not HLS.
    nonisolated static func kind(of text: String) -> PlaylistKind? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("#EXTM3U") else { return nil }
        if t.contains("#EXT-X-STREAM-INF") { return .master }
        if t.contains("#EXTINF") || t.contains("#EXT-X-TARGETDURATION") { return .media }
        return nil
    }

    /// A playlist that won't change while it plays (a master, or a media playlist with EXT-X-ENDLIST): safe to
    /// fetch once ahead and answer from memory. Live/EVENT playlists are always relayed fresh.
    nonisolated static func cacheable(_ text: String) -> Bool {
        guard let k = kind(of: text) else { return false }
        return k == .master || text.contains("#EXT-X-ENDLIST")
    }

    /// The local master's variant must be a MEDIA playlist: a master nested in a master isn't valid HLS and
    /// AVPlayer just waits. True when the variant's text is itself a master.
    nonisolated static func isNestedMaster(variant text: String) -> Bool { kind(of: text) == .master }

    /// Every URI in a playlist (lines and URI="…" attributes), in order.
    nonisolated static func uris(_ playlist: String) -> [String] {
        playlist.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n").compactMap { raw in
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty { return nil }
            if l.hasPrefix("#") { return l.hasPrefix("#EXT") ? AirPlayHLS.attr(l, "URI") : nil }
            return l
        }
    }

    /// The relay ids a playlist hands out under `base` for session `code` (`playlistsOnly`: only `.m3u8` ones,
    /// i.e. what the TV asks for right after it).
    nonisolated static func relayIds(in playlist: String, base: String, code: String, playlistsOnly: Bool = false) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for u in uris(playlist) where u.hasPrefix(base + "/") {
            guard let id = relayId(String(u.dropFirst(base.count)), code: code) else { continue }
            if playlistsOnly, !id.lowercased().hasSuffix(".m3u8") { continue }
            if seen.insert(id).inserted { out.append(id) }
        }
        return out
    }

    /// Registration before advertising: the relay links in `playlist` whose id the table doesn't know (each one
    /// would be a 404 for the TV). Empty = every link the TV can see already resolves.
    nonisolated static func unresolved(_ playlist: String, table: Table, base: String) -> [String] {
        uris(playlist).filter { u in
            guard u.hasPrefix(base + "/"), u.contains("/r/") else { return false }
            return lookup(String(u.dropFirst(base.count)), table: table) == nil
        }
    }

    /// What a relayed link is, for the log (by its extension; no host, no query).
    nonisolated static func requestKind(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "m3u8": return "playlist"
        case "ts", "m4s", "mp4", "m4a", "aac", "vtt", "webvtt", "mp3": return url.lastPathComponent.lowercased().hasPrefix("stream.") ? "file" : "segment"
        default: return "file"
        }
    }

    /// The Range sent upstream: never for playlists (a server that honours it would answer 206 with half a
    /// playlist, which then can't be rewritten).
    nonisolated static func upstreamRange(_ range: String?, url: URL) -> String? {
        url.pathExtension.lowercased() == "m3u8" ? nil : range
    }

    /// Which relayed requests get a log line: every playlist and error, the first segments, then every 50th.
    nonisolated static func shouldLog(kind: String, count: Int, failed: Bool) -> Bool {
        failed || kind != "segment" || count <= 5 || count % 50 == 0
    }

    /// One relayed request in the log (no host, no link, no token).
    nonisolated static func logLine(kind: String, from: String, status: Int?, bytes: Int, seconds: Double,
                                    error: String? = nil, note: String? = nil,
                                    prefix: String = "airplay relay") -> String {
        var s = "\(prefix): \(kind) for \(from): "
        s += status.map { "HTTP \($0)" } ?? "no answer"
        s += ", \(bytes) bytes, \(String(format: "%.2f", seconds)) s"
        if let note { s += ", \(note)" }
        if let error { s += ", error \(error)" }
        return s
    }

    /// An error as "domain code" (never its text: URL errors can contain the link).
    nonisolated static func errorCode(_ e: Error?) -> String? {
        guard let e else { return nil }
        let n = e as NSError
        return "\(n.domain) \(n.code)"
    }

    /// True when a response is an HLS playlist (rewritten before it is passed on, never streamed raw).
    nonisolated static func isPlaylist(contentType: String?, url: URL) -> Bool {
        let t = (contentType ?? "").lowercased()
        return t.contains("mpegurl") || url.pathExtension.lowercased() == "m3u8"
    }

    // MARK: Upstream request

    /// The server request for a relayed link: the token taken OUT of the query and put into the headers (only for
    /// the signed-in server's own origin; other hosts get neither), the TV's Range passed through, a timeout.
    nonisolated static func upstreamRequest(_ url: URL, server: URL?, authHeaders: [String: String],
                                            range: String?, timeout: TimeInterval = 30) -> URLRequest {
        let own = server.map { Net.sameOrigin(url, $0) } ?? false
        var u = url
        if own, var c = URLComponents(url: url, resolvingAgainstBaseURL: false), let q = c.queryItems {
            let kept = q.filter { !keyNames.contains($0.name.lowercased()) }
            c.queryItems = kept.isEmpty ? nil : kept
            u = c.url ?? url
        }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        if own { for (k, v) in authHeaders { r.setValue(v, forHTTPHeaderField: k) } }
        if let range, !range.isEmpty { r.setValue(range, forHTTPHeaderField: "Range") }
        return r
    }

    // MARK: Request / response heads

    /// The request head's header fields (names lower-cased).
    nonisolated static func headers(_ head: Data) -> [String: String] {
        guard let s = String(data: head, encoding: .utf8) ?? String(data: head, encoding: .isoLatin1) else { return [:] }
        var out: [String: String] = [:]
        let end = s.range(of: "\r\n\r\n")?.lowerBound ?? s.range(of: "\n\n")?.lowerBound ?? s.endIndex
        for line in s[..<end].replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            out[k] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    /// The Range the TV asked for, only in the one form servers understand (`bytes=…`).
    nonisolated static func range(_ head: Data) -> String? {
        guard let r = headers(head)["range"], r.lowercased().hasPrefix("bytes=") else { return nil }
        return r
    }

    /// Server response headers passed on to the TV (type, length, range); everything else (cookies, server
    /// names, transfer coding) stays behind.
    nonisolated static let passHeaders = ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges",
                                          "Last-Modified", "ETag"]

    /// The response head for a streamed (not rewritten) body. `length`: nil → no Content-Length (close-delimited).
    nonisolated static func streamHead(status: Int, upstream: [String: String], length: Int?) -> Data {
        func get(_ n: String) -> String? { upstream.first { $0.key.lowercased() == n.lowercased() }?.value }
        var h = "HTTP/1.1 \(status) \(reason(status))\r\n"
        for n in passHeaders where n != "Content-Length" { if let v = get(n) { h += "\(n): \(v)\r\n" } }
        if let length { h += "Content-Length: \(length)\r\n" }
        h += "Access-Control-Allow-Origin: *\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
        return Data(h.utf8)
    }

    nonisolated static func reason(_ status: Int) -> String {
        [200: "OK", 204: "No Content", 206: "Partial Content", 304: "Not Modified", 400: "Bad Request",
         401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
         416: "Range Not Satisfiable", 500: "Internal Server Error", 502: "Bad Gateway",
         503: "Service Unavailable", 504: "Gateway Timeout"][status] ?? "OK"
    }

    // MARK: Backpressure

    /// Bytes queued to the TV above which the server download pauses, and below which it resumes.
    nonisolated static let highWater = 4 << 20
    nonisolated static let lowWater = 1 << 20

    /// Whether the download should pause / resume with `pending` bytes still queued (pure, tested).
    nonisolated static func shouldPause(pending: Int, paused: Bool) -> Bool {
        paused ? pending > lowWater : pending > highWater
    }
}

#if canImport(Network)
import Network

/// One relayed request: downloads from the server with URLSession and writes each chunk to the TV's connection as
/// it arrives (no full buffering), pausing the download while the TV is behind. Playlists are the exception: they
/// are small, read whole and rewritten (a HEAD for a playlist is answered with the REWRITTEN length). All callbacks
/// run on the server's queue. `report(status, bytes, error)` runs once when the request ends (for the log).
// @unchecked: all mutable state is touched only on `queue` (the URLSession delegate queue too)
final class AirPlayRelayStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let conn: NWConnection
    private let queue: DispatchQueue
    private let head: Bool
    private let rewrite: (String, URL) -> String
    private let done: () -> Void
    private let report: (Int?, Int, String?) -> Void
    private var url: URL
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var playlist: Data?
    private var playlistStatus = 200
    private var upstreamStatus: Int?
    private var bytesOut = 0
    private var pending = 0
    private var paused = false
    private var finished = false
    private var sentAny = false

    /// `rewrite(text, playlistURL)`: the playlist with every link relayed.
    init(conn: NWConnection, queue: DispatchQueue, head: Bool, url: URL,
         rewrite: @escaping (String, URL) -> String, done: @escaping () -> Void,
         report: @escaping (Int?, Int, String?) -> Void = { _, _, _ in }) {
        self.conn = conn; self.queue = queue; self.head = head; self.url = url
        self.rewrite = rewrite; self.done = done; self.report = report
    }

    private var isPlaylistLink: Bool { url.pathExtension.lowercased() == "m3u8" }

    func start(_ request: URLRequest) {
        let q = OperationQueue()
        q.underlyingQueue = queue
        q.maxConcurrentOperationCount = 1
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 30          // no byte for 30 s: give up
        cfg.timeoutIntervalForResource = 6 * 3600
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: q)
        session = s
        var r = request
        // A playlist HEAD is fetched whole (its rewritten length differs from the server's)
        if head, !isPlaylistLink { r.httpMethod = "HEAD" }
        let t = s.dataTask(with: r)
        task = t
        conn.stateUpdateHandler = { [weak self] st in
            switch st {
            case .failed, .cancelled: self?.queue.async { self?.cancel() }
            default: break
            }
        }
        t.resume()
    }

    /// The TV went away (or AirPlay stopped): stop downloading.
    func cancel() {
        guard !finished else { return }
        finished = true
        task?.cancel()
        session?.invalidateAndCancel()
        conn.cancel()
        report(upstreamStatus, bytesOut, "cancelled")
        done()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Same rule as the rest of the app: same host only, never https → http (headers keep the token)
        guard let to = request.url else { completionHandler(nil); return }
        let downgrade = url.scheme?.lowercased() == "https" && to.scheme?.lowercased() != "https"
        if !downgrade, Net.sameOrigin(url, to) { url = to; completionHandler(request) } else { completionHandler(nil) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard !finished, let http = response as? HTTPURLResponse else { completionHandler(.cancel); return }
        upstreamStatus = http.statusCode
        var h: [String: String] = [:]
        for (k, v) in http.allHeaderFields { if let k = k as? String, let v = v as? String { h[k] = v } }
        let type = h.first { $0.key.lowercased() == "content-type" }?.value
        if http.statusCode == 200, AirPlayRelay.isPlaylist(contentType: type, url: url) {
            playlist = Data(); playlistStatus = http.statusCode
            completionHandler(.allow); return
        }
        // (a compressed body arrives decompressed: its length is unknown, so the connection close ends it)
        let encoded = h.keys.contains { $0.lowercased() == "content-encoding" }
        let len = http.expectedContentLength >= 0 && !encoded ? Int(http.expectedContentLength) : nil
        send(AirPlayRelay.streamHead(status: http.statusCode, upstream: h, length: len), body: false)
        completionHandler(head ? .cancel : .allow)
        if head { finish() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished else { return }
        if playlist != nil {
            playlist?.append(data)
            if (playlist?.count ?? 0) > 16 << 20 { cancel() }   // not a real playlist
            return
        }
        send(data, body: true)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished else { return }
        if let p = playlist {
            if error == nil, let text = String(data: p, encoding: .utf8) {
                let body = Data(rewrite(text, url).utf8)
                send(AirPlayRelay.streamHead(status: playlistStatus,
                                             upstream: ["Content-Type": "application/vnd.apple.mpegurl"],
                                             length: body.count), body: false)
                if !head { send(body, body: true) }
            } else {
                send(Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), body: false)
            }
        } else if error != nil, pending == 0, !sentAny {
            send(Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), body: false)
        }
        finish(error: AirPlayRelay.errorCode(error))
    }

    private func send(_ d: Data, body: Bool) {
        sentAny = true
        if body { bytesOut += d.count }
        pending += d.count
        if AirPlayRelay.shouldPause(pending: pending, paused: paused), !paused { paused = true; task?.suspend() }
        conn.send(content: d, completion: .contentProcessed { [weak self] err in
            guard let self else { return }
            self.queue.async {
                self.pending -= d.count
                if err != nil { self.cancel(); return }
                if self.paused, !AirPlayRelay.shouldPause(pending: self.pending, paused: true) {
                    self.paused = false; self.task?.resume()
                }
            }
        })
    }

    /// Everything handed to the connection: end the response (FIN) and close it once sent. The connection is
    /// held strongly here: this object may be gone by then, and a connection left open keeps the TV waiting.
    private func finish(error: String? = nil) {
        guard !finished else { return }
        finished = true
        session?.finishTasksAndInvalidate()
        let c = conn
        c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            c.cancel()
        })
        report(upstreamStatus, bytesOut, error)
        done()
    }
}
#endif

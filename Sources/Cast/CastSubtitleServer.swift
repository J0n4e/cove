import Foundation
#if canImport(Network)
import Network
#endif
#if canImport(IOKit)
import IOKit.pwr_mgt
#endif

// Cove serves the cast subtitle itself: Emby's own subtitle URLs have no CORS headers, so Google's Default Media
// Receiver can't fetch them as a side track (detailedErrorCode=100), and Emby's burn-in shows nothing on the TV.
// While a cast with a text subtitle runs, a tiny HTTP/1.1 server on this Mac serves the track as WebVTT with CORS
// headers at an unguessable path. Pure parts (VTT conversion, request parsing, responses, LAN address choice) are
// unit-tested in Tests/CastSubtitleServerTests.swift.

/// Cues → WebVTT.
enum CastVTT {
    /// "HH:MM:SS.mmm" (hours always shown, so tracks over an hour work).
    nonisolated static func stamp(_ t: Double) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }

    /// Text for a cue: ASS override tags and HTML-ish tags gone, &<> escaped, line breaks kept (ASS \N too).
    nonisolated static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\h", with: " ")
            .replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        // A blank line would end the cue early in WebVTT
        let lines = t.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.joined(separator: "\n").replacingOccurrences(of: "-->", with: "--&gt;")
    }

    /// Every cue moved by `offsetMs` (positive = later); a cue pushed before 0 starts at 0, one that ends
    /// before 0 is dropped.
    nonisolated static func shift(_ cues: [Cue], offsetMs: Int) -> [Cue] {
        let off = Double(offsetMs) / 1000
        guard off != 0 else { return cues }
        return cues.compactMap { c in
            let a = max(0, c.start + off), e = c.end + off
            guard e > 0, e > a else { return nil }
            return Cue(start: a, end: e, text: c.text)
        }
    }

    /// A WebVTT file. `offsetMs`: positive shows the subtitles later (as the player's offset).
    nonisolated static func make(_ cues: [Cue], offsetMs: Int = 0) -> String {
        var out = "WEBVTT\n\n"
        for c in shift(cues, offsetMs: offsetMs) {
            let a = c.start, e = c.end
            guard e > 0, e > a else { continue }
            let text = clean(c.text)
            guard !text.isEmpty else { continue }
            out += "\(stamp(a)) --> \(stamp(e))\n\(text)\n\n"
        }
        return out
    }
}

/// The tiny HTTP side: parse one request, build one response.
enum CastHTTP {
    struct Request: Equatable { var method: String; var path: String }

    /// The request line of a (complete or partial) request head; nil until the first line has arrived.
    nonisolated static func parse(_ data: Data) -> Request? {
        guard let s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              let r = s.range(of: "\r\n") ?? s.range(of: "\n") else { return nil }
        let p = s[..<r.lowerBound].split(separator: " ")
        guard p.count >= 2 else { return nil }
        var path = String(p[1])
        if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
        return Request(method: p[0].uppercased(), path: path)
    }

    /// True once the whole head (up to the blank line) has arrived.
    nonisolated static func headComplete(_ data: Data) -> Bool {
        data.range(of: Data("\r\n\r\n".utf8)) != nil || data.range(of: Data("\n\n".utf8)) != nil
    }

    nonisolated static let corsHeaders: [(String, String)] = [
        ("Access-Control-Allow-Origin", "*"), ("Access-Control-Allow-Methods", "GET, OPTIONS"),
        ("Access-Control-Allow-Headers", "*"), ("Cache-Control", "no-cache"), ("Connection", "close"),
    ]

    struct Response: Equatable {
        var status: Int
        var headers: [(String, String)]
        var body: Data
        static func == (a: Response, b: Response) -> Bool {
            a.status == b.status && a.body == b.body && a.headers.map { "\($0.0):\($0.1)" } == b.headers.map { "\($0.0):\($0.1)" }
        }
        func header(_ name: String) -> String? { headers.first { $0.0.lowercased() == name.lowercased() }?.1 }

        var data: Data {
            let reason = [200: "OK", 204: "No Content", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "OK"
            var h = "HTTP/1.1 \(status) \(reason)\r\n"
            for (k, v) in headers { h += "\(k): \(v)\r\n" }
            return Data((h + "\r\n").utf8) + body
        }
    }

    /// The answer for `req`: GET/HEAD of `/sub/<token>.vtt` → the VTT, OPTIONS → 204, anything else 404/405.
    nonisolated static func respond(_ req: Request?, token: String, vtt: Data) -> Response {
        func make(_ status: Int, _ type: String?, _ body: Data) -> Response {
            var h = corsHeaders
            if let type { h.insert(("Content-Type", type), at: 0) }
            h.append(("Content-Length", String(body.count)))
            return Response(status: status, headers: h, body: body)
        }
        guard let req, !token.isEmpty, req.path == path(token) else { return make(404, "text/plain", Data("Not found".utf8)) }
        switch req.method {
        case "OPTIONS": return make(204, nil, Data())
        case "GET": return make(200, "text/vtt; charset=utf-8", vtt)
        case "HEAD":
            var r = make(200, "text/vtt; charset=utf-8", Data())
            if let i = r.headers.firstIndex(where: { $0.0 == "Content-Length" }) { r.headers[i].1 = String(vtt.count) }
            return r
        default: return make(405, "text/plain", Data())
        }
    }

    nonisolated static func path(_ token: String) -> String { "/sub/\(token).vtt" }

    /// 32 random hex characters.
    nonisolated static func newToken() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}

/// Which of this Mac's addresses the TV can reach.
enum CastLAN {
    struct Interface: Equatable { var name: String; var ip: String; var mask: String }

    nonisolated static func v4(_ s: String) -> UInt32? {
        let p = s.split(separator: ".")
        guard p.count == 4 else { return nil }
        var v: UInt32 = 0
        for x in p { guard let b = UInt8(x) else { return nil }; v = v << 8 | UInt32(b) }
        return v
    }

    nonisolated static func isLoopback(_ ip: String) -> Bool { ip.hasPrefix("127.") }
    nonisolated static func isLinkLocal(_ ip: String) -> Bool { ip.hasPrefix("169.254.") }

    /// The address in the TV's subnet; else the first non-loopback en* address; else any usable one.
    nonisolated static func pick(tv: String?, _ ifs: [Interface]) -> String? {
        let usable = ifs.filter { v4($0.ip) != nil && !isLoopback($0.ip) }
        if let tv, let t = v4(tv) {
            if let m = usable.first(where: { i in
                guard let a = v4(i.ip), let k = v4(i.mask), k != 0 else { return false }
                return a & k == t & k
            }) { return m.ip }
        }
        if let e = usable.first(where: { $0.name.hasPrefix("en") && !isLinkLocal($0.ip) }) { return e.ip }
        return usable.first { !isLinkLocal($0.ip) }?.ip ?? usable.first?.ip
    }

    /// This Mac's IPv4 interfaces.
    static func interfaces() -> [Interface] {
        var out: [Interface] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let i = p {
            defer { p = i.pointee.ifa_next }
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) else { continue }
            func str(_ sa: UnsafeMutablePointer<sockaddr>?) -> String? {
                guard let sa else { return nil }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(sa, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
                return String(cString: host)
            }
            guard let ip = str(a) else { continue }
            out.append(Interface(name: String(cString: i.pointee.ifa_name), ip: ip, mask: str(i.pointee.ifa_netmask) ?? "255.255.255.0"))
        }
        return out
    }
}

#if canImport(Network)
/// The HTTP server itself. Runs only while a cast with a text subtitle is on; all socket work on a private queue.
// @unchecked: listener/token/vtt are confined to `queue`
final class CastSubtitleServer: @unchecked Sendable {
    static let shared = CastSubtitleServer()

    private let queue = DispatchQueue(label: "eu.jonae.cove.castsubs")
    private var listener: NWListener?
    private var port: UInt16?
    private var token = ""
    private var vtt = Data()
    private var fetchesLogged = Set<String>()

    /// Serves `vtt` at a new unguessable path and returns its URL for the TV (nil: no server / no LAN address).
    /// `tv`: the Cast device's IPv4, `local`: this Mac's address on the connection to it (best when known).
    func serve(_ vttText: String, tv: String?, local: String?) async -> URL? {
        let host = Self.castHost(tv: tv, local: local)
        guard let host else { DebugLog.write("cast: no LAN address for the subtitle server"); return nil }
        // Listens only on this address (the network the TV is on), not on every interface (VPN, Thunderbolt…)
        guard let port = await start(bindTo: host) else { return nil }
        let t = CastHTTP.newToken()
        let body = Data(vttText.utf8)
        queue.sync { token = t; vtt = body; fetchesLogged = [] }
        DebugLog.write("cast: subtitle server on \(host):\(port)")
        return URL(string: "http://\(host):\(port)\(CastHTTP.path(t))")
    }

    /// The Mac's address toward the Cast device: the connection's own local address when known, else the
    /// interface in the TV's subnet. Subtitle and relay share it, so they never move the listener.
    static func castHost(tv: String?, local: String?) -> String? {
        (local.flatMap { CastLAN.v4($0) != nil && !CastLAN.isLoopback($0) ? $0 : nil })
            ?? CastLAN.pick(tv: tv, CastLAN.interfaces())
    }

    /// The address the listener is bound to (nil while stopped).
    private var boundHost: String?

    /// TCP parameters that bind the listener to one local address (port picked by the system).
    static func listenParameters(host: String) -> NWParameters {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: .any)
        return params
    }

    /// Starts listening on `host` only (port picked by the system); the port, or nil when it failed. Already
    /// listening on another address (the Mac changed networks): restarted on the new one.
    private func start(bindTo host: String) async -> UInt16? {
        let running: UInt16? = queue.sync {
            if let p = port, boundHost == host { return p }
            if listener != nil {
                DebugLog.write("cast: local server moves to another network address")
                listener?.cancel(); listener = nil; port = nil; boundHost = nil
            }
            return nil
        }
        if let running { return running }
        return await withCheckedContinuation { (cont: CheckedContinuation<UInt16?, Never>) in
            queue.async {
                let params = Self.listenParameters(host: host)
                guard let l = try? NWListener(using: params) else {
                    DebugLog.write("cast: subtitle server couldn't start"); cont.resume(returning: nil); return
                }
                let resumed = Locked(false)
                let done: @Sendable (UInt16?) -> Void = { p in
                    if resumed.withLock({ r in defer { r = true }; return !r }) { cont.resume(returning: p) }
                }
                l.stateUpdateHandler = { [weak self] st in
                    guard let self else { return }
                    switch st {
                    case .ready: self.port = l.port?.rawValue; self.boundHost = host; done(self.port)
                    case .failed(let e):
                        DebugLog.write("cast: subtitle server failed (\(e))")
                        self.listener = nil; self.port = nil; self.boundHost = nil; l.cancel(); done(nil)
                    case .cancelled: done(nil)
                    default: break
                    }
                }
                l.newConnectionHandler = { [weak self] c in self?.accept(c) }
                self.listener = l
                l.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + 5) { done(nil) }
            }
        }
    }

    // MARK: AirPlay (Player/AirPlayLocalHLS.swift, Player/AirPlayRelay.swift)
    // /hls/<code>/master.m3u8, subs.m3u8, sub_<i>.vtt: Cove's own subtitle rendition; /<code>/r/<id>: everything
    // from the media server, relayed with the token in headers (the TV never sees it). One random code per session.

    private var hlsToken = ""
    private var hlsMaster = ""
    private var hlsSubs = ""
    private var hlsCues: [Cue] = []
    private var hlsMpegts = 0
    private var hlsOffsetMs = 0
    private var relay: AirPlayRelay.Table?
    private var relayBase = ""
    private var relayServer: URL?
    private var relayAuth: [String: String] = [:]
    private var relayStreams: [ObjectIdentifier: AirPlayRelayStream] = [:]
    /// Playlists fetched ahead and rewritten (relay id → body): the TV's first requests are answered at once
    /// from memory, exactly like Cove's own master, instead of waiting on a server round trip per request.
    private var relayCache: [String: Data] = [:]
    /// Relayed requests so far per kind (the log keeps every playlist and error, but only some segments).
    private var relayCounts: [String: Int] = [:]
    /// When the relay last finished a request
    private var relayLastDone = Date()
    /// Who runs the relay session: "airplay" or "cast" (CastRelay.swift). Each side only stops its own.
    private var relayOwner = ""
    /// AirPlay: the next video segments, loaded before the TV asks (Player/AirPlayReadAhead.swift)
    private var readAhead: AirPlayReadAhead?
    /// AirPlay: where playback starts (s), for the encode the read-ahead asks first
    private var relayStart = 0.0
    private var relayLog: String { relayOwner == "cast" ? "cast: relay" : "airplay relay" }

    /// Starts (or reuses) the relay session: listener on the Mac's LAN address, a new code, an empty table.
    /// Returns the base "http://<ip>:<port>" (nil: no server / no LAN address).
    private func startRelay(server: URL?, auth: [String: String], host bind: String? = nil,
                            owner: String = "airplay", startAt: Double = 0) async -> String? {
        // AirPlay doesn't say the receiver's address: the Mac's main LAN address (Wi-Fi / Ethernet), and only it.
        // Cast passes the address toward its device (`bind`).
        guard let host = bind ?? CastLAN.pick(tv: nil, CastLAN.interfaces()) else {
            DebugLog.write("\(owner): no LAN address for the relay"); return nil
        }
        guard let port = await start(bindTo: host) else { return nil }
        let base = "http://\(host):\(port)"
        let code = AirPlayRelay.newCode()
        queue.sync {
            stopReadAhead()
            for s in relayStreams.values { s.cancel() }
            relayStreams = [:]
            relay = AirPlayRelay.Table(code: code); relayBase = base; relayServer = server; relayAuth = auth
            relayCache = [:]; relayCounts = [:]; relayOwner = owner; relayStart = startAt
            hlsToken = code; hlsMaster = ""; hlsSubs = ""; hlsCues = []
            fetchesLogged = []
        }
        return base
    }

    /// Relays one server link (a whole stream without Cove's subtitle: HLS master or a Direct Play file) and
    /// returns its local link. nil: couldn't start.
    func serveRelay(_ upstream: URL, server: URL?, auth: [String: String], host: String? = nil,
                    owner: String = "airplay", originalOnly: Bool = false, bare: Int = 0, start: Double = 0,
                    warm: Bool = false) async -> URL? {
        guard let base = await startRelay(server: server, auth: auth, host: host, owner: owner, startAt: start) else { return nil }
        let (link, code): (String?, String) = queue.sync { (relay?.link(upstream, base: base), relay?.code ?? "") }
        guard let link, let u = URL(string: link) else { return nil }
        // An HLS stream: its master and variants are fetched now, before the TV gets the link
        if upstream.pathExtension.lowercased() == "m3u8" {
            await prefetchRelayPlaylists(AirPlayRelay.relayIds(in: link, base: base, code: code), code: code, originalOnly: originalOnly, bare: bare)
            if warm { await warmUp(code: code) }
        }
        return u
    }

    /// Fetches the playlists the TV asks for first (`ids`, then the variants of any master among them), rewrites
    /// them and keeps the ones that don't change (masters, VOD media playlists) in memory. Failures only cost the
    /// head start: the TV's request is then relayed live as before. Each fetch is logged (kind, status, size, time).
    /// `originalOnly`: an HDR master is handed on without the conversions offered next to the original.
    private func prefetchRelayPlaylists(_ ids: [String], code: String, originalOnly: Bool = false, bare: Int = 0) async {
        var todo = ids, depth = 0
        while !todo.isEmpty, depth < 2 {
            var next: [String] = []
            for id in todo {
                let got: (URL, URL?, [String: String])? = queue.sync {
                    guard let t = relay, t.code == code, let u = t.url(for: id) else { return nil }
                    return (u, relayServer, relayAuth)
                }
                guard let g = got else { continue }
                let (url, server, auth) = g
                let r = AirPlayRelay.upstreamRequest(url, server: server, authHeaders: auth, range: nil, timeout: 10)
                let t0 = Date()
                var status: Int?, bytes = 0, err: String?, note: String?
                do {
                    let (d, resp) = try await Net.session.data(for: r)
                    status = (resp as? HTTPURLResponse)?.statusCode; bytes = d.count
                    if status == 200, let served = String(data: d, encoding: .utf8), let kind = AirPlayRelay.kind(of: served) {
                        let final = resp.url ?? url
                        let only = (originalOnly && kind == .master ? OriginalVariant.filter(served, base: final) : nil) ?? served
                        let text = bare > 0 && kind == .master ? AirPlayFailure.bareMaster(only, keepRange: bare == 1) : only
                        if originalOnly, kind == .master { DebugLog.write("airplay: offered to the TV: \(AirPlayFailure.offered(text))") }
                        let body: String? = queue.sync {
                            guard var t = relay, t.code == code else { return nil }
                            let b = relayBase
                            let out = AirPlayRelay.rewrite(text, base: final, keep: { $0.hasPrefix(b + "/") },
                                                           link: { t.link($0, base: b) })
                            relay = t
                            if AirPlayRelay.cacheable(text) { relayCache[id] = Data(out.utf8) }
                            return out
                        }
                        note = kind.rawValue + (AirPlayRelay.cacheable(text) ? ", kept for the TV" : ", live: relayed fresh")
                        if depth > 0, kind == .master { note = "WARNING nested master inside a master (not valid HLS)" }
                        if kind == .master, let body {
                            next += AirPlayRelay.relayIds(in: body, base: queue.sync { relayBase }, code: code, playlistsOnly: true)
                        }
                    } else if status == 200 {
                        note = "not an HLS playlist"
                    }
                } catch {
                    err = AirPlayRelay.errorCode(error)
                }
                DebugLog.write(AirPlayRelay.logLine(kind: "prefetch playlist", from: "this Mac", status: status, bytes: bytes,
                                                    seconds: Date().timeIntervalSince(t0), error: err, note: note,
                                                    prefix: queue.sync { relayLog }))
            }
            todo = next; depth += 1
        }
    }

    /// Serves an AirPlay master playlist (built by `master(subsURI, link)`) and its WebVTT rendition cut from `cues`.
    /// Every server link in the master goes through the relay. Returns the master's URL on this Mac's LAN address
    /// (nil: no server / no address).
    func serveHLS(master: @Sendable (String, @escaping (URL) -> String) -> String?, cues: [Cue], duration: Double, offsetMs: Int,
                  mpegts: Int, start: Double = 0, server: URL?, auth: [String: String], warm: Bool = false) async -> URL? {
        guard let root = await startRelay(server: server, auth: auth, startAt: start) else { return nil }
        let (code, base): (String, String) = queue.sync { (hlsToken, root + "/hls/\(hlsToken)/") }
        var table = AirPlayRelay.Table(code: code)
        guard let m = master(base + "subs.m3u8", { table.link($0, base: root) }) else { return nil }
        let subs = AirPlayHLS.subsPlaylist(duration: duration) { base + "sub_\($0).vtt" }
        // Registration before advertising: every relay link in the master must resolve before the TV sees it
        let missing = AirPlayRelay.unresolved(m, table: table, base: root)
        if !missing.isEmpty { DebugLog.write("airplay relay: \(missing.count) link(s) in the master aren't registered") }
        queue.sync {
            relay = table
            hlsMaster = m; hlsSubs = subs; hlsCues = cues; hlsMpegts = mpegts; hlsOffsetMs = offsetMs
            fetchesLogged = []
        }
        // The variant (and audio) playlists are fetched now, so the TV's first request after the master is
        // answered from memory like the master itself
        await prefetchRelayPlaylists(AirPlayRelay.relayIds(in: m, base: root, code: code, playlistsOnly: true), code: code)
        await measureTimestampMap(code: code, root: root, start: start, fallback: mpegts)
        if warm { await warmUp(code: code) }
        return URL(string: base + "master.m3u8")
    }

    /// The X-TIMESTAMP-MAP value the WebVTT segments use now (for the log).
    var hlsTimestampMpegts: Int { queue.sync { hlsMpegts } }

    /// Reads the first video PTS of the server segment the player starts in (`start`: the resume / seek position
    /// in the whole-file playlist) and maps the cues to it: MPEGTS = PTS − that segment's start. The player asks
    /// for that same segment right after, so the server's job is already running for it. Falls back to `fallback`
    /// when the playlist or the segment can't be read (fMP4, timeout).
    private func measureTimestampMap(code: String, root: String, start: Double, fallback: Int) async {
        let media: String? = queue.sync {
            relayCache.values.compactMap { String(data: $0, encoding: .utf8) }.first { AirPlayRelay.kind(of: $0) == .media }
        }
        guard let media, let seg = AirPlayHLS.segmentAt(media, time: start), seg.uri.hasPrefix(root + "/"),
              let id = AirPlayRelay.relayId(String(seg.uri.dropFirst(root.count)), code: code) else {
            DebugLog.write("airplay: subtitle timing: no media playlist to measure, X-TIMESTAMP-MAP MPEGTS:\(fallback) (fallback)")
            return
        }
        let got: (URL, URL?, [String: String])? = queue.sync {
            guard let t = relay, t.code == code, let u = t.url(for: id) else { return nil }
            return (u, relayServer, relayAuth)
        }
        guard let g = got else { return }
        let (url, server, auth) = g
        let r = AirPlayRelay.upstreamRequest(url, server: server, authHeaders: auth, range: nil, timeout: 15)
        let t0 = Date()
        let pts = await Self.firstPTS(r)
        guard let pts else {
            DebugLog.write("airplay: subtitle timing: segment #\(seg.index) gave no TS video PTS (\(String(format: "%.1f", Date().timeIntervalSince(t0))) s), X-TIMESTAMP-MAP MPEGTS:\(fallback) (fallback)")
            return
        }
        let ts = AirPlayHLS.timestampOffset(pts: pts, segmentStart: seg.start)
        queue.sync { if hlsToken == code { hlsMpegts = ts } }
        DebugLog.write("airplay: subtitle timing: segment #\(seg.index) (starts at \(String(format: "%.3f", seg.start)) s) first video PTS \(pts) → X-TIMESTAMP-MAP MPEGTS:\(ts) (\(String(format: "%.3f", Double(ts) / 90_000)) s), measured in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
    }

    /// The first video PTS of a TS segment, reading at most ~4 MB and 12 s (nil: none / not TS).
    nonisolated static func firstPTS(_ r: URLRequest) async -> Int? {
        await withTaskGroup(of: Int??.self) { g in
            g.addTask { .some(await CastSubtitleServer.readPTS(r)) }
            g.addTask { try? await Task.sleep(for: .seconds(12)); return .some(nil) }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first ?? nil
        }
    }

    private nonisolated static func readPTS(_ r: URLRequest) async -> Int? {
        guard let (bytes, resp) = try? await Net.session.bytes(for: r),
              let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { return nil }
        defer { bytes.task.cancel() }
        var buf = Data()
        let step = 188 * 128
        do {
            for try await b in bytes {
                buf.append(b)
                if buf.count % step == 0 {
                    if let p = AirPlayHLS.firstVideoPTS(buf) { return p }
                    if buf.count >= 4_000_000 || Task.isCancelled { break }
                }
            }
        } catch { }
        return AirPlayHLS.firstVideoPTS(buf)
    }

    /// New cues for the served rendition (another text track, or the offset changed): same URLs.
    func updateHLSCues(_ cues: [Cue], offsetMs: Int) {
        queue.async { self.hlsCues = cues; self.hlsOffsetMs = offsetMs; self.fetchesLogged = [] }
    }

    /// Only the offset changed (the player's ± buttons during AirPlay): segments fetched from now on are shifted.
    func updateHLSOffset(_ offsetMs: Int) {
        queue.async { self.hlsOffsetMs = offsetMs }
    }

    /// Stops the AirPlay session: table forgotten, running relays cut, listener closed unless a Cast subtitle uses it.
    func stopHLS() {
        queue.async {
            guard !self.hlsToken.isEmpty, self.relayOwner != "cast" else { return }
            self.hlsToken = ""; self.hlsMaster = ""; self.hlsSubs = ""; self.hlsCues = []; self.relayOwner = ""
            self.relay = nil; self.relayBase = ""; self.relayServer = nil; self.relayAuth = [:]
            self.relayCache = [:]; self.relayCounts = [:]
            self.stopReadAhead()
            for s in self.relayStreams.values { s.cancel() }
            self.relayStreams = [:]
            DebugLog.write("airplay: relay stopped")
            if self.token.isEmpty, self.listener != nil {
                self.listener?.cancel(); self.listener = nil; self.port = nil; self.boundHost = nil
            }
        }
    }

    /// The /hls/ answer, or nil when the path isn't one of ours.
    private func hlsResponse(_ req: CastHTTP.Request) -> CastHTTP.Response? {
        guard !hlsMaster.isEmpty else { return nil }
        let cues = hlsCues, ts = hlsMpegts, off = hlsOffsetMs
        guard let (type, body) = AirPlayHLS.route(req.path, token: hlsToken, master: hlsMaster, subs: hlsSubs,
                                                  segment: { i in i >= 0 ? AirPlayHLS.segment(cues, index: i, mpegts: ts, offsetMs: off) : nil })
        else { return nil }
        var h = CastHTTP.corsHeaders
        h.insert(("Content-Type", type), at: 0)
        let data = Data(body.utf8)
        h.append(("Content-Length", String(data.count)))
        switch req.method {
        case "OPTIONS": return CastHTTP.Response(status: 204, headers: CastHTTP.corsHeaders, body: Data())
        case "HEAD": return CastHTTP.Response(status: 200, headers: h, body: Data())
        case "GET": return CastHTTP.Response(status: 200, headers: h, body: data)
        default: return CastHTTP.Response(status: 405, headers: CastHTTP.corsHeaders, body: Data())
        }
    }

    /// Who asked (for the log only, no address): this Mac itself or another device (the TV).
    private func requester(_ c: NWConnection) -> String {
        guard case .hostPort(let h, _) = c.endpoint else { return "a device" }
        let ip = "\(h)".components(separatedBy: "%").first ?? "\(h)"
        return ip == boundHost || CastLAN.isLoopback(ip) ? "this Mac" : "the TV"
    }

    /// A /<code>/r/<id> request: answered from memory (playlists fetched ahead) or proxied from the server,
    /// streamed. False: not a known relay link (→ 404). Every request is logged: kind, status, bytes, time.
    private func relayRequest(_ c: NWConnection, _ req: CastHTTP.Request, head: Data) -> Bool {
        guard req.method == "GET" || req.method == "HEAD", let table = relay,
              let id = AirPlayRelay.relayId(req.path, code: table.code), let upstream = table.url(for: id)
        else { return false }
        let kind = AirPlayRelay.requestKind(upstream)
        let from = requester(c)
        let n = (relayCounts[kind] ?? 0) + 1
        relayCounts[kind] = n
        let pfx = relayLog
        if fetchesLogged.insert("relay \(kind) \(from)").inserted {
            DebugLog.write("\(relayOwner == "cast" ? "cast" : "airplay"): \(from) fetched relayed \(kind)")
        }
        if let body = relayCache[id] {
            var h = CastHTTP.corsHeaders
            h.insert(("Content-Type", "application/vnd.apple.mpegurl"), at: 0)
            h.append(("Content-Length", String(body.count)))
            let r = CastHTTP.Response(status: 200, headers: h, body: req.method == "HEAD" ? Data() : body)
            DebugLog.write(AirPlayRelay.logLine(kind: kind, from: from, status: 200, bytes: r.body.count, seconds: 0,
                                                note: "from memory", prefix: pfx))
            c.send(content: r.data, completion: .contentProcessed { _ in c.cancel() })
            return true
        }
        if kind == "segment", req.method == "GET", relayOwner != "cast", AirPlayRelay.range(head) == nil, relayAhead(id, code: table.code) {
            serveAhead(id, c, req, head: head, upstream: upstream, kind: kind, from: from, n: n)
            return true
        }
        relayStream(c, req, head: head, upstream: upstream, kind: kind, from: from, n: n)
        return true
    }

    /// One answer from the read-ahead, for the log.
    // @unchecked: touched only on `queue`
    private final class AheadAnswer: @unchecked Sendable {
        let key: ObjectIdentifier, kind: String, from: String, n: Int, prefix: String, t0 = Date()
        var first: Double?, bytes = 0, status = 200
        init(key: ObjectIdentifier, kind: String, from: String, n: Int, prefix: String) {
            self.key = key; self.kind = kind; self.from = from; self.n = n; self.prefix = prefix
        }
    }

    /// The answer ended, one way or another (only the first call counts).
    private func aheadOver(_ a: AheadAnswer, _ error: String?) {
        guard relayAheadConns[a.key] != nil else { return }
        relayAheadConns[a.key] = nil
        relayLastDone = Date()
        readAhead?.drop(a.key)
        let slow = Date().timeIntervalSince(a.t0) > AirPlayReadAheadPlan.slow
        guard slow || AirPlayRelay.shouldLog(kind: a.kind, count: a.n, failed: error != nil) else { return }
        DebugLog.write(AirPlayRelay.logLine(kind: "\(a.kind) #\(a.n)", from: a.from, status: a.status, bytes: a.bytes,
                                            seconds: Date().timeIntervalSince(a.t0), error: error,
                                            note: a.first.map { "first byte after \(String(format: "%.2f", $0)) s" }, prefix: a.prefix))
    }

    /// A segment from the read-ahead: what is there goes out at once, the rest as it arrives from the server.
    private func serveAhead(_ id: String, _ c: NWConnection, _ req: CastHTTP.Request, head: Data, upstream: URL,
                            kind: String, from: String, n: Int) {
        let key = ObjectIdentifier(c), code = relay?.code
        let a = AheadAnswer(key: key, kind: kind, from: from, n: n, prefix: relayLog)
        relayAheadConns[key] = c
        c.stateUpdateHandler = { [weak self] st in   // (runs on `queue`, as the connection does)
            switch st {
            case .failed(let e): self?.aheadOver(a, AirPlayRelay.errorCode(e)); c.cancel()
            case .cancelled: self?.aheadOver(a, "cancelled")
            default: break
            }
        }
        readAhead?.get(id, key: key) { [weak self] e in
            guard let self, self.relay?.code == code, self.relayAheadConns[key] != nil else { c.cancel(); return }
            func send(_ d: Data) {
                c.send(content: d, completion: .contentProcessed { [weak self] err in
                    if let err { self?.aheadOver(a, AirPlayRelay.errorCode(err)); c.cancel() }
                })
            }
            switch e {
            case .head(let st, let h, let length):
                a.status = st
                a.first = Date().timeIntervalSince(a.t0)
                send(AirPlayRelay.streamHead(status: st, upstream: h, length: length))
            case .data(let d):
                a.bytes += d.count
                send(d)
            case .end:
                c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] err in
                    self?.aheadOver(a, AirPlayRelay.errorCode(err))
                    c.cancel()
                })
            case .failed(let started):
                if started { self.aheadOver(a, "the server's answer broke off"); c.cancel(); return }
                // Couldn't be loaded ahead: streamed as before
                self.relayAheadConns[key] = nil
                self.relayStream(c, req, head: head, upstream: upstream, kind: kind, from: from, n: n)
            }
        }
    }

    /// Connections answered from the read-ahead, until their segment is sent
    private var relayAheadConns: [ObjectIdentifier: NWConnection] = [:]

    private func stopReadAhead() {
        let conns = relayAheadConns.values
        relayAheadConns = [:]
        for c in conns { c.cancel() }
        readAhead?.stop(); readAhead = nil
    }

    /// Ends the encodes the read-ahead started on the server (best effort; Jellyfin ends idle ones after a minute itself).
    private static func endEncodes(_ sessions: [String], like url: URL?, server: URL?, auth: [String: String]) {
        guard let url, let server, let device = AirPlayServerJobs.query(url, "deviceid") else { return }
        for s in sessions {
            guard var c = URLComponents(url: server.appendingPathComponent("Videos/ActiveEncodings"), resolvingAgainstBaseURL: false) else { continue }
            c.queryItems = [URLQueryItem(name: "deviceId", value: device), URLQueryItem(name: "playSessionId", value: s)]
            guard let u = c.url else { continue }
            var r = AirPlayRelay.upstreamRequest(u, server: server, authHeaders: auth, range: nil, timeout: 5)
            r.httpMethod = "DELETE"
            let req = r
            Task { _ = try? await Net.session.data(for: req) }
        }
        DebugLog.write("airplay relay: ending \(sessions.count) extra encode(s) on the server")
    }

    /// 4K originals: the first segments are loaded before the TV gets the link, so it starts with some film in hand. Ends
    /// after 3 segments or 15 s, and at once when the line is much faster than needed.
    private func warmUp(code: String) async {
        let t0 = Date()
        let on: Bool = queue.sync {
            guard relay?.code == code, relayOwner == "airplay",
                  let media = relayCache.values.compactMap({ String(data: $0, encoding: .utf8) }).first(where: { AirPlayRelay.kind(of: $0) == .media }),
                  let seg = AirPlayHLS.segmentAt(media, time: relayStart), seg.uri.hasPrefix(relayBase + "/"),
                  let id = AirPlayRelay.relayId(String(seg.uri.dropFirst(relayBase.count)), code: code), relayAhead(id, code: code) else { return false }
            readAhead?.warm(id)
            return true
        }
        guard on else { return }
        var ready = 0
        while Date().timeIntervalSince(t0) < 15, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
            let r: Int? = queue.sync { relay?.code == code ? readAhead?.ready : nil }
            guard let r else { return }
            ready = r
            if ready >= 3 || (ready >= 1 && Date().timeIntervalSince(t0) < 1.5) { break }
        }
        DebugLog.write("airplay relay: \(ready) segment(s) loaded before the TV starts, \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
    }

    /// Whether `id` is a video segment of a playlist kept in memory; sets the read-ahead up on the first one.
    private func relayAhead(_ id: String, code: String) -> Bool {
        if readAhead == nil {
            var plan = AirPlayReadAheadPlan(), first: Int?
            for d in relayCache.values {
                guard let t = String(data: d, encoding: .utf8), AirPlayRelay.kind(of: t) == .media else { continue }
                let map = t.components(separatedBy: "\n").first { $0.hasPrefix("#EXT-X-MAP") }.flatMap { AirPlayHLS.attr($0, "URI") }
                plan.add(AirPlayRelay.relayIds(in: t, base: relayBase, code: code),
                         initFile: map.flatMap { AirPlayRelay.relayId(String($0.dropFirst(relayBase.count)), code: code) })
                if first == nil { first = AirPlayHLS.segmentAt(t, time: relayStart)?.index }
            }
            let pfx = relayLog
            var jobs: AirPlayServerJobs?
            if let first, let u = relay?.url(for: id), AirPlayServerJobs.applies(to: u) { jobs = AirPlayServerJobs(start: first) }
            let sample = relay?.url(for: id), server = relayServer, auth = relayAuth
            readAhead = AirPlayReadAhead(queue: queue, plan: plan, jobs: jobs, ended: { Self.endEncodes($0, like: sample, server: server, auth: auth) }, log: { DebugLog.write("\(pfx): \($0)") }) { [weak self] id in
                guard let self, let u = self.relay?.url(for: id) else { return nil }
                return AirPlayRelay.upstreamRequest(u, server: self.relayServer, authHeaders: self.relayAuth, range: nil)
            }
        }
        return readAhead?.covers(id) ?? false
    }

    /// One request proxied from the server, streamed as it arrives.
    private func relayStream(_ c: NWConnection, _ req: CastHTTP.Request, head: Data, upstream: URL, kind: String, from: String, n: Int) {
        let pfx = relayLog
        let r = AirPlayRelay.upstreamRequest(upstream, server: relayServer, authHeaders: relayAuth,
                                             range: AirPlayRelay.upstreamRange(AirPlayRelay.range(head), url: upstream))
        let cid = ObjectIdentifier(c)
        let base = relayBase
        let t0 = Date()
        let s = AirPlayRelayStream(conn: c, queue: queue, head: req.method == "HEAD", url: upstream,
                                   rewrite: { [weak self] text, url in
                                       guard let self, var t = self.relay else { return "" }
                                       let out = AirPlayRelay.rewrite(text, base: url,
                                                                      keep: { $0.hasPrefix(base + "/") },
                                                                      link: { t.link($0, base: base) })
                                       if self.relay?.code == t.code { self.relay = t }
                                       return out
                                   },
                                   done: { [weak self] in self?.relayStreams[cid] = nil; self?.relayLastDone = Date() },
                                   report: { status, bytes, err in
                                       let failed = err != nil || (status ?? 0) >= 400 || status == nil
                                       guard AirPlayRelay.shouldLog(kind: kind, count: n, failed: failed) else { return }
                                       DebugLog.write(AirPlayRelay.logLine(kind: kind + (kind == "segment" ? " #\(n)" : ""),
                                                                           from: from, status: status, bytes: bytes,
                                                                           seconds: Date().timeIntervalSince(t0), error: err,
                                                                           prefix: pfx))
                                   })
        relayStreams[cid] = s
        s.start(r)
    }

    // MARK: Cast relay (Cast/CastRelay.swift)

    /// Relays a Cast stream through this Mac (bound to `host`, the address toward the Cast device): a new random
    /// session code, the stream's local link (nil: the relay couldn't start → the caller falls back).
    func serveCastRelay(_ upstream: URL, server: URL?, auth: [String: String], host: String) async -> URL? {
        await serveRelay(upstream, server: server, auth: auth, host: host, owner: "cast")
    }

    /// One more server link (a poster) in the running Cast relay session; nil when no Cast relay runs.
    func castRelayLink(_ upstream: URL) -> URL? {
        queue.sync {
            guard relayOwner == "cast", var t = relay else { return nil }
            let l = t.link(upstream, base: relayBase)
            relay = t
            return URL(string: l)
        }
    }

    /// True while a Cast relay session runs (tests, log).
    var castRelayActive: Bool { queue.sync { relayOwner == "cast" && relay != nil } }

    /// Seconds since the relay last finished sending something to the TV (0 while a request runs).
    func relayIdle() -> TimeInterval { queue.sync { relayStreams.isEmpty ? Date().timeIntervalSince(relayLastDone) : 0 } }

    /// The longest segment (s) in the media playlists fetched ahead (0: none kept).
    func relayLongestSegment() -> Double {
        queue.sync {
            relayCache.values.compactMap { String(data: $0, encoding: .utf8) }
                .filter { AirPlayRelay.kind(of: $0) == .media }.map(AirPlayHLS.longestSegment).max() ?? 0
        }
    }

    /// Whether a local path still resolves in the relay (after a stop it must not).
    func relayResolves(_ path: String) -> Bool { queue.sync { AirPlayRelay.lookup(path, table: relay) != nil } }

    /// Cast ended: the table is forgotten, running relays cut, the listener closed unless a Cast subtitle still uses it.
    func stopCastRelay() {
        queue.sync {
            guard relayOwner == "cast" else { return }
            relayOwner = ""
            hlsToken = ""; hlsMaster = ""; hlsSubs = ""; hlsCues = []
            relay = nil; relayBase = ""; relayServer = nil; relayAuth = [:]
            relayCache = [:]; relayCounts = [:]
            stopReadAhead()
            for s in relayStreams.values { s.cancel() }
            relayStreams = [:]
            DebugLog.write("cast: relay stopped")
            if token.isEmpty, listener != nil {
                listener?.cancel(); listener = nil; port = nil; boundHost = nil
            }
        }
    }

    func stop() {
        queue.async {
            guard self.listener != nil else { return }
            guard self.hlsToken.isEmpty else {   // AirPlay still uses the server: only the Cast subtitle goes
                self.token = ""; self.vtt = Data(); return
            }
            self.listener?.cancel(); self.listener = nil; self.port = nil; self.boundHost = nil
            self.token = ""; self.vtt = Data()
            DebugLog.write("cast: subtitle server stopped")
        }
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        read(c, Data())
        // Never keep a stuck client (a relayed stream runs as long as the TV reads it)
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self else { c.cancel(); return }
            if self.relayStreams[ObjectIdentifier(c)] == nil, self.relayAheadConns[ObjectIdentifier(c)] == nil { c.cancel() }
        }
    }

    private func read(_ c: NWConnection, _ got: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, err in
            guard let self else { c.cancel(); return }
            var buf = got
            if let data { buf.append(data) }
            if CastHTTP.headComplete(buf) || done || err != nil || buf.count > 32_768 {
                self.answer(c, CastHTTP.parse(buf), head: buf)
            } else {
                self.read(c, buf)
            }
        }
    }

    private func answer(_ c: NWConnection, _ req: CastHTTP.Request?, head: Data) {
        if let req, relay != nil, relayRequest(c, req, head: head) { return }
        if let req, req.path.hasPrefix("/hls/"), let r = hlsResponse(req) {
            let what = AirPlayHLS.fetchName(req.path)
            if fetchesLogged.insert("hls \(what)").inserted { DebugLog.write("airplay: TV/player fetched \(what)") }
            c.send(content: r.data, completion: .contentProcessed { _ in c.cancel() })
            return
        }
        let r = CastHTTP.respond(req, token: token, vtt: vtt)
        if r.status != 404, let req {
            var from = "?"
            if case .hostPort(let h, _) = c.endpoint { from = "\(h)".components(separatedBy: "%").first ?? "\(h)" }
            let key = "\(req.method) \(from)"
            if fetchesLogged.insert(key).inserted { DebugLog.write("cast: TV fetched the subtitle (\(req.method), from \(from))") }
        } else {
            DebugLog.write("cast: subtitle server: 404 for \(req?.method ?? "a bad request")")
        }
        c.send(content: r.data, completion: .contentProcessed { _ in c.cancel() })
    }
}
#endif

#if canImport(IOKit)
/// Keeps the Mac from idle sleep while the TV may still fetch the subtitle from it.
@MainActor
enum CastSubAwake {
    private static var id: IOPMAssertionID = 0
    static func set(_ on: Bool) {
        if on, id == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn), "Cove Cast subtitles" as CFString, &id)
        } else if !on, id != 0 {
            IOPMAssertionRelease(id); id = 0
        }
    }
}
#endif

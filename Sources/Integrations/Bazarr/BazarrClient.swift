import Foundation

// Bazarr's API: request shapes (pure, tested in Tests/BazarrClientTests.swift) and the one place that sends them.
// Auth is the X-API-KEY header (bazarr/api/utils.py `authenticate`). GETs carry their arguments in the query;
// POST / PATCH / DELETE send them as a form body, exactly like Bazarr's own web page (frontend/src/apis/raw/base.ts).
// Booleans are the strings "True" / "False" Bazarr compares against. The key and the address are never logged.

enum BazarrAPI {
    struct Request: Equatable {
        let method: String
        let path: String                 // below the address, with the query
        var form: [(String, String)] = []
        var timeout: TimeInterval = 30

        static func == (a: Request, b: Request) -> Bool {
            a.method == b.method && a.path == b.path && a.timeout == b.timeout
                && a.form.map { $0.0 + "=" + $0.1 } == b.form.map { $0.0 + "=" + $0.1 }
        }
        /// application/x-www-form-urlencoded body (nil for GET).
        var body: Data? { method == "GET" ? nil : Data(BazarrAPI.encode(form).utf8) }
        var contentType: String? { method == "GET" ? nil : "application/x-www-form-urlencoded" }
    }

    /// Strict percent-encoding for query and form values (paths with spaces, &, +, brackets…).
    nonisolated static func q(_ s: String) -> String {
        var ok = CharacterSet.alphanumerics
        ok.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: ok) ?? s
    }
    nonisolated static func encode(_ pairs: [(String, String)]) -> String {
        pairs.map { q($0.0) + "=" + q($0.1) }.joined(separator: "&")
    }
    nonisolated static func tf(_ b: Bool) -> String { b ? "True" : "False" }

    /// "bazarr.example.com" → "https://bazarr.example.com" (https unless http is written), no trailing / or /api.
    nonisolated static func normalizedAddress(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            if s.contains("://") { return nil }   // another scheme (ftp://…)
            s = "https://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        if s.lowercased().hasSuffix("/api") { s.removeLast(4) }
        while s.hasSuffix("/") { s.removeLast() }
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
              u.host?.isEmpty == false else { return nil }
        return s
    }

    // MARK: Reading

    nonisolated static func status() -> Request { Request(method: "GET", path: "/api/system/status", timeout: 15) }
    nonisolated static func settings() -> Request { Request(method: "GET", path: "/api/system/settings", timeout: 20) }
    nonisolated static func languages() -> Request { Request(method: "GET", path: "/api/system/languages", timeout: 20) }
    /// Bazarr's job queue (Translate and Sync run there in the background; the PATCH returns 204 at once).
    nonisolated static func jobs() -> Request { Request(method: "GET", path: "/api/system/jobs", timeout: 15) }

    nonisolated static func moviesPage(start: Int, length: Int) -> Request {
        Request(method: "GET", path: "/api/movies?start=\(start)&length=\(length)", timeout: 60)
    }
    nonisolated static func movies(ids: [Int]) -> Request {
        Request(method: "GET", path: "/api/movies?" + ids.map { "radarrid%5B%5D=\($0)" }.joined(separator: "&"))
    }
    nonisolated static func seriesPage(start: Int, length: Int) -> Request {
        Request(method: "GET", path: "/api/series?start=\(start)&length=\(length)", timeout: 60)
    }
    nonisolated static func episodes(seriesId: Int) -> Request {
        Request(method: "GET", path: "/api/episodes?seriesid%5B%5D=\(seriesId)", timeout: 45)
    }
    nonisolated static func episodes(ids: [Int]) -> Request {
        Request(method: "GET", path: "/api/episodes?" + ids.map { "episodeid%5B%5D=\($0)" }.joined(separator: "&"))
    }
    nonisolated static func history(_ kind: BazarrEvent.Kind, length: Int = 20) -> Request {
        Request(method: "GET", path: "/api/\(kind == .movie ? "movies" : "episodes")/history?start=0&length=\(length)", timeout: 20)
    }

    // MARK: The title a window works on

    /// A film (radarrId) or an episode (sonarrEpisodeId + its show's sonarrSeriesId).
    enum Target: Equatable, Hashable, Sendable {
        case movie(radarrId: Int)
        case episode(seriesId: Int, episodeId: Int)
        var mediaType: String { if case .movie = self { return "movie" }; return "episode" }
        var mediaId: Int {
            switch self { case .movie(let r): return r; case .episode(_, let e): return e }
        }
    }

    // MARK: Manual search + download

    /// GET /api/providers/movies?radarrid= / episodes?episodeid=. Bazarr asks every provider: allow 90 s.
    nonisolated static func manualSearch(_ t: Target) -> Request {
        switch t {
        case .movie(let r): return Request(method: "GET", path: "/api/providers/movies?radarrid=\(r)", timeout: 90)
        case .episode(_, let e): return Request(method: "GET", path: "/api/providers/episodes?episodeid=\(e)", timeout: 90)
        }
    }

    /// POST the same path with provider + subtitle (as GET returned them) + hi / forced / original_format.
    nonisolated static func download(_ t: Target, _ c: BazarrCandidate) -> Request {
        var form: [(String, String)]
        let path: String
        switch t {
        case .movie(let r): path = "/api/providers/movies"; form = [("radarrid", "\(r)")]
        case .episode(let s, let e): path = "/api/providers/episodes"; form = [("seriesid", "\(s)"), ("episodeid", "\(e)")]
        }
        form += [("hi", tf(c.hi)), ("forced", tf(c.forced)), ("original_format", tf(false)),
                 ("provider", c.provider), ("subtitle", c.subtitle)]
        return Request(method: "POST", path: path, form: form, timeout: 120)
    }

    // MARK: Sync / translate (PATCH /api/subtitles)

    struct SyncOptions: Equatable {
        var reference: String? = nil           // nil = automatic (the video's own audio)
        var maxOffsetSeconds: Int = 60
        var noFixFramerate = true
        var gss = true
    }

    nonisolated static func sync(_ t: Target, _ s: BazarrSubtitle, _ o: SyncOptions) -> Request? {
        guard s.isExternal, let p = s.path else { return nil }
        var form: [(String, String)] = [("action", "sync"), ("language", s.code2), ("path", p), ("type", t.mediaType),
                                        ("id", "\(t.mediaId)"), ("forced", tf(s.forced)), ("hi", tf(s.hi))]
        if let r = o.reference, !r.isEmpty { form.append(("reference", r)) }
        form += [("max_offset_seconds", "\(max(1, o.maxOffsetSeconds))"), ("no_fix_framerate", tf(o.noFixFramerate)),
                 ("gss", tf(o.gss))]
        return Request(method: "PATCH", path: "/api/subtitles", form: form, timeout: 300)
    }

    /// `language` is the TARGET language (code2); the source file is `s`.
    nonisolated static func translate(_ t: Target, _ s: BazarrSubtitle, to language: String) -> Request? {
        guard s.isExternal, let p = s.path, !language.isEmpty else { return nil }
        return Request(method: "PATCH", path: "/api/subtitles",
                       form: [("action", "translate"), ("language", language), ("path", p), ("type", t.mediaType),
                              ("id", "\(t.mediaId)"), ("forced", tf(s.forced)), ("hi", tf(s.hi))], timeout: 600)
    }

    /// GET /api/subtitles?subtitlesPath=&radarrMovieId= | sonarrEpisodeId= (the Sync Reference choices).
    nonisolated static func syncReferences(_ t: Target, path: String) -> Request {
        let idPart: String
        switch t {
        case .movie(let r): idPart = "radarrMovieId=\(r)"
        case .episode(_, let e): idPart = "sonarrEpisodeId=\(e)"
        }
        return Request(method: "GET", path: "/api/subtitles?subtitlesPath=\(q(path))&\(idPart)", timeout: 45)
    }

    // MARK: Delete (the only destructive call)

    /// DELETE /api/movies/subtitles | /api/episodes/subtitles. nil — nothing is sent — unless the subtitle is an
    /// external subtitle FILE in the video's own folder (`mediaPath` is Bazarr's path of the video). Bazarr lists
    /// other titles' files under some titles; deleting one of those would remove the wrong film's subtitle.
    nonisolated static func delete(_ t: Target, _ s: BazarrSubtitle, mediaPath: String) -> Request? {
        guard BazarrMatcher.canDelete(s, mediaPath: mediaPath), let p = s.path else { return nil }
        var form: [(String, String)]
        let path: String
        switch t {
        case .movie(let r): path = "/api/movies/subtitles"; form = [("radarrid", "\(r)")]
        case .episode(let sid, let e): path = "/api/episodes/subtitles"; form = [("seriesid", "\(sid)"), ("episodeid", "\(e)")]
        }
        form += [("language", s.code2), ("forced", tf(s.forced)), ("hi", tf(s.hi)), ("path", p)]
        return Request(method: "DELETE", path: path, form: form, timeout: 60)
    }

    // MARK: Search missing / scan disk

    enum TitleAction: String { case searchMissing = "search-missing", scanDisk = "scan-disk" }

    /// Films: PATCH /api/movies?radarrid=&action=. Episodes: Bazarr has no per-episode action, so the episode's
    /// SHOW is used (PATCH /api/series?seriesid=&action=), as Bazarr's own series page does.
    nonisolated static func titleAction(_ t: Target, _ a: TitleAction) -> Request {
        switch t {
        case .movie(let r):
            return Request(method: "PATCH", path: "/api/movies", form: [("radarrid", "\(r)"), ("action", a.rawValue)], timeout: 300)
        case .episode(let s, _):
            return Request(method: "PATCH", path: "/api/series", form: [("seriesid", "\(s)"), ("action", a.rawValue)], timeout: 300)
        }
    }

    // MARK: Errors

    enum Action: String { case test, load, search, download, sync, translate, delete, searchMissing, scanDisk }

    /// nil = success; else a plain sentence (Bazarr's codes per bazarr/api/*).
    nonisolated static func message(status: Int, action: Action, body: String? = nil) -> String? {
        switch status {
        case 200..<300: return nil
        case 0: return "Couldn't reach Bazarr. Check the address in Settings \u{2192} Connect \u{2192} Bazarr."
        case 401, 403: return "Bazarr refused the API key. Check it in Settings \u{2192} Connect \u{2192} Bazarr."
        case 404:
            if action == .test { return "No Bazarr answered at this address (not found). Check the address." }
            return "Bazarr doesn't know this title any more (not found)."
        case 409: return "Bazarr couldn't change the subtitle file \u{2014} check Bazarr's log (permissions or path mapping)."
        case 415: return "Picture-based subtitles can't be used for this."
        case 501: return "Bazarr needs the subtitle's file for this."
        case 502: return "Translation failed \u{2014} check Bazarr's log."
        case 500:
            switch action {
            case .delete: return "Subtitle file not found or not allowed to delete \u{2014} check Bazarr's log."
            case .sync, .translate: return "Subtitle file not found \u{2014} path mapping?"
            case .search, .download, .searchMissing:
                return "Bazarr ran into a problem" + (body.map { ": " + $0 } ?? " \u{2014} check Bazarr's log.")
            default: return "Bazarr ran into a problem (error 500)" + (body.map { ": " + $0 } ?? ".")
            }
        case -1: return "Bazarr took too long to answer. Try again."
        default: return "Bazarr answered with error \(status)" + (body.map { ": " + $0 } ?? ".")
        }
    }
}

extension BazarrAPI {
    /// A plain http address is only allowed on the home network (same rule as the server sign-in warning,
    /// ConnectionSecurity.isPrivate): over the internet the API key would travel unencrypted. nil = fine.
    nonisolated static func addressProblem(_ address: String) -> String? {
        guard let n = normalizedAddress(address), let u = URL(string: n), u.scheme?.lowercased() == "http" else { return nil }
        if ConnectionSecurity.isPrivate(u.host ?? "") { return nil }
        return "This address uses plain http and isn't on your home network, so the API key could be read on the way. Use Bazarr's https address."
    }
}

/// The address + key of this Mac's Bazarr (one per Mac, not per media server; admins only).
@MainActor
final class BazarrConnection: ObservableObject {
    static let shared = BazarrConnection()
    static let addressKey = "bazarrAddress", keyName = "bazarrApiKey", liveKey = "bazarrLive"

    @Published var address: String = UserDefaults.standard.string(forKey: addressKey) ?? ""
    @Published private(set) var hasKey: Bool = SealedPrefs.get(keyName) != nil
    @Published var status: String?
    @Published var version: String?

    var configured: Bool { hasKey && BazarrAPI.normalizedAddress(address) != nil && BazarrAPI.addressProblem(address) == nil }

    /// Refused (returns the reason, nothing saved) for a public plain-http address.
    @discardableResult
    func saveAddress(_ a: String) -> String? {
        if let problem = BazarrAPI.addressProblem(a) { status = problem; return problem }
        let n = BazarrAPI.normalizedAddress(a) ?? a.trimmingCharacters(in: .whitespaces)
        guard n != address else { return nil }
        address = n; UserDefaults.standard.set(n, forKey: Self.addressKey)
        BazarrStore.shared.reset()
        return nil
    }
    func setKey(_ k: String?) {
        let t = k?.trimmingCharacters(in: .whitespacesAndNewlines)
        SealedPrefs.set(t?.isEmpty == true ? nil : t, for: Self.keyName)
        hasKey = SealedPrefs.get(Self.keyName) != nil
        BazarrStore.shared.reset()
        BazarrLive.shared.evaluate()
    }
    func disconnect() { setKey(nil); version = nil; status = "Disconnected." }

    /// One call. Returns (status, body); status 0 = not reachable, -1 = timed out.
    func send(_ req: BazarrAPI.Request) async -> (Int, Data) {
        // Never send the key over plain http on the internet (an address saved before this rule)
        guard BazarrAPI.addressProblem(address) == nil,
              let base = BazarrAPI.normalizedAddress(address), let u = URL(string: base + req.path) else { return (0, Data()) }
        var r = URLRequest(url: u, timeoutInterval: req.timeout)
        r.httpMethod = req.method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let k = SealedPrefs.get(Self.keyName) { r.setValue(k, forHTTPHeaderField: "X-API-KEY") }
        if let ct = req.contentType { r.setValue(ct, forHTTPHeaderField: "Content-Type") }
        r.httpBody = req.body
        let label = req.method + " " + (req.path.split(separator: "?").first.map(String.init) ?? "")
        do {
            let (d, resp) = try await Net.session.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if !(200..<300).contains(code) { DebugLog.write("bazarr: \(label) HTTP \(code)") }
            return (code, d)
        } catch {
            let e = error as NSError
            DebugLog.write("bazarr: \(label) failed \(e.domain) \(e.code)")
            if e.domain == NSURLErrorDomain && e.code == NSURLErrorTimedOut { return (-1, Data()) }
            return (0, Data())
        }
    }

    /// Sends and maps the error. nil = OK.
    func run(_ req: BazarrAPI.Request, _ action: BazarrAPI.Action) async -> String? {
        let (c, d) = await send(req)
        if Task.isCancelled { return nil }
        return BazarrAPI.message(status: c, action: action, body: BazarrDecode.errorText(d))
    }

    /// The newest job id in Bazarr's queue (0 when unknown): taken before an action, so the jobs it starts are found.
    func lastJobId() async -> Int {
        let (c, d) = await send(BazarrAPI.jobs())
        guard (200..<300).contains(c) else { return 0 }
        return BazarrDecode.jobs(d).map(\.id).max() ?? 0
    }

    /// Translate / Sync: wait until the background job they started in Bazarr has finished.
    /// nil = done (or no job seen: Bazarr ran it inline); a message = the job failed or did not finish in time.
    /// Cancelled (window closed) = returns nil at once; the caller checks Task.isCancelled.
    func waitForJobs(after lastId: Int, action: BazarrAPI.Action, subtitlePath: String? = nil, from: String? = nil,
                     to: String? = nil, limit: TimeInterval = 15 * 60) async -> String? {
        let start = Date()
        var seen = false
        while Date().timeIntervalSince(start) < limit {
            try? await Task.sleep(for: .seconds(seen ? 4 : 2))
            if Task.isCancelled { return nil }
            let (c, d) = await send(BazarrAPI.jobs())
            if Task.isCancelled { return nil }
            guard (200..<300).contains(c) else { continue }
            let mine = BazarrJobs.mine(BazarrDecode.jobs(d), after: lastId, action: action, subtitlePath: subtitlePath,
                                       from: from, to: to)
            if mine.isEmpty {
                // No job after ~20 s: nothing queued for it (finished inline) -> carry on
                if !seen && Date().timeIntervalSince(start) > 20 { return nil }
                continue
            }
            seen = true
            switch BazarrJobs.state(mine) {
            case .running: continue
            case .done: DebugLog.write("bazarr: \(action) job finished"); return nil
            case .failed: DebugLog.write("bazarr: \(action) job failed"); return BazarrJobs.failedMessage(action)
            }
        }
        DebugLog.write("bazarr: \(action) job still running after \(Int(limit)) s")
        return "Bazarr is still working on it. The subtitle appears by itself when it's ready."
    }

    /// GET /api/system/status → "Connected · Bazarr 1.6.2".
    @discardableResult
    func test() async -> String {
        let (c, d) = await send(BazarrAPI.status())
        let s: String
        if (200..<300).contains(c), let v = BazarrDecode.version(d) {
            version = v
            s = "Connected \u{00B7} Bazarr \(v)"
            DebugLog.write("bazarr: test OK (version \(v))")
        } else if (200..<300).contains(c) {
            s = "Something answered, but it doesn't look like Bazarr. Check the address."
        } else {
            s = BazarrAPI.message(status: c, action: .test) ?? "Couldn't reach Bazarr."
        }
        status = s
        return s
    }
}

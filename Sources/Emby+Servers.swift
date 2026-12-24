import Foundation
import os

extension Emby {
    /// Asks the server what it is ("Jellyfin Server" in ProductName) and remembers the answer per server.
    static func detectJellyfin(_ s: String) async -> Bool? { await publicInfo(s)?.jellyfin }

    /// One /System/Info/Public read: whether it is Jellyfin, and its version.
    static func publicInfo(_ s: String) async -> (jellyfin: Bool, version: String?)? {
        guard let u = URL(string: s + "/System/Info/Public"),
              let (data, _) = try? await Net.session.data(for: URLRequest(url: u, timeoutInterval: 10)),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return Self.parseInfo(j)
    }

    nonisolated static func parseInfo(_ j: [String: Any]) -> (jellyfin: Bool, version: String?) {
        (((j["ProductName"] as? String) ?? "").localizedCaseInsensitiveContains("jellyfin"), j["Version"] as? String)
    }

    func refreshServerKind() async {
        let s = server
        let key = "jellyfin-" + s.lowercased()
        isJellyfin = d.bool(forKey: key)
        ReportIssue.note(server: s, jellyfin: isJellyfin, version: d.string(forKey: "serverVersion-" + s.lowercased()))
        guard let info = await Self.publicInfo(s) else { return }
        let j = info.jellyfin
        d.set(j, forKey: key)
        if server == s { isJellyfin = j }       // the user may have switched server meanwhile
        if server == s { Task { await probeCoveHelper() } }   // optional plugin; never awaited by callers
        // Server version for the bug report (Report an issue…), cached per server (same answer, no second request)
        if let v = info.version { d.set(v, forKey: "serverVersion-" + s.lowercased()) }
        if server == s {
            ReportIssue.note(server: s, jellyfin: j, version: d.string(forKey: "serverVersion-" + s.lowercased()))
        }
    }

    /// At launch: a server whose kind is already known gets checked in the background (Home doesn't wait);
    /// an unknown one is still asked first, so the first requests use the right flavour.
    func refreshServerKindForLaunch() async {
        if d.object(forKey: "jellyfin-" + server.lowercased()) != nil {
            isJellyfin = d.bool(forKey: "jellyfin-" + server.lowercased())
            Task { await refreshServerKind() }
        } else {
            await refreshServerKind()
        }
    }

    /// The list goes to the preferences file, its sign-in tokens sealed (ServerStore). Keychain storage tested in
    /// v1.20.4-beta.12/13 and dropped: self-signed builds get a Keychain permission prompt after every update
    /// (errSecAuthFailed -25293).
    func saveServers() { ServerStore.save(servers, to: d) }

    func upsert(_ e: SavedServer) {
        if let i = servers.firstIndex(where: { $0.id == e.id }) { servers[i] = e } else { servers.append(e) }
        saveServers()
    }

    /// Picks https when the user typed no scheme and the server answers on it; otherwise http, as before.
    static func resolveAddress(_ raw: String) async -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hasScheme(t) else { return normalize(t) }
        let secure = normalize("https://" + t)
        // Ports that only speak https (Emby/Jellyfin's 8920, 443): never fall back to plain http there
        if let p = URL(string: secure)?.port, p == 8920 || p == 443 { return secure }
        if let u = URL(string: secure + "/System/Info/Public"),
           let (_, r) = try? await Net.session.data(for: URLRequest(url: u, timeoutInterval: 5)),
           (r as? HTTPURLResponse)?.statusCode == 200 { return secure }
        return normalize(t)
    }

    /// Renames a saved server (empty keeps the old name).
    func renameServer(_ e: SavedServer, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let i = servers.firstIndex(where: { $0.id == e.id }) else { return }
        servers[i].name = n; saveServers()
    }

    /// "Jellyfin" or "Emby", as last detected for that server.
    func kindLabel(_ e: SavedServer) -> String { d.bool(forKey: "jellyfin-" + e.id) ? "Jellyfin" : "Emby" }

    func removeServer(_ e: SavedServer) {
        // Removing the server we're signed in to (Classic settings allow it) signs out first: its token is revoked
        if e.id == server.lowercased(), loggedIn { logout() }
        else if let t = e.token { revoke(server: e.url, token: t) }
        // Other users' sign-ins kept for this server (profile menu → switch user) end on the server too
        let others = TokenHygiene.otherUserTokens(server: e.url, skipping: e.token, ProfileUserStore.all())
        for t in others { revoke(server: e.url, token: t, quiet: true) }
        for k in ProfileUserStore.all().keys where ProfileUserStore.split(k)?.server == e.id {
            if let p = ProfileUserStore.split(k) { ProfileUserStore.forget(server: e.url, userId: p.userId) }
        }
        servers.removeAll { $0.id == e.id }
        saveServers()
        ImageCache.shared.clear()
        SubtitleCache.shared.removeServer(e.url)
        SavedLists.shared.removeServer(e.url)
        PlaybackReportingStore.shared.removeServer(e.url)
        NotInterestedStore.shared.removeServer(e.url)   // Discover's ✕ list for this server
    }

    /// Ends the session on the server too, so the token stops working there (and leaves its Devices list).
    /// In the background: signing out must still work when the server can't be reached. When the server doesn't
    /// confirm it (offline, error), a short message says so, because the sign-in may still be valid there.
    func revoke(server s: String, token t: String, quiet: Bool = false) {
        guard var r = TokenHygiene.logoutRequest(server: s, token: t) else { return }
        authorize(&r, token: t)
        let req = r
        Task.detached {
            let status = await Emby.revokeStatus(req)
            DebugLog.write("sign-out: revoke token, server answered \(status.map(String.init) ?? "no answer")")
            guard !Emby.revokeConfirmed(status: status), !quiet else { return }
            await MainActor.run { GlassMessage.show(Emby.signOutUnconfirmedTitle, Emby.signOutUnconfirmedText) }
        }
    }

    /// HTTP status of the sign-out call, nil when the server couldn't be reached.
    nonisolated static func revokeStatus(_ r: URLRequest) async -> Int? {
        guard let (_, resp) = try? await Net.session.data(for: r) else { return nil }
        return (resp as? HTTPURLResponse)?.statusCode
    }

    /// The server ended the session (Emby answers 204/200, Jellyfin 204).
    nonisolated static func revokeConfirmed(status: Int?) -> Bool {
        guard let status else { return false }
        return (200..<300).contains(status)
    }

    nonisolated static let signOutUnconfirmedTitle = "Signed out"
    nonisolated static let signOutUnconfirmedText =
        "Signed out on this Mac; the server didn't confirm the sign-out. To be sure, remove this Mac in the server's Devices page."


    static func hasScheme(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.hasPrefix("http://") || l.hasPrefix("https://")
    }

    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)   // pasted addresses often end in a newline
        if !hasScheme(s) { s = "http://" + s }                          // (a host named "httpnas" is a host)
        // An address copied from the browser: drop "#!/home", "?query" and the web app's path ("/web/index.html")
        if let i = s.firstIndex(where: { $0 == "#" || $0 == "?" }) { s = String(s[..<i]) }
        if let r = s.range(of: "/web/", options: .caseInsensitive) { s = String(s[..<r.lowerBound]) }
        else if s.lowercased().hasSuffix("/web") { s.removeLast(4) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    enum ResumeResult: Equatable { case ok, expired, unreachable }

    /// Signs in with a remembered token. The token is forgotten only when the server rejects it (401/403).
    /// When the server can't be reached (offline, timeout, server error) it is kept, so the next try still works.
    func resume(_ e: SavedServer) async -> ResumeResult {
        guard let t = e.token, let u = e.userId,
              let url = URL(string: "\(e.url)/Users/\(u)") else { return .expired }
        var r = URLRequest(url: url)
        authorize(&r, token: t)
        r.timeoutInterval = 10
        guard let (_, resp) = try? await Net.session.data(for: r) else { return .unreachable }
        switch (resp as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: break
        case 401, 403:
            var x = e; x.token = nil; x.userId = nil; upsert(x)
            return .expired
        default: return .unreachable
        }
        resetSession()
        server = e.url; token = t; userId = u
        d.set(server, forKey: "server"); d.set(u, forKey: "uid")
        await refreshServerKindForLaunch()
        await ensureLibs()      // the top bar lists every library whatever page shows first
        return .ok
    }

    func serverName(_ s: String) async -> String? {
        guard let u = URL(string: s + "/System/Info/Public"),
              let (data, _) = try? await Net.session.data(for: URLRequest(url: u, timeoutInterval: 10)),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return j["ServerName"] as? String
    }

    func resetSession() {
        boxFilms = [:]; boxLoading = []
        playing = nil; libs = []; played = [:]; faved = [:]
        libsFlight = SingleFlight()   // a load still running for the previous server/user is not joined
        // Resume points and image tags/previews are keyed by item id only, so they must not carry over to
        // another server or user
        positions = [:]
        Self.imageTags.withLock { $0.removeAll() }
        BlurHash.hashes.withLock { $0.removeAll() }
    }

    /// Back to the server list, staying signed in on this server.
    func switchServer() {
        resetSession()
        token = ""; userId = ""; coveHelper = nil
        d.removeObject(forKey: "token"); d.removeObject(forKey: "uid")
    }
}

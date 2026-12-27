import Foundation
import os

extension Emby {
    /// A short explanation of a failed request, for the screen.
    static func describe(_ error: Error, server name: String = "the server") -> String {
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet: return "You're offline. Check your network connection."
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot, .clientCertificateRejected, .secureConnectionFailed:
                return "\(name) has a certificate Cove can't trust, so the connection was refused."
            case .userAuthenticationRequired: return "\(name) didn't accept the sign-in."
            case .badServerResponse: return "\(name) answered with an error. Try again in a moment."
            case .cancelled: return ""
            default: return "Can't reach \(name). Check that it's running and that you're on the right network."
            }
        }
        if error is DecodingError { return "\(name) sent an answer Cove couldn't read." }
        return "Something went wrong talking to \(name)."
    }

    func noteFailure(_ error: Error) {
        let m = Self.describe(error, server: currentServerName)
        if !m.isEmpty, lastFailure != m { lastFailure = m }
    }

    /// A 401 can come from one endpoint the user isn't allowed to use, so check the sign-in itself before
    /// telling the user it expired.
    func checkSession() {
        guard !checkingSession, !sessionExpired, loggedIn, let u = URL(string: "\(server)/Users/\(userId)") else { return }
        checkingSession = true
        let t = token
        var r = URLRequest(url: u, timeoutInterval: 10)
        authorize(&r, token: t)
        Task {
            let status = ((try? await Net.session.data(for: r))?.1 as? HTTPURLResponse)?.statusCode
            checkingSession = false
            if status == 401, t == token { sessionExpired = true }
        }
    }

    /// "Sign in again" after the session expired: forget the token for this server and go back to the list.
    func expireSession() {
        sessionExpired = false
        if let i = servers.firstIndex(where: { $0.id == server.lowercased() }) {
            servers[i].token = nil; servers[i].userId = nil; saveServers()
        }
        switchServer()
    }

    /// Pictures are fetched with the token in headers (not in the link), so the saved image cache holds no token.
    func updateImageAuth() {
        ImageCache.shared.setAuth(server: server, headers: token.isEmpty ? [:]
            : ["X-Emby-Token": token, "Authorization": authHeader + ", Token=\"\(token)\""])
    }

    /// Adds the token to a request in every form Emby and Jellyfin accept.
    func authorize(_ r: inout URLRequest, token t: String? = nil) {
        let t = t ?? token
        r.setValue(t, forHTTPHeaderField: "X-Emby-Token")
        r.setValue(authHeader + ", Token=\"\(t)\"", forHTTPHeaderField: "Authorization")
        Net.setLanguage(&r)
    }

    /// "macOS Keychain access was refused": shown once per launch, never repeated, Cove keeps working signed out.
    func askAfterKeychainRefusal() async {
        guard KeychainVault.shared.takeDeniedAlert() else { return }
        let (i, _) = await GlassMessage.choose("Keychain access refused", KeychainVaultText.deniedText,
                                               choices: ["Sign in again", "Stop using the Keychain", "Later"], offerDontAsk: false)
        let choice = KeychainVaultText.choice(i)
        KeychainVault.shared.handle(choice)
        if choice == .signInAgain, !loggedIn { switchServer() }
    }

    /// The server lists Cove under Devices / Activity with this version: the installed app's own number
    /// (e.g. 1.15.12), so it is always current after an update. "1.0" only when run without an app bundle.
    var authHeader: String {
        "MediaBrowser Client=\"Cove\", Device=\"Mac\", DeviceId=\"\(deviceId)\", Version=\"\(AppVersion.number)\""
    }

    /// `name`: what to call the server in the list; empty uses the name the server reports.
    func login(server raw: String, user: String, pw: String, name label: String = "") async throws {
        let s = Self.normalize(raw)
        guard let authURL = URL(string: s + "/Users/AuthenticateByName"), authURL.host != nil else { throw URLError(.badURL) }
        var r = URLRequest(url: authURL)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Jellyfin only reads `Authorization`; Emby reads either
        r.setValue(authHeader, forHTTPHeaderField: "Authorization")
        r.setValue(authHeader, forHTTPHeaderField: "X-Emby-Authorization")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["Username": user, "Pw": pw])
        let (data, resp) = try await Net.session.data(for: r)
        switch (resp as? HTTPURLResponse)?.statusCode ?? 200 {
        case 200..<300: break
        case 401, 403: throw LoginError.wrongPassword
        default: throw URLError(.badServerResponse)
        }
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let t = j["AccessToken"] as? String,
              let u = (j["User"] as? [String: Any])?["Id"] as? String
        else { throw URLError(.userAuthenticationRequired) }
        resetSession()
        server = s; token = t; userId = u
        d.set(s, forKey: "server"); d.set(u, forKey: "uid")
        await refreshServerKind()
        await ensureLibs()      // the top bar lists every library whatever page shows first
        let typed = label.trimmingCharacters(in: .whitespaces)
        let name = typed.isEmpty ? (await serverName(s) ?? servers.first { $0.id == s.lowercased() }?.name ?? s) : typed
        upsert(SavedServer(url: s, name: name, user: user, token: t, userId: u))
    }

    /// Signs out of this server: forgets its token but keeps it (and the username) in the list.
    func logout() {
        revoke(server: server, token: token)
        ImageCache.shared.clear()
        SubtitleCache.shared.removeServer(server)
        SavedLists.shared.removeServer(server)
        PlaybackReportingStore.shared.removeServer(server)
        NotInterestedStore.shared.removeServer(server)   // Discover's ✕ list for this server
        if let i = servers.firstIndex(where: { $0.id == server.lowercased() }) {
            servers[i].token = nil; servers[i].userId = nil; saveServers()
        }
        resetSession()
        token = ""; userId = ""
        d.removeObject(forKey: "token"); d.removeObject(forKey: "uid")
        BazarrLive.shared.stop("signed out")   // Bazarr's live connection is for signed-in admins only
    }
}

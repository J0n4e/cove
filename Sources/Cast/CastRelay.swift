import Foundation

// Cast relay (audit B8): the Chromecast never gets a link with the sign-in token. As with AirPlay
// (Player/AirPlayRelay.swift), the stream, its nested playlists and segments, and the posters are handed out as
// `http://<lan-ip>:<port>/<random session code>/r/<opaque id>` by Cove's local server (CastSubtitleServer.swift),
// bound to the Mac's address toward the Cast device; Cove fetches each from the server with the token in the request
// headers. So a server only this Mac can reach (remote HTTPS, localhost) also casts. The relay stops when the cast
// ends (CastSession.end). If it can't start, the TV gets the server link as before, with a warning in the log.
// Pure parts are unit-tested in Tests/CastRelayTests.swift.

enum CastRelay {
    /// How the LOAD reaches the TV.
    enum Plan: Equatable {
        case relay(URL)    // through this Mac (no token)
        case direct(URL)   // fallback: the server link (carries the token)
        case fail(CastError)
    }

    /// The relay link when there is one; else the server link, unless the TV can't reach that server anyway.
    nonisolated static func plan(relayed: URL?, direct: URL, server: String) -> Plan {
        if let r = relayed { return .relay(r) }
        return CastStream.isLocalOnly(server) ? .fail(.localServer) : .direct(direct)
    }

    /// The LOAD's contentId: the relay link plus the PlaySessionId (not secret), so a re-attach still recognises our
    /// media (CastReconnect.mediaAlive). The local server ignores the query.
    nonisolated static func loadLink(_ relayed: URL, playSessionId: String) -> URL {
        guard !playSessionId.isEmpty, var c = URLComponents(url: relayed, resolvingAgainstBaseURL: false) else { return relayed }
        c.queryItems = [URLQueryItem(name: "ps", value: playSessionId)]
        return c.url ?? relayed
    }

    /// True when `url` would give the TV the token (its value, or one of the token's query names).
    nonisolated static func leaksToken(_ url: URL, token: String) -> Bool {
        let s = url.absoluteString
        return (!token.isEmpty && s.contains(token)) || AirPlayRelay.carriesKey(s)
    }

    /// A cast saved by a run that relayed it can't be re-attached after a relaunch: its relay is gone.
    nonisolated static func skipRestore(_ saved: SavedCast) -> Bool { saved.relayed == true }
}

extension CastSession {
    /// Starts the relay for `url` (the server stream) on the Mac's address toward the TV, falling back to the
    /// server link when it can't start. Sets `castRelayed`.
    func relayPlan(_ url: URL, emby: Emby) async -> CastRelay.Plan {
        var relayed: URL?
        #if canImport(Network)
        if let host = CastSubtitleServer.castHost(tv: channel?.remoteIP, local: channel?.localIP) {
            relayed = await CastSubtitleServer.shared.serveCastRelay(url, server: URL(string: emby.server),
                                                                     auth: PlayerModel.airPlayRelayAuth(emby), host: host)
        } else {
            DebugLog.write("cast: no LAN address for the relay")
        }
        #endif
        if let r = relayed, CastRelay.leaksToken(r, token: emby.token) { relayed = nil }   // never: belt and braces
        let plan = CastRelay.plan(relayed: relayed, direct: url, server: emby.server)
        switch plan {
        case .relay(let r):
            castRelayed = true
            DebugLog.write("cast: stream relayed through this Mac at \(r.host ?? "?"):\(r.port ?? 0)")
        case .direct:
            castRelayed = false
            DebugLog.write("cast: WARNING relay couldn't start, the TV gets the server link (with sign-in) as before")
        case .fail:
            castRelayed = false
            DebugLog.write("cast: relay couldn't start and the server is local only")
        }
        return plan
    }

    /// The posters for the TV: through the relay when it runs, else the server's links (fallback).
    func castImages(_ emby: Emby, _ item: Item) -> [URL] {
        var raw: [URL] = []
        if let b = item.backdropId, let u = CastStream.imageURL(server: emby.server, token: emby.token, keyName: emby.keyName, id: b, kind: "Backdrop") { raw.append(u) }
        if let u = CastStream.imageURL(server: emby.server, token: emby.token, keyName: emby.keyName, id: item.posterId, kind: "Primary") { raw.append(u) }
        guard castRelayed else { return raw }
        #if canImport(Network)
        return raw.compactMap { CastSubtitleServer.shared.castRelayLink($0) }
        #else
        return []
        #endif
    }

    /// Cast ended: the relay goes with it.
    func stopCastRelay() {
        guard castRelayed else { return }
        castRelayed = false
        #if canImport(Network)
        CastSubtitleServer.shared.stopCastRelay()
        #endif
    }
}

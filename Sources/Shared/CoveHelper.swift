import Foundation

/// The optional Cove Helper Emby server plugin (GET /CoveHelper/Info). Cove works without it; absent = nil.
struct CoveHelperInfo: Decodable, Equatable {
    struct PauseKeeper: Decodable, Equatable {
        var enabled: Bool?
        var running: Bool?
        var maxPauseMinutes: Int?
        var stopPlayerAtMax: Bool?
        var sessionsKeptAlive: Int64?
        var playersStopped: Int64?
        var pausedNow: Int?
        enum CodingKeys: String, CodingKey {
            case enabled = "Enabled", running = "Running", maxPauseMinutes = "MaxPauseMinutes"
            case stopPlayerAtMax = "StopPlayerAtMax", sessionsKeptAlive = "SessionsKeptAlive"
            case playersStopped = "PlayersStopped", pausedNow = "PausedNow"
        }
    }
    var name: String?
    var version: String?
    var capabilities: [String]?
    var pauseKeeper: PauseKeeper?
    enum CodingKeys: String, CodingKey {
        case name = "Name", version = "Version", capabilities = "Capabilities", pauseKeeper = "PauseKeeper"
    }

    static let learnMoreURL = URL(string: "https://github.com/J0n4e/cove-helper")!

    func has(_ capability: String) -> Bool {
        (capabilities ?? []).contains { $0.caseInsensitiveCompare(capability) == .orderedSame }
    }
    var pauseKeeperOn: Bool { has("pauseKeeper") && pauseKeeper?.enabled == true }

    /// nil for anything that isn't a valid answer (absent plugin, HTML error page, empty body).
    static func decode(_ data: Data) -> CoveHelperInfo? {
        guard let i = try? JSONDecoder().decode(CoveHelperInfo.self, from: data) else { return nil }
        return i
    }

    /// "Pause Keeper: on · keeps paused sessions alive (stops the player after N min)"
    var pauseKeeperLine: String {
        guard pauseKeeperOn else { return "Pause Keeper: off" }
        var s = "Pause Keeper: on · keeps paused sessions alive"
        if pauseKeeper?.stopPlayerAtMax == true, let m = pauseKeeper?.maxPauseMinutes, m > 0 {
            s += " (stops the player after \(m) min)"
        }
        return s
    }

    var countsLine: String? {
        guard let p = pauseKeeper else { return nil }
        return "\(p.sessionsKeptAlive ?? 0) kept alive · \(p.playersStopped ?? 0) players stopped · \(p.pausedNow ?? 0) paused now"
    }
}

extension Emby {
    /// Probes the plugin once per server (cached); never blocks, 3 s timeout, silent on failure. Jellyfin: always nil.
    func probeCoveHelper(force: Bool = false) async {
        let s = server, t = token
        guard !s.isEmpty, !t.isEmpty, !isJellyfin else { coveHelper = nil; return }
        let key = s.lowercased()
        if !force, let c = coveHelperCache[key] { coveHelper = c; return }
        guard let u = URL(string: s + "/CoveHelper/Info") else { return }
        var r = URLRequest(url: u, timeoutInterval: 3)
        authorize(&r, token: t)
        var info: CoveHelperInfo?
        if let (data, resp) = try? await Net.session.data(for: r),
           (resp as? HTTPURLResponse)?.statusCode == 200 { info = CoveHelperInfo.decode(data) }
        guard server == s else { return }   // switched server meanwhile
        coveHelperCache[key] = .some(info)
        coveHelper = info
    }
}

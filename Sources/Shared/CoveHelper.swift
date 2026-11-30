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
    /// Plugin 0.3.0-beta.5+: keeps short resume points the server would otherwise drop.
    struct ResumeKeeper: Decodable, Equatable {
        var enabled: Bool?
        var minResumeSeconds: Int?
        var resumePointsKept: Int64?
        /// Plugin 0.3.0-beta.11+: also keeps resume points of titles already watched (rewatching).
        var keepResumeForPlayed: Bool?
        enum CodingKeys: String, CodingKey {
            case enabled = "Enabled", minResumeSeconds = "MinResumeSeconds", resumePointsKept = "ResumePointsKept"
            case keepResumeForPlayed = "KeepResumeForPlayed"
        }
    }
    /// Plugin 0.3.0-beta.5+: picks up new subtitle files next to media automatically.
    struct SubtitleWatcher: Decodable, Equatable {
        var enabled: Bool?
        var running: Bool?
        var folders: Int?
        var scans: Int64?
        enum CodingKeys: String, CodingKey { case enabled = "Enabled", running = "Running", folders = "Folders", scans = "Scans" }
    }
    /// Plugin 0.3.0-beta.6+: announces new movies and episodes on Emby's socket (New Items).
    struct NewItems: Decodable, Equatable {
        var enabled: Bool?
        var delaySeconds: Int?
        var sent: Int64?
        enum CodingKeys: String, CodingKey { case enabled = "Enabled", delaySeconds = "DelaySeconds", sent = "Sent" }
    }
    /// Plugin 0.3.0-beta.7+: fills missing intro/credits markers (Marker Filler, C# MarkersInfoDto).
    struct Markers: Decodable, Equatable {
        var enabled: Bool?
        var fillCreditsFromSeason: Bool?
        var introsFilled: Int?
        var creditsFilled: Int?
        var lastRunUtc: String?
        enum CodingKeys: String, CodingKey {
            case enabled = "Enabled", fillCreditsFromSeason = "FillCreditsFromSeason", introsFilled = "IntrosFilled"
            case creditsFilled = "CreditsFilled", lastRunUtc = "LastRunUtc"
        }
    }
    /// Plugin 0.3.0-beta.8+: Playback Insight (C# PlaybackInsightInfoDto).
    struct PlaybackInsightInfo: Decodable, Equatable {
        var enabled: Bool?
        var requests: Int64?
        enum CodingKeys: String, CodingKey { case enabled = "Enabled", requests = "Requests" }
    }
    var name: String?
    var version: String?
    var capabilities: [String]?
    var markers: Markers?
    var playbackInsight: PlaybackInsightInfo?
    var newItems: NewItems?
    var pauseKeeper: PauseKeeper?
    var resumeKeeper: ResumeKeeper?
    var subtitleWatcher: SubtitleWatcher?
    /// Plugin 0.3.0-beta.9+: Library Stats (C# LibraryStatsInfoDto).
    var libraryStats: LibraryStatsInfo?
    var pluginId: String?
    var settingsSchema: Int?
    enum CodingKeys: String, CodingKey {
        case name = "Name", version = "Version", capabilities = "Capabilities", pauseKeeper = "PauseKeeper"
        case resumeKeeper = "ResumeKeeper", subtitleWatcher = "SubtitleWatcher", newItems = "NewItems"
        case pluginId = "PluginId", settingsSchema = "SettingsSchema", markers = "Markers"
        case playbackInsight = "PlaybackInsight", libraryStats = "LibraryStats"
    }

    /// The plugin's id in Emby (its settings live at /Plugins/{id}/Configuration).
    static let defaultPluginId = "4918235a-c0e2-445d-9b1d-8d8e8b9d472d"
    /// The settings schema this version of Cove knows. A newer plugin may have settings Cove doesn't show.
    static let knownSettingsSchema = 6

    /// Manage server → Cove Helper tab: the plugin offers the management API Cove understands.
    var canManage: Bool { has("manage") && (settingsSchema ?? 0) >= 1 }
    /// The plugin has settings this Cove doesn't know (they're kept on save, changed in the Emby dashboard).
    var hasNewerSettings: Bool { (settingsSchema ?? 0) > Self.knownSettingsSchema }
    var configPluginId: String { (pluginId?.isEmpty == false ? pluginId : nil) ?? Self.defaultPluginId }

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

    /// "Resume Keeper: on · 12 kept" — nil when this plugin doesn't have the feature (older plugin).
    var resumeKeeperLine: String? {
        guard resumeKeeper != nil || has("resumeKeeper") else { return nil }
        guard has("resumeKeeper"), resumeKeeper?.enabled != false else { return "Resume Keeper: off" }
        return "Resume Keeper: on · \(resumeKeeper?.resumePointsKept ?? 0) kept"
    }

    /// "Subtitle Watcher: on · 3 scans" — nil when this plugin doesn't have the feature (older plugin).
    var subtitleWatcherLine: String? {
        guard subtitleWatcher != nil || has("subtitleWatcher") else { return nil }
        guard has("subtitleWatcher"), subtitleWatcher?.enabled != false else { return "Subtitle Watcher: off" }
        let n = subtitleWatcher?.scans ?? 0
        return "Subtitle Watcher: on · \(n) scan" + (n == 1 ? "" : "s")
    }

    /// The plugin announces new items right now (capability listed only while it's on).
    var newItemsOn: Bool { has("newItems") && newItems?.enabled != false }

    /// "New Items: on · 12 sent" — nil when this plugin doesn't have the feature (older plugin).
    var newItemsLine: String? {
        guard newItems != nil || has("newItems") else { return nil }
        guard newItemsOn else { return "New Items: off" }
        return "New Items: on · \(newItems?.sent ?? 0) sent"
    }

    /// "Markers: on · 12 intros · 30 credits" — nil when this plugin doesn't have the feature (older plugin).
    var markersLine: String? {
        guard markers != nil || has("markers") else { return nil }
        guard has("markers"), markers?.enabled != false else { return "Markers: off" }
        return "Markers: on · \(markers?.introsFilled ?? 0) intros · \(markers?.creditsFilled ?? 0) credits"
    }

    /// Playback Insight answers right now (capability listed only while it's on).
    var playbackInsightOn: Bool { has("playbackInsight") && playbackInsight?.enabled != false }

    /// "Playback Insight: on · VAAPI" — nil when this plugin doesn't have the feature (older plugin).
    /// `hardware`: from the last answer Cove got from this server (nil = not asked yet).
    func playbackInsightLine(hardware: String?) -> String? {
        guard playbackInsight != nil || has("playbackInsight") else { return nil }
        guard playbackInsightOn else { return "Playback Insight: off" }
        if let h = hardware { return "Playback Insight: on · \(h)" }
        return "Playback Insight: on · \(playbackInsight?.requests ?? 0) requests"
    }

    /// Library Stats answers right now (capability listed only while the setting is on).
    var libraryStatsOn: Bool { has("libraryStats") && libraryStats?.enabled != false }

    /// "Library Stats: on · 2 hours ago" — nil when this plugin doesn't have the feature (older plugin).
    func libraryStatsLine(now: Date = Date()) -> String? {
        guard libraryStats != nil || has("libraryStats") else { return nil }
        guard libraryStatsOn else { return "Library Stats: off" }
        guard let d = libraryStats?.computed else { return "Library Stats: on · not computed yet" }
        return "Library Stats: on · " + ServerAdminDate.relative(d, now: now)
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

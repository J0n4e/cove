import Foundation

// MARK: - Cove Helper management (Manage server → Cove Helper tab). Emby + plugin with the "manage" capability only.

/// GET /CoveHelper/Status (admin). Every field optional: Emby may omit nulls.
struct CoveHelperStatus: Decodable, Equatable {
    struct Paused: Decodable, Equatable {
        var user: String?
        var device: String?
        var client: String?
        var item: String?
        var pausedMinutes: Double?
        var pings: Int64?
        enum CodingKeys: String, CodingKey {
            case user = "User", device = "Device", client = "Client", item = "Item", pausedMinutes = "PausedMinutes", pings = "Pings"
        }

        /// "Anna · Dune · Living Room TV (Emby Theater) · paused 12 min"
        var line: String {
            var parts: [String] = []
            if let u = user, !u.isEmpty { parts.append(u) }
            if let i = item, !i.isEmpty { parts.append(i) }
            var d = device ?? ""
            if let c = client, !c.isEmpty { d = d.isEmpty ? c : d + " (\(c))" }
            if !d.isEmpty { parts.append(d) }
            parts.append("paused \(Int((pausedMinutes ?? 0).rounded())) min")
            return parts.joined(separator: " · ")
        }
    }

    struct PauseKeeper: Decodable, Equatable {
        var running: Bool?
        var enabled: Bool?
        var maxPauseMinutes: Int?
        var startedUtc: String?
        var sessionsKeptAlive: Int64?
        var totalPings: Int64?
        var lastPingUtc: String?
        var playersStopped: Int64?
        var lastStopUtc: String?
        var stopPlayerAtMax: Bool?
        var paused: [Paused]?
        enum CodingKeys: String, CodingKey {
            case running = "Running", enabled = "Enabled", maxPauseMinutes = "MaxPauseMinutes", startedUtc = "StartedUtc"
            case sessionsKeptAlive = "SessionsKeptAlive", totalPings = "TotalPings", lastPingUtc = "LastPingUtc"
            case playersStopped = "PlayersStopped", lastStopUtc = "LastStopUtc", stopPlayerAtMax = "StopPlayerAtMax", paused = "Paused"
        }

        enum State: Equatable { case running, disabled, notRunning }
        /// Green = running, orange = switched off, red = on but not running.
        var state: State {
            if enabled == false { return .disabled }
            return running == true ? .running : .notRunning
        }
        var stateText: String {
            switch state {
            case .running: return "Running"
            case .disabled: return "Switched off"
            case .notRunning: return "Not running"
            }
        }
        var started: Date? { startedUtc.flatMap(ServerAdminDate.parse) }
    }

    struct Update: Decodable, Equatable {
        var installedVersion: String?
        var latestSeenVersion: String?
        var lastCheckUtc: String?
        var lastResult: String?
        var pendingVersion: String?
        var restartPending: Bool?
        var autoUpdate: Bool?
        var autoRestart: Bool?
        var betaUpdates: Bool?
        var channel: String?
        var onBeta: Bool?
        var canSelfRestart: Bool?
        var checking: Bool?
        enum CodingKeys: String, CodingKey {
            case installedVersion = "InstalledVersion", latestSeenVersion = "LatestSeenVersion", lastCheckUtc = "LastCheckUtc"
            case lastResult = "LastResult", pendingVersion = "PendingVersion", restartPending = "RestartPending"
            case autoUpdate = "AutoUpdate", autoRestart = "AutoRestart", betaUpdates = "BetaUpdates", channel = "Channel"
            case onBeta = "OnBeta", canSelfRestart = "CanSelfRestart", checking = "Checking"
        }

        var lastCheck: Date? { lastCheckUtc.flatMap(ServerAdminDate.parse) }
        /// "Update to v0.4.0 installed — restart pending" (nil when nothing waits for a restart).
        var restartPendingLine: String? {
            guard restartPending == true else { return nil }
            let v = (pendingVersion ?? "").trimmingCharacters(in: .whitespaces)
            guard !v.isEmpty else { return "Update installed — restart pending" }
            return "Update to " + (v.lowercased().hasPrefix("v") ? v : "v" + v) + " installed — restart pending"
        }
        var channelText: String {
            let c = (channel ?? "").lowercased() == "beta" ? "Beta" : "Stable"
            return onBeta == true ? c + " · running a beta" : c
        }
    }

    struct ResumeKeeper: Decodable, Equatable {
        var enabled: Bool?
        var running: Bool?
        var minResumeSeconds: Int?
        var resumePointsKept: Int64?
        var lastResumeKeptUtc: String?
        var lastItem: String?
        var error: String?
        // Plugin 0.3.0-beta.10/11+ (all optional: older plugins don't send them)
        var keepResumeForPlayed: Bool?
        var lastSkippedUtc: String?
        var lastSkippedItem: String?
        var lastSkippedReason: String?
        enum CodingKeys: String, CodingKey {
            case enabled = "Enabled", running = "Running", minResumeSeconds = "MinResumeSeconds"
            case resumePointsKept = "ResumePointsKept", lastResumeKeptUtc = "LastResumeKeptUtc", lastItem = "LastItem", error = "Error"
            case keepResumeForPlayed = "KeepResumeForPlayed", lastSkippedUtc = "LastSkippedUtc"
            case lastSkippedItem = "LastSkippedItem", lastSkippedReason = "LastSkippedReason"
        }
        var lastKept: Date? { lastResumeKeptUtc.flatMap(ServerAdminDate.parse) }
        var lastSkipped: Date? { lastSkippedUtc.flatMap(ServerAdminDate.parse) }

        /// "Last skipped: Dune — already watched (rewatch keeping off) · 2 min ago"; nil without a skipped item.
        func skippedLine(now: Date = Date()) -> String? {
            guard let item = lastSkippedItem?.trimmingCharacters(in: .whitespaces), !item.isEmpty else { return nil }
            var s = "Last skipped: " + item
            if let r = lastSkippedReason?.trimmingCharacters(in: .whitespaces), !r.isEmpty { s += " — " + r }
            if let d = lastSkipped { s += " · " + ServerAdminDate.relative(d, now: now) }
            return s
        }
        var errorText: String? { error.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }

        /// "12 resume points kept · last: Dune 5 min ago", or the error.
        func line(now: Date = Date()) -> String {
            if let e = errorText { return e }
            let n = resumePointsKept ?? 0
            var s = "\(n) resume point" + (n == 1 ? "" : "s") + " kept"
            var last: [String] = []
            if let i = lastItem, !i.isEmpty { last.append(i) }
            if let d = lastKept { last.append(ServerAdminDate.relative(d, now: now)) }
            if !last.isEmpty { s += " · last: " + last.joined(separator: " ") }
            return s
        }
    }

    struct SubtitleWatcher: Decodable, Equatable {
        struct Scan: Decodable, Equatable {
            var file: String?
            var item: String?
            var utc: String?
            enum CodingKeys: String, CodingKey { case file = "File", item = "Item", utc = "Utc" }
            var date: Date? { utc.flatMap(ServerAdminDate.parse) }
        }
        var enabled: Bool?
        var running: Bool?
        var folders: Int?
        var scans: Int64?
        var lastSubtitleScan: Scan?
        var error: String?
        enum CodingKeys: String, CodingKey {
            case enabled = "Enabled", running = "Running", folders = "Folders", scans = "Scans"
            case lastSubtitleScan = "LastSubtitleScan", error = "Error"
        }
        var errorText: String? { error.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
        /// Shown in the warning colour: the watcher reported an error.
        var unavailable: Bool { errorText != nil }

        /// "Watching 4 folders · 3 scans · last: Dune.de.srt → Dune 2 min ago", or "Not available (<error>)".
        func line(now: Date = Date()) -> String {
            if let e = errorText { return "Not available (\(e))" }
            let f = folders ?? 0, n = scans ?? 0
            var s = "Watching \(f) folder" + (f == 1 ? "" : "s") + " · \(n) scan" + (n == 1 ? "" : "s")
            if let l = lastSubtitleScan {
                var last = ""
                if let file = l.file, !file.isEmpty { last = (file as NSString).lastPathComponent }
                if let i = l.item, !i.isEmpty { last += last.isEmpty ? i : " → " + i }
                if let d = l.date { last += (last.isEmpty ? "" : " ") + ServerAdminDate.relative(d, now: now) }
                if !last.isEmpty { s += " · last: " + last }
            }
            return s
        }
    }

    /// Plugin 0.3.0-beta.6+: new movies and episodes sent to Cove (C# NewItemsStatusDto).
    struct NewItems: Decodable, Equatable {
        var enabled: Bool?
        var running: Bool?
        var delaySeconds: Int?
        var pending: Int?
        var sent: Int64?
        var deduplicated: Int64?
        var lastSentUtc: String?
        var lastItem: String?
        var error: String?
        enum CodingKeys: String, CodingKey {
            case enabled = "Enabled", running = "Running", delaySeconds = "DelaySeconds", pending = "Pending"
            case sent = "Sent", deduplicated = "Deduplicated", lastSentUtc = "LastSentUtc", lastItem = "LastItem", error = "Error"
        }
        var lastSent: Date? { lastSentUtc.flatMap(ServerAdminDate.parse) }
        var errorText: String? { error.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }

        /// "12 sent · 3 duplicates merged · 1 waiting · last: Dune 5 min ago", or the error.
        func line(now: Date = Date()) -> String {
            if let e = errorText { return e }
            let n = sent ?? 0, d = deduplicated ?? 0, w = pending ?? 0
            var s = "\(n) sent · \(d) duplicate" + (d == 1 ? "" : "s") + " merged · \(w) waiting"
            var last: [String] = []
            if let i = lastItem?.trimmingCharacters(in: .whitespaces), !i.isEmpty { last.append(i) }
            if let t = lastSent { last.append(ServerAdminDate.relative(t, now: now)) }
            if !last.isEmpty { s += " · last: " + last.joined(separator: " ") }
            return s
        }
    }

    /// Plugin 0.3.0-beta.7+: the Marker Filler (C# MarkersStatusDto).
    struct Markers: Decodable, Equatable {
        var enabled: Bool?
        var fillCreditsFromSeason: Bool?
        var running: Bool?
        var busy: Bool?
        var introsFilled: Int?
        var creditsFilled: Int?
        var lastRunUtc: String?
        var lastRunItems: Int?
        var lastRunIntros: Int?
        var lastRunCredits: Int?
        var error: String?
        enum CodingKeys: String, CodingKey {
            case enabled = "Enabled", fillCreditsFromSeason = "FillCreditsFromSeason", running = "Running", busy = "Busy"
            case introsFilled = "IntrosFilled", creditsFilled = "CreditsFilled", lastRunUtc = "LastRunUtc"
            case lastRunItems = "LastRunItems", lastRunIntros = "LastRunIntros", lastRunCredits = "LastRunCredits", error = "Error"
        }
        var lastRun: Date? { lastRunUtc.flatMap(ServerAdminDate.parse) }
        var errorText: String? { error.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }

        /// "12 intros · 30 credits filled · last run 5 min ago (240 items)", "Running…", or the error.
        func line(now: Date = Date()) -> String {
            if let e = errorText { return e }
            if busy == true { return "Running…" }
            var s = "\(introsFilled ?? 0) intro" + (introsFilled == 1 ? "" : "s") + " · \(creditsFilled ?? 0) credits filled"
            if let d = lastRun {
                s += " · last run " + ServerAdminDate.relative(d, now: now)
                if let n = lastRunItems { s += " (\(n) item" + (n == 1 ? "" : "s") + ")" }
            } else {
                s += " · not run yet"
            }
            return s
        }
    }

    var name: String?
    var version: String?
    var markers: Markers?
    /// Plugin 0.3.0-beta.8+: Playback Insight (C# PlaybackInsightStatusDto).
    var playbackInsight: PlaybackInsightStatus?
    /// Plugin 0.3.0-beta.9+: Library Stats (C# LibraryStatsStatusDto).
    var libraryStats: LibraryStatsStatus?
    var pauseKeeper: PauseKeeper?
    var resumeKeeper: ResumeKeeper?
    var subtitleWatcher: SubtitleWatcher?
    var newItems: NewItems?
    var update: Update?
    enum CodingKeys: String, CodingKey {
        case name = "Name", version = "Version", pauseKeeper = "PauseKeeper", update = "Update"
        case resumeKeeper = "ResumeKeeper", subtitleWatcher = "SubtitleWatcher", newItems = "NewItems", markers = "Markers"
        case playbackInsight = "PlaybackInsight", libraryStats = "LibraryStats"
    }

    static func decodeMarkers(_ data: Data) -> Markers? { try? JSONDecoder().decode(Markers.self, from: data) }
    static func decode(_ data: Data) -> CoveHelperStatus? { try? JSONDecoder().decode(CoveHelperStatus.self, from: data) }
    static func decodeUpdate(_ data: Data) -> Update? { try? JSONDecoder().decode(Update.self, from: data) }

    /// "3 kept alive · 1,204 keep-alives · 2 players stopped · 1 paused now"
    var countsLine: String {
        let p = pauseKeeper
        return "\(p?.sessionsKeptAlive ?? 0) kept alive · \(p?.totalPings ?? 0) keep-alives · "
            + "\(p?.playersStopped ?? 0) players stopped · \(p?.paused?.count ?? 0) paused now"
    }
}

/// POST /CoveHelper/Restart → {Restarting, Reason?}
struct CoveHelperRestartAnswer: Decodable, Equatable {
    var restarting: Bool?
    var reason: String?
    enum CodingKeys: String, CodingKey { case restarting = "Restarting", reason = "Reason" }
    static func decode(_ data: Data) -> CoveHelperRestartAnswer? { try? JSONDecoder().decode(CoveHelperRestartAnswer.self, from: data) }
}

/// POST /CoveHelper/Markers/Undo → {ItemsChanged, MarkersRemoved, FillMarkersTurnedOff, Error}
struct CoveHelperMarkersUndo: Decodable, Equatable {
    var itemsChanged: Int?
    var markersRemoved: Int?
    var fillMarkersTurnedOff: Bool?
    var error: String?
    enum CodingKeys: String, CodingKey {
        case itemsChanged = "ItemsChanged", markersRemoved = "MarkersRemoved", fillMarkersTurnedOff = "FillMarkersTurnedOff", error = "Error"
    }
    static func decode(_ data: Data) -> CoveHelperMarkersUndo? { try? JSONDecoder().decode(CoveHelperMarkersUndo.self, from: data) }
    var errorText: String? { error.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }

    /// "Removed 42 markers from 30 items. Filling is turned off."
    var toast: String {
        let m = markersRemoved ?? 0, i = itemsChanged ?? 0
        var s = "Removed \(m) marker" + (m == 1 ? "" : "s") + " from \(i) item" + (i == 1 ? "" : "s") + "."
        if fillMarkersTurnedOff == true { s += " Filling is turned off." }
        return s
    }
}

/// The settings Cove shows. Everything else in the plugin's configuration is kept untouched.
struct CoveHelperSettings: Equatable {
    var enabled = true
    var maxPauseMinutes = 120
    var verboseLogging = false
    var stopPlayerAtMax = true
    var showStopMessage = true
    var stopMessage = "Playback stopped after a long pause."
    var autoUpdate = true
    var autoRestart = true
    var betaUpdates = false
    // Plugin 0.3.0-beta.5+ (only written back when the plugin's configuration has the key)
    var keepShortResume = true
    var minResumeSeconds = 60
    // Plugin 0.3.0-beta.11+ (only written back when the plugin's configuration has the key)
    var keepResumeForPlayed = true
    var watchSubtitles = true
    // Plugin 0.3.0-beta.6+ (only written back when the plugin's configuration has the key)
    var notifyNewItems = true
    var notifyDelaySeconds = 60
    // Plugin 0.3.0-beta.7+ (only written back when the plugin's configuration has the key)
    var fillMarkers = true
    var fillCreditsFromSeason = true
    // Plugin 0.3.0-beta.8+ (only written back when the plugin's configuration has the key)
    var playbackInsight = true
    // Plugin 0.3.0-beta.9+ (only written back when the plugin's configuration has the key)
    var libraryStats = true

    static let delayRange = 10...600
    static func clampDelay(_ s: Int) -> Int { min(max(s, delayRange.lowerBound), delayRange.upperBound) }
    static let maxResumeSeconds = 3600
    static func clampSeconds(_ s: Int) -> Int { min(max(s, 0), maxResumeSeconds) }
    static let maxMinutes = 10080   // one week
    static func clampMinutes(_ m: Int) -> Int { min(max(m, 0), maxMinutes) }
}

/// GET/POST /Plugins/{id}/Configuration: the full JSON object. Saving writes the known keys into what was received,
/// so settings a newer plugin adds are never lost.
struct CoveHelperConfig {
    var raw: [String: Any]

    static func decode(_ data: Data) -> CoveHelperConfig? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return CoveHelperConfig(raw: o)
    }

    private func bool(_ k: String, _ d: Bool) -> Bool {
        if let b = raw[k] as? Bool { return b }
        return (raw[k] as? NSNumber)?.boolValue ?? d
    }
    private func int(_ k: String, _ d: Int) -> Int {
        if let n = raw[k] as? NSNumber { return n.intValue }
        if let s = raw[k] as? String, let n = Int(s) { return n }
        return d
    }

    var settings: CoveHelperSettings {
        let d = CoveHelperSettings()
        return CoveHelperSettings(enabled: bool("Enabled", d.enabled),
                                  maxPauseMinutes: CoveHelperSettings.clampMinutes(int("MaxPauseMinutes", d.maxPauseMinutes)),
                                  verboseLogging: bool("VerboseLogging", d.verboseLogging),
                                  stopPlayerAtMax: bool("StopPlayerAtMax", d.stopPlayerAtMax),
                                  showStopMessage: bool("ShowStopMessage", d.showStopMessage),
                                  stopMessage: (raw["StopMessage"] as? String) ?? d.stopMessage,
                                  autoUpdate: bool("AutoUpdate", d.autoUpdate),
                                  autoRestart: bool("AutoRestart", d.autoRestart),
                                  betaUpdates: bool("BetaUpdates", d.betaUpdates),
                                  keepShortResume: bool("KeepShortResume", d.keepShortResume),
                                  minResumeSeconds: CoveHelperSettings.clampSeconds(int("MinResumeSeconds", d.minResumeSeconds)),
                                  keepResumeForPlayed: bool("KeepResumeForPlayed", d.keepResumeForPlayed),
                                  watchSubtitles: bool("WatchSubtitles", d.watchSubtitles),
                                  notifyNewItems: bool("NotifyNewItems", d.notifyNewItems),
                                  notifyDelaySeconds: CoveHelperSettings.clampDelay(int("NotifyDelaySeconds", d.notifyDelaySeconds)),
                                  fillMarkers: bool("FillMarkers", d.fillMarkers),
                                  fillCreditsFromSeason: bool("FillCreditsFromSeason", d.fillCreditsFromSeason),
                                  playbackInsight: bool("PlaybackInsight", d.playbackInsight),
                                  libraryStats: bool("LibraryStats", d.libraryStats))
    }

    /// The plugin has Resume Keeper settings (older plugins don't: the card stays hidden).
    var hasResumeKeeper: Bool { raw["KeepShortResume"] != nil }
    /// The plugin has the rewatch setting (0.3.0-beta.11+; older plugins don't: the toggle stays hidden).
    var hasKeepResumeForPlayed: Bool { raw["KeepResumeForPlayed"] != nil }
    /// The plugin has the Subtitle Watcher setting (older plugins don't: the card stays hidden).
    var hasSubtitleWatcher: Bool { raw["WatchSubtitles"] != nil }
    /// The plugin has the New Items setting (older plugins don't: the card stays hidden).
    var hasNewItems: Bool { raw["NotifyNewItems"] != nil }
    /// The plugin has the Marker Filler setting (older plugins don't: the card stays hidden).
    var hasMarkers: Bool { raw["FillMarkers"] != nil }
    /// The plugin has the Playback Insight setting (older plugins don't: the card stays hidden).
    var hasPlaybackInsight: Bool { raw["PlaybackInsight"] != nil }
    /// The plugin has the Library Stats setting (older plugins don't: the card stays hidden).
    var hasLibraryStats: Bool { raw["LibraryStats"] != nil }

    /// The received object with the known keys replaced; unknown keys stay as they were.
    func applying(_ s: CoveHelperSettings) -> [String: Any] {
        var o = raw
        o["Enabled"] = s.enabled
        o["MaxPauseMinutes"] = CoveHelperSettings.clampMinutes(s.maxPauseMinutes)
        o["VerboseLogging"] = s.verboseLogging
        o["StopPlayerAtMax"] = s.stopPlayerAtMax
        o["ShowStopMessage"] = s.showStopMessage
        o["StopMessage"] = s.stopMessage
        o["AutoUpdate"] = s.autoUpdate
        o["AutoRestart"] = s.autoRestart
        o["BetaUpdates"] = s.betaUpdates
        // Never add keys an older plugin doesn't know.
        if raw["KeepShortResume"] != nil { o["KeepShortResume"] = s.keepShortResume }
        if raw["MinResumeSeconds"] != nil { o["MinResumeSeconds"] = CoveHelperSettings.clampSeconds(s.minResumeSeconds) }
        if raw["KeepResumeForPlayed"] != nil { o["KeepResumeForPlayed"] = s.keepResumeForPlayed }
        if raw["WatchSubtitles"] != nil { o["WatchSubtitles"] = s.watchSubtitles }
        if raw["NotifyNewItems"] != nil { o["NotifyNewItems"] = s.notifyNewItems }
        if raw["NotifyDelaySeconds"] != nil { o["NotifyDelaySeconds"] = CoveHelperSettings.clampDelay(s.notifyDelaySeconds) }
        if raw["FillMarkers"] != nil { o["FillMarkers"] = s.fillMarkers }
        if raw["FillCreditsFromSeason"] != nil { o["FillCreditsFromSeason"] = s.fillCreditsFromSeason }
        if raw["PlaybackInsight"] != nil { o["PlaybackInsight"] = s.playbackInsight }
        if raw["LibraryStats"] != nil { o["LibraryStats"] = s.libraryStats }
        return o
    }

    func body(_ s: CoveHelperSettings) -> Data? { try? JSONSerialization.data(withJSONObject: applying(s), options: [.sortedKeys]) }
}

extension ServerAdmin.Tab {
    /// The tabs shown, in order. Cove Helper (after Overview) only for an Emby admin whose server runs a manageable plugin.
    static func visible(kind: ServerAdminKind, isAdmin: Bool, helper: CoveHelperInfo?) -> [ServerAdmin.Tab] {
        let helperTab = kind == .emby && isAdmin && helper?.canManage == true
        var tabs: [ServerAdmin.Tab] = [.overview]
        if helperTab { tabs.append(.coveHelper) }
        for t in allCases where t != .overview && t != .coveHelper && t != .subtitles {
            tabs.append(t)
            if t == .libraries { tabs.append(.subtitles) }
        }
        return tabs
    }
}

// MARK: - Model

@MainActor
final class CoveHelperManageModel: ObservableObject {
    enum RestartState: Equatable { case none, restarting, back, failed(String) }

    @Published var status: CoveHelperStatus?
    @Published var statusError: String?
    @Published var forbidden = false
    @Published var config: CoveHelperConfig?
    @Published var saved = CoveHelperSettings()
    @Published var edit = CoveHelperSettings()
    @Published var configError: String?
    @Published var checking = false
    @Published var runningMarkers = false
    @Published var undoingMarkers = false
    @Published var computingStats = false
    @Published var saving = false
    @Published var restart: RestartState = .none

    let api: ServerAdminAPI
    let pluginId: String
    var sleep: (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }

    init(api: ServerAdminAPI, pluginId: String) {
        self.api = api
        self.pluginId = pluginId
    }

    var dirty: Bool { config != nil && edit != saved }
    var configPath: String { "/Plugins/\(pluginId)/Configuration" }

    private func send(_ method: String, _ path: String, _ body: Data? = nil) async -> (Data?, Int) {
        if let s = api.send { return await s(method, path, body) }
        return await api.call(method, path)
    }

    private func denied(_ st: Int) -> Bool {
        if st == 401 || st == 403 { forbidden = true; return true }
        return false
    }

    func loadStatus() async {
        let (d, st) = await api.call("GET", "/CoveHelper/Status")
        if denied(st) { return }
        if st == 200, let d, let s = CoveHelperStatus.decode(d) { status = s; statusError = nil }
        else if status == nil { statusError = "Couldn't load the Cove Helper status." }
    }

    func loadConfig() async {
        let (d, st) = await api.call("GET", configPath)
        if denied(st) { return }
        guard st == 200, let d, let c = CoveHelperConfig.decode(d) else {
            configError = "Couldn't load the Cove Helper settings."
            return
        }
        config = c
        saved = c.settings
        edit = c.settings
        configError = nil
    }

    func load() async {
        await loadConfig()
        await loadStatus()
    }

    /// Refreshes the status every 5 s; ends when the tab goes away (the task is cancelled).
    func poll() async {
        while !Task.isCancelled {
            await sleep(5)
            if Task.isCancelled || forbidden { return }
            if restart != .restarting { await loadStatus() }
        }
    }

    func revert() { edit = saved }

    /// nil = saved; otherwise the error text.
    func save() async -> String? {
        guard let c = config, let body = c.body(edit) else { return "Couldn't prepare the settings." }
        saving = true
        defer { saving = false }
        let (_, st) = await send("POST", configPath, body)
        if denied(st) { return "Admin rights needed." }
        guard (200..<300).contains(st) else { return st == 0 ? "The server didn't answer." : "The server answered with error \(st)." }
        config = CoveHelperConfig(raw: c.applying(edit))
        saved = edit
        await loadStatus()
        return nil
    }

    /// nil = done; otherwise the error text.
    func checkNow() async -> String? {
        checking = true
        defer { checking = false }
        let (d, st) = await send("POST", "/CoveHelper/Update/Check")
        if denied(st) { return "Admin rights needed." }
        guard (200..<300).contains(st) else { return st == 0 ? "The server didn't answer." : "The server answered with error \(st)." }
        if let d, let u = CoveHelperStatus.decodeUpdate(d) {
            if status == nil { status = CoveHelperStatus() }
            status?.update = u
        }
        await loadStatus()
        return nil
    }

    /// Marker Filler "Run now": queues a run, takes the returned status, then refreshes. nil = done, else the error.
    func runMarkers() async -> String? {
        runningMarkers = true
        defer { runningMarkers = false }
        let (d, st) = await send("POST", "/CoveHelper/Markers/Run")
        if denied(st) { return "Admin rights needed." }
        guard (200..<300).contains(st) else { return st == 0 ? "The server didn't answer." : "The server answered with error \(st)." }
        if let d, let m = CoveHelperStatus.decodeMarkers(d) {
            if status == nil { status = CoveHelperStatus() }
            status?.markers = m
        }
        await loadStatus()
        return nil
    }

    /// Library Stats "Compute now": POST /CoveHelper/Stats/Refresh, takes the returned status, then refreshes.
    /// nil = queued; otherwise the error text.
    func computeStats() async -> String? {
        computingStats = true
        defer { computingStats = false }
        let (d, st) = await send("POST", "/CoveHelper/Stats/Refresh")
        if denied(st) { return "Admin rights needed." }
        if st == 404 { return "Library Stats is switched off on the server." }
        guard (200..<300).contains(st) else { return st == 0 ? "The server didn't answer." : "The server answered with error \(st)." }
        if let d, let s = LibraryStatsStatus.decode(d) {
            if status == nil { status = CoveHelperStatus() }
            status?.libraryStats = s
        }
        await loadStatus()
        return nil
    }

    /// "Remove added markers": the plugin removes its markers and turns FillMarkers off, so the settings are reloaded
    /// (unsaved edits elsewhere are kept). Returns the answer, or an error text.
    func undoMarkers() async -> Result<CoveHelperMarkersUndo, UndoError> {
        undoingMarkers = true
        defer { undoingMarkers = false }
        let (d, st) = await send("POST", "/CoveHelper/Markers/Undo")
        if denied(st) { return .failure(UndoError(text: "Admin rights needed.")) }
        guard (200..<300).contains(st) else {
            return .failure(UndoError(text: st == 0 ? "The server didn't answer." : "The server answered with error \(st)."))
        }
        let a = d.flatMap(CoveHelperMarkersUndo.decode) ?? CoveHelperMarkersUndo()
        if let e = a.errorText { await loadStatus(); return .failure(UndoError(text: e)) }
        let pending = edit
        let wasDirty = dirty
        await loadConfig()
        if wasDirty {   // keep the other unsaved edits; the marker switches follow the server
            var e = pending
            e.fillMarkers = saved.fillMarkers
            e.fillCreditsFromSeason = saved.fillCreditsFromSeason
            edit = e
        }
        await loadStatus()
        return .success(a)
    }

    struct UndoError: Error, Equatable { var text: String }

    /// Asks the plugin to restart Emby, then waits ~20 s and probes until the server answers again.
    func restartEmby(reprobe: @escaping () async -> Void) async {
        let (d, st) = await send("POST", "/CoveHelper/Restart")
        if denied(st) { return }
        let a = d.flatMap(CoveHelperRestartAnswer.decode)
        guard (200..<300).contains(st), a?.restarting == true else {
            restart = .failed(a?.reason.flatMap { $0.isEmpty ? nil : $0 } ?? "Emby didn't restart.")
            return
        }
        restart = .restarting
        await sleep(20)
        for _ in 0..<16 {
            if Task.isCancelled { return }
            let (_, s) = await api.call("GET", "/CoveHelper/Status")
            if s == 200 { break }
            await sleep(5)
        }
        await reprobe()
        await load()
        restart = .back
    }
}

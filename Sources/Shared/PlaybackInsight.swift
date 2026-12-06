import Foundation

// Cove Helper 0.3.0-beta.8 "Playback Insight": GET /CoveHelper/Playback/Insight (C# PlaybackInsightDto in
// PlaybackInsightLogic.cs). Asked once per play start, in parallel with the usual work, with a short timeout.
// Absent plugin, feature off, Jellyfin, 404, error or too slow: playback is exactly as without it.
// Emby leaves null fields out, so everything is optional.

struct PlaybackInsight: Decodable, Equatable {
    struct Server: Decodable, Equatable {
        var activeTranscodes: Int?
        var activeStreams: Int?
        /// "VAAPI", "QSV", "NVENC", …, "None" (no usable hardware codec); nil = unknown.
        var hardwareAcceleration: String?
        var hardwareDecodeCodecs: [String]?
        var hardwareEncode: Bool?
        var toneMapping: Bool?
        var busy: Bool?
        var busyReason: String?
        enum CodingKeys: String, CodingKey {
            case activeTranscodes = "ActiveTranscodes", activeStreams = "ActiveStreams"
            case hardwareAcceleration = "HardwareAcceleration", hardwareDecodeCodecs = "HardwareDecodeCodecs"
            case hardwareEncode = "HardwareEncode", toneMapping = "ToneMapping", busy = "Busy", busyReason = "BusyReason"
        }
    }
    struct User: Decodable, Equatable {
        var canTranscode: Bool?
        var canRemux: Bool?
        /// bits/s; nil = no limit.
        var remoteBitrateLimit: Int?
        var isRemote: Bool?
        enum CodingKeys: String, CodingKey {
            case canTranscode = "CanTranscode", canRemux = "CanRemux", remoteBitrateLimit = "RemoteBitrateLimit", isRemote = "IsRemote"
        }
    }
    struct Video: Decodable, Equatable {
        var codec: String?
        var profile: String?
        var level: Double?
        var bitDepth: Int?
        var width: Int?
        var height: Int?
        /// "HDR 10", "HLG", "Dolby Vision", …; nil = SDR.
        var hdr: String?
        var dolbyVision: Bool?
        enum CodingKeys: String, CodingKey {
            case codec = "Codec", profile = "Profile", level = "Level", bitDepth = "BitDepth", width = "Width", height = "Height"
            case hdr = "Hdr", dolbyVision = "DolbyVision"
        }
    }
    struct Audio: Decodable, Equatable {
        var index: Int?
        var codec: String?
        var channels: Int?
        var language: String?
        var isDefault: Bool?
        enum CodingKeys: String, CodingKey {
            case index = "Index", codec = "Codec", channels = "Channels", language = "Language", isDefault = "IsDefault"
        }
    }
    struct Subtitle: Decodable, Equatable {
        var index: Int?
        var codec: String?
        var language: String?
        var title: String?
        var isExternal: Bool?
        var isTextBased: Bool?
        var needsBurnIn: Bool?
        var extractionNeeded: Bool?
        enum CodingKeys: String, CodingKey {
            case index = "Index", codec = "Codec", language = "Language", title = "Title", isExternal = "IsExternal"
            case isTextBased = "IsTextBased", needsBurnIn = "NeedsBurnIn", extractionNeeded = "ExtractionNeeded"
        }
    }
    struct Source: Decodable, Equatable {
        var container: String?
        var bitrate: Int?
        var video: Video?
        var audio: [Audio]?
        var subtitles: [Subtitle]?
        enum CodingKeys: String, CodingKey {
            case container = "Container", bitrate = "Bitrate", video = "Video", audio = "Audio", subtitles = "Subtitles"
        }
    }
    struct Advice: Decodable, Equatable {
        var code: String?
        var text: String?
        enum CodingKeys: String, CodingKey { case code = "Code", text = "Text" }
    }

    var server: Server?
    var user: User?
    var source: Source?
    var advice: [Advice]?
    enum CodingKeys: String, CodingKey { case server = "Server", user = "User", source = "Source", advice = "Advice" }

    static func decode(_ data: Data) -> PlaybackInsight? { try? JSONDecoder().decode(PlaybackInsight.self, from: data) }

    enum Code {
        static let serverBusy = "serverBusy", imageSubtitleBurnIn = "imageSubtitleBurnIn"
        static let textSubtitleClientDraw = "textSubtitleClientDraw", remoteBitrateLimit = "remoteBitrateLimit"
        static let noTranscodePermission = "noTranscodePermission", hdrNoToneMapping = "hdrNoToneMapping"
    }

    var codes: [String] { (advice ?? []).compactMap(\.code) }
    func has(_ code: String) -> Bool { codes.contains { $0.caseInsensitiveCompare(code) == .orderedSame } }
    var canTranscode: Bool { user?.canTranscode != false && !has(Code.noTranscodePermission) }
    var canRemux: Bool { user?.canRemux != false }
    var busy: Bool { server?.busy == true || has(Code.serverBusy) }

    func subtitle(_ index: Int?) -> Subtitle? {
        guard let index else { return nil }
        return (source?.subtitles ?? []).first { $0.index == index }
    }

    /// "VAAPI" / "Software only" / "unknown"
    var hardwareLabel: String {
        guard let h = server?.hardwareAcceleration, !h.isEmpty else { return "unknown" }
        return h.caseInsensitiveCompare("None") == .orderedSame ? "Software only" : h
    }

    /// Playback info "Server" row: "VAAPI · 2 transcodes running" / "Software only · nothing converting".
    var serverLine: String {
        let n = server?.activeTranscodes ?? 0
        let hw = hardwareLabel == "unknown" ? "Hardware unknown" : hardwareLabel
        return hw + " · " + (n == 0 ? "nothing converting" : "\(n) transcode" + (n == 1 ? "" : "s") + " running")
    }

    /// The advice texts that concern this start: subtitle advice only for the subtitle played.
    func adviceTexts(selectedSub: Int?) -> [String] {
        let sel = subtitle(selectedSub)
        return (advice ?? []).compactMap { a in
            guard let c = a.code, let t = a.text, !t.isEmpty else { return nil }
            if c == Code.imageSubtitleBurnIn { return sel?.needsBurnIn == true ? t : nil }
            if c == Code.textSubtitleClientDraw { return nil }   // Cove draws text subtitles itself: nothing to say
            return t
        }
    }

    /// DebugLog line: "insight: serverBusy,remoteBitrateLimit (server: VAAPI, 2 transcodes)".
    var logLine: String {
        let c = codes.isEmpty ? "no advice" : codes.joined(separator: ",")
        return "insight: \(c) (server: \(server?.hardwareAcceleration ?? "unknown"), \(server?.activeTranscodes ?? 0) transcodes)"
    }
}

/// Info / Status blocks (C# PlaybackInsightInfoDto / PlaybackInsightStatusDto).
struct PlaybackInsightStatus: Decodable, Equatable {
    var enabled: Bool?
    var requests: Int64?
    var lastRequestUtc: String?
    var activeTranscodes: Int?
    var hardwareAcceleration: String?
    var error: String?
    enum CodingKeys: String, CodingKey {
        case enabled = "Enabled", requests = "Requests", lastRequestUtc = "LastRequestUtc"
        case activeTranscodes = "ActiveTranscodes", hardwareAcceleration = "HardwareAcceleration", error = "Error"
    }
    var errorText: String? { error.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }

    /// "12 requests · hardware: VAAPI · 1 transcode now", or the error.
    func line() -> String {
        if let e = errorText { return e }
        let r = requests ?? 0, t = activeTranscodes ?? 0
        let hw = hardwareAcceleration.flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        return "\(r) request" + (r == 1 ? "" : "s") + " · hardware: \(hw) · \(t) transcode" + (t == 1 ? "" : "s") + " now"
    }
}

// MARK: - Decisions (pure, unit tested)

enum InsightPlan {
    /// The fetch's time budget at a play start: never waited for longer.
    static let timeout: TimeInterval = 1.5
    /// Answers are reused for the same item for this long.
    static let cacheSeconds: TimeInterval = 60
    /// Settings → Playback "Warn before subtitles that force a conversion" (default on).
    static let warnKey = "insightSubWarn"
    static var warnBeforeBurnIn: Bool { UserDefaults.standard.object(forKey: warnKey) as? Bool ?? true }
    /// Busy server, a conversion is needed, quality on Auto: start at this.
    static let busyBitrate = 10_000_000
    static let busyWidth = 1920

    enum Fetch: Equatable {
        case use(PlaybackInsight)
        case unavailable(String)
        var insight: PlaybackInsight? { if case .use(let i) = self { return i }; return nil }
        var logLine: String {
            switch self {
            case .use(let i): return i.logLine
            case .unavailable(let r): return "insight: not available (\(r))"
            }
        }
    }

    /// Whether the answer is used: anything but a decoded 200 in time from a server announcing the feature falls
    /// back to today's behaviour.
    static func select(isJellyfin: Bool, capability: Bool, timedOut: Bool, status: Int?, decoded: PlaybackInsight?) -> Fetch {
        if isJellyfin { return .unavailable("Jellyfin") }
        if !capability { return .unavailable("no capability") }
        if timedOut { return .unavailable("timeout") }
        guard let status else { return .unavailable("no answer") }
        if status != 200 { return .unavailable("HTTP \(status)") }
        guard let decoded else { return .unavailable("unreadable answer") }
        return .use(decoded)
    }

    /// (3) Remote bitrate limit: cap at 95 % of the limit while Cove's quality is Auto or above it; a lower quality
    /// the user chose stays. nil = no cap from Insight.
    static func bitrateCap(userQuality: Int, insight: PlaybackInsight?) -> Int? {
        guard let i = insight, i.user?.isRemote == true || i.has(PlaybackInsight.Code.remoteBitrateLimit),
              let limit = i.user?.remoteBitrateLimit, limit > 0 else { return nil }
        let cap = limit / 100 * 95
        if userQuality > 0 && userQuality <= cap { return nil }
        // A file already below the limit plays as today (a cap would only stop direct play for nothing)
        if !i.has(PlaybackInsight.Code.remoteBitrateLimit), let b = i.source?.bitrate, b <= cap { return nil }
        return cap
    }

    /// (4) Busy server: when a conversion is still needed and the quality is Auto, start at 10 Mbps / 1080p.
    /// Never overrides a quality the user chose.
    static func busyFallback(userQuality: Int, insight: PlaybackInsight?, expectedMethod: String) -> Int? {
        guard userQuality == 0, insight?.busy == true, expectedMethod == PlayMethod.transcode else { return nil }
        return busyBitrate
    }

    /// (5) The account may not convert, and Cove's own decision needs the server to convert (or remux without
    /// permission): stop with a clear error instead of trying.
    static func permissionBlocked(insight: PlaybackInsight?, expectedMethod: String) -> Bool {
        guard let i = insight, !i.canTranscode else { return false }
        if expectedMethod == PlayMethod.transcode { return true }
        return expectedMethod == PlayMethod.directStream && !i.canRemux
    }

    /// (6) HDR video, the server can't tone map, an SDR screen and a conversion expected: warn once per item.
    static func hdrToast(insight: PlaybackInsight?, screenIsHDR: Bool, expectedMethod: String, alreadyShown: Bool) -> Bool {
        guard let i = insight, !alreadyShown, !screenIsHDR, expectedMethod == PlayMethod.transcode else { return false }
        return i.has(PlaybackInsight.Code.hdrNoToneMapping)
    }

    /// (2) The burn-in question before playing.
    struct SubPrompt: Equatable {
        enum Choice: Equatable { case useText(Int), withoutSubtitles, playAnyway }
        var textAlternative: Int?
        var textAlternativeName: String?
        /// The account can't convert: the subtitle can't be shown, no "Play anyway".
        var noPermission: Bool
        var title: String {
            noPermission ? "This subtitle can't be shown on this account" : "This subtitle makes the server convert the video"
        }
        var text: String {
            noPermission
                ? "It's a picture subtitle the server would have to burn into the video, and your server account isn't allowed to convert videos."
                : "It's a picture subtitle: the server has to burn it into the video, which takes more server power and can lower the quality."
        }
        /// Buttons in order (the first is the default).
        var choices: [(Choice, String)] {
            var out: [(Choice, String)] = []
            if let t = textAlternative { out.append((.useText(t), "Use " + (textAlternativeName ?? "the text subtitle"))) }
            out.append((.withoutSubtitles, "Play without subtitles"))
            if !noPermission { out.append((.playAnyway, "Play anyway")) }
            return out
        }
    }

    /// nil = no question (no Insight, not a picture subtitle, warning switched off — unless the account can't
    /// convert, which is always said).
    static func subPrompt(selected: Int?, insight: PlaybackInsight?, warn: Bool) -> SubPrompt? {
        guard let i = insight, let s = i.subtitle(selected), s.needsBurnIn == true else { return nil }
        let noPerm = !i.canTranscode
        guard warn || noPerm else { return nil }
        let text = (i.source?.subtitles ?? []).filter { $0.needsBurnIn != true && $0.isTextBased != false && $0.index != nil }
        let lang = (s.language ?? "").lowercased()
        let alt = text.first { !lang.isEmpty && ($0.language ?? "").lowercased() == lang } ?? text.first
        return SubPrompt(textAlternative: alt?.index, textAlternativeName: alt.map(Self.subName), noPermission: noPerm)
    }

    /// "English (SubRip)" / "the SubRip subtitle"
    static func subName(_ s: PlaybackInsight.Subtitle) -> String {
        let codec = (s.codec ?? "").lowercased()
        let c = codec == "subrip" || codec == "srt" ? "SubRip" : codec == "ass" || codec == "ssa" ? "ASS" : codec.uppercased()
        let code = s.language ?? ""
        let lang: String? = code.isEmpty ? nil : (Locale.current.localizedString(forLanguageCode: code) ?? code)
        if let l = lang { return c.isEmpty ? l : "\(l) (\(c))" }
        return c.isEmpty ? "the text subtitle" : "the \(c) subtitle"
    }

    /// Mid-playback switch to a picture subtitle: a short toast instead of the question. `allowed` false = the
    /// account can't convert: Cove doesn't switch.
    static func switchToast(_ idx: Int, insight: PlaybackInsight?, warn: Bool) -> (text: String, allowed: Bool)? {
        guard let i = insight, i.subtitle(idx)?.needsBurnIn == true else { return nil }
        if !i.canTranscode { return ("This subtitle can't be shown on this account", false) }
        return warn ? ("This subtitle makes the server convert the video", true) : nil
    }

    /// Short "Expected" line for the Playback info panel.
    static func expected(method: String, capped: Int?) -> String {
        var s: String
        switch method {
        case PlayMethod.directPlay: s = "Direct play"
        case PlayMethod.directStream: s = "Direct stream"
        default: s = "Transcode"
        }
        if let c = capped { s += String(format: " · capped at %.1f Mbps", Double(c) / 1_000_000) }
        return s
    }
}

// MARK: - Fetching

/// Answers per server + item + source, kept 60 s.
@MainActor enum InsightCache {
    static var entries: [String: (at: Date, insight: PlaybackInsight)] = [:]
    /// The last answer per server (Overview card: hardware).
    static var lastByServer: [String: PlaybackInsight] = [:]
    static func key(_ server: String, _ item: String, _ source: String?) -> String {
        server.lowercased() + "|" + item + "|" + (source ?? "")
    }
    static func get(_ k: String, now: Date = Date()) -> PlaybackInsight? {
        guard let e = entries[k], now.timeIntervalSince(e.at) < InsightPlan.cacheSeconds else { return nil }
        return e.insight
    }
    static func put(_ k: String, _ i: PlaybackInsight, server: String) {
        if entries.count > 50 { entries = entries.filter { Date().timeIntervalSince($0.value.at) < InsightPlan.cacheSeconds } }
        entries[k] = (Date(), i)
        lastByServer[server.lowercased()] = i
    }
}

extension Emby {
    /// GET /CoveHelper/Playback/Insight, at most `InsightPlan.timeout` seconds. Never throws; logs the outcome.
    func playbackInsight(itemId: String, sourceId: String?) async -> InsightPlan.Fetch {
        let s = server, t = token
        let cap = coveHelper?.playbackInsightOn == true
        if isJellyfin || !cap || s.isEmpty || t.isEmpty {
            let r = InsightPlan.select(isJellyfin: isJellyfin, capability: cap && !s.isEmpty, timedOut: false, status: nil, decoded: nil)
            DebugLog.write(r.logLine)
            return r
        }
        let key = InsightCache.key(s, itemId, sourceId)
        if let c = InsightCache.get(key) {
            let r = InsightPlan.Fetch.use(c)
            DebugLog.write(r.logLine + " [cached]")
            return r
        }
        var c = URLComponents(string: s + "/CoveHelper/Playback/Insight")
        c?.queryItems = [URLQueryItem(name: "ItemId", value: itemId)]
            + (sourceId.map { [URLQueryItem(name: "MediaSourceId", value: $0)] } ?? [])
        guard let u = c?.url else { return .unavailable("bad URL") }
        var r = URLRequest(url: u, timeoutInterval: InsightPlan.timeout)
        authorize(&r, token: t)
        let req = r
        let got: (Data, Int)?? = await withTaskGroup(of: (Data, Int)??.self) { g in
            g.addTask {
                guard let (d, resp) = try? await Net.session.data(for: req) else { return .some(nil) }
                return .some((d, (resp as? HTTPURLResponse)?.statusCode ?? 0))
            }
            g.addTask {
                try? await Task.sleep(nanoseconds: UInt64(InsightPlan.timeout * 1_000_000_000))
                return nil   // timed out
            }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first
        }
        let timedOut = got == nil
        let answer = got ?? nil
        let res = InsightPlan.select(isJellyfin: false, capability: true, timedOut: timedOut, status: answer?.1,
                                     decoded: answer.flatMap { PlaybackInsight.decode($0.0) })
        if let i = res.insight, server == s { InsightCache.put(key, i, server: s) }
        DebugLog.write(res.logLine)
        return res
    }
}

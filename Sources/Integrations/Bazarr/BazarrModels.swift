import Foundation

// Bazarr (subtitle manager) — the shapes Cove reads from Bazarr's API (bazarr/api/swaggerui.py, movies/movies.py,
// series/series.py, episodes/episodes.py, providers/providers_*.py, subtitles/subtitles.py, system/*.py).
// Decoded with JSONSerialization so a missing or extra field never fails the whole answer. Pure, tested in
// Tests/BazarrClientTests.swift.

/// One subtitle Bazarr knows for a film or an episode (swaggerui `subtitles_model`).
struct BazarrSubtitle: Equatable, Hashable, Identifiable, Sendable {
    var name: String            // "Romanian"
    var code2: String           // "ro"
    var code3: String           // "rum" / "ron"
    var path: String?           // nil = embedded in the video
    var forced: Bool
    var hi: Bool
    var fileSize: Int?
    var embeddedTrackId: Int?

    var id: String { (path ?? "embedded-\(embeddedTrackId ?? -1)") + "|" + code2 + (forced ? ":forced" : "") + (hi ? ":hi" : "") }
    /// A separate file next to the video (the only kind Bazarr can sync, translate or delete).
    var isExternal: Bool { (path?.isEmpty == false) && embeddedTrackId == nil }
    var fileName: String { BazarrPaths.fileName(path ?? "") }
}

/// A language as Bazarr lists it in missing_subtitles / audio_language / system/languages.
struct BazarrLanguage: Equatable, Hashable, Identifiable, Sendable {
    var name: String
    var code2: String
    var code3: String
    var forced = false
    var hi = false
    var enabled = false
    var id: String { code2 + (forced ? ":forced" : "") + (hi ? ":hi" : "") }
    /// "English", "English HI", "English forced"
    var label: String { name + (hi ? " HI" : "") + (forced ? " forced" : "") }
}

/// GET /api/movies row.
struct BazarrMovie: Equatable, Identifiable, Sendable {
    var radarrId: Int
    var title: String
    var year: String
    var imdbId: String
    var path: String
    var subtitles: [BazarrSubtitle]
    var missing: [BazarrLanguage]
    var audio: [BazarrLanguage]
    var id: Int { radarrId }
}

/// GET /api/series row.
struct BazarrSeries: Equatable, Identifiable, Sendable {
    var sonarrSeriesId: Int
    var title: String
    var imdbId: String
    var tvdbId: Int?
    var path: String
    var id: Int { sonarrSeriesId }
}

/// GET /api/episodes row.
struct BazarrEpisode: Equatable, Identifiable, Sendable {
    var sonarrEpisodeId: Int
    var sonarrSeriesId: Int
    var season: Int
    var episode: Int
    var title: String
    var path: String
    var subtitles: [BazarrSubtitle]
    var missing: [BazarrLanguage]
    var audio: [BazarrLanguage]
    var id: Int { sonarrEpisodeId }
}

/// One manual-search result (GET /api/providers/movies|episodes).
struct BazarrCandidate: Equatable, Identifiable, Sendable {
    var provider: String
    var subtitle: String        // Bazarr's pickled id, sent back unchanged to download
    var language: String        // code2 ("en", "ro", "pt-BR")
    var score: Int
    var origScore: Int?
    var releaseInfo: [String]
    var hi: Bool
    var forced: Bool
    var originalFormat: Bool
    var matches: [String]
    var dontMatches: [String]
    var uploader: String?
    var url: String?
    var id: String { provider + "|" + subtitle }
    /// The release names on one line ("" when the provider gave none).
    var release: String { releaseInfo.joined(separator: " \u{00B7} ") }
}

/// GET /api/subtitles (the Sync window's Reference list).
struct BazarrSyncReference: Equatable, Hashable, Identifiable, Sendable {
    enum Kind: String, Sendable { case audio, embeddedSubtitle, externalSubtitle }
    var kind: Kind
    var value: String           // "a:0", "s:2" or a subtitle file path
    var label: String
    var id: String { value }
}

/// The Sync window's Reference list: which choices to offer and which one to start on.
enum BazarrSyncRefs {
    /// Audio and embedded tracks, plus subtitle files of the title itself: in a folder of the same name (Bazarr
    /// gives these under another mount) AND named after the video (never the file being synced, never another
    /// film's or episode's file in a shared folder).
    nonisolated static func usable(_ refs: [BazarrSyncReference], syncing path: String, mediaPath: String) -> [BazarrSyncReference] {
        refs.filter { r in
            r.kind != .externalSubtitle
                || (BazarrPaths.fileName(r.value) != BazarrPaths.fileName(path)
                    && BazarrPaths.sameFolderName(r.value, mediaPath)
                    && BazarrPaths.namedAfterVideo(r.value, video: mediaPath))
        }
    }

    /// Start on an existing subtitle when there is one (owner): an embedded text track (timed with the video) in
    /// the same language first, then any embedded track, then another subtitle file of the title; else "" = the
    /// video's audio. The choice stays changeable in the picker.
    nonisolated static func defaultChoice(_ refs: [BazarrSyncReference], language: String) -> String {
        let lang = language.lowercased()
        let emb = refs.filter { $0.kind == .embeddedSubtitle }
        if let r = emb.first(where: { $0.label.lowercased().contains(lang) && !lang.isEmpty }) { return r.value }
        if let r = emb.first { return r.value }
        if let r = refs.first(where: { $0.kind == .externalSubtitle }) { return r.value }
        return ""
    }
}

/// The few settings the window shows (GET /api/system/settings; only these fields are read, nothing else kept).
struct BazarrSyncDefaults: Equatable, Sendable {
    var maxOffsetSeconds = 60
    var gss = true
    var noFixFramerate = true
    var translator: String?
}

/// One row of GET /api/movies/history or /api/episodes/history (the 30 s fallback compares these).
struct BazarrHistoryEntry: Equatable, Hashable, Sendable {
    var kind: BazarrEvent.Kind
    var id: Int                 // radarrId or sonarrEpisodeId
    var seriesId: Int?
    var action: Int
    var timestamp: String       // parsed_timestamp (absolute) when present, else timestamp
    var path: String?
    /// What tells two rows apart.
    var key: String { "\(kind.rawValue)|\(id)|\(action)|\(timestamp)|\(path ?? "")" }
}

/// What Bazarr's live connection says changed (app/event_handler.py: {type, action, payload}).
struct BazarrEvent: Equatable, Sendable {
    enum Kind: String, Sendable { case movie, episode, series }
    var kind: Kind
    var action: String          // "update" / "delete"
    var id: Int
}

/// A plain sentence to show when a Bazarr call fails.
struct BazarrFailure: Error, Equatable {
    let message: String
    init(_ m: String) { message = m }
}

/// Path helpers. Bazarr runs in its own container (/movies, /tv): its paths are compared only with its OWN paths.
enum BazarrPaths {
    nonisolated static func components(_ p: String) -> [String] {
        p.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }
    nonisolated static func fileName(_ p: String) -> String { components(p).last ?? p }
    /// The folder a file sits in, normalised ("/movies/1408 (2007)"). "" for a bare name.
    nonisolated static func folder(_ p: String) -> String {
        let c = components(p)
        guard c.count > 1 else { return "" }
        return "/" + c.dropLast().joined(separator: "/")
    }
    /// The name of the folder a file sits in ("1408.(2007)"). Bazarr reports the Sync reference files under a
    /// different mount than the video ("/media/filme/…" vs "/movies/…"), so folders are compared by name.
    nonisolated static func folderName(_ p: String) -> String {
        let c = components(p)
        return c.count > 1 ? c[c.count - 2] : ""
    }
    /// Both files sit in a folder of the same name (the title's own folder, whatever the mount).
    nonisolated static func sameFolderName(_ a: String, _ b: String) -> Bool {
        let x = folderName(a), y = folderName(b)
        return !x.isEmpty && x == y
    }
    /// The video's file name without its extension ("1408.(2007).Bluray-1080p").
    nonisolated static func stem(_ p: String) -> String {
        let n = fileName(p)
        guard let dot = n.lastIndex(of: "."), dot != n.startIndex else { return n }
        return String(n[..<dot])
    }
    /// The subtitle file is named after the video: its name starts with the video's stem followed by a dot
    /// ("1408.(2007).Bluray-1080p.en.srt"), case-insensitive. In a flat folder (/movies/ with every film) or a
    /// season folder shared by episodes, the folder alone says nothing about which title a file belongs to.
    nonisolated static func namedAfterVideo(_ subtitle: String, video: String) -> Bool {
        let s = stem(video).lowercased()
        guard !s.isEmpty, !fileName(video).isEmpty else { return false }
        return fileName(subtitle).lowercased().hasPrefix(s + ".")
    }
    nonisolated static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "sub", "idx", "vtt", "smi", "txt", "sup"]
    nonisolated static func isSubtitleFile(_ p: String) -> Bool {
        guard let ext = fileName(p).split(separator: ".").last, fileName(p).contains(".") else { return false }
        return subtitleExtensions.contains(ext.lowercased())
    }
}

/// Decoding of Bazarr's answers.
/// One entry of GET /api/system/jobs.
struct BazarrJob: Equatable, Sendable {
    var id: Int
    var name: String       // "Translating from EN to RO using …", "Syncing /movies/…/x.ro.srt", "Synced …"
    var status: String     // pending, running, failed, canceled, completed
    /// Bazarr's progress (app/jobs_queue.py `update_job_progress`): the translators set the line count as max and
    /// the lines done as value; Lingarr only 0 → 1. nil = not sent (older Bazarr) .
    var progressValue: Int? = nil
    var progressMax: Int? = nil
    /// "Translation failed: …", the source file name, … ("" = none).
    var progressMessage: String = ""
}

/// Which jobs an action started, and whether they are done (Bazarr's job names: subtitles/tools/translate/main.py,
/// subtitles/sync.py).
enum BazarrJobs {
    enum State: Equatable { case running, done, failed }

    nonisolated static func started(_ jobs: [BazarrJob], after lastId: Int, action: BazarrAPI.Action) -> [BazarrJob] {
        jobs.filter { j in
            guard j.id > lastId else { return false }
            let n = j.name.lowercased()
            switch action {
            case .translate: return n.contains("translat")
            case .sync: return n.hasPrefix("sync") && !n.contains("with radarr") && !n.contains("with sonarr")
            case .upload: return n.hasPrefix("upload")   // "Uploading cove-repair.ro.srt" (Subtitle Repair)
            default: return false
            }
        }
    }

    /// The jobs of THIS action: among the new jobs of its kind, the ones naming the subtitle's file (Bazarr's sync
    /// job names carry the path); for Translate the newest job naming both languages ("from EN to RO"). Falls back
    /// to every new job of the kind when nothing names it.
    nonisolated static func mine(_ jobs: [BazarrJob], after lastId: Int, action: BazarrAPI.Action,
                                 subtitlePath: String?, from: String? = nil, to: String? = nil) -> [BazarrJob] {
        let all = started(jobs, after: lastId, action: action)
        if let p = subtitlePath {
            let f = BazarrPaths.fileName(p).lowercased()
            let hits = all.filter { !f.isEmpty && $0.name.lowercased().contains(f) }
            if !hits.isEmpty { return hits }
        }
        if action == .translate, let from, let to, !from.isEmpty, !to.isEmpty {
            let a = "from " + from.lowercased() + " ", b = " to " + to.lowercased()
            let hits = all.filter { let n = $0.name.lowercased(); return n.contains(a) && n.contains(b) }
            if let newest = hits.max(by: { $0.id < $1.id }) { return [newest] }
        }
        return all
    }

    nonisolated static func state(_ jobs: [BazarrJob]) -> State {
        if jobs.contains(where: { $0.status == "failed" || $0.status == "canceled" }) { return .failed }
        if jobs.allSatisfy({ $0.status == "completed" }) { return .done }
        return .running
    }

    nonisolated static func failedMessage(_ a: BazarrAPI.Action) -> String {
        if a == .upload { return "Bazarr couldn't save the subtitle. Its log (System → Logs) says why." }
        return a == .translate ? "Bazarr couldn't translate this subtitle. Its log (System → Logs) says why."
                        : "Bazarr couldn't sync this subtitle. Its log (System → Logs) says why."
    }

    /// Only these two run as background jobs in Bazarr.
    nonisolated static func waits(_ a: BazarrAPI.Action) -> Bool { a == .translate || a == .sync }
}

enum BazarrDecode {
    nonisolated static func jobs(_ d: Data) -> [BazarrJob] {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let arr = o["data"] as? [[String: Any]] else { return [] }
        return arr.compactMap { j in
            guard let id = (j["job_id"] as? Int) ?? (j["job_id"] as? NSNumber)?.intValue else { return nil }
            return BazarrJob(id: id, name: j["job_name"] as? String ?? "", status: (j["status"] as? String ?? "").lowercased(),
                             progressValue: int(j["progress_value"]), progressMax: int(j["progress_max"]),
                             progressMessage: (j["progress_message"] as? String) ?? "")
        }
    }

    nonisolated static func json(_ d: Data) -> Any? { try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) }
    nonisolated static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }
    nonisolated static func bool(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String { return ["true", "1", "yes"].contains(s.lowercased()) }
        return false
    }
    nonisolated static func str(_ v: Any?) -> String { (v as? String) ?? (v as? NSNumber)?.stringValue ?? "" }
    nonisolated static func rows(_ d: Data) -> [[String: Any]] {
        let j = json(d)
        if let o = j as? [String: Any], let rows = o["data"] as? [[String: Any]] { return rows }
        return j as? [[String: Any]] ?? []
    }
    nonisolated static func total(_ d: Data) -> Int? { int((json(d) as? [String: Any])?["total"]) }

    nonisolated static func subtitle(_ m: [String: Any]) -> BazarrSubtitle {
        let p = m["path"] as? String
        return BazarrSubtitle(name: str(m["name"]), code2: str(m["code2"]), code3: str(m["code3"]),
                              path: (p?.isEmpty == false) ? p : nil, forced: bool(m["forced"]), hi: bool(m["hi"]),
                              fileSize: int(m["file_size"]), embeddedTrackId: int(m["embedded_track_id"]))
    }
    nonisolated static func language(_ m: [String: Any]) -> BazarrLanguage {
        BazarrLanguage(name: str(m["name"]), code2: str(m["code2"]), code3: str(m["code3"]),
                       forced: bool(m["forced"]), hi: bool(m["hi"]), enabled: bool(m["enabled"]))
    }
    nonisolated static func languages(_ v: Any?) -> [BazarrLanguage] { (v as? [[String: Any]] ?? []).map(language) }
    nonisolated static func subtitles(_ v: Any?) -> [BazarrSubtitle] { (v as? [[String: Any]] ?? []).map(subtitle) }

    nonisolated static func movies(_ d: Data) -> [BazarrMovie] {
        rows(d).compactMap { m in
            guard let id = int(m["radarrId"]) else { return nil }
            return BazarrMovie(radarrId: id, title: str(m["title"]), year: str(m["year"]), imdbId: str(m["imdbId"]),
                               path: str(m["path"]), subtitles: subtitles(m["subtitles"]),
                               missing: languages(m["missing_subtitles"]), audio: languages(m["audio_language"]))
        }
    }
    nonisolated static func series(_ d: Data) -> [BazarrSeries] {
        rows(d).compactMap { m in
            guard let id = int(m["sonarrSeriesId"]) else { return nil }
            return BazarrSeries(sonarrSeriesId: id, title: str(m["title"]), imdbId: str(m["imdbId"]),
                                tvdbId: int(m["tvdbId"]), path: str(m["path"]))
        }
    }
    nonisolated static func episodes(_ d: Data) -> [BazarrEpisode] {
        rows(d).compactMap { m in
            guard let id = int(m["sonarrEpisodeId"]), let sid = int(m["sonarrSeriesId"]) else { return nil }
            return BazarrEpisode(sonarrEpisodeId: id, sonarrSeriesId: sid, season: int(m["season"]) ?? -1,
                                 episode: int(m["episode"]) ?? -1, title: str(m["title"]), path: str(m["path"]),
                                 subtitles: subtitles(m["subtitles"]), missing: languages(m["missing_subtitles"]),
                                 audio: languages(m["audio_language"]))
        }
    }
    /// Best score first; equal scores keep Bazarr's order.
    nonisolated static func candidates(_ d: Data) -> [BazarrCandidate] {
        let list: [BazarrCandidate] = rows(d).compactMap { m in
            let sub = str(m["subtitle"]), prov = str(m["provider"])
            guard !sub.isEmpty, !prov.isEmpty else { return nil }
            return BazarrCandidate(provider: prov, subtitle: sub, language: str(m["language"]), score: int(m["score"]) ?? 0,
                                   origScore: int(m["orig_score"]), releaseInfo: (m["release_info"] as? [Any] ?? []).map { str($0) }.filter { !$0.isEmpty },
                                   hi: bool(m["hearing_impaired"]), forced: bool(m["forced"]),
                                   originalFormat: bool(m["original_format"]),
                                   matches: (m["matches"] as? [Any] ?? []).map { str($0) },
                                   dontMatches: (m["dont_matches"] as? [Any] ?? []).map { str($0) },
                                   uploader: (m["uploader"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                   url: (m["url"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
        return list.enumerated().sorted { a, b in
            a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
        }.map(\.element)
    }
    /// {data: {audio_tracks, embedded_subtitles_tracks, external_subtitles_tracks}}
    nonisolated static func syncReferences(_ d: Data) -> [BazarrSyncReference] {
        guard let o = json(d) as? [String: Any] else { return [] }
        let data = o["data"] as? [String: Any] ?? o
        var out: [BazarrSyncReference] = []
        func name(_ m: [String: Any]) -> String {
            let n = str(m["name"]), l = str(m["language"])
            return n.isEmpty ? (l.isEmpty ? "Unknown language" : l) : n
        }
        for m in data["audio_tracks"] as? [[String: Any]] ?? [] {
            let s = str(m["stream"]); guard !s.isEmpty else { continue }
            out.append(.init(kind: .audio, value: s, label: "Audio: \(name(m)) (\(s))"))
        }
        for m in data["embedded_subtitles_tracks"] as? [[String: Any]] ?? [] {
            let s = str(m["stream"]); guard !s.isEmpty else { continue }
            out.append(.init(kind: .embeddedSubtitle, value: s, label: "Embedded subtitle: \(name(m)) (\(s))"))
        }
        for m in data["external_subtitles_tracks"] as? [[String: Any]] ?? [] {
            let p = str(m["path"]); guard !p.isEmpty else { continue }
            out.append(.init(kind: .externalSubtitle, value: p, label: "Subtitle file: " + BazarrPaths.fileName(p)))
        }
        return out
    }
    /// Only subsync + translator are read; the rest of Bazarr's settings (provider passwords…) is dropped at once.
    nonisolated static func syncDefaults(_ d: Data) -> BazarrSyncDefaults {
        var out = BazarrSyncDefaults()
        guard let o = json(d) as? [String: Any] else { return out }
        if let s = o["subsync"] as? [String: Any] {
            if let v = int(s["max_offset_seconds"]), v > 0 { out.maxOffsetSeconds = v }
            if s["gss"] != nil { out.gss = bool(s["gss"]) }
            if s["no_fix_framerate"] != nil { out.noFixFramerate = bool(s["no_fix_framerate"]) }
        }
        if let t = (o["translator"] as? [String: Any])?["translator_type"] as? String, !t.isEmpty { out.translator = t }
        return out
    }
    /// The translator's name as Bazarr's settings page shows it.
    nonisolated static func translatorName(_ t: String?) -> String {
        switch (t ?? "").lowercased() {
        case "": return "Bazarr's translator"
        case "google_translate", "google": return "Google Translate"
        case "gemini": return "Gemini"
        case "lingarr": return "Lingarr"
        case "openai", "openai_compatible": return "OpenAI"
        case "deepl": return "DeepL"
        default: return t!.prefix(1).uppercased() + t!.dropFirst()
        }
    }
    /// GET /api/system/languages: only the enabled ones (the languages Bazarr is set up for), by name.
    nonisolated static func enabledLanguages(_ d: Data) -> [BazarrLanguage] {
        let all = (json(d) as? [[String: Any]] ?? rows(d)).map(language)
        return all.filter(\.enabled).sorted { $0.name < $1.name }
    }
    nonisolated static func version(_ d: Data) -> String? {
        let o = json(d) as? [String: Any]
        let v = str((o?["data"] as? [String: Any])?["bazarr_version"])
        return v.isEmpty ? nil : v
    }
    nonisolated static func history(_ d: Data, kind: BazarrEvent.Kind) -> [BazarrHistoryEntry] {
        rows(d).compactMap { m in
            let id = kind == .movie ? int(m["radarrId"]) : int(m["sonarrEpisodeId"])
            guard let id else { return nil }
            let ts = str(m["parsed_timestamp"]).isEmpty ? str(m["timestamp"]) : str(m["parsed_timestamp"])
            return BazarrHistoryEntry(kind: kind, id: id, seriesId: int(m["sonarrSeriesId"]), action: int(m["action"]) ?? 0,
                                      timestamp: ts, path: m["subtitles_path"] as? String)
        }
    }
    /// Bazarr's error bodies are JSON strings ("\"Movie not found\"") or plain text.
    nonisolated static func errorText(_ d: Data) -> String? {
        if let s = json(d) as? String { return s.isEmpty ? nil : s }
        if let o = json(d) as? [String: Any], let m = o["message"] as? String { return m }
        guard let s = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty,
              s.count < 300, !s.hasPrefix("<") else { return nil }
        return s
    }
}

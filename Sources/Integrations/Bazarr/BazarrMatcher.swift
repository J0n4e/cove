import Foundation

// Which Bazarr film / episode a Cove title is, and which of Bazarr's subtitle files really belong to it.
// Pure, tested in Tests/BazarrMatcherTests.swift.
//
// Matching is by provider id, never by path: Bazarr sees /movies/… and /tv/…, the media server /data/movies/….
// The file-name fallback compares only the LAST path component. The folder rule compares Bazarr's subtitle path
// with Bazarr's OWN video path (same container), because Bazarr lists other films' subtitle files under some
// titles (e.g. 1408 listing Mortal Engines' .en.srt): those are hidden and can never be deleted from Cove.

/// What Cove knows about a title (from the media server; Emby and Jellyfin send the same fields).
struct BazarrCoveRef: Equatable, Sendable {
    var itemId: String
    var type: String              // "Movie" / "Episode"
    var name: String
    var imdb: String?
    var tmdb: String?
    var tvdb: String?
    var path: String?             // the media server's path of the video (only its file name is used)
    var seriesId: String?
    var season: Int?
    var episode: Int?
    /// Episodes: the show's ids (read from the series record).
    var seriesImdb: String?
    var seriesTvdb: String?
}

enum BazarrMatch: Equatable {
    case movie(BazarrMovie)
    case episode(BazarrEpisode, BazarrSeries)
    case notFound(String)

    var target: BazarrAPI.Target? {
        switch self {
        case .movie(let m): return .movie(radarrId: m.radarrId)
        case .episode(let e, _): return .episode(seriesId: e.sonarrSeriesId, episodeId: e.sonarrEpisodeId)
        case .notFound: return nil
        }
    }
}

enum BazarrMatcher {
    /// "tt0450385", "0450385" and "TT0450385" are the same IMDb id.
    nonisolated static func normImdb(_ s: String?) -> String? {
        guard var t = s?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !t.isEmpty else { return nil }
        if !t.hasPrefix("tt") { t = "tt" + t }
        return t.count > 2 ? t : nil
    }
    nonisolated static func normNumber(_ s: String?) -> Int? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), let n = Int(t), n > 0 else { return nil }
        return n
    }

    /// Provider ids from the server's ProviderIds, whatever the key's case ("Imdb", "IMDB", "imdb").
    nonisolated static func providerId(_ ids: [String: String]?, _ key: String) -> String? {
        guard let ids else { return nil }
        let v = ids.first { $0.key.lowercased() == key.lowercased() }?.value.trimmingCharacters(in: .whitespacesAndNewlines)
        return (v?.isEmpty == false) ? v : nil
    }

    /// A raw /Users/{id}/Items/{item} record → the fields used for matching.
    nonisolated static func coveRef(_ d: [String: Any]) -> BazarrCoveRef? {
        guard let id = d["Id"] as? String else { return nil }
        var ids: [String: String] = [:]
        for (k, v) in d["ProviderIds"] as? [String: Any] ?? [:] {
            if let s = v as? String { ids[k] = s } else if let n = v as? NSNumber { ids[k] = n.stringValue }
        }
        let src = (d["MediaSources"] as? [[String: Any]])?.first
        return BazarrCoveRef(itemId: id, type: d["Type"] as? String ?? "", name: d["Name"] as? String ?? "",
                             imdb: providerId(ids, "Imdb"), tmdb: providerId(ids, "Tmdb"), tvdb: providerId(ids, "Tvdb"),
                             path: (d["Path"] as? String) ?? (src?["Path"] as? String), seriesId: d["SeriesId"] as? String,
                             season: BazarrDecode.int(d["ParentIndexNumber"]), episode: BazarrDecode.int(d["IndexNumber"]))
    }

    // MARK: Films

    nonisolated static func movie(_ ref: BazarrCoveRef, in movies: [BazarrMovie]) -> BazarrMatch {
        if let imdb = normImdb(ref.imdb), let m = movies.first(where: { normImdb($0.imdbId) == imdb }) { return .movie(m) }
        // Fallback: the same video file name (Bazarr and the server see the same files under different mounts)
        if let p = ref.path, !BazarrPaths.fileName(p).isEmpty {
            let name = BazarrPaths.fileName(p).lowercased()
            let hits = movies.filter { BazarrPaths.fileName($0.path).lowercased() == name }
            if hits.count == 1, let m = hits.first { return .movie(m) }
        }
        if movies.isEmpty { return .notFound("Bazarr has no films yet.") }
        if normImdb(ref.imdb) == nil {
            return .notFound("This film has no IMDb id on the server, and no film in Bazarr has the same file name.")
        }
        return .notFound("Not in Bazarr: no film there has IMDb id \(normImdb(ref.imdb)!). Bazarr only knows the films its Radarr source hands it.")
    }

    // MARK: Shows + episodes

    /// TVDB first, then IMDb.
    nonisolated static func series(tvdb: String?, imdb: String?, in list: [BazarrSeries]) -> BazarrSeries? {
        if let t = normNumber(tvdb), let s = list.first(where: { $0.tvdbId == t }) { return s }
        if let i = normImdb(imdb), let s = list.first(where: { normImdb($0.imdbId) == i }) { return s }
        return nil
    }

    nonisolated static func seriesNotFound(_ ref: BazarrCoveRef) -> String {
        if normNumber(ref.seriesTvdb) == nil && normImdb(ref.seriesImdb) == nil {
            return "This show has no TVDB or IMDb id on the server, so Bazarr's copy can't be found."
        }
        return "Not in Bazarr: no show there has this show's TVDB / IMDb id. Bazarr only knows the shows its Sonarr source hands it."
    }

    nonisolated static func episode(season: Int?, episode: Int?, in list: [BazarrEpisode]) -> BazarrEpisode? {
        guard let season, let episode else { return nil }
        return list.first { $0.season == season && $0.episode == episode }
    }

    nonisolated static func episodeNotFound(_ ref: BazarrCoveRef) -> String {
        guard let s = ref.season, let e = ref.episode else { return "This episode has no season / episode number on the server." }
        return "Not in Bazarr: the show is there, but not season \(s) episode \(e) (no file for it in Bazarr yet?)."
    }

    // MARK: Which subtitle files belong to the title

    /// The subtitle sits in the video's own folder (both are Bazarr's paths).
    nonisolated static func inOwnFolder(_ s: BazarrSubtitle, mediaPath: String) -> Bool {
        guard let p = s.path, !p.isEmpty, !mediaPath.isEmpty else { return false }
        let a = BazarrPaths.folder(p), b = BazarrPaths.folder(mediaPath)
        return !a.isEmpty && a == b
    }

    /// The title's own file: in the video's folder AND named after the video (its name starts with the video's
    /// file name without extension). Flat movie folders and season folders hold other titles' files too.
    nonisolated static func isOwnFile(_ s: BazarrSubtitle, mediaPath: String) -> Bool {
        guard let p = s.path else { return false }
        return inOwnFolder(s, mediaPath: mediaPath) && BazarrPaths.namedAfterVideo(p, video: mediaPath)
    }

    /// The list the window shows: the title's own external files only (embedded tracks and other titles' files
    /// are left out), plus how many were hidden for belonging elsewhere.
    nonisolated static func ownSubtitles(_ subs: [BazarrSubtitle], mediaPath: String) -> (shown: [BazarrSubtitle], foreign: Int) {
        var shown: [BazarrSubtitle] = [], foreign = 0
        var seen = Set<String>()
        for s in subs where s.isExternal {
            if isOwnFile(s, mediaPath: mediaPath) {
                if seen.insert(s.id).inserted { shown.append(s) }
            } else { foreign += 1 }
        }
        shown.sort { ($0.name, $0.fileName) < ($1.name, $1.fileName) }
        return (shown, foreign)
    }

    /// Delete is only ever offered (and only ever sent) for an external subtitle FILE of the title itself: in the
    /// video's own folder and named after the video.
    nonisolated static func canDelete(_ s: BazarrSubtitle, mediaPath: String) -> Bool {
        guard s.isExternal, let p = s.path else { return false }
        return BazarrPaths.isSubtitleFile(p) && isOwnFile(s, mediaPath: mediaPath)
    }

    // MARK: The player's current subtitle

    /// ISO 639-2 B and T forms of the same language.
    nonisolated static let alpha3Twins: [String: String] = [
        "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho", "cze": "ces", "dut": "nld", "fre": "fra",
        "geo": "kat", "ger": "deu", "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri", "may": "msa", "per": "fas",
        "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym",
    ]
    nonisolated static func sameLanguage(_ serverLanguage: String?, _ s: BazarrSubtitle) -> Bool {
        guard let l = serverLanguage?.lowercased().trimmingCharacters(in: .whitespaces), !l.isEmpty else { return false }
        let base = String(l.split(separator: "-").first ?? Substring(l))
        var mine: Set<String> = [s.code2.lowercased(), s.code3.lowercased()]
        mine.insert(String(s.code2.lowercased().split(separator: "-").first ?? ""))
        if let t = alpha3Twins[s.code3.lowercased()] { mine.insert(t) }
        if let b = alpha3Twins.first(where: { $0.value == s.code3.lowercased() })?.key { mine.insert(b) }
        mine.remove("")
        return mine.contains(l) || mine.contains(base)
    }

    /// The player shows this subtitle file: an external track of the same language and the same HI / forced marks.
    nonisolated static func isShowing(_ s: BazarrSubtitle, streamLanguage: String?, external: Bool?, forced: Bool?, hi: Bool?) -> Bool {
        external == true && sameLanguage(streamLanguage, s) && (forced ?? false) == s.forced && (hi ?? false) == s.hi
    }

    /// The server's track IS this file: an external track with the same file name (Bazarr and the server may see
    /// different mounts). nil: the server gives no path, so only the language can tell.
    nonisolated static func isSameFile(_ s: BazarrSubtitle, streamPath: String?, external: Bool?) -> Bool? {
        guard external == true else { return false }
        guard let p = streamPath, !p.isEmpty, !s.fileName.isEmpty else { return nil }
        return BazarrPaths.fileName(p).lowercased() == s.fileName.lowercased()
    }

    /// The server's tracks for this Bazarr file: by file name, which also finds a file without a language code in its
    /// name (the server knows no language for it); by language and marks only when no name matches.
    nonisolated static func tracks(of s: BazarrSubtitle, in streams: [MStream]) -> [MStream] {
        let subs = streams.filter { $0.`Type` == "Subtitle" }
        let named = subs.filter { isSameFile(s, streamPath: $0.Path, external: $0.IsExternal) == true }
        if !named.isEmpty { return named }
        return subs.filter {
            isShowing(s, streamLanguage: $0.Language, external: $0.IsExternal, forced: $0.IsForced, hi: $0.IsHearingImpaired)
        }
    }

    /// "Romanian, English HI" (missing languages line).
    nonisolated static func missingLine(_ l: [BazarrLanguage]) -> String? {
        let names = l.map(\.label).filter { !$0.isEmpty }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    /// The live event / history row concerns this resolved title.
    nonisolated static func concerns(_ e: BazarrEvent, _ t: BazarrAPI.Target) -> Bool {
        switch (e.kind, t) {
        case (.movie, .movie(let r)): return e.id == r
        case (.episode, .episode(_, let ep)): return e.id == ep
        case (.series, .episode(let s, _)): return e.id == s
        default: return false
        }
    }
}

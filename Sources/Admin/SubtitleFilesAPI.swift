import Foundation

// ⋯ → Subtitles… / Subtitles (Bazarr)… → "Other subtitle files": a title's external subtitle files as the MEDIA
// SERVER lists them (Emby and Jellyfin), each deletable with one confirmation, with or without Bazarr. Pure parts,
// tested in Tests/SubtitleFilesTests.swift. Embedded tracks are listed apart (embedded) and never deleted.
//
// Delete: DELETE /Videos/{itemId}/Subtitles/{index} on both servers (admins):
// - Jellyfin: SubtitleController.DeleteSubtitle, [HttpDelete("Videos/{itemId}/Subtitles/{index}")],
//   Policies.RequiresElevation (administrator); 204 No Content, 404 when the item isn't found.
// - Emby: SubtitleService deleteVideosByIdSubtitlesByIndex, DELETE /Videos/{Id}/Subtitles/{Index}
//   (the web dashboard's subtitle editor uses it).

struct ServerSubtitleFile: Equatable, Identifiable, Sendable {
    let index: Int
    let path: String
    let language: String?
    let title: String
    let forced: Bool
    let hi: Bool
    /// The server's codec name ("subrip", "ass", "PGSSUB"); nil when unknown
    var codec: String? = nil
    /// False for a track inside the video (embedded): no path; the chip says so
    var external: Bool = true
    var id: Int { index }
    var fileName: String { SubtitleFilesAPI.fileName(path) }
}

/// A subtitle track inside the video. Its server index moves when files are added, so rows go by their place.
struct EmbeddedSubtitle: Equatable, Identifiable, Sendable {
    let place: Int
    let track: ServerSubtitleFile
    var id: Int { place }
}

enum SubtitleFilesAPI {
    /// The ⋯ menu entry's name: it says whether Bazarr is connected.
    nonisolated static func menuTitle(bazarr: Bool) -> String { bazarr ? "Subtitles (Bazarr)\u{2026}" : "Subtitles\u{2026}" }

    /// What needs Bazarr: on Jellyfin Cove syncs and repairs by itself, Emby takes no uploads.
    nonisolated static func connectNote(jellyfin: Bool) -> String {
        "To search for \(jellyfin ? "new subtitles or translate them" : "new subtitles, or to translate, sync and repair them"), "
            + "connect Bazarr in Settings \u{2192} Integrations \u{2192} Bazarr."
    }

    nonisolated static func fileName(_ path: String) -> String {
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        return parts.last.map(String.init) ?? path
    }

    /// GET the item with its media sources and streams (fresh: Net.session ignores the URL cache).
    nonisolated static func itemPath(itemId: String, userId: String) -> String {
        "/Users/\(ItemAdminAPI.p(userId))/Items/\(ItemAdminAPI.p(itemId))?Fields=MediaSources,MediaStreams"
    }

    nonisolated static func delete(itemId: String, index: Int) -> ItemAdminAPI.Request {
        .init(method: "DELETE", path: "/Videos/\(ItemAdminAPI.p(itemId))/Subtitles/\(index)")
    }

    /// The streams of the item's own media source.
    nonisolated static func ownStreams(_ record: [String: Any]) -> [[String: Any]] {
        let id = record["Id"] as? String
        let sources = record["MediaSources"] as? [[String: Any]] ?? []
        let source = sources.first { ($0["Id"] as? String) == id } ?? sources.first
        return (source?["MediaStreams"] as? [[String: Any]]) ?? (record["MediaStreams"] as? [[String: Any]]) ?? []
    }

    /// The subtitle tracks inside the video, in the file's order.
    nonisolated static func embedded(_ record: [String: Any]) -> [EmbeddedSubtitle] {
        let tracks = ownStreams(record).compactMap { s -> ServerSubtitleFile? in
            guard (s["Type"] as? String) == "Subtitle", (s["IsExternal"] as? Bool) != true,
                  let i = (s["Index"] as? Int) ?? (s["Index"] as? NSNumber)?.intValue else { return nil }
            let title = (s["DisplayTitle"] as? String) ?? (s["Title"] as? String) ?? (s["Language"] as? String) ?? ""
            return ServerSubtitleFile(index: i, path: "", language: s["Language"] as? String, title: title,
                                      forced: (s["IsForced"] as? Bool) == true,
                                      hi: (s["IsHearingImpaired"] as? Bool) == true, codec: s["Codec"] as? String, external: false)
        }.sorted { $0.index < $1.index }
        return tracks.enumerated().map { EmbeddedSubtitle(place: $0.offset, track: $0.element) }
    }

    /// The user's languages (English names) first, the rest in the file's order.
    nonisolated static func mineFirst(_ t: [EmbeddedSubtitle], languages: [String]) -> [EmbeddedSubtitle] {
        let want = languages.map { $0.lowercased() }
        func rank(_ e: EmbeddedSubtitle) -> Int { languageName(e.track.language).flatMap { want.firstIndex(of: $0.lowercased()) } ?? want.count }
        return t.sorted { (rank($0), $0.place) < (rank($1), $1.place) }
    }

    /// A file of the same language and marks is there already (the server then numbers the new one).
    nonisolated static func hasSame(_ t: ServerSubtitleFile, in files: [ServerSubtitleFile]) -> Bool {
        files.contains {
            languageName($0.language) == languageName(t.language) && $0.forced == t.forced && $0.hi == t.hi
        }
    }

    /// The external subtitle files of the item's own media source (the one with the item's id, else the first;
    /// the server deletes from that one), in index order. Embedded tracks and entries without a path are left out.
    nonisolated static func externalFiles(_ record: [String: Any]) -> [ServerSubtitleFile] {
        let streams = ownStreams(record)
        var seen = Set<Int>()
        return streams.compactMap { s -> ServerSubtitleFile? in
            guard (s["Type"] as? String) == "Subtitle", (s["IsExternal"] as? Bool) == true,
                  let i = (s["Index"] as? Int) ?? (s["Index"] as? NSNumber)?.intValue,
                  let p = s["Path"] as? String, !p.isEmpty, seen.insert(i).inserted else { return nil }
            let title = (s["DisplayTitle"] as? String) ?? (s["Title"] as? String) ?? (s["Language"] as? String) ?? ""
            return ServerSubtitleFile(index: i, path: p, language: s["Language"] as? String, title: title,
                                      forced: (s["IsForced"] as? Bool) == true,
                                      hi: (s["IsHearingImpaired"] as? Bool) == true, codec: s["Codec"] as? String)
        }.sorted { $0.index < $1.index }
    }

    /// The server's files that Bazarr's list doesn't show (unknown to Bazarr, or failing the own-name rule, e.g.
    /// "1.srt"). Compared by file name, case-insensitively: Bazarr and the server may see different mount paths.
    nonisolated static func others(_ files: [ServerSubtitleFile], bazarrPaths: [String]) -> [ServerSubtitleFile] {
        let known = Set(bazarrPaths.map { fileName($0).lowercased() })
        return files.filter { !known.contains($0.fileName.lowercased()) }
    }

    /// The chips under a file name (owner, beta 6): LANGUAGE, FORMAT, EXTERNAL/EMBEDDED, then HI / FORCED.
    nonisolated static func chips(_ f: ServerSubtitleFile) -> [String] {
        var out: [String] = []
        if let l = languageName(f.language) { out.append(l) }
        if let c = format(codec: f.codec, path: f.path) { out.append(c) }
        out.append(f.external ? "External" : "Embedded")
        if f.hi { out.append("HI") }
        if f.forced { out.append("Forced") }
        return out.map { $0.uppercased() }
    }

    /// "eng" / "en" → "English"; unknown codes as they are; nil for none / "und".
    nonisolated static func languageName(_ code: String?) -> String? {
        guard let c = code?.trimmingCharacters(in: .whitespaces), !c.isEmpty, c.lowercased() != "und" else { return nil }
        return Locale(identifier: "en_US").localizedString(forLanguageCode: c) ?? c
    }

    /// "SRT", "ASS", "PGS", "VOBSUB", "VTT": from the server's codec, else the file's extension.
    nonisolated static func format(codec: String?, path: String) -> String? {
        let known: [String: String] = ["subrip": "SRT", "srt": "SRT", "ass": "ASS", "ssa": "SSA", "pgssub": "PGS",
                                       "hdmv_pgs_subtitle": "PGS", "pgs": "PGS", "sup": "PGS", "dvdsub": "VOBSUB",
                                       "dvd_subtitle": "VOBSUB", "sub": "VOBSUB", "idx": "VOBSUB", "webvtt": "VTT",
                                       "vtt": "VTT", "mov_text": "TX3G", "ttml": "TTML", "smi": "SMI"]
        if let c = codec?.lowercased(), !c.isEmpty { return known[c] ?? c.uppercased() }
        let name = fileName(path)
        guard let dot = name.lastIndex(of: "."), name.index(after: dot) < name.endIndex else { return nil }
        let ext = String(name[name.index(after: dot)...]).lowercased()
        return known[ext] ?? ext.uppercased()
    }

    nonisolated static func question(_ f: ServerSubtitleFile, title: String) -> String {
        "Delete the subtitle file \u{201C}\(f.fileName)\u{201D} of \u{201C}\(title)\u{201D}? The server removes it from the disk."
    }

    nonisolated static func deletedToast(_ title: String) -> String { "Subtitle deleted for \u{201C}\(title)\u{201D}" }

    /// A player showing the deleted track turns subtitles off.
    nonisolated static func mustSwitchOff(playingItem: String?, playingSub: Int?, itemId: String, index: Int) -> Bool {
        playingItem == itemId && playingSub == index
    }
}

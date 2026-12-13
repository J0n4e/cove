import Foundation

// ⋯ → Subtitles… / Subtitles (Bazarr)… → "Other subtitle files": a title's external subtitle files as the MEDIA
// SERVER lists them (Emby and Jellyfin), each deletable with one confirmation, with or without Bazarr. Pure parts,
// tested in Tests/SubtitleFilesTests.swift. Embedded tracks are never offered.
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
    var id: Int { index }
    var fileName: String { SubtitleFilesAPI.fileName(path) }
}

enum SubtitleFilesAPI {
    /// The ⋯ menu entry's name: it says whether Bazarr is connected.
    nonisolated static func menuTitle(bazarr: Bool) -> String { bazarr ? "Subtitles (Bazarr)\u{2026}" : "Subtitles\u{2026}" }

    nonisolated static let connectNote = "Connect Bazarr in Settings \u{2192} Integrations \u{2192} Bazarr for search, sync, translate and repair."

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

    /// The external subtitle files of the item's own media source (the one with the item's id, else the first;
    /// the server deletes from that one), in index order. Embedded tracks and entries without a path are left out.
    nonisolated static func externalFiles(_ record: [String: Any]) -> [ServerSubtitleFile] {
        let id = record["Id"] as? String
        let sources = record["MediaSources"] as? [[String: Any]] ?? []
        let source = sources.first { ($0["Id"] as? String) == id } ?? sources.first
        let streams = (source?["MediaStreams"] as? [[String: Any]]) ?? (record["MediaStreams"] as? [[String: Any]]) ?? []
        var seen = Set<Int>()
        return streams.compactMap { s -> ServerSubtitleFile? in
            guard (s["Type"] as? String) == "Subtitle", (s["IsExternal"] as? Bool) == true,
                  let i = (s["Index"] as? Int) ?? (s["Index"] as? NSNumber)?.intValue,
                  let p = s["Path"] as? String, !p.isEmpty, seen.insert(i).inserted else { return nil }
            let title = (s["DisplayTitle"] as? String) ?? (s["Title"] as? String) ?? (s["Language"] as? String) ?? ""
            return ServerSubtitleFile(index: i, path: p, language: s["Language"] as? String, title: title,
                                      forced: (s["IsForced"] as? Bool) == true,
                                      hi: (s["IsHearingImpaired"] as? Bool) == true)
        }.sorted { $0.index < $1.index }
    }

    /// The server's files that Bazarr's list doesn't show (unknown to Bazarr, or failing the own-name rule, e.g.
    /// "1.srt"). Compared by file name, case-insensitively: Bazarr and the server may see different mount paths.
    nonisolated static func others(_ files: [ServerSubtitleFile], bazarrPaths: [String]) -> [ServerSubtitleFile] {
        let known = Set(bazarrPaths.map { fileName($0).lowercased() })
        return files.filter { !known.contains($0.fileName.lowercased()) }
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

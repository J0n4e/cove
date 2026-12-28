import Foundation

// Server Repair (beta 13): repair a title's EXTERNAL text subtitle straight on a Jellyfin server, for films Bazarr
// doesn't know ("Not in Bazarr"). Pure parts, tested in Tests/ServerSubtitleRepairTests.swift.
//
// Verified from jellyfin/jellyfin Jellyfin.Api/Controllers/SubtitleController.cs (10.8+):
// - Upload: [HttpPost("Videos/{itemId}/Subtitles")], Policies.SubtitleManagement, JSON body UploadSubtitleDto
//   { Language, Format, IsForced, IsHearingImpaired, Data } where Data is the file BASE64; 204 No Content. The
//   server then queues a refresh of the item. SubtitleManager.TrySaveToFiles never overwrites: next to the video
//   as <video>.<language>[.forced][.sdh].<format>, or <…>.0.<format>, .1. … when that name exists, so the new
//   file always has a NEW path.
// - Delete: [HttpDelete("Videos/{itemId}/Subtitles/{index}")], Policies.RequiresElevation (administrator).
// Emby has no subtitle upload endpoint, so the server Repair button is Jellyfin-only (Emby: use Bazarr).
// The text is read as SRT through GET /Videos/{id}/{source}/Subtitles/{index}/Stream.srt (the server converts
// ASS / SSA / VTT), so the repaired file is always uploaded as .srt.

enum ServerRepairAPI {
    /// Why the Repair… button of a server file is hidden; nil = shown.
    enum Block: Equatable {
        case emby, notAdmin, picture
        /// The one-line hint next to the row (owner: say the reason in one short line).
        var hint: String {
            switch self {
            case .emby: return "Needs Jellyfin"
            case .notAdmin: return "Admins only"
            case .picture: return "Picture subtitles can't be repaired"
            }
        }
    }

    nonisolated static let pictureCodecs: Set<String> = ["pgssub", "pgs", "hdmv_pgs_subtitle", "dvdsub", "dvd_subtitle",
                                                         "vobsub", "dvbsub", "dvb_subtitle", "sup", "sub", "idx"]
    nonisolated static let textExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "webvtt"]

    /// A text subtitle (SRT, ASS/SSA, VTT) by codec, else by the file extension.
    nonisolated static func isText(codec: String?, path: String) -> Bool {
        if let c = codec?.lowercased(), !c.isEmpty {
            if pictureCodecs.contains(c) { return false }
            if ["subrip", "srt", "ass", "ssa", "vtt", "webvtt", "text", "mov_text"].contains(c) { return true }
        }
        let ext = (path as NSString).pathExtension.lowercased()
        return textExtensions.contains(ext)
    }

    /// Order: the server first (Emby can't upload), then the account, then the file kind.
    nonisolated static func block(isJellyfin: Bool, isAdmin: Bool?, codec: String?, path: String, external: Bool = true) -> Block? {
        if !isJellyfin { return .emby }
        if isAdmin != true { return .notAdmin }
        if !external || !isText(codec: codec, path: path) { return .picture }
        return nil
    }

    /// Why an embedded track can't be saved as a file; nil = it can.
    nonisolated static func saveBlock(isJellyfin: Bool, isAdmin: Bool?, codec: String?) -> Block? {
        if !isJellyfin { return .emby }
        if isAdmin != true { return .notAdmin }
        return isText(codec: codec, path: "") ? nil : .picture
    }

    /// The three-letter code, for backups and comparing ("rum", "eng"); 2-letter codes are
    /// mapped (ISO 639-2/B where it differs, as Jellyfin's own files use), unknown → "und".
    nonisolated static func language3(_ code: String?) -> String {
        let c = (code ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if c.count == 3, c.allSatisfy(\.isLetter) { return c }
        let bib = ["ro": "rum", "de": "ger", "fr": "fre", "nl": "dut", "el": "gre", "zh": "chi", "cs": "cze", "sk": "slo",
                   "hy": "arm", "ka": "geo", "is": "ice", "mk": "mac", "sq": "alb", "fa": "per", "ms": "may", "my": "bur",
                   "eu": "baq", "cy": "wel", "bo": "tib"]
        if c.count == 2 {
            if let b = bib[c] { return b }
            if let a3 = Locale.Language(identifier: c).languageCode?.identifier(.alpha3) { return a3.lowercased() }
        }
        return "und"
    }

    /// "ron" / "rum" / "ro" -> "ro"; codes without a two-letter form as language3 gives them.
    nonisolated static func language2(_ code: String?) -> String {
        let c3 = language3(code)
        let bib = ["rum": "ro", "ger": "de", "fre": "fr", "dut": "nl", "gre": "el", "chi": "zh", "cze": "cs", "slo": "sk", "arm": "hy",
                   "geo": "ka", "ice": "is", "mac": "mk", "alb": "sq", "per": "fa", "may": "ms", "bur": "my", "baq": "eu", "wel": "cy", "tib": "bo"]
        if let b = bib[c3] { return b }
        if c3 != "und", let a2 = Locale.Language(identifier: c3).languageCode?.identifier(.alpha2) { return a2.lowercased() }
        return c3
    }

    /// The code for the new file's name: ".ro.srt", as Bazarr names them. When that name is taken Jellyfin would write
    /// ".ro.0.srt", so the three-letter code is used then.
    nonisolated static func uploadLanguage(_ code: String?, forced: Bool, hi: Bool, existing: [String]) -> String {
        let c = language2(code)
        let end = "." + c + (forced ? ".forced" : "") + (hi ? ".sdh" : "") + ".srt"
        return existing.contains { $0.lowercased().hasSuffix(end) } ? language3(code) : c
    }

    struct UploadBody: Codable, Equatable {
        let Language: String
        let Format: String
        let IsForced: Bool
        let IsHearingImpaired: Bool
        let Data: String
    }

    /// POST /Videos/{itemId}/Subtitles with the UTF-8 text as base64 (always .srt: the text was read as SRT).
    nonisolated static func upload(itemId: String, language: String?, forced: Bool, hi: Bool, text: String,
                                   existing: [String] = []) -> ItemAdminAPI.Request {
        let body = UploadBody(Language: uploadLanguage(language, forced: forced, hi: hi, existing: existing), Format: "srt", IsForced: forced, IsHearingImpaired: hi,
                              Data: Foundation.Data(text.utf8).base64EncodedString())
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return .init(method: "POST", path: "/Videos/\(ItemAdminAPI.p(itemId))/Subtitles", contentType: "application/json",
                     body: try? enc.encode(body))
    }

    /// The new file after the upload: an external file whose path wasn't there before. nil = not listed yet.
    nonisolated static func newFile(before: [ServerSubtitleFile], after: [ServerSubtitleFile]) -> ServerSubtitleFile? {
        let old = Set(before.map { $0.path.lowercased() })
        return after.first { !old.contains($0.path.lowercased()) }
    }

    /// Which index to DELETE after a save: the old file's CURRENT index (it can move after a rescan), only once the
    /// upload succeeded AND the new file is listed with a different path. nil = delete nothing.
    nonisolated static func indexToDelete(uploadOK: Bool, oldPath: String, before: [ServerSubtitleFile],
                                          after: [ServerSubtitleFile]) -> Int? {
        guard uploadOK, let n = newFile(before: before, after: after), n.path.lowercased() != oldPath.lowercased() else { return nil }
        return after.first { $0.path.lowercased() == oldPath.lowercased() }?.index
    }

    /// The steps of a save, in order (for the log and the tests): upload → rescan → find the new file → delete old.
    enum Step: Equatable { case upload, rescan, delete(Int), keptOld(String) }

    nonisolated static func steps(uploadOK: Bool, oldPath: String, before: [ServerSubtitleFile], after: [ServerSubtitleFile]) -> [Step] {
        guard uploadOK else { return [.upload] }
        if let i = indexToDelete(uploadOK: true, oldPath: oldPath, before: before, after: after) { return [.upload, .rescan, .delete(i)] }
        return [.upload, .rescan, .keptOld("the new file isn't listed yet")]
    }

    nonisolated static func logLine(_ steps: [Step]) -> String {
        "server repair: " + steps.map {
            switch $0 {
            case .upload: return "upload"
            case .rescan: return "rescan"
            case .delete(let i): return "delete old #\(i)"
            case .keptOld(let why): return "kept old (\(why))"
            }
        }.joined(separator: " \u{2192} ")
    }
}

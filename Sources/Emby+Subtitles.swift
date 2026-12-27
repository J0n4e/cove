import Foundation
import os

extension Emby {
    func subtitleCues(_ itemId: String, _ sourceId: String?, _ index: Int, upTo: Double? = nil) async -> [Cue]? {
        var sid = sourceId
        if sid == nil { sid = await full(itemId)?.MediaSources?.first?.Id }
        guard let sid else { return nil }
        if let c = cachedCues(itemId, sid, index) { return c }
        guard let u = URL(string: Self.subtitleStreamPath(server: server, itemId: itemId, sourceId: sid, index: index, upTo: upTo))
        else { return nil }
        // Embedded subtitles are extracted from the whole video file the first time, which can take minutes.
        var r = URLRequest(url: u)
        authorize(&r)
        r.timeoutInterval = 600
        guard let (data, resp) = try? await ResponseCap.data(for: r, session: Net.session, limit: ResponseCap.subtitles,
                                                             what: "subtitle"),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let text = SubtitleText.decode(data, language: SubtitleText.language(fingerprint: subtitleFingerprints[Self.subKey(itemId, sid, index)]))
        else { return nil }
        let cues = Cue.parseSRT(text)
        if cues.isEmpty { return nil }
        // Whole track (a server that ignores the end returns it all too)
        if upTo == nil || (cues.last?.end ?? 0) > (upTo ?? 0) + 120 { saveCues(itemId, sid, index, text) }
        return cues
    }

    func cueFile(_ itemId: String, _ sourceId: String, _ index: Int) -> URL? {
        // The track's identity is part of the key: adding a subtitle file renumbers the tracks, and the old
        // cue file of another track at the same number was used (owner: an added subtitle out of sync)
        var fp = subtitleFingerprints[Self.subKey(itemId, sourceId, index)] ?? ""
        // "enc2": files saved before old Windows-1250 subtitles were read properly hold wrong letters. Embedded tracks
        // were always UTF-8 and keep their (slow to extract) copy.
        if !fp.hasPrefix("emb~") { fp += "~enc2" }
        return SubtitleCache.shared.file(Self.cueCacheKey(server: server, itemId: itemId, sourceId: sourceId, index: index, fingerprint: fp))
    }

    nonisolated static func subKey(_ itemId: String, _ sourceId: String, _ index: Int) -> String { "\(itemId)|\(sourceId)|\(index)" }

    /// Where a track's cues come from (embedded and external alike: the server converts embedded SubRip/ASS/SSA/
    /// mov_text/WebVTT to SRT). The track index is part of the path, so track 4 never reads track 0.
    nonisolated static func subtitleStreamPath(server: String, itemId: String, sourceId: String, index: Int, upTo: Double?) -> String {
        if let upTo { return "\(server)/Videos/\(itemId)/\(sourceId)/Subtitles/\(index)/0/Stream.srt?EndPositionTicks=\(Int64(upTo * 10_000_000))" }
        return "\(server)/Videos/\(itemId)/\(sourceId)/Subtitles/\(index)/Stream.srt"
    }

    /// The same, without the server (for the log).
    nonisolated static func subtitleSourceKey(_ itemId: String, _ sourceId: String, _ index: Int) -> String {
        "\(itemId)/\(sourceId)/Subtitles/\(index)"
    }

    /// The disk-cache key of a track's cues: server, item, source, index and the track's identity (fingerprint).
    nonisolated static func cueCacheKey(server: String, itemId: String, sourceId: String, index: Int, fingerprint: String) -> String {
        "\(server)|\(itemId)|\(sourceId)|\(index)" + (fingerprint.isEmpty ? "" : "|" + fingerprint)
    }

    /// What a subtitle track is (external file or embedded, format, language, title): remembered from the item's
    /// streams so the cached cues of one track are never served for another.
    nonisolated static func subtitleFingerprint(_ s: MStream) -> String {
        [s.IsExternal == true ? "ext" : "emb", s.Codec ?? "", s.Language ?? "", s.DisplayTitle ?? "", s.Title ?? ""]
            .joined(separator: "~")
    }

    func noteSubtitleStreams(_ itemId: String, _ sourceId: String?, _ streams: [MStream]) {
        guard let sourceId else { return }
        for s in streams where s.`Type` == "Subtitle" {
            subtitleFingerprints[Self.subKey(itemId, sourceId, s.Index)] = Self.subtitleFingerprint(s)
        }
    }

    /// Look for new subtitles: forget everything kept about these items' subtitles, the downloaded cues on disk
    /// (all sources and tracks; cachedCues has no memory layer) and the noted track identities, so the next
    /// playback reads the edited or re-synced file again.
    func forgetSubtitles(_ itemIds: Set<String>) {
        SubtitleCache.shared.removeItems(server: server, itemIds: itemIds)
        for k in subtitleFingerprints.keys {
            if let id = k.split(separator: "|").first, itemIds.contains(String(id)) { subtitleFingerprints[k] = nil }
        }
    }

    /// A whole track downloaded before.
    func cachedCues(_ itemId: String, _ sourceId: String?, _ index: Int) -> [Cue]? {
        guard let sourceId, let f = cueFile(itemId, sourceId, index), let text = try? String(contentsOf: f, encoding: .utf8) else { return nil }
        let c = Cue.parseSRT(text)
        if !c.isEmpty { SubtitleCache.shared.touch(f) }
        return c.isEmpty ? nil : c
    }

    private func saveCues(_ itemId: String, _ sourceId: String, _ index: Int, _ text: String) {
        if let f = cueFile(itemId, sourceId, index) { try? text.write(to: f, atomically: true, encoding: .utf8) }
        Task.detached(priority: .utility) { SubtitleCache.shared.prune() }
    }
}

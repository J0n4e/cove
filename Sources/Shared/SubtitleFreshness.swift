import Foundation

// Repaired / edited subtitles on every Mac. Cove keeps whole subtitle tracks on disk (SubtitleCache), keyed by the
// track's identity, which doesn't change when only the file's CONTENT changes (Subtitle Repair, a Bazarr sync on
// another Mac). So before a cached EXTERNAL track is trusted again, Cove asks the server for the same track once
// (one GET of Stream.srt, at most every few minutes per track) and compares the cues. Different = the cached copy
// is replaced. The player never waits for it: it starts with the cached cues and swaps them in when they differ.
// A slow or failing answer (timeout) keeps the cached copy.

@MainActor
final class SubtitleFreshness {
    static let shared = SubtitleFreshness()

    /// How long one check of a track counts (per app session, in memory only).
    var checkValidity: TimeInterval = 5 * 60
    /// The longest Cove waits for the server's copy before it keeps the cached one.
    var timeout: Double = 1.5
    private var checked: [String: Date] = [:]

    enum Verdict: Equatable { case unchanged, changed, unknown }

    /// Cached text vs the server's text, compared by cues (times + text), so line endings or numbering don't count.
    nonisolated static func verdict(cached: String, server: String?) -> Verdict {
        guard let server else { return .unknown }
        let fresh = Cue.parseSRT(server)
        guard !fresh.isEmpty else { return .unknown }
        return signature(Cue.parseSRT(cached)) == signature(fresh) ? .unchanged : .changed
    }

    nonisolated static func signature(_ cues: [Cue]) -> String {
        cues.map { "\($0.start)|\($0.end)|\($0.text)" }.joined(separator: "\n")
    }

    /// Forgets which tracks were checked (Clear subtitle cache).
    func reset() { checked = [:] }

    /// Checks one cached track. Returns the server's text when it differs (the cache file already holds it), else
    /// nil: unchanged, checked recently, no cache file, or no answer within `timeout` (the cached copy stays).
    func check(key: String, cacheFile: URL, now: Date = Date(),
               fetch: @escaping @Sendable () async -> String?) async -> String? {
        if let t = checked[key], now.timeIntervalSince(t) < checkValidity { return nil }
        guard let cached = try? String(contentsOf: cacheFile, encoding: .utf8) else { return nil }
        checked[key] = now
        let fresh = await Self.within(timeout, fetch)
        guard Self.verdict(cached: cached, server: fresh) == .changed, let fresh else { return nil }
        try? fresh.write(to: cacheFile, atomically: true, encoding: .utf8)
        return fresh
    }

    /// `op`'s answer, or nil when it takes longer than `seconds` (op is cancelled then).
    nonisolated static func within<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { g in
            g.addTask { await op() }
            g.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first
        }
    }
}

extension Emby {
    /// The freshness check of a cached external track (see SubtitleFreshness). Returns the new cues when the server's
    /// copy changed (the cache already holds them), else nil (keep what you have).
    func checkCachedSubtitle(_ itemId: String, _ sourceId: String?, _ index: Int) async -> [Cue]? {
        guard let sourceId,
              subtitleFingerprints[Self.subKey(itemId, sourceId, index)]?.hasPrefix("ext~") == true,
              let f = cueFile(itemId, sourceId, index), FileManager.default.fileExists(atPath: f.path),
              let u = URL(string: Self.subtitleStreamPath(server: server, itemId: itemId, sourceId: sourceId, index: index, upTo: nil))
        else { return nil }
        var r = URLRequest(url: u)
        authorize(&r)
        r.timeoutInterval = 15
        let req = r
        let key = server.lowercased() + "|" + Self.subKey(itemId, sourceId, index)
        let language = SubtitleText.language(fingerprint: subtitleFingerprints[Self.subKey(itemId, sourceId, index)])
        guard let fresh = await SubtitleFreshness.shared.check(key: key, cacheFile: f, fetch: {
            guard let (data, resp) = try? await ResponseCap.data(for: req, session: Net.session, limit: ResponseCap.subtitles,
                                                                 what: "subtitle check"),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return SubtitleText.decode(data, language: language)
        }) else { return nil }
        let cues = Cue.parseSRT(fresh)
        guard !cues.isEmpty else { return nil }
        DebugLog.write("subs: server copy changed for \(itemId) track \(index), reloaded")
        return cues
    }

    /// Settings → Maintenance → Storage → Subtitles → Clear ("Reload all subtitles"): every saved track on this Mac
    /// goes, so each subtitle is read from the server again the next time it's used.
    func reloadAllSubtitles() {
        SubtitleCache.shared.clear()
        SubtitleFreshness.shared.reset()
        DebugLog.write("subs: cleared every saved subtitle on this Mac")
        toast = Toast(text: "All subtitles will reload from the server", icon: "captions.bubble")
    }
}

/// Subtitle Repair's Save: the upload, then a rescan of THAT title on the server, so every client (the owner's
/// other Mac too) sees the new file. Separate so tests can drive it with fakes.
@MainActor
enum RepairSync {
    /// nil = saved. `rescan` gets the item id and returns the HTTP status of the server's Refresh (0 = no answer).
    static func save(itemId: String, title: String, upload: () async -> String?, rescan: (String) async -> Int) async -> String? {
        if let err = await upload() { return err }
        let code = await rescan(itemId)
        DebugLog.write("repair: asked server to rescan \(title): HTTP \(code)")
        return nil
    }
}

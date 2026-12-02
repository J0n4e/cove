import Foundation

/// Which episode a series' Play button (series page, Home, Glass) starts, and why. Pure, tested in
/// Tests/SeriesPlayTargetTests.swift.
///
/// Order (same on Emby and Jellyfin):
/// 1. An episode with a saved position (past Cove's first 30 s, not at the end), even when it is also marked
///    watched: re-watching keeps Played on the server and /Shows/NextUp skips played episodes, so Next Up alone
///    showed the episode AFTER the one in progress. Several: the most recently played one.
/// 2. The server's Next Up.
/// 3. The first unwatched episode that isn't a special, else the first episode that isn't a special, else the first.
enum SeriesPlayTarget {
    enum Reason: Equatable { case inProgress, nextUp, firstEpisode }

    struct Pick: Equatable {
        let item: Item
        let reason: Reason
        /// Seconds to resume from (only for `.inProgress`; 0 otherwise)
        let resumeAt: Double
    }

    /// `resumeAt`: seconds to resume an episode from (0 = none; already ignores the first 30 s).
    /// `isPlayed`: the app's watched state of an episode.
    static func pick(episodes: [Item], nextUp: Item?, resumeAt: (Item) -> Double, isPlayed: (Item) -> Bool) -> Pick? {
        let started = episodes.compactMap { e -> (Item, Double, Date?)? in
            let at = resumeAt(e)
            guard isInProgress(e, resumeAt: at) else { return nil }
            return (e, at, lastPlayed(e))
        }
        // Newest LastPlayedDate first; an episode without a date counts as older than any dated one
        if let best = started.max(by: { a, b in (a.2 ?? .distantPast) < (b.2 ?? .distantPast) }) {
            return Pick(item: best.0, reason: .inProgress, resumeAt: best.1)
        }
        if let n = nextUp { return Pick(item: n, reason: .nextUp, resumeAt: 0) }
        let regular = episodes.filter { ($0.ParentIndexNumber ?? 0) != 0 }
        if let e = regular.first(where: { !isPlayed($0) }) ?? regular.first ?? episodes.first {
            return Pick(item: e, reason: .firstEpisode, resumeAt: 0)
        }
        return nil
    }

    /// In progress: a saved position (`at`, already 0 inside Cove's first 30 s) that isn't at / past the end.
    /// Played doesn't matter (a re-watch keeps Played on the server).
    static func isInProgress(_ e: Item, resumeAt at: Double) -> Bool {
        guard at > 0 else { return false }
        // A position at (or past) the end is a finished episode, not one to resume
        if let rt = e.RunTimeTicks, rt > 0, at >= Double(rt) / 10_000_000 { return false }
        return true
    }

    /// The season row's episodes. "Hide watched" drops watched episodes but never one in progress (a re-watch of a
    /// watched episode stays, so the row doesn't start after the episode Play resumes). Same on Emby and Jellyfin.
    static func visibleEpisodes(_ all: [Item], hideWatched: Bool, resumeAt: (Item) -> Double, isPlayed: (Item) -> Bool) -> [Item] {
        guard hideWatched else { return all }
        return all.filter { !isPlayed($0) || isInProgress($0, resumeAt: resumeAt($0)) }
    }

    /// The episode the row should start at: the first shown one in progress (nil = start at the beginning).
    static func startEpisode(_ shown: [Item], resumeAt: (Item) -> Double) -> Item? {
        shown.first { isInProgress($0, resumeAt: resumeAt($0)) }
    }

    static func lastPlayed(_ e: Item) -> Date? {
        guard let s = e.UserData?.LastPlayedDate, !s.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        // Jellyfin sends 7 fraction digits ("2026-12-01T20:14:03.1234567Z"): drop the fraction
        if let dot = s.firstIndex(of: ".") {
            let tail = s[dot...].drop(while: { $0 == "." || $0.isNumber })
            return f.date(from: String(s[..<dot]) + tail)
        }
        return nil
    }

    /// "series play: resume S1E2 at 90s (in progress)" / "series play: next up S1E3" / "series play: first episode S1E1"
    static func logLine(_ p: Pick) -> String {
        let code = "S\(p.item.ParentIndexNumber ?? 0)E\(p.item.IndexNumber ?? 0)"
        switch p.reason {
        case .inProgress: return "series play: resume \(code) at \(Int(p.resumeAt))s (in progress)"
        case .nextUp: return "series play: next up \(code)"
        case .firstEpisode: return "series play: first episode \(code)"
        }
    }
}

extension Notification.Name {
    /// The server took a watched / unwatched mark (any item); userInfo "id" (String), "played" (Bool).
    static let covePlayedChanged = Notification.Name("covePlayedChanged")
}

/// Calls `apply` (item id, played) after the server took a watched / unwatched mark. Main actor only.
@MainActor
final class PlayedChangeWatch {
    private let token = ObserverToken()
    init(_ apply: @escaping @MainActor (String, Bool) -> Void) {
        token.token = NotificationCenter.default.addObserver(forName: .covePlayedChanged, object: nil, queue: .main) { n in
            let id = n.userInfo?["id"] as? String ?? ""
            let v = n.userInfo?["played"] as? Bool ?? false
            MainActor.assumeIsolated { apply(id, v) }
        }
    }
}

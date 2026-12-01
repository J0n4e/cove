import Foundation

// Watch history on Jellyfin: real viewings instead of the server's PlayCount. Jellyfin raises
// UserData.PlayCount at EVERY playback start (resume, restart), so a film watched once over four sittings reads
// "Watched 4×". Here the Playback Reporting rows of an item are grouped into watches: plays of the same user and
// item (episode key on a show) sorted by start; a play joins the group when it starts no later than 6 h after the
// group's latest end (start + duration). A group is a watch when its summed duration reaches 70% of the runtime
// (or it reached a known credits marker); without a runtime, 20 minutes. A watch is dated at the END of its last
// play. Pure and tested (Tests/WatchGroupingTests.swift); used by WatchHistoryStore (Shared/WatchHistory.swift).

enum WatchGrouping {
    /// Plays closer than this (next start after the previous end) belong to one sitting.
    static let mergeGap: TimeInterval = 6 * 3600
    /// Share of the runtime a group must add up to.
    static let minShare = 0.70
    /// Runtime unknown: a group counts from this many seconds.
    static let unknownRuntimeMinimum = 20 * 60

    struct Group: Equatable, Sendable {
        var plays: [WatchHistoryEmbyPlay]
        var seconds: Int { plays.reduce(0) { $0 + max(0, $1.seconds) } }
        /// When the group's last play ended (start + duration; the latest end in the group).
        var end: Date { plays.map { $0.date.addingTimeInterval(TimeInterval(max(0, $0.seconds))) }.max() ?? Date.distantPast }
    }

    /// Plays → groups, per user and per item key (episode on a show), each group in start order.
    static func groups(_ plays: [WatchHistoryEmbyPlay]) -> [Group] {
        var buckets: [String: [WatchHistoryEmbyPlay]] = [:]
        for p in plays { buckets[StatsDecode.norm(p.userId) + "|" + p.key, default: []].append(p) }
        var out: [Group] = []
        for k in buckets.keys.sorted() {
            var current: Group?
            for p in buckets[k]!.sorted(by: { $0.date < $1.date }) {
                if var g = current, p.date <= g.end.addingTimeInterval(mergeGap) {
                    g.plays.append(p); current = g
                } else {
                    if let g = current { out.append(g) }
                    current = Group(plays: [p])
                }
            }
            if let g = current { out.append(g) }
        }
        return out
    }

    /// Whether a group is a real viewing. `runtime` in seconds (nil/0 = unknown); `creditsAt` = seconds into the
    /// item where the credits start, when known (then reaching it is enough).
    static func qualifies(_ g: Group, runtime: TimeInterval?, creditsAt: TimeInterval? = nil) -> Bool {
        let s = TimeInterval(g.seconds)
        if let c = creditsAt, c > 0, s >= c { return true }
        guard let r = runtime, r > 0 else { return g.seconds >= unknownRuntimeMinimum }
        return s >= r * minShare
    }

    /// The watches (one entry each, dated at the end of the group's last play), newest first. `runtime(key)`
    /// gives the runtime in seconds for an item key ("" for a film / single episode, "s1e2" on a show).
    static func watches(_ plays: [WatchHistoryEmbyPlay], runtime: (String) -> TimeInterval?) -> [WatchHistoryEmbyPlay] {
        groups(plays).compactMap { g -> WatchHistoryEmbyPlay? in
            guard let last = g.plays.last, qualifies(g, runtime: runtime(last.key)) else { return nil }
            return WatchHistoryEmbyPlay(date: g.end, userId: last.userId, userName: last.userName, key: last.key,
                                        label: last.label, seconds: g.seconds)
        }.sorted { $0.date > $1.date }
    }

    /// Runtime in seconds from RunTimeTicks; nil when unknown.
    static func seconds(ticks: Int64?) -> TimeInterval? {
        guard let t = ticks, t > 0 else { return nil }
        return TimeInterval(t) / 10_000_000
    }

    /// `/Users/{u}/Items?ParentId=…&IncludeItemTypes=Episode` → "s1e2" → runtime seconds.
    static func episodeRuntimes(_ data: Data) -> [String: TimeInterval] {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = o["Items"] as? [[String: Any]] else { return [:] }
        var out: [String: TimeInterval] = [:]
        for it in items {
            let k = WatchHistory.episodeKey(season: (it["ParentIndexNumber"] as? NSNumber)?.intValue,
                                            number: (it["IndexNumber"] as? NSNumber)?.intValue)
            if !k.isEmpty, let s = seconds(ticks: (it["RunTimeTicks"] as? NSNumber)?.int64Value) { out[k] = s }
        }
        return out
    }

    /// The pill's count on Jellyfin: the number of watches; nil = show "✓ Watched" without a number (the server
    /// says watched but no viewing qualifies, e.g. marked by hand, or Playback Reporting isn't available).
    static func jellyfinCount(watches: Int?, played: Bool, playCount: Int) -> (count: Int, exact: Bool) {
        if let w = watches, w > 0 { return (w, true) }
        return (played || playCount > 0) ? (1, false) : (0, true)
    }
}

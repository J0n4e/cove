import Foundation

/// Rewatch series… / Rewatch collection… (full name in the row's tooltip) on a series or collection page's ⋯ menu (every user, not only admins): everything is marked
/// unwatched after a confirmation, then playback starts from the beginning (series: the first episode that isn't
/// a special; collection: collection mode from film 1). Below it: Mark whole series as unwatched / watched, or a
/// collection's Mark all N films unwatched / watched. Rewatch never talks to Trakt (Cove never removes Trakt
/// plays, and nothing new was watched). Same on Emby and Jellyfin. Tested in Tests/RewatchTests.swift.
enum Rewatch {
    enum Entry: Equatable { case rewatch, playFromStart, markUnwatched, markWatched }

    /// The menu section's header (the first section of the ⋯ menu).
    static let header = "Watch"

    /// Longest name shown in the menu before it's shortened with "…".
    static let maxNameLength = 32

    /// Series and collections only; for every user (admin or not, role known or not).
    static func entries(type: String?) -> [Entry] {
        // Collections: Play collection continues with the next unwatched film; this row starts at film 1
        type == "BoxSet" ? [.rewatch, .playFromStart, .markUnwatched, .markWatched]
            : type == "Series" ? [.rewatch, .markUnwatched, .markWatched] : []
    }

    /// "Seinfeld", or a long name cut at a word boundary with "…".
    static func shortName(_ name: String, max: Int = maxNameLength) -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard n.count > max else { return n }
        var cut = String(n.prefix(max - 1))
        if let sp = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: sp) >= max / 2 { cut = String(cut[..<sp]) }
        return cut.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "\u{2026}"
    }

    /// The menu row's text. `filmCount`: a collection's films when known.
    static func title(_ e: Entry, type: String?, name: String, filmCount: Int? = nil) -> String {
        switch e {
        case .rewatch: return type == "BoxSet" ? "Rewatch collection\u{2026}" : "Rewatch series\u{2026}"
        case .playFromStart: return "Play collection from the beginning"
        case .markUnwatched:
            return type == "BoxSet" ? CollectionWatched.tip(played: true, count: filmCount) : "Mark whole series as unwatched\u{2026}"
        case .markWatched:
            return type == "BoxSet" ? CollectionWatched.tip(played: false, count: filmCount) : "Mark whole series as watched"
        }
    }

    /// The menu row's tooltip: the full name the row no longer shows (labels stay name-free so long titles never
    /// widen or cut the menu). Collections name the film playback starts with, when it is known. Nil for rows
    /// that need none.
    static func tip(_ e: Entry, type: String?, name: String, firstFilm: String? = nil) -> String? {
        guard e == .rewatch else { return nil }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if type == "BoxSet" {
            let f = (firstFilm ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return f.isEmpty ? "Starts \(n) again from the first film" : "Starts again with \(f)"
        }
        return "Starts \(n) again from the first episode"
    }

    // MARK: Counts

    /// Episodes that aren't specials, in season / episode order (server order breaks ties).
    static func regularEpisodes(_ eps: [Item]) -> [Item] {
        eps.enumerated().filter { ($0.element.ParentIndexNumber ?? 0) != 0 }
            .sorted { a, b in
                (a.element.ParentIndexNumber ?? 0, a.element.IndexNumber ?? 0, a.offset)
                    < (b.element.ParentIndexNumber ?? 0, b.element.IndexNumber ?? 0, b.offset)
            }.map(\.element)
    }

    /// (episodes, seasons), both without specials / season 0.
    static func counts(_ eps: [Item]) -> (episodes: Int, seasons: Int) {
        let r = regularEpisodes(eps)
        return (r.count, Set(r.compactMap(\.ParentIndexNumber)).count)
    }

    /// The episode a rewatch starts with: the first that isn't a special (else the first one).
    static func firstEpisode(_ eps: [Item]) -> Item? { regularEpisodes(eps).first ?? eps.first }

    static func code(_ e: Item) -> String { "S\(e.ParentIndexNumber ?? 0):E\(e.IndexNumber ?? 0)" }

    private static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    static let keeps = "Your watch history, statistics and Trakt stay unchanged."

    // MARK: Confirmations (title, text, button)

    static func seriesConfirm(name: String, episodes eps: [Item]) -> (title: String, text: String, button: String) {
        let c = counts(eps)
        let start = firstEpisode(eps).map(code) ?? "S1:E1"
        let all = c.episodes == 1 ? "The only episode (1 season) is" : "All \(plural(c.episodes, "episode")) (\(plural(c.seasons, "season"))) are"
        return ("Rewatch \(shortName(name))?",
                "\(all) marked unwatched and playback starts at \(start). \(keeps)", "Rewatch")
    }

    static func collectionConfirm(name: String, films: Int) -> (title: String, text: String, button: String) {
        let all = films == 1 ? "The only film is" : "All \(plural(films, "film")) are"
        return ("Rewatch \(shortName(name))?",
                "\(all) marked unwatched and the collection starts from the first film. \(keeps)", "Rewatch")
    }

    static func markUnwatchedConfirm(name: String, episodes eps: [Item]) -> (title: String, text: String, button: String) {
        let c = counts(eps)
        let all = c.episodes == 1 ? "The only episode (1 season) is" : "All \(plural(c.episodes, "episode")) (\(plural(c.seasons, "season"))) are"
        return ("Mark \(shortName(name)) as unwatched?", "\(all) marked unwatched. \(keeps)", "Mark as unwatched")
    }

    // MARK: Requests

    /// What marking a whole series unwatched sends: DELETE PlayedItems on the series (the server passes it down to
    /// every episode), then once more on each episode that still has a saved position, so its progress is surely
    /// cleared too and the rewatch starts at the first episode. Only server calls: never Trakt.
    static func seriesRequests(userId: String, seriesId: String, episodes: [Item],
                               hasPosition: (Item) -> Bool) -> [(method: String, path: String)] {
        [("DELETE", "/Users/\(userId)/PlayedItems/\(seriesId)")]
            + episodes.filter(hasPosition).map { ("DELETE", "/Users/\(userId)/PlayedItems/\($0.id)") }
    }
}

@MainActor
extension Emby {
    /// Marks a whole series unwatched (episodes' progress too), without Trakt. The page reloads its episodes,
    /// seasons and Play target through `.covePlayedChanged`.
    @discardableResult
    func markSeriesUnwatched(_ seriesId: String, episodes: [Item]) async -> Bool {
        let reqs = Rewatch.seriesRequests(userId: userId, seriesId: seriesId, episodes: episodes,
                                          hasPosition: { [self] in resumeAt($0) > 0 || ($0.UserData?.PlaybackPositionTicks ?? 0) > 0 })
        notePlayed([seriesId] + episodes.map(\.id), false)
        var ok = true
        for r in reqs {
            let done = await sendChecked(r.method, r.path)
            if !done { ok = false }
        }
        DebugLog.write("rewatch: series marked unwatched (\(reqs.count) requests, ok=\(ok))")
        if !ok { toast = BadgeRollback.failureToast }
        NotificationCenter.default.post(name: .covePlayedChanged, object: nil, userInfo: ["id": seriesId, "played": false])
        return ok
    }
}

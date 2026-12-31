import Foundation

// Texts of the Subtitles (Bazarr) window (owner, v1.20.5 beta 6): the 'Title (Year)' line under the title and the
// one-card 'Not in Bazarr' message. The matcher's technical reason (IMDb id etc.) goes to the debug log only.

enum BazarrWindowText {
    /// "Aliens (1986)"; episodes: "Show · S1·E2 · Pilot".
    nonisolated static func subtitle(_ item: Item) -> String {
        subtitle(name: item.Name, year: item.ProductionYear, seriesName: item.isEpisode ? item.SeriesName : nil,
                 season: item.ParentIndexNumber, episode: item.IndexNumber)
    }

    nonisolated static func subtitle(name: String, year: Int?, seriesName: String? = nil, season: Int? = nil,
                                     episode: Int? = nil) -> String {
        if let show = seriesName, !show.isEmpty {
            var parts = [show]
            if let s = season, let e = episode { parts.append("S\(s)·E\(e)") }
            if !name.isEmpty && name != show { parts.append(name) }
            return parts.joined(separator: " · ")
        }
        guard let y = year, y > 0 else { return name }
        return "\(name) (\(y))"
    }

    /// Who hands Bazarr its titles: nexcrate when it's connected in cove, else Radarr (films) / Sonarr (shows).
    nonisolated static func source(series: Bool, nexcrate: Bool) -> String {
        nexcrate ? "nexcrate" : (series ? "Sonarr" : "Radarr")
    }

    /// "Bazarr only knows films that nexcrate sends it. Add Aliens in nexcrate, then try again."
    nonisolated static func notFoundHint(title: String, series: Bool, nexcrate: Bool) -> String {
        let src = source(series: series, nexcrate: nexcrate)
        return "Bazarr only knows \(series ? "shows" : "films") that \(src) sends it. Add \(title) in \(src), then try again."
    }

    /// Window height for the Not in Bazarr state: header, the message card, the section heading and one card per
    /// server file (or the one-line "none"), plus the bottom inset. The window clamps it to the screen.
    nonisolated static func notFoundHeight(files: Int) -> Int {
        let header = 92, card = 96, resync = 40, heading = 30, row = 82, none = 24, bottom = 40
        return header + card + resync + heading + (files > 0 ? row * files : none) + bottom
    }

    /// The card's grey line for a matcher reason: the plain "not there" cases get the hint above; others (no id on
    /// the server, episode not in Bazarr yet, server unreachable) keep their own short reason.
    nonisolated static func notFoundMessage(why: String, title: String, series: Bool, nexcrate: Bool) -> String {
        let plain = why.hasPrefix("Not in Bazarr: no ") || why.hasPrefix("Bazarr has no ")
        if plain { return notFoundHint(title: title, series: series, nexcrate: nexcrate) }
        let prefix = "Not in Bazarr: "
        guard why.hasPrefix(prefix) else { return why }
        let rest = String(why.dropFirst(prefix.count))
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    // MARK: Sync Bazarr now (beta 13)

    nonisolated static let syncing = "Bazarr is syncing\u{2026}"
    nonisolated static let stillMissing = "Still not in Bazarr. nexcrate may not have sent it yet; Repair below works without Bazarr."
    /// Matching runs again every 5 s for up to 60 s after the sync task was started.
    nonisolated static let resyncInterval: Double = 5
    nonisolated static let resyncLimit: Double = 60
    nonisolated static func resyncAttempts() -> Int { Int(resyncLimit / resyncInterval) }

    nonisolated static func resyncLog(series: Bool, found: Bool, seconds: Int) -> String {
        "bazarr: sync now (\(BazarrAPI.syncTaskId(series: series))): " + (found ? "found after \(seconds) s" : "still not found after \(seconds) s")
    }
}

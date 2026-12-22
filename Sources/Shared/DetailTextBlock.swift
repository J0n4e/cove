import Foundation

// Detail page info block (movie and series pages): the fact chips under the title, the credits line under the
// overview and the Cast & Crew grouping (director → writers → cast). Pure logic, so it is unit tested; the views
// live in Sources/Classic/Glass3DDetailText.swift.

enum DetailTextBlock {
    /// Most names per part of the credits line ("Directed by A, B, C").
    static let maxCreditNames = 3

    // MARK: Chips

    /// Series chips: year range ("1989–1998", "1989–" while continuing), official rating, "9 SEASONS", "180 EPISODES".
    static func seriesChips(year: Int?, endYear: Int?, continuing: Bool, officialRating: String?,
                            seasons: Int?, episodes: Int?) -> [String] {
        var out: [String] = []
        if let y = yearRange(year: year, endYear: endYear, continuing: continuing) { out.append(y) }
        if let r = clean(officialRating) { out.append(r) }
        if let s = seasons, s > 0 { out.append("\(s) " + (s == 1 ? "Season" : "Seasons")) }
        if let e = episodes, e > 0 { out.append("\(e) " + (e == 1 ? "Episode" : "Episodes")) }
        return out.map { $0.uppercased() }
    }

    static func yearRange(year: Int?, endYear: Int?, continuing: Bool) -> String? {
        guard let y = year, y > 0 else { return nil }
        if continuing { return "\(y)–" }
        if let e = endYear, e > y { return "\(y)–\(e)" }
        return String(y)
    }

    /// "2H 22M" / "48M" / "2H"; nil for no length.
    static func runtime(_ ticks: Int64?) -> String? {
        guard let t = ticks, t > 0 else { return nil }
        let minutes = Int((Double(t) / 10_000_000 / 60).rounded())
        guard minutes > 0 else { return nil }
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)M" }
        return m == 0 ? "\(h)H" : "\(h)H \(m)M"
    }

    /// "4K HDR", "4K SDR" (range known to be SDR), "1080P", "4K DV"; nil when the resolution is unknown.
    static func quality(resolution: String?, hdr: String?, videoRange: String? = nil) -> String? {
        guard let r = clean(resolution) else { return nil }
        guard let h = clean(hdr) else {
            return clean(videoRange)?.lowercased() == "sdr" ? (r + " SDR").uppercased() : r.uppercased()
        }
        let short = h.lowercased().contains("dolby vision") ? "DV" : "HDR"
        return (r + " " + short).uppercased()
    }

    // MARK: Credits line

    enum CreditPart: Equatable {
        /// "Directed by " + names (names drawn brighter)
        case people(lead: String, names: String)
        /// Genres, plain grey
        case plain(String)
    }

    /// Movies: "Directed by … · Written by … · Drama · Crime"; series: "Created by … · Comedy". Empty parts left out.
    static func credits(isSeries: Bool, directors: [String], writers: [String], creators: [String],
                        genres: [String]) -> [CreditPart] {
        var out: [CreditPart] = []
        if isSeries {
            let c = names(creators.isEmpty ? writers : creators)
            if !c.isEmpty { out.append(.people(lead: "Created by ", names: c)) }
        } else {
            let d = names(directors), w = names(writers)
            if !d.isEmpty { out.append(.people(lead: "Directed by ", names: d)) }
            if !w.isEmpty { out.append(.people(lead: "Written by ", names: w)) }
        }
        let g = unique(genres).prefix(maxCreditNames)
        if !g.isEmpty { out.append(.plain(g.joined(separator: " · "))) }
        return out
    }

    private static func names(_ list: [String]) -> String {
        unique(list).prefix(maxCreditNames).joined(separator: ", ")
    }

    private static func unique(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.compactMap(clean).filter { seen.insert($0).inserted }
    }

    // MARK: Cast & Crew grouping

    enum CastGroup: Int, CaseIterable { case directors, writers, cast
        /// The small vertical label before the group (none before the directors, which lead the row)
        var label: String? {
            switch self { case .directors: return nil; case .writers: return "WRITERS"; case .cast: return "CAST" }
        }
    }

    struct CastEntry<P> {
        let person: P
        let group: CastGroup
        /// The first card of a group after another group: draws the divider + label before it
        let startsGroup: Bool
    }

    private static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

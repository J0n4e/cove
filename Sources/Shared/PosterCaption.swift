import Foundation

/// The small line under a poster: "2026 · IMDb 6.3 · 🍅 79%". Uses only what the lists already carry (no request per
/// poster); a missing number is left out. Pure, tested in Tests/PosterCaptionTests.swift.
enum PosterCaption {
    static let ratingsKey = "posterShowRatings"

    enum Part: Equatable {
        case text(String)
        /// The coloured "IMDb" / "TMDB" before the number
        case source(RatingSource)
    }

    static func parts(year: String, isSeries: Bool, community: Double?, critic: Double?, imdbId: String?,
                      showYear: Bool, showRatings: Bool) -> [Part] {
        var groups: [[Part]] = []
        let y = year.trimmingCharacters(in: .whitespaces)
        if showYear, !y.isEmpty { groups.append([.text(y)]) }
        if showRatings {
            if let c = community, c > 0 {
                groups.append([.source(RatingSource.label(critic: critic, imdbId: imdbId)), .text(String(format: " %.1f", c))])
            }
            // "2007 – 2019 · IMDb 8.7 · 🍅 79%" is wider than the poster: a show's year range goes without the 🍅
            let range = isSeries && showYear && y.count > 4
            if let c = critic, c > 0, !range { groups.append([.text("🍅 \(Int(c.rounded(.down)))%")]) }
        }
        return Array(groups.joined(separator: [.text(" · ")]))
    }

    /// Movies and shows have ratings; collections, seasons and episodes keep the year alone.
    static func parts(_ item: Item, showYear: Bool, showRatings: Bool) -> [Part] {
        parts(year: item.yearText, isSeries: item.isSeries, community: item.CommunityRating, critic: item.CriticRating,
              imdbId: RatingSource.imdbId(item.ProviderIds), showYear: showYear,
              showRatings: showRatings && (item.isSeries || item.`Type` == "Movie"))
    }

    static func plain(_ parts: [Part]) -> String {
        parts.map { p in
            switch p {
            case .text(let s): return s
            case .source(let s): return s.title
            }
        }.joined()
    }
}

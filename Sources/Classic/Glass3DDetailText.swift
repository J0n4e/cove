import SwiftUI

// Detail page info block (owner, v1.20.5): fact chips + the existing watch pills, the rating line, the italic grey
// tagline, the credits line, and the Cast & Crew group dividers. Logic in Sources/Shared/DetailTextBlock.swift.

private typealias DT = Glass3DTokens.DetailText

/// One small rounded fact chip ("1994", "R", "2H 22M", "4K HDR").
struct DetailFactChip: View {
    let text: String
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DT.chipRadius, style: .continuous)
        Text(text).cvFont(DT.chipFont, weight: .bold).kerning(DT.chipKerning).lineLimit(1)
            .foregroundColor(Glass3DTokens.Grey.primary)
            .padding(.horizontal, DT.chipPadH).padding(.vertical, DT.chipPadV)
            .background(shape.fill(Color.white.opacity(DT.chipFill)))
            .overlay(shape.strokeBorder(Color.white.opacity(DT.chipStroke), lineWidth: 1))
    }
}

/// Beta 4 (owner-approved mock-up): the plain facts line (year · age rating · runtime · quality, then the grey
/// "Ends at … · Added …"), the clickable watch pills after it (unchanged), and ONE ratings line under it:
/// IMDb/TMDB badge + value, 🍅 critic score, then your ★ (moved here from the button row).
struct DetailFactsBlock<Pills: View, Rating: View>: View {
    let facts: [String]
    let community: Double?
    let critic: Double?
    var imdbId: String? = nil
    let endsAt: String?
    let added: Date?
    /// Grey text before "Ends at …" (collections: "Average of 8 films")
    var note: String? = nil
    /// Your ★ (RatingButton), only when it is shown today
    var showsRating = false
    @ViewBuilder let pills: () -> Pills
    @ViewBuilder let rating: () -> Rating

    var body: some View {
        let grey = DetailFacts.grey(note: note, endsAt: endsAt,
                                    added: added.map { $0.formatted(date: .abbreviated, time: .omitted) })
        let line = DetailFacts.line(facts)
        VStack(alignment: .leading, spacing: DT.rowGap) {
            FlowLayout(hSpacing: DT.chipGap, vSpacing: DT.rowGap) {
                if !line.isEmpty || !grey.isEmpty {
                    (Text(line).foregroundColor(Glass3DTokens.Grey.primary)
                     + Text(!line.isEmpty && !grey.isEmpty ? DetailFacts.separator : "").foregroundColor(Glass3DTokens.Grey.secondary)
                     + Text(grey).foregroundColor(Glass3DTokens.Grey.secondary))
                        .cvFont(13, weight: .medium).lineLimit(1)
                        .tip(added.map { "Date added: " + $0.formatted(date: .abbreviated, time: .shortened) } ?? line)
                }
                pills()
            }.cvFont(11, weight: .regular).foregroundColor(.secondary)
            if community != nil || critic != nil || showsRating {
                DetailRatingsLine(community: community, critic: critic, imdbId: imdbId, collection: note != nil, rating: rating)
            }
        }
    }
}

/// The ratings line: badge + value, 🍅 critic, your ★.
struct DetailRatingsLine<Rating: View>: View {
    let community: Double?
    let critic: Double?
    let imdbId: String?
    let collection: Bool
    @ViewBuilder let rating: () -> Rating

    var body: some View {
        HStack(spacing: DT.lineGap) {
            if let r = community {
                let src = RatingSource.label(critic: critic, imdbId: imdbId)
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text(src.title).cvFont(DT.badgeFont, weight: .bold).kerning(DT.chipKerning)
                        .foregroundColor(src == .imdb ? DT.imdbText : DT.badgeText)
                        .padding(.horizontal, Glass3DTokens.Space.s).padding(.vertical, DT.badgePadV)
                        .background(RoundedRectangle(cornerRadius: DT.badgeRadius, style: .continuous)
                            .fill(src == .imdb ? DT.imdb : DT.tmdb))
                    Text(String(format: "%.1f", r)).cvFont(15, weight: .bold).foregroundColor(.white)
                }.help(collection ? "Average community rating of the films" : src == .imdb ? "IMDb rating" : "Community rating")
            }
            if let c = critic { Text("🍅 \(Int(c))%").cvFont(15, weight: .bold).foregroundColor(.white).help("Critic rating") }
            rating()
        }.cvFont(13, weight: .medium).foregroundColor(Glass3DTokens.Grey.secondary)
    }
}

/// The tagline: italic, regular, light grey.
struct DetailTagline: View {
    let text: String
    var body: some View {
        Text(text).italic().cvFont(DT.taglineFont).foregroundColor(DT.tagline)
    }
}

/// "Directed by A · Written by B, C · Drama · Crime": grey, names brighter and semibold.
struct DetailCreditsLine: View {
    let parts: [DetailTextBlock.CreditPart]
    var body: some View {
        if !parts.isEmpty {
            parts.enumerated().reduce(Text("")) { acc, el in
                let sep = el.offset == 0 ? Text("") : Text(" · ")
                switch el.element {
                case .people(let lead, let names):
                    return acc + sep + Text(lead) + Text(names).fontWeight(.semibold).foregroundColor(DT.creditsNames)
                case .plain(let s):
                    return acc + sep + Text(s)
                }
            }
            .cvFont(DT.creditsFont).foregroundColor(Glass3DTokens.Grey.secondary)
        }
    }
}

/// Thin vertical line + a vertical small-caps label ("WRITERS", "CAST") before a group in the Cast & Crew row.
struct CastGroupDivider: View {
    let label: String
    let height: CGFloat
    var body: some View {
        HStack(spacing: DT.groupGap) {
            Rectangle().fill(Color.white.opacity(Glass3DTokens.Stroke.subtle)).frame(width: 1, height: height)
            Text(label).cvFont(DT.groupLabelFont, weight: .semibold).kerning(DT.groupLabelKerning)
                .foregroundColor(Glass3DTokens.Grey.tertiary).lineLimit(1).fixedSize()
                .rotationEffect(.degrees(-90))
                .frame(width: DT.groupLabelWidth, height: height)
        }
    }
}

extension DetailTextBlock {
    /// The plain facts for this page's item (movie, or series with episodes loaded); normal case, no genre.
    @MainActor static func facts(item: Item, full: Full?, model: DetailModel) -> [String] {
        if item.isSeries {
            let endYear = (full?.EndDate ?? item.EndDate).flatMap { Int($0.prefix(4)) }
            let status = full?.Status ?? item.Status
            let eps = model.kids.filter { ($0.ParentIndexNumber ?? 0) != 0 }
            let seasons = model.seasonNumbers.filter { $0 != 0 }.count
            return DetailFacts.series(year: full?.ProductionYear ?? item.ProductionYear, endYear: endYear,
                                      continuing: status == "Continuing", officialRating: full?.OfficialRating,
                                      seasons: model.kids.isEmpty ? nil : seasons, episodes: model.kids.isEmpty ? nil : eps.count)
        }
        let v = model.streams("Video").first
        let q = DetailFacts.quality(resolution: AboutCard.resolution(width: v?.Width, height: v?.Height),
                                    hdr: AboutCard.hdr(v?.VideoRange), videoRange: v?.VideoRange)
        return DetailFacts.movie(year: item.ProductionYear, officialRating: full?.OfficialRating,
                                 runTimeTicks: full?.RunTimeTicks, quality: q)
    }

    static func credits(isSeries: Bool, full: Full?) -> [CreditPart] {
        let people = full?.People ?? []
        func names(_ t: String) -> [String] { people.filter { $0.`Type`?.lowercased() == t }.map(\.Name) }
        return credits(isSeries: isSeries, directors: names("director"), writers: names("writer"),
                       creators: names("creator"), genres: full?.Genres ?? [])
    }
}

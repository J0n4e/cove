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

/// The chips row (with the watch pills after it, unchanged) and the rating line under it.
struct DetailFactsBlock<Pills: View>: View {
    let chips: [String]
    let community: Double?
    let critic: Double?
    let endsAt: String?
    let added: Date?
    /// Grey text before "Added …" (collections: "Average of 8 films")
    var note: String? = nil
    @ViewBuilder let pills: () -> Pills

    var body: some View {
        VStack(alignment: .leading, spacing: DT.rowGap) {
            FlowLayout(hSpacing: DT.chipGap, vSpacing: DT.rowGap) {
                ForEach(Array(chips.enumerated()), id: \.offset) { DetailFactChip(text: $0.element) }
                pills()
            }.cvFont(11, weight: .regular).foregroundColor(.secondary)
            if community != nil || critic != nil || endsAt != nil || added != nil || note != nil {
                HStack(spacing: DT.lineGap) {
                    if let r = community {
                        HStack(spacing: Glass3DTokens.Space.s) {
                            Text("TMDB").cvFont(DT.badgeFont, weight: .bold).kerning(DT.chipKerning)
                                .foregroundColor(DT.badgeText)
                                .padding(.horizontal, Glass3DTokens.Space.s).padding(.vertical, DT.badgePadV)
                                .background(RoundedRectangle(cornerRadius: DT.badgeRadius, style: .continuous).fill(DT.tmdb))
                            Text(String(format: "%.1f", r)).cvFont(15, weight: .bold).foregroundColor(.white)
                        }.help(note == nil ? "Community rating" : "Average community rating of the films")
                    }
                    if let c = critic { Text("🍅 \(Int(c))%").cvFont(15, weight: .bold).foregroundColor(.white) }
                    let grey = [note, endsAt.map { "Ends at " + $0 }, added.map { "Added " + $0.formatted(date: .abbreviated, time: .omitted) }]
                        .compactMap { $0 }.joined(separator: " · ")
                    if !grey.isEmpty {
                        Text(grey).tip(added.map { "Date added: " + $0.formatted(date: .abbreviated, time: .shortened) } ?? grey)
                    }
                }.cvFont(13, weight: .medium).foregroundColor(Glass3DTokens.Grey.secondary)
            }
        }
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
    /// Chips for this page's item (movie, or series with episodes loaded).
    @MainActor static func chips(item: Item, full: Full?, model: DetailModel) -> [String] {
        if item.isSeries {
            let endYear = (full?.EndDate ?? item.EndDate).flatMap { Int($0.prefix(4)) }
            let status = full?.Status ?? item.Status
            let eps = model.kids.filter { ($0.ParentIndexNumber ?? 0) != 0 }
            let seasons = model.seasonNumbers.filter { $0 != 0 }.count
            return seriesChips(year: full?.ProductionYear ?? item.ProductionYear, endYear: endYear,
                               continuing: status == "Continuing", officialRating: full?.OfficialRating,
                               seasons: model.kids.isEmpty ? nil : seasons, episodes: model.kids.isEmpty ? nil : eps.count)
        }
        let v = model.streams("Video").first
        let q = quality(resolution: AboutCard.resolution(width: v?.Width, height: v?.Height), hdr: AboutCard.hdr(v?.VideoRange),
                        videoRange: v?.VideoRange)
        return movieChips(year: item.ProductionYear, officialRating: full?.OfficialRating,
                          runTimeTicks: full?.RunTimeTicks, quality: q,
                          genre: full?.Genres?.first)
    }

    static func credits(isSeries: Bool, full: Full?) -> [CreditPart] {
        let people = full?.People ?? []
        func names(_ t: String) -> [String] { people.filter { $0.`Type`?.lowercased() == t }.map(\.Name) }
        return credits(isSeries: isSeries, directors: names("director"), writers: names("writer"),
                       creators: names("creator"), genres: full?.Genres ?? [])
    }
}

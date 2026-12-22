import SwiftUI

/// Cast & Crew as two rows (beta 4): row 1 the crew — Director(s), then Writers, each group after its small vertical
/// label —, row 2 the cast (scrolling as before). Grouping in DetailCrew (Sources/Shared/DetailLookB4.swift).
struct CastCrewRows: View {
    let rows: DetailCrew.Rows
    @AppStorage("castSize") private var castSize = "normal"

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
            if !rows.crew.isEmpty { row(rows.crew) }
            if !rows.cast.isEmpty { row(rows.cast) }
        }
    }

    private func row(_ entries: [DetailCrew.Entry]) -> some View {
        ArrowScrollRow(ids: Array(entries.indices), itemWidth: CastTile.width(castSize)) { i in
            let e = entries[i]
            HStack(alignment: .top, spacing: Glass3DTokens.DetailText.lineGap) {
                if e.startsGroup {
                    CastGroupDivider(label: e.group.label, height: ClassicCastTile.photoSize(castSize).height)
                }
                NavigationLink(value: PersonRef(id: e.person.Id, name: e.person.Name)) { ClassicCastTile(p: e.person) }
                    .buttonStyle(.plainHand).accessibilityLabel("Show everything with \(e.person.Name)")
            }
        }
    }
}

import SwiftUI

// Collection discs (Jellyfin only): a row of overlapping silver discs along the bottom of a collection (BoxSet)
// poster, one per film, at most 6, no numbers. On Emby the CoverArt plugin already bakes discs into the image, so
// Cove draws nothing there. Vector-drawn, sized from the poster width so it scales in every layout.

enum CollectionDiscs {
    /// Most discs drawn, however many films the collection has.
    nonisolated static let maxDiscs = 6
    /// Disc diameter as a share of the poster width.
    nonisolated static let diameterShare: CGFloat = 0.2
    /// How far each disc moves right of the previous one, as a share of the diameter (the rest overlaps).
    nonisolated static let stepShare: CGFloat = 0.6
    /// Centre hole diameter as a share of the disc.
    nonisolated static let holeShare: CGFloat = 0.16
    /// Light hub ring around the hole, as a share of the disc.
    nonisolated static let hubShare: CGFloat = 0.36

    /// Discs for a film count: 0 or unknown → none, capped at `maxDiscs`.
    nonisolated static func count(_ films: Int?) -> Int {
        guard let n = films, n > 0 else { return 0 }
        return min(n, maxDiscs)
    }

    /// Discs on a poster: only for collections on Jellyfin. The films Cove already knows (`boxFilms`) win over the
    /// server's ChildCount.
    nonisolated static func count(type: String?, childCount: Int?, knownFilms: Int?, isJellyfin: Bool) -> Int {
        guard isJellyfin, type == "BoxSet" else { return 0 }
        return count(knownFilms ?? childCount)
    }

    @MainActor static func count(_ item: Item, emby: Emby) -> Int {
        count(type: item.`Type`, childCount: item.ChildCount, knownFilms: emby.boxFilms[item.id]?.count,
              isJellyfin: emby.isJellyfin)
    }

    /// Width of the row for `n` discs of diameter `d`.
    nonisolated static func rowWidth(_ n: Int, diameter d: CGFloat) -> CGFloat {
        n > 0 ? d + d * stepShare * CGFloat(n - 1) : 0
    }
}

/// One silver disc: metallic radial gradient with a faint rainbow sheen, light hub, small dark hole, darker rim.
struct CollectionDisc: View {
    let diameter: CGFloat
    private static let sheen: [Color] = [0.0, 0.17, 0.33, 0.5, 0.67, 0.83, 1.0].map {
        Color(hue: $0, saturation: 0.35, brightness: 1).opacity(0.22)
    }
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color.white, Color(white: 0.86), Color(white: 0.72)],
                                         center: .center, startRadius: 0, endRadius: diameter / 2))
            Circle().fill(AngularGradient(colors: Self.sheen, center: .center)).blendMode(.overlay)
            Circle().fill(Color(white: 0.93))
                .frame(width: diameter * CollectionDiscs.hubShare, height: diameter * CollectionDiscs.hubShare)
            Circle().fill(Color(white: 0.25))
                .frame(width: diameter * CollectionDiscs.holeShare, height: diameter * CollectionDiscs.holeShare)
            Circle().strokeBorder(Color.black.opacity(Glass3DTokens.Stroke.strong * 2), lineWidth: max(0.5, diameter / 40))
        }
        .frame(width: diameter, height: diameter)
        .compositingGroup()
        .g3Shadow(Glass3DTokens.shadowSmall)
    }
}

/// The disc row over a whole poster (bottom centre, inset like the badges). Draws nothing off Jellyfin, for
/// non-collections, or when the film count is 0 / unknown.
struct CollectionDiscsOverlay: View {
    let item: Item
    @EnvironmentObject var emby: Emby
    var body: some View {
        let n = CollectionDiscs.count(item, emby: emby)
        if n > 0 {
            GeometryReader { g in
                let d = g.size.width * CollectionDiscs.diameterShare
                ZStack(alignment: .leading) {
                    ForEach(0..<n, id: \.self) { i in
                        CollectionDisc(diameter: d).offset(x: d * CollectionDiscs.stepShare * CGFloat(i))
                    }
                }
                .frame(width: CollectionDiscs.rowWidth(n, diameter: d), height: d, alignment: .leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, PosterBadges.inset)
            }
            .allowsHitTesting(false)
        }
    }
}

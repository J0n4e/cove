import SwiftUI

// Collection count badge (Jellyfin only): one silver disc with the film count drawn on its dark centre, in the
// poster's bottom-left corner, inset like the top badges. No capsule, no hole. On Emby the CoverArt plugin already bakes discs into
// the image, so Cove draws nothing there. Sized from the poster width so it scales in every layout.

enum CollectionDiscs {
    /// Disc diameter: a little over the ♡/✓ badges, so a 2-digit number fits; smaller on tiny posters.
    nonisolated static let diameterShare: CGFloat = 0.18
    nonisolated static let maxDiameter: CGFloat = 26
    nonisolated static let minDiameter: CGFloat = 20
    /// Dark centre (where the hub was) that carries the number, as a share of the disc.
    nonisolated static let labelShare: CGFloat = 0.62
    /// Centre hole diameter as a share of the disc.
    nonisolated static let holeShare: CGFloat = 0.16
    /// Light hub ring around the hole, as a share of the disc.
    nonisolated static let hubShare: CGFloat = 0.36

    /// The film count shown: 0 or unknown → no badge. Not capped.
    nonisolated static func count(_ films: Int?) -> Int {
        guard let n = films, n > 0 else { return 0 }
        return n
    }

    /// Count on a poster: only for collections on Jellyfin. The films Cove already knows (`boxFilms`) win over the
    /// server's ChildCount.
    nonisolated static func count(type: String?, childCount: Int?, knownFilms: Int?, isJellyfin: Bool) -> Int {
        guard isJellyfin, type == "BoxSet" else { return 0 }
        return count(knownFilms ?? childCount)
    }

    @MainActor static func count(_ item: Item, emby: Emby) -> Int {
        count(type: item.`Type`, childCount: item.ChildCount, knownFilms: emby.boxFilms[item.id]?.count,
              isJellyfin: emby.isJellyfin)
    }

    /// Disc diameter for a poster of width `w`.
    nonisolated static func diameter(posterWidth w: CGFloat) -> CGFloat {
        min(maxDiameter, max(minDiameter, w * diameterShare))
    }

    /// Where the badge sits on the poster: bottom-left, inset like the top badges.
    nonisolated static let alignment: Alignment = .bottomLeading
}

/// One silver disc: metallic radial gradient with a faint rainbow sheen, light hub, small dark hole, darker rim.
struct CollectionDisc: View {
    let diameter: CGFloat
    /// Hub + hole (off for the count badge, whose number sits there instead).
    var hole = true
    private static let sheen: [Color] = [0.0, 0.17, 0.33, 0.5, 0.67, 0.83, 1.0].map {
        Color(hue: $0, saturation: 0.35, brightness: 1).opacity(0.22)
    }
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color.white, Color(white: 0.86), Color(white: 0.72)],
                                         center: .center, startRadius: 0, endRadius: diameter / 2))
            Circle().fill(AngularGradient(colors: Self.sheen, center: .center)).blendMode(.overlay)
            if hole {
                Circle().fill(Color(white: 0.93))
                    .frame(width: diameter * CollectionDiscs.hubShare, height: diameter * CollectionDiscs.hubShare)
                Circle().fill(Color(white: 0.25))
                    .frame(width: diameter * CollectionDiscs.holeShare, height: diameter * CollectionDiscs.holeShare)
            }
            Circle().strokeBorder(Color.black.opacity(Glass3DTokens.Stroke.strong * 2), lineWidth: max(0.5, diameter / 40))
        }
        .frame(width: diameter, height: diameter)
        .compositingGroup()
        .g3Shadow(Glass3DTokens.shadowSmall)
    }
}

/// The count badge: one silver disc (no hole), the number centred on a dark hub, white semibold with a soft shadow.
struct CollectionCountBadge: View {
    let count: Int
    let diameter: CGFloat
    var body: some View {
        let hub = diameter * CollectionDiscs.labelShare
        ZStack {
            CollectionDisc(diameter: diameter, hole: false)
            Circle().fill(Color.black.opacity(0.55)).frame(width: hub, height: hub)
            Text("\(count)").cvFont(diameter * 0.4, weight: .semibold).foregroundColor(.white)
                .lineLimit(1).minimumScaleFactor(0.6)
                .shadow(color: .black.opacity(0.6), radius: 1.2, x: 0, y: 0.5)
                .frame(width: hub * 0.95)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityLabel("\(count) film\(count == 1 ? "" : "s")")
    }
}

/// The count badge over a whole poster (bottom-left, inset like the top badges). Shared by every poster (grid
/// pre-render and live hover use the same view). Draws nothing off Jellyfin, for non-collections, or when the film
/// count is 0 / unknown.
struct CollectionDiscsOverlay: View {
    let item: Item
    @EnvironmentObject var emby: Emby
    var body: some View {
        let n = CollectionDiscs.count(item, emby: emby)
        if n > 0 {
            GeometryReader { g in
                CollectionCountBadge(count: n, diameter: CollectionDiscs.diameter(posterWidth: g.size.width))
                    .padding(PosterBadges.inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: CollectionDiscs.alignment)
            }
            .allowsHitTesting(false)
        }
    }
}

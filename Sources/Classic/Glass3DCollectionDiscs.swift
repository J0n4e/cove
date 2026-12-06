import SwiftUI

// Collection count badge (Jellyfin only): one whole silver disc (hub ring + centre hole, nothing on it) in the
// poster's bottom-left corner, inset like the top badges, with a small white "×N" beside it, both on ONE dark glass
// pill (the same PosterBadgeGlass as the ♡/✓ badges, same height) so the count reads on white posters too. On Emby the CoverArt plugin already bakes discs into
// the image, so Cove draws nothing there. Sized from the poster width so it scales in every layout.

enum CollectionDiscs {
    /// Disc diameter: about the ♡/✓ badges; smaller on tiny posters.
    nonisolated static let diameterShare: CGFloat = 0.16
    nonisolated static let maxDiameter: CGFloat = 24
    nonisolated static let minDiameter: CGFloat = 18
    /// "×N" text size as a share of the disc diameter.
    nonisolated static let textShare: CGFloat = 0.5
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

    /// Pill height: the top badges' circle diameter, so it reads as the same family.
    nonisolated static var pillHeight: CGFloat { PosterBadges.size }
    /// Gap between the disc and the pill edge (top, bottom).
    nonisolated static let discInset: CGFloat = Glass3DTokens.Space.edgeRoom
    /// Pill's horizontal padding (both sides).
    nonisolated static let pillPadding: CGFloat = Glass3DTokens.Space.xs

    /// Disc diameter for a poster of width `w`: scales with the poster but always fits inside the pill.
    nonisolated static func diameter(posterWidth w: CGFloat) -> CGFloat {
        min(pillHeight - 2 * discInset, min(maxDiameter, max(minDiameter, w * diameterShare)))
    }

    /// The text beside the disc, e.g. "×5".
    nonisolated static func label(_ n: Int) -> String { "×\(n)" }

    /// Where the badge sits on the poster: bottom-left, inset like the top badges.
    nonisolated static let alignment: Alignment = .bottomLeading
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

/// The count badge: the whole disc (with its hole), then "×N" beside it, white semibold, vertically centred, on one
/// dark glass capsule shared with the ♡/✓ badges (PosterBadgeGlass), as tall as those badges.
struct CollectionCountBadge: View {
    let count: Int
    let diameter: CGFloat
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.xs) {
            CollectionDisc(diameter: diameter)
            Text(CollectionDiscs.label(count)).cvFont(diameter * CollectionDiscs.textShare, weight: .semibold)
                .foregroundColor(.white).lineLimit(1).fixedSize()
                .g3Shadow(Glass3DTokens.shadowSmall)
        }
        .padding(.horizontal, CollectionDiscs.pillPadding)
        .frame(height: CollectionDiscs.pillHeight)
        .background(PosterBadgeGlass(shape: Capsule()))
        .accessibilityElement(children: .ignore)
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

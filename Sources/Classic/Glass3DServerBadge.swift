import SwiftUI

// The small server badge on the profile circle (bottom right) and the "Now on <server>" toast after a server
// switch. Pure logic first (ServerBadge), then the view. The circle is shared by both toolbar styles (Classic and
// Clean), so the badge looks the same in both.

/// What the badge shows inside: always the server type's logo (drawn as vector paths, no bitmaps).
enum ServerKindBadgeMark: Equatable {
    case jellyfin
    case emby
}

enum ServerKindBadge {
    /// About a third of the 44-pt circle; 16 pt so the logos stay legible.
    static let size: CGFloat = 16

    /// The type's logo, always (two servers of the same type are told apart by the tooltip).
    nonisolated static func mark(jellyfin: Bool) -> ServerKindBadgeMark { jellyfin ? .jellyfin : .emby }

    /// Greyed only when the server is known to be unreachable (nil = not checked yet: keep the colour).
    nonisolated static func greyed(online: Bool?) -> Bool { online == false }

    /// Tooltip on the circle: "Jellyfin · Home · Jonas" (never the address).
    nonisolated static func tooltip(jellyfin: Bool, server: String, user: String) -> String {
        [jellyfin ? "Jellyfin" : "Emby", server, user]
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " \u{00B7} ")
    }

    nonisolated static func toastText(server: String) -> String { "Now on \(server)" }

    /// A toast only when the server really changed during this run: not at launch (no previous server), not
    /// for another user on the same server.
    nonisolated static func showsSwitchToast(previous: String?, current: String) -> Bool {
        guard let p = previous, !p.isEmpty, !current.isEmpty else { return false }
        return p.lowercased() != current.lowercased()
    }
}

/// The server the circle last showed during this run (see Glass3DProfileCircle), so a switch can be told
/// from a launch.
@MainActor
enum ServerSwitchWatch {
    static var last: String?

    static func note(_ emby: Emby) {
        let current = emby.server
        defer { last = current }
        guard ServerKindBadge.showsSwitchToast(previous: last, current: current) else { return }
        emby.toast = Emby.Toast(text: ServerKindBadge.toastText(server: emby.currentServerName), icon: "server.rack")
    }
}

/// The badge: the server type's official logo in a small dark disc, separated from the avatar by a thin dark
/// ring. Desaturated (grey) when the server can't be reached.
struct ServerKindBadgeView: View {
    let mark: ServerKindBadgeMark
    let greyed: Bool
    var size: CGFloat = ServerKindBadge.size

    var body: some View {
        ZStack {
            Circle().fill(Glass3DTokens.Brand.logoBackdrop)
            switch mark {
            case .jellyfin:
                // Gradient in the SVG's user space: (110.25, 213.3) → (496.14, 436.09) of 512
                JellyfinLogoShape()
                    .fill(LinearGradient(colors: [Glass3DTokens.Brand.jellyfinStart, Glass3DTokens.Brand.jellyfinEnd],
                                         startPoint: UnitPoint(x: 110.25 / 512, y: 213.3 / 512),
                                         endPoint: UnitPoint(x: 496.14 / 512, y: 436.09 / 512)),
                          style: FillStyle(eoFill: true))
                    .frame(width: size * 0.8, height: size * 0.8)
            case .emby:
                ZStack {
                    EmbyLogoShape().fill(Glass3DTokens.Brand.emby)
                    EmbyPlayShape().fill(Color.white)
                }
                .frame(width: size * 0.86, height: size * 0.86)
            }
        }
        .frame(width: size, height: size)
        .saturation(greyed ? 0 : 1)
        .opacity(greyed ? 0.75 : 1)
        .background(Circle().fill(Color.black.opacity(0.85)).padding(-1.5))   // thin dark ring against the avatar
        .accessibilityHidden(true)
    }
}

// The logo paths below are converted 1:1 from the official SVGs (same coordinates, scaled to the frame).
//
// Jellyfin: https://raw.githubusercontent.com/jellyfin/jellyfin-ux/master/branding/SVG/icon-transparent.svg
//   (viewBox 0 0 512 512). Jellyfin logo © Jellyfin contributors, licensed CC BY-SA 4.0
//   (http://creativecommons.org/licenses/by-sa/4.0/).
// Emby: https://raw.githubusercontent.com/MediaBrowser/Emby.Resources/master/images/svg_logos/EmbyLogo_Reconstruct_Step3_Outset_15.svg
//   (viewBox 0 0 200 200; the layer's translate(0,-97) and the triangle's matrix(1,0,0,0.98824546,0.089,0.165)
//   are applied). Emby is a trademark of Emby LLC, used to identify the server.

/// Jellyfin icon: inner shape + outer ring (outer has a hole: fill with eoFill).
struct JellyfinLogoShape: Shape {
    func path(in r: CGRect) -> Path {
        let s = min(r.width, r.height) / 512
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * s, y: r.minY + y * s) }
        var p = Path()
        p.move(to: pt(256.0000, 201.6000))
        p.addCurve(to: pt(179.8000, 341.0000), control1: pt(235.6000, 201.6000), control2: pt(169.8000, 320.9000))
        p.addCurve(to: pt(332.2000, 341.0000), control1: pt(189.8000, 361.1000), control2: pt(322.3000, 360.9000))
        p.addCurve(to: pt(256.0000, 201.6000), control1: pt(342.1000, 321.1000), control2: pt(276.5000, 201.6000))
        p.closeSubpath()
        p.move(to: pt(256.0000, 23.3000))
        p.addCurve(to: pt(26.4000, 443.4000), control1: pt(194.4000, 23.3000), control2: pt(-3.8000, 382.7000))
        p.addCurve(to: pt(485.6000, 443.4000), control1: pt(56.6000, 504.1000), control2: pt(455.7000, 503.4000))
        p.addCurve(to: pt(256.0000, 23.3000), control1: pt(515.5000, 383.4000), control2: pt(317.6000, 23.3000))
        p.closeSubpath()
        p.move(to: pt(406.5000, 390.8000))
        p.addCurve(to: pt(105.6000, 390.8000), control1: pt(386.9000, 430.1000), control2: pt(125.4000, 430.6000))
        p.addCurve(to: pt(256.0000, 115.5000), control1: pt(85.8000, 351.0000), control2: pt(215.7000, 115.5000))
        p.addCurve(to: pt(406.5000, 390.8000), control1: pt(296.3000, 115.5000), control2: pt(426.1000, 351.4000))
        p.closeSubpath()
        return p
    }
}

/// Emby icon: the green shape (official #52B54B).
struct EmbyLogoShape: Shape {
    func path(in r: CGRect) -> Path {
        let s = min(r.width, r.height) / 200
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * s, y: r.minY + y * s) }
        var p = Path()
        p.move(to: pt(38.2696, 51.9870))
        p.addLine(to: pt(48.5581, 62.2755))
        p.addLine(to: pt(0.5453, 110.2883))
        p.addLine(to: pt(51.9874, 161.7304))
        p.addLine(to: pt(62.2759, 151.4419))
        p.addLine(to: pt(110.2883, 199.4544))
        p.addLine(to: pt(165.1600, 144.5827))
        p.addLine(to: pt(154.8715, 134.2942))
        p.addLine(to: pt(199.4544, 89.7114))
        p.addLine(to: pt(148.0127, 38.2696))
        p.addLine(to: pt(137.7242, 48.5581))
        p.addLine(to: pt(89.7114, 0.5453))
        p.closeSubpath()
        return p
    }
}

/// Emby icon: the white play triangle (same 200×200 space as EmbyLogoShape).
struct EmbyPlayShape: Shape {
    func path(in r: CGRect) -> Path {
        let s = min(r.width, r.height) / 200
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * s, y: r.minY + y * s) }
        var p = Path()
        p.move(to: pt(77.0000, 137.0000))
        p.addLine(to: pt(77.0000, 99.5000))
        p.addLine(to: pt(77.0000, 62.0000))
        p.addLine(to: pt(109.8622, 80.7500))
        p.addLine(to: pt(142.7245, 99.5000))
        p.addLine(to: pt(109.8622, 118.2500))
        p.closeSubpath()
        return p
    }
}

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

/// The badge: the server type's logo in a small disc, separated from the avatar by a thin dark ring.
/// Desaturated (grey) when the server can't be reached.
struct ServerKindBadgeView: View {
    let mark: ServerKindBadgeMark
    let greyed: Bool
    var size: CGFloat = ServerKindBadge.size

    var body: some View {
        ZStack {
            switch mark {
            case .jellyfin:
                Circle().fill(Glass3DTokens.Brand.jellyfinBackdrop)
                JellyfinLogoShape()
                    .fill(LinearGradient(colors: [Glass3DTokens.Brand.jellyfinStart, Glass3DTokens.Brand.jellyfinEnd],
                                         startPoint: .topLeading, endPoint: .bottomTrailing),
                          style: FillStyle(eoFill: true))
                    .frame(width: size * 0.72, height: size * 0.72)
                    .offset(y: size * 0.02)
            case .emby:
                EmbyLogoShape().fill(Glass3DTokens.Brand.emby)
                EmbyPlayShape().fill(Color.white)
                    .frame(width: size * 0.36, height: size * 0.40)
                    .offset(x: size * 0.04)   // a play mark looks centred a little right of the middle
            }
        }
        .frame(width: size, height: size)
        .saturation(greyed ? 0 : 1)
        .opacity(greyed ? 0.75 : 1)
        .background(Circle().fill(Color.black.opacity(0.85)).padding(-1.5))   // thin dark ring against the avatar
        .accessibilityHidden(true)
    }
}

/// A polygon with rounded corners (radius r, as a fraction-free point value), for the logo shapes.
private func roundedPolygon(_ pts: [CGPoint], radius r: CGFloat, into p: inout Path) {
    guard pts.count > 2 else { return }
    let n = pts.count
    let start = CGPoint(x: (pts[0].x + pts[1].x) / 2, y: (pts[0].y + pts[1].y) / 2)
    p.move(to: start)
    for i in 1...n {
        p.addArc(tangent1End: pts[i % n], tangent2End: pts[(i + 1) % n], radius: r)
    }
    p.closeSubpath()
}

/// Jellyfin: a rounded triangle outline with a smaller solid rounded triangle inside (fill with eoFill).
struct JellyfinLogoShape: Shape {
    func path(in r: CGRect) -> Path {
        func tri(_ inset: CGFloat) -> [CGPoint] {
            let w = r.width, h = r.height
            return [CGPoint(x: r.midX, y: r.minY + h * inset * 1.15),
                    CGPoint(x: r.maxX - w * inset, y: r.maxY - h * inset * 0.6),
                    CGPoint(x: r.minX + w * inset, y: r.maxY - h * inset * 0.6)]
        }
        var p = Path()
        roundedPolygon(tri(0), radius: r.width * 0.14, into: &p)      // outer edge
        roundedPolygon(tri(0.17), radius: r.width * 0.08, into: &p)   // hole
        roundedPolygon(tri(0.33), radius: r.width * 0.05, into: &p)   // inner solid triangle
        return p
    }
}

/// Emby: a rounded hexagon-like shape (flat sides left and right), filling the badge.
struct EmbyLogoShape: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        let pts = [CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX - w * 0.04, y: r.minY + h * 0.25),
                   CGPoint(x: r.maxX - w * 0.04, y: r.maxY - h * 0.25), CGPoint(x: r.midX, y: r.maxY),
                   CGPoint(x: r.minX + w * 0.04, y: r.maxY - h * 0.25), CGPoint(x: r.minX + w * 0.04, y: r.minY + h * 0.25)]
        var p = Path()
        roundedPolygon(pts, radius: w * 0.16, into: &p)
        return p
    }
}

/// The white play triangle on the Emby logo.
struct EmbyPlayShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        roundedPolygon([CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.minX, y: r.maxY)],
                       radius: r.width * 0.15, into: &p)
        return p
    }
}

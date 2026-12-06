import SwiftUI

// The small server badge on the profile circle (bottom right) and the "Now on <server>" toast after a server
// switch. Pure logic first (ServerBadge), then the view. The circle is shared by both toolbar styles (Classic and
// Clean), so the badge looks the same in both.

/// What the badge shows inside.
enum ServerKindBadgeMark: Equatable {
    /// The server type's own mark: a small triangle (Jellyfin) or a play mark (Emby).
    case typeMark(jellyfin: Bool)
    /// The server name's first letter, used when another saved server is of the same type.
    case letter(String)
}

enum ServerKindBadge {
    /// Jellyfin purple and Emby green: the same tints as the server badge on Activity → Users (StatsUsers).
    static let jellyfinTint = Color(red: 0.68, green: 0.50, blue: 0.92)
    static var embyTint: Color { StatsUsersStyle.directPlay }
    /// About a third of the 44-pt circle.
    static let size: CGFloat = 15

    /// The type mark, unless another saved server has the same type: then the server name's first letter
    /// (so two Jellyfin servers can be told apart). `otherKinds`: isJellyfin of the other saved servers whose
    /// type is known on this Mac.
    nonisolated static func mark(name: String, jellyfin: Bool, otherKinds: [Bool]) -> ServerKindBadgeMark {
        guard otherKinds.contains(jellyfin),
              let c = name.first(where: { $0.isLetter || $0.isNumber }) else { return .typeMark(jellyfin: jellyfin) }
        return .letter(String(c).uppercased())
    }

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

/// The badge: a small round tinted disc with the server mark in white, separated from the avatar by a thin
/// dark ring. Grey when the server can't be reached.
struct ServerKindBadgeView: View {
    let mark: ServerKindBadgeMark
    let jellyfin: Bool
    let greyed: Bool
    var size: CGFloat = ServerKindBadge.size

    var body: some View {
        ZStack {
            Circle().fill(greyed ? Color.gray : (jellyfin ? ServerKindBadge.jellyfinTint : ServerKindBadge.embyTint))
            switch mark {
            case .typeMark(let j):
                ServerKindBadgeTriangle(pointsRight: !j)
                    .fill(Color.white)
                    .overlay(ServerKindBadgeTriangle(pointsRight: !j)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 1, lineJoin: .round)))
                    .frame(width: size * 0.42, height: size * 0.42)
                    .offset(x: j ? 0 : size * 0.04)   // a play mark looks centred a little right of the middle
            case .letter(let l):
                Text(l).cvFont(size * 0.62, weight: .bold).foregroundColor(.white).lineLimit(1)
            }
        }
        .frame(width: size, height: size)
        .background(Circle().fill(Color.black.opacity(0.85)).padding(-1.5))   // thin dark ring against the avatar
        .accessibilityHidden(true)
    }
}

/// Jellyfin: a triangle pointing up. Emby: a play triangle pointing right.
struct ServerKindBadgeTriangle: Shape {
    var pointsRight: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if pointsRight {
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        } else {
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        }
        p.closeSubpath()
        return p
    }
}

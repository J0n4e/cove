import AppKit
import SwiftUI

/// Where the circle sits, so the menu can open right under it (see Glass3DProfileMenuLayer).
struct ProfileCircleAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

/// The user's picture (or initials on accent-tinted dark glass) in a circle with a thin glass rim.
struct ProfileAvatar: View {
    @ObservedObject private var profile = ProfileModel.shared
    @AppStorage("accent") private var accentName = "red"
    var size: CGFloat
    var body: some View {
        ZStack {
            if let img = profile.image {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                Circle().fill(Theme.accent(accentName).opacity(0.35))
                Circle().fill(Color.black.opacity(0.35))
                Text(ProfileInitials.of(profile.name)).cvFont(size * 0.4, weight: .semibold).foregroundColor(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.12)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 1))
    }
}

/// A subtle glass ring around the avatar: a thin light gradient stroke, brighter at the top left and faint at the
/// bottom right, like the specular rim of the glass pills. Drawn inside the circle so its size never changes.
struct ProfileGlassRing: View {
    static let width: CGFloat = 1.75
    var body: some View {
        Circle()
            .strokeBorder(LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.14), .white.opacity(0.04)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing),
                          lineWidth: Self.width)
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
    }
}

/// Far right of the Glass3D top bar (both toolbar styles): the profile circle with the server badge. Click opens
/// the profile menu.
struct Glass3DProfileCircle: View {
    @EnvironmentObject var emby: Emby
    @ObservedObject private var profile = ProfileModel.shared
    var body: some View {
        if emby.loggedIn {
            Button { profile.menuOpen.toggle() } label: {
                ProfileAvatar(size: 44)   // as big as the 44-pt glass pills of the top bar (owner)
                    .overlay(ProfileGlassRing())   // subtle glass rim, inside the 44 pt (size unchanged)
                    .overlay(alignment: .bottomTrailing) {
                        // Which server this is (Glass3DServerBadge.swift), slightly over the circle's edge
                        ServerKindBadgeView(mark: ServerKindBadge.mark(jellyfin: emby.isJellyfin),
                                            greyed: ServerKindBadge.greyed(online: profile.online[emby.server.lowercased()]))
                            .offset(x: 2, y: 2)
                    }
                    .frame(width: 44, height: 44).contentShape(Circle())
            }
            .buttonStyle(HoverButton())
            .focusEffectDisabled()
            .tip(ServerKindBadge.tooltip(jellyfin: emby.isJellyfin, server: emby.currentServerName,
                                     user: profile.name.isEmpty ? (emby.currentServer?.user ?? "") : profile.name))
            .accessibilityLabel("Profile")
            .anchorPreference(key: ProfileCircleAnchor.self, value: .bounds) { $0 }
            .task(id: emby.server + "|" + emby.userId) {
                profile.menuOpen = false
                ServerSwitchWatch.note(emby)   // "Now on <server>" after a switch, not at launch
                await profile.load(emby)
                ProfileActions.rememberCurrent(emby)
                await profile.checkOnline(emby.currentServer.map { [$0] } ?? [])   // badge grey when unreachable
            }
            .onChange(of: emby.lastFailure) {
                Task { await profile.checkOnline(emby.currentServer.map { [$0] } ?? []) }
            }
        }
    }
}

/// The menu under the circle, over the whole window (outside clicks and Esc close it). Applied once on the Glass3D
/// shell with `.modifier(Glass3DProfileMenuLayer())`.
struct Glass3DProfileMenuLayer: ViewModifier {
    @ObservedObject private var profile = ProfileModel.shared
    func body(content: Content) -> some View {
        content.overlayPreferenceValue(ProfileCircleAnchor.self) { anchor in
            GeometryReader { g in
                if profile.menuOpen, let anchor {
                    let r = g[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.001).contentShape(Rectangle())
                            .onTapGesture { profile.menuOpen = false }
                        Glass3DProfileMenu()
                            .frame(width: Glass3DProfileMenu.width)
                            .offset(x: max(8, min(r.maxX - Glass3DProfileMenu.width, g.size.width - Glass3DProfileMenu.width - 8)),
                                    y: r.maxY + 8)
                            .transition(.coveMenuPopIn)   // menus open and close alike (Glass3DTokens.Menu, GlassPopIn.swift)
                    }
                    .onExitCommand { profile.menuOpen = false }
                }
            }
            .animation(Glass3DTokens.Menu.animation, value: profile.menuOpen)
        }
    }
}

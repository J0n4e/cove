import SwiftUI
import AppKit

// Settings window redesign: 7 tabs in a glass sidebar with search, compact cards and an "Advanced" fold per tab.
// Tabs: General · Home & Libraries · Playback · Subtitles · Servers · Integrations · Maintenance.
// Version, What's New and the GitHub link are in Cove → About Cove (AboutWindow.swift).

/// The Settings tabs, in sidebar order.
enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general, homeLibraries, playback, subtitles, servers, integrations, maintenance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .homeLibraries: return "Home & Libraries"
        case .playback: return "Playback"
        case .subtitles: return "Subtitles"
        case .servers: return "Servers"
        case .integrations: return "Integrations"
        case .maintenance: return "Maintenance"
        }
    }

    /// One line under the tab's title.
    var subtitle: String {
        switch self {
        case .general: return "Look, navigation and notifications"
        case .homeLibraries: return "Your libraries, Home, posters and pages"
        case .playback: return "Quality, audio, autoplay and playing on a TV"
        case .subtitles: return "Language, look and repair of subtitles"
        case .servers: return "Your servers and sign-in security"
        case .integrations: return "Trakt, Bazarr, nexcrate and Nexview"
        case .maintenance: return "Updates, storage, backup and reset"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .homeLibraries: return "house.fill"
        case .playback: return "play.fill"
        case .subtitles: return "captions.bubble.fill"
        case .servers: return "server.rack"
        case .integrations: return "puzzlepiece.extension.fill"
        case .maintenance: return "wrench.and.screwdriver.fill"
        }
    }

    /// The coloured tile behind the icon (like System Settings).
    var tile: Color {
        switch self {
        case .general: return Color(red: 0.55, green: 0.36, blue: 0.96)
        case .homeLibraries: return Color(red: 0.96, green: 0.62, blue: 0.04)
        case .playback: return Color(red: 0.23, green: 0.51, blue: 0.96)
        case .subtitles: return Color(red: 0.06, green: 0.73, blue: 0.51)
        case .servers: return Color(red: 0.05, green: 0.65, blue: 0.91)
        case .integrations: return Color(red: 0.93, green: 0.28, blue: 0.60)
        case .maintenance: return Color(red: 0.42, green: 0.45, blue: 0.50)
        }
    }

    /// The stored last tab; anything unknown (or the old tab names) opens General.
    nonisolated static func from(stored: String?) -> SettingsTab {
        stored.flatMap { SettingsTab(rawValue: $0) } ?? .general
    }
}

/// Selected tab, open Advanced folds and the search jump (scroll + short highlight). One per app.
@MainActor
final class SettingsNav: ObservableObject {
    static let shared = SettingsNav()
    static let lastTabKey = "settingsLastTab"

    @Published var tab: SettingsTab = SettingsTab.from(stored: UserDefaults.standard.string(forKey: SettingsNav.lastTabKey))
    /// Advanced folds that are open (this session only).
    @Published var advancedOpen: Set<SettingsTab> = []
    /// The row glowing after a search jump.
    @Published var highlight: String?
    @Published var scrollTarget: String?
    @Published var scrollTick = 0
    /// A row to show once the window is open (`SettingsLink.open`).
    var pending: String?

    func select(_ t: SettingsTab) {
        tab = t
        UserDefaults.standard.set(t.rawValue, forKey: Self.lastTabKey)
    }

    func toggleAdvanced(_ t: SettingsTab) {
        if advancedOpen.contains(t) { advancedOpen.remove(t) } else { advancedOpen.insert(t) }
    }

    /// Switches tab, opens Advanced if needed, scrolls to the row and lights it up for about 1.5 s.
    func jump(_ e: SettingsEntry) {
        if e.aboutWindow { AboutWindow.show(); return }
        select(e.tab)
        if e.advanced { advancedOpen.insert(e.tab) }
        let anchor = e.anchor
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)   // the tab draws first
            self.scrollTarget = anchor
            self.scrollTick += 1
            withAnimation(Glass3DTokens.Motion.standard) { self.highlight = anchor }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if self.highlight == anchor { withAnimation(Glass3DTokens.Motion.slow) { self.highlight = nil } }
        }
    }

    func jump(anchor: String) {
        if let e = SettingsIndex.entry(anchor: anchor) { jump(e) }
    }
}

/// "Open Settings at <setting>": opens the Settings window and jumps to the row (toasts, errors, hints).
@MainActor
enum SettingsLink {
    static func open(_ anchor: String) {
        SettingsNav.shared.pending = anchor
        ClassicNavState.shared.showSettings = true
    }
}

// MARK: - Building blocks of the new layout

/// The rounded coloured tile with a white SF Symbol (sidebar rows, tab header).
struct SettingsTileIcon: View {
    let tab: SettingsTab
    var size: CGFloat = Glass3DTokens.Window.settingsTile
    var body: some View {
        Image(systemName: tab.icon)
            .coveFont(size: size * 0.55, weight: .semibold)
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.thumb, style: .continuous).fill(tab.tile))
    }
}

/// The tab's icon, title and one-line subtitle at the top of the content column.
struct SettingsTabHeader: View {
    let tab: SettingsTab
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            SettingsTileIcon(tab: tab, size: Glass3DTokens.Window.settingsHeaderTile)
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.title).coveFont(size: Glass3DTokens.Text.section, weight: .bold).foregroundColor(.white).glassReadable()
                Text(tab.subtitle).coveFont(size: Glass3DTokens.Text.meta).foregroundColor(Glass3DTokens.Grey.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

/// The search-jump target: an id for ScrollViewReader and the accent outline while it is highlighted.
struct SettingsAnchorMark: ViewModifier {
    let id: String
    @ObservedObject private var nav = SettingsNav.shared
    @AppStorage("accent") private var accentName = "red"
    func body(content: Content) -> some View {
        content.id(id).overlay {
            if nav.highlight == id {
                let shape = RoundedRectangle(cornerRadius: Glass3DTokens.Radius.row, style: .continuous)
                shape.fill(Theme.accent(accentName).opacity(0.08))
                    .overlay(shape.stroke(Theme.accent(accentName), lineWidth: 2))
                    .padding(-Glass3DTokens.Space.xs)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
    }
}

extension View {
    /// Marks a Settings row (or card) as a search target.
    func settingsAnchor(_ id: String) -> some View { modifier(SettingsAnchorMark(id: id)) }
}

/// "Advanced (N)" at the bottom of a tab: a small card that folds the rarely used cards open below it.
struct SettingsAdvanced<C: View>: View {
    let tab: SettingsTab
    let content: C
    @ObservedObject private var nav = SettingsNav.shared
    @ObservedObject private var profile = ProfileModel.shared

    init(tab: SettingsTab, @ViewBuilder content: () -> C) {
        self.tab = tab
        self.content = content()
    }

    var body: some View {
        let open = nav.advancedOpen.contains(tab)
        let n = SettingsIndex.advancedCount(tab, admin: profile.admin == true)
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(Glass3DTokens.Motion.standard) { nav.toggleAdvanced(tab) } } label: {
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text("Advanced").foregroundColor(.white)
                    Text("\(n)").coveFont(size: 10, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
                        .padding(.horizontal, Glass3DTokens.Space.xs)
                        .background(Capsule().fill(Color.white.opacity(Glass3DTokens.Fill.strong)))
                    Spacer(minLength: 0)
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .coveFont(size: 11, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
                }
                .padding(.horizontal, Glass3DTokens.Space.l).padding(.vertical, Glass3DTokens.Space.m)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plainHand)
            .elevation(2, radius: Glass3DTokens.Radius.panel)
            .padding(.vertical, Glass3DTokens.Space.s)
            .help(open ? "Hide the advanced settings" : "Show the advanced settings")
            if open {
                VStack(alignment: .leading, spacing: 0) { content }
                    .transition(.opacity)
            }
        }
    }
}

/// Shows its content only for server admins (the same gate as Bazarr: ProfileModel.admin == true).
struct SettingsAdminOnly<C: View>: View {
    let content: C
    init(@ViewBuilder content: () -> C) { self.content = content() }
    @ObservedObject private var profile = ProfileModel.shared
    @EnvironmentObject private var emby: Emby
    var body: some View {
        Group {
            if profile.admin == true { content }
        }
        .onAppear { profile.refreshIfUnknown(emby) }   // role still unknown (failed read): ask again
    }
}

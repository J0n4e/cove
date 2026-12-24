import SwiftUI

// The Classic toolbar style (Settings → General → Toolbar style, the default): the top bar exactly as before the
// Clean style existed: glossy 3D lettering, tab hover, the old glass, the old icons, the red streams count after
// Activity's name with the unread dot inside its pill, and on a narrow window icons only, then sideways scrolling.
// The Clean style lives in Glass3DToolbar.swift.

/// The classic centre of the top bar: names → icons only → sideways scroll as the window narrows.
struct ClassicTopNavCenterClassic: View {
    var body: some View {
        // On a narrow window the sections don't all fit: the pill then scrolls sideways instead of
        // spilling past the window edge, where its buttons can't be clicked and Back gets squeezed out
        // Too narrow for the names: icons only (names on hover); scrolling only if even those don't fit
        ViewThatFits(in: .horizontal) {
            ClassicTopNavButtonsClassic()
            ClassicTopNavButtonsClassic(compact: true)
            ScrollView(.horizontal, showsIndicators: false) { ClassicTopNavButtonsClassic(compact: true) }
        }
    }
}

struct ClassicTopNavButtonsClassic: View {
    @AppStorage("accent") private var accentName = "red"
    @EnvironmentObject var emby: Emby
    @ObservedObject private var navStore = NavOrderStore.shared   // per-server order (NavOrderStore)
    private var navOrder: String { navStore.order(server: emby.server, libIds: emby.libs.map(\.id)) }
    @ObservedObject private var nav = ClassicNavState.shared
    @ObservedObject private var savedViews = SavedViewStore.shared
    @ObservedObject private var discoverSection = DiscoverSectionStore.shared   // Discover's name / shown, per server
    @AppStorage(NavArranger.favoritesKey) private var showFavorites = true   // Settings' Sidebar boxes (also Hide)
    @AppStorage(NavArranger.activityKey) private var showNowPlaying = true
    @Namespace private var hoverNS   // Settings → Hover effect → Sliding light glides in it
    @StateObject private var slide = TopBarSlideState()
    @AppStorage("topBarLabels") private var labelSetting = "both"   // Settings → General: "both", "names" or "icons"
    /// The window is too narrow for the names: icons only, whatever Settings says.
    var compact = false
    var labels: String { compact ? "icons" : labelSetting }
    func item(_ title: String, _ id: String, _ icon: String, badge: Int = 0) -> some View {
        let on = nav.sel == id
        let activity = id == "nowplaying"
        let tipText: String = labels == "icons" ? title : ""
        return Button {
            nav.query = ""; nav.searchOpen = false
            if nav.sel == id { nav.reselect += 1 }
            nav.sel = id; nav.popToRoot()
        } label: {
            // Small icon before each name, as in the sidebar
            HStack(spacing: Glass3DTokens.Space.s) {
                // Glossy lettering (the 3D face, no thickness)
                if labels != "names" {
                    Text3D(image: Image(systemName: icon), size: labels == "icons" ? 16 : 14, thick: false)
                        .modifier(WatchTogetherDot(enabled: activity))   // green dot: a group to join
                }
                if labels != "icons" {
                    Text3D(text: title, size: 15, thick: false, weight: .bold)   // every tab as readable as the selected one (owner)
                        .modifier(WatchTogetherDot(enabled: activity && labels == "names", corner: .topLeading))
                }
                // the count in a red circle (owner's mock-up), names or icons alike
                if badge > 0 { CountBadge(count: badge) }
            }
                .padding(.horizontal, labels == "names" ? 18 : 16).frame(height: 36)
                .modifier(ClassicTabSelectedLabel(on: on))   // the selected section's lettering and hover
                .tabPillAnchor(id)   // the bar's gliding glass pill sits at this frame when selected (TabPillGlide)
                .modifier(Glass3DTabHover(on: on))   // the others: a lighter dark pill; hover sheen, lift and white label
                .modifier(SectionHoverGlow(on: !on, slideId: id))   // the others: the chosen hover look (Sliding light: shared)
                .contentShape(Capsule())
        }
        .buttonStyle(.plainHand)
        .modifier(ActivityTip(base: tipText, activity: activity))   // names show on hover when only icons are shown
        .focusEffectDisabled()   // no blue keyboard-focus ring around a section
    }
    /// Favorites or Activity, wherever Settings → Home & Libraries placed it.
    @ViewBuilder func section(_ id: String) -> some View {
        if id == NavOrder.favorites { if showFavorites { item("Favorites", "favorites", "heart.fill").navArrangeable("favorites", .bar) } }
        else if id == NavOrder.discover {
            if discoverSection.shown(server: emby.server) {
                item(discoverSection.title(server: emby.server), DiscoverSection.navId, DiscoverSection.icon)
                    .navArrangeable(DiscoverSection.navId, .bar)
            }
        }
        else if id == NavOrder.nowPlaying && showNowPlaying {
            item(ActivitySection.title, "nowplaying", ActivitySection.icon, badge: nav.activeCount).modifier(ActivityUnreadDot(inset: 7))
                .navArrangeable("nowplaying", .bar)
        }
    }
    func icon(_ lib: LibPref) -> String { LibraryIcon.classic(kind: lib.kind) }
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            item("Home", "home", "house.fill")
            // Settings → Home & Libraries' order: libraries, saved views (right-click: Edit…, Rename…, Delete…), sections
            ForEach(SavedViewOrder.entries(navOrder, libs: emby.libs, views: savedViews.views, server: emby.server)) { e in
                switch e {
                case .section(let id): section(id)
                case .library(let lib): if lib.visible { item(lib.title, lib.id, icon(lib)).navArrangeable(lib.id, .bar) }
                case .view(let v, _): item(v.name, SavedViewNav.id(v), v.icon).navArrangeable(SavedViewNav.id(v), .bar, view: v)
                }
            }
        }
        .modifier(TabPillBackground { ClassicTabGlass() })   // ONE glass pill glides behind the tabs
        .environment(\.topBarSlide, TopBarSlide(ns: hoverNS, state: slide))
        .padding(Glass3DTokens.Space.xs)
        .frame(height: 44)
        .classicClearGlass()
        .navArrangeMenu()   // empty bar space: Show hidden…, Reset order (tabs: NavDragReorder.swift)
        .modifier(TabPillFollow(sel: nav.sel))

    }
}

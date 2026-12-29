import SwiftUI

// Settings → Home & Libraries: Your libraries (list + the selected row's options), Home (incl. taste recommendations), Posters, Movie & show
// pages; Advanced: banner navigation / refresh, other sections, caption alignment, season / episode layouts,
// descriptions, More Like This, Cast & Crew and the layout new libraries open with.

struct HomeLibrariesTab: View {
    var body: some View {
        LibrariesSettings()
        HomeCard()
        PostersCard()
        MoviePagesCard()
        SettingsAdvanced(tab: .homeLibraries) {
            HomeExtrasCard()
            PagesExtrasCard()
        }
    }
}

/// Banner style and what it shows, Continue Watching, Up Next, Recently Added.
private struct HomeCard: View {
    @AppStorage("homeResumeLayout") private var resumeLayout = "row"
    @AppStorage("showUpNextRow") private var showUpNextRow = true
    @AppStorage("classicBannerStyle") private var bannerStyle = "cinematic"
    @AppStorage(BannerSource.key) private var bannerSource = BannerSource.defaultValue
    @AppStorage("showRecent") private var showRecent = true

    var body: some View {
        PrefSection(title: "Home") {
            PrefRow(label: "Banner style", hint: "The banner at the top of Home") {
                menuPicker($bannerStyle, [("cinematic", "Cinematic"), ("panel", "Glass panel"), ("card", "Framed card")])
            }.settingsAnchor("bannerStyle")
            PrefRow(label: "Banner shows", hint: "Which titles it cycles through") { menuPicker($bannerSource, BannerSource.options) }
                .settingsAnchor("bannerSource")
            PrefRow(label: "Continue Watching", hint: "Rows scroll sideways; Grid shows all") { menuPicker($resumeLayout, [("row", "Row"), ("grid", "Grid")]) }
                .settingsAnchor("resumeLayout")
            PrefRow(label: "Watching", hint: "Next episode of each show you watch") { Toggle("Up Next", isOn: $showUpNextRow) }
                .settingsAnchor("upNext")
            PrefRow(label: "Also show", hint: "In the sidebar or top bar") { Toggle("Recently Added", isOn: $showRecent) }
                .settingsAnchor("showRecent")
            TasteSettingsRows()
        }
    }
}

/// Title / year / ratings under posters and Dim watched posters.
private struct PostersCard: View {
    @AppStorage("posterShowTitle") private var showTitle = true
    @AppStorage("posterShowYear") private var showYear = true
    @AppStorage(PosterCaption.ratingsKey) private var showRatings = true
    @AppStorage(WatchedDim.key) private var dimWatched = true

    var body: some View {
        PrefSection(title: "Posters") {
            PrefRow(label: "Show under poster") {
                HStack(spacing: Glass3DTokens.Space.m) {
                    Toggle("Title", isOn: $showTitle)
                    Toggle("Year", isOn: $showYear)
                    Toggle("Ratings", isOn: $showRatings)
                }
            }.settingsAnchor("posterLabels")
            PrefRow(label: "Watched", hint: "The ✓ shows it either way") { Toggle("Dim watched posters", isOn: $dimWatched) }
                .settingsAnchor("dimWatched")
        }
    }
}

/// Movie pages: big banner or poster and details.
private struct MoviePagesCard: View {
    @AppStorage("moviePage") private var moviePage = "banner"
    var body: some View {
        PrefSection(title: "Movie & show pages") {
            PrefRow(label: "Movie pages", hint: "Big banner fills the page with the backdrop") {
                menuPicker($moviePage, [("banner", "Big banner"), ("poster", "Poster and details")])
            }.settingsAnchor("moviePage")
        }
    }
}

/// Advanced: banner navigation and refresh, other Home sections, caption alignment.
private struct HomeExtrasCard: View {
    @AppStorage("homeLayout") private var homeLayout = "row"
    @AppStorage(Glass3DBannerNav.key) private var bannerNav = Glass3DBannerNav.defaultValue
    @AppStorage(BannerRefresh.key) private var bannerRefresh = BannerRefresh.defaultValue
    @AppStorage("posterLabelAlign") private var labelAlign = "center"
    @AppStorage("posterShowTitle") private var showTitle = true
    @AppStorage("posterShowYear") private var showYear = true
    @AppStorage(PosterCaption.ratingsKey) private var showRatings = true

    var body: some View {
        PrefSection(title: "Home extras") {
            PrefRow(label: "Banner navigation") { menuPicker($bannerNav, Glass3DBannerNav.options) }
                .settingsAnchor("bannerNav")
            PrefRow(label: "Refresh banner", hint: "Not while Cove is hidden or a video plays") { menuPicker($bannerRefresh, BannerRefresh.options) }
                .settingsAnchor("bannerRefresh")
            PrefRow(label: "Other sections", hint: "The Home rows after Continue Watching") { menuPicker($homeLayout, [("row", "Rows"), ("grid", "Grid")]) }
                .settingsAnchor("homeLayout")
            PrefRow(label: "Caption alignment", hint: "Title, year and ratings under posters") { menuPicker($labelAlign, [("center", "Centered"), ("left", "Left")]) }
                .disabled(!showTitle && !showYear && !showRatings).settingsAnchor("labelAlign")
        }
    }
}

/// Advanced: season / episode layout and descriptions (TV), More Like This, Cast & Crew, new libraries.
private struct PagesExtrasCard: View {
    @EnvironmentObject var emby: Emby
    @AppStorage("seasonLayoutTV") private var seasonLayout = "row"
    @AppStorage("episodeLayoutTV") private var epLayout = "row"
    @AppStorage("showEpisodeDescription") private var showEpDesc = true
    @AppStorage("similarLayout") private var similarLayout = "row"
    @AppStorage("castSize") private var castSize = "normal"
    @AppStorage("defaultLibraryLayout") private var defaultLayout = "grid"

    var body: some View {
        PrefSection(title: "Pages") {
            PrefRow(label: "Season layout", hint: "TV shows") {
                menuPicker($seasonLayout, [("row", "Row"), ("grid", "Grid"), ("deck", "Cards")])
            }.settingsAnchor("seasonLayout")
            PrefRow(label: "Episode layout", hint: "TV shows") {
                VStack(alignment: .trailing, spacing: Glass3DTokens.Space.s) {
                    menuPicker($epLayout, [("row", "Row"), ("grid", "Grid"), ("list", "List")])
                    Toggle("Show episode descriptions", isOn: $showEpDesc)
                }
            }.settingsAnchor("episodeLayout")
            PrefRow(label: "More Like This", hint: "You can also switch it on the page") {
                menuPicker($similarLayout, [("row", "Row"), ("grid", "Grid"), ("list", "List")])
            }.settingsAnchor("similarLayout")
            PrefRow(label: "Cast & Crew", hint: "Large shows bigger photos") { menuPicker($castSize, [("normal", "Normal"), ("large", "Large")]) }
                .settingsAnchor("castSize")
            PrefRow(label: "New libraries open as") {
                HStack(spacing: Glass3DTokens.Space.m) {
                    menuPicker($defaultLayout, [("grid", "Grid"), ("list", "List")])
                    Button("Apply to All") {
                        for lib in emby.libs { LibraryDefaults(id: lib.id).set("layout", defaultLayout) }
                    }
                }
            }.settingsAnchor("defaultLayout")
        }
    }
}

// MARK: - Your libraries

struct LibrariesSettings: View {
    @EnvironmentObject var emby: Emby
    @AppStorage("defaultLibraryLayout") private var defaultLayout = "grid"
    @AppStorage("showFavorites") private var showFavorites = true
    @AppStorage("showNowPlaying") private var showNowPlaying = true
    @AppStorage("favoritesLayout") private var favLayout = "row"
    @ObservedObject private var navStore = NavOrderStore.shared   // per-server order (NavOrderStore)
    private var navOrder: String { navStore.order(server: emby.server, libIds: emby.libs.map(\.id)) }
    @State private var tick = 0   // redraw after writing per-library defaults

    func bind(_ lib: LibPref, _ k: String, _ def: String) -> Binding<String> {
        let d = LibraryDefaults(id: lib.id)
        return Binding(get: { _ = tick; return d.get(k, def) }, set: { d.set(k, $0); tick += 1 })
    }

    var body: some View {
        PrefSection(title: "Your libraries", anchor: "libraries") {
            PrefRow {
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                    libraryTable
                    if let note = SavedViewOrder.hiddenNote(savedViews.views, libs: emby.libs, server: emby.server) {
                        Text(note).coveFont(size: 11).foregroundColor(Glass3DTokens.Grey.secondary)
                    }
                    Text("Drag ≡ to reorder. Click a row to change its options below.")
                        .coveFont(size: 11).foregroundColor(Glass3DTokens.Grey.secondary)
                }
            }
        }
        if selectedLib == Self.favoritesId {
            PrefSection(title: "Favorites") {
                PrefRow(label: "View", hint: "How Favorites shows its items") { menuPicker($favLayout, [("row", "Row"), ("grid", "Grid"), ("list", "List")]) }
            }
        } else if let id = selectedLib.flatMap(SavedViewNav.viewId), let v = savedViews.view(id) {
            viewOptions(v)
        } else if selectedLib == NavOrder.discover {
            discoverOptions()
        } else if selectedLib == NavOrder.nowPlaying {
            PrefSection(title: ActivitySection.title) { PrefNote("Activity shows what is playing on your server right now, plus your stats and history. Move it with its ≡ handle.") }
        } else if let i = emby.libs.firstIndex(where: { $0.id == selectedLib }) ?? (emby.libs.isEmpty ? nil : 0) {
            libraryOptions(i, emby.libs[i])
        }
    }

    // MARK: Library table

    @State private var selectedLib: String?
    /// Table selection for the Favorites line (not a server library).
    static let favoritesId = NavOrder.favorites
    @AppStorage("accent") private var accentName = "red"
    var blue: Color { Theme.accent(accentName) }

    func kindIcon(_ lib: LibPref) -> String {
        switch lib.kind {
        case "movies": return "film"
        case "tvshows": return "tv"
        case "boxsets": return "square.stack"
        case "music": return "music.note"
        default: return "folder"
        }
    }

    /// Library | Sidebar | Home, one line per library; drag rows to reorder.
    var libraryTable: some View {
        let sel = selectedLib ?? emby.libs.first?.id
        return VStack(spacing: 0) {
            HStack {
                Text("Library").frame(maxWidth: .infinity, alignment: .leading)
                Text("Sidebar").frame(width: 70)
                Text("Home").frame(width: 60)
            }
            .coveFont(size: 10, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
            .padding(.horizontal, Glass3DTokens.Space.m).padding(.vertical, Glass3DTokens.Space.s)
            Divider()
            // A plain stack, not a List: the List's table view (NSTableView) took the drag over for its own row
            // dragging and cancelled ours, so rows never moved (owner)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(tableRows, id: \.self) { id in
                        Group {
                            if NavOrder.sections.contains(id) { sectionLine(id, on: sel == id) }
                            else if let i = emby.libs.firstIndex(where: { $0.id == id }) { libraryLine(i, on: sel == id) }
                            else if let v = SavedViewNav.viewId(id).flatMap({ savedViews.view($0) }) { viewLine(v, on: sel == id) }
                        }
                        .zIndex(dragId == id ? 1 : 0)
                    }
                }
                .padding(.horizontal, Glass3DTokens.Space.xs).padding(.vertical, Glass3DTokens.Space.xs)
            }
            .scrollDisabled(tableRows.count <= 7 || dragId != nil)
            .scrollIndicators(tableRows.count > 7 ? .visible : .hidden)
            .frame(height: CGFloat(min(tableRows.count, 7)) * 32 + 8)
        }
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field).fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field).stroke(Color.white.opacity(0.1)))
    }

    /// Every row in the stored order, including views that belong to another server or have no library here.
    var allRows: [String] {
        SavedViewOrder.rows(navOrder, libIds: emby.libs.map(\.id), views: savedViews.views, libs: emby.libs, server: emby.server)
    }

    /// Table order: the libraries and this server's saved views, with Favorites and Now Playing at their saved places.
    /// Views for other servers (or with no matching library) aren't listed; a note under the table counts them.
    var tableRows: [String] {
        SavedViewOrder.visibleRows(allRows, views: savedViews.views, libs: emby.libs, server: emby.server)
    }

    @ObservedObject private var savedViews = SavedViewStore.shared

    /// A saved view: its icon, name and a small "View" mark. Sidebar = its tab, Home = a Home row. A view listed here always has a
    /// library on this server (others are filtered out by `tableRows`); `here` stays as a guard.
    func viewLine(_ v: SavedView, on: Bool) -> some View {
        let here = SavedViewMatch.library(for: v, libs: emby.libs, server: emby.server) != nil
        let sidebar = Binding(get: { v.sidebar }, set: { savedViews.set(v.id, sidebar: $0) })
        let home = Binding(get: { v.onHome }, set: { savedViews.set(v.id, onHome: $0) })
        return HStack {
            dragHandle(SavedViewNav.id(v), on: on)
            Image(systemName: v.icon).foregroundColor(on ? .white : blue).frame(width: 20)
            Text(v.name).foregroundColor(here && v.sidebar ? .primary : .secondary).lineLimit(1)
            Text("View").coveFont(size: 10, weight: .semibold).foregroundColor(on ? .white : Glass3DTokens.Grey.secondary)
                .padding(.horizontal, Glass3DTokens.Space.xs)
                .overlay(Capsule().stroke(on ? Color.white.opacity(0.6) : Glass3DTokens.Grey.secondary.opacity(0.5), lineWidth: 0.5))
                .tip(here ? "Saved view of \(v.libraryName)" : "Saved view: no matching library on this server")
            Spacer()
            Toggle("", isOn: sidebar).labelsHidden().disabled(!here).frame(width: 70)
            Toggle("", isOn: home).labelsHidden().disabled(!here).frame(width: 60)
        }
        .opacity(here ? 1 : 0.5)
        .padding(.horizontal, Glass3DTokens.Space.s).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.thumb).fill(on ? blue.opacity(0.85) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { selectedLib = SavedViewNav.id(v) }.handCursor()
    }

    /// Options for a saved view picked in the table: what it is, and the view's own Edit… / Delete….
    func viewOptions(_ v: SavedView) -> some View {
        PrefSection(title: v.name) {
            PrefRow(label: "Library") { Text(v.libraryName).foregroundColor(Glass3DTokens.Grey.secondary) }
            PrefRow(label: "Server") {
                Text(v.onlyServer.map { URL(string: $0)?.host ?? $0 } ?? "Every server").foregroundColor(Glass3DTokens.Grey.secondary)
            }
            PrefRow(label: "View") {
                HStack(spacing: Glass3DTokens.Space.m) {
                    Button("Edit\u{2026}") { SavedViewWindows.edit(v, server: emby.server) }.buttonStyle(GlassButtonStyle(.secondary))
                    Button("Delete\u{2026}") { SavedViewWindows.delete(v) }.buttonStyle(GlassButtonStyle(.secondary))
                }
            }
            PrefNote("Edit changes its name, icon, filters and Only on this server.")
        }
    }

    func libraryLine(_ i: Int, on: Bool) -> some View {
        let lib = emby.libs[i]
        return HStack {
            dragHandle(lib.id, on: on)
            Image(systemName: kindIcon(lib)).foregroundColor(on ? .white : blue).frame(width: 20)
            Text(lib.title).foregroundColor(lib.visible ? .primary : .secondary).lineLimit(1)
            Spacer()
            Toggle("", isOn: $emby.libs[i].visible).labelsHidden().frame(width: 70)
            Toggle("", isOn: $emby.libs[i].onHome).labelsHidden().disabled(!lib.visible).frame(width: 60)
        }
        .padding(.horizontal, Glass3DTokens.Space.s).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.thumb).fill(on ? blue.opacity(0.85) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { selectedLib = lib.id }.handCursor()
    }

    /// Favorites or Now Playing: not server libraries, so the Sidebar box is the section's show switch
    /// and there is no Home row.
    func sectionLine(_ id: String, on: Bool) -> some View {
        let fav = id == NavOrder.favorites, disc = id == NavOrder.discover
        let shown = disc ? discoverShown : fav ? $showFavorites : $showNowPlaying
        let icon = disc ? DiscoverSection.icon : fav ? "heart" : ActivitySection.icon
        let title = disc ? discoverSection.title(server: emby.server) : fav ? "Favorites" : ActivitySection.title
        return HStack {
            dragHandle(id, on: on)
            Image(systemName: icon).foregroundColor(on ? .white : blue).frame(width: 20)
            Text(title).foregroundColor(shown.wrappedValue ? .primary : .secondary).lineLimit(1)
            Spacer()
            Toggle("", isOn: shown).labelsHidden().frame(width: 70)
            Color.clear.frame(width: 60, height: 1)
        }
        .padding(.horizontal, Glass3DTokens.Space.s).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.thumb).fill(on ? blue.opacity(0.85) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { selectedLib = id }.handCursor()
    }

    @ObservedObject private var discoverSection = DiscoverSectionStore.shared   // Discover's name / shown, per server
    /// Discover's Sidebar box: shows or hides the section on this server.
    var discoverShown: Binding<Bool> {
        Binding(get: { discoverSection.shown(server: emby.server) }, set: { discoverSection.setShown($0, server: emby.server) })
    }

    /// Options for Discover picked in the table: its name (blank = Discover).
    func discoverOptions() -> some View {
        PrefSection(title: discoverSection.title(server: emby.server)) {
            PrefRow(label: "Name") {
                TextField(DiscoverSection.defaultTitle, text: Binding(get: { discoverSection.rawTitle(server: emby.server) },
                                                                      set: { discoverSection.setTitle($0, server: emby.server) }))
                    .textFieldStyle(.roundedBorder).frame(width: 220)
            }
            PrefNote("Suggestions from what you watch on this server. Kept for each server.")
        }
    }

    @State private var dragId: String?
    @State private var dragFrom = 0

    /// ≡ handle: drag it up or down and the row moves one place for every row height passed.
    /// (List's onMove and drag-and-drop never started a drag in this table on macOS.)
    func dragHandle(_ id: String, on: Bool) -> some View {
        Image(systemName: "line.3.horizontal")
            .coveFont(size: 12, weight: .semibold)
            .foregroundColor(on || dragId == id ? .white : .secondary)
            .frame(width: 18, height: 28).contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.openHand.push() } else { NSCursor.pop() } }
            .highPriorityGesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { v in
                    let rows = tableRows
                    if dragId == nil {
                        dragId = id; selectedLib = id
                        dragFrom = rows.firstIndex(of: id) ?? 0
                    }
                    let target = min(max(dragFrom + Int((v.translation.height / 32).rounded()), 0), rows.count - 1)
                    if let d = dragId, let cur = rows.firstIndex(of: d), cur != target {
                        var r = rows
                        r.move(fromOffsets: [cur], toOffset: target > cur ? target + 1 : target)
                        withAnimation(Glass3DTokens.Motion.fast) { applyOrder(r) }
                    }
                }
                .onEnded { _ in dragId = nil })
            .tip("Drag to reorder")
    }

    /// Splits a table order back into the library order and the sections' places.
    func applyOrder(_ rows: [String]) {
        // hidden views keep their stored places around the reordered visible rows
        navStore.save(SavedViewOrder.merge(rows, into: allRows).joined(separator: ","), server: emby.server)
        let byId = Dictionary(emby.libs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        emby.libs = rows.compactMap { byId[$0] }
    }

    /// Options for the library picked in the table.
    func libraryOptions(_ i: Int, _ lib: LibPref) -> some View {
        PrefSection(title: lib.title, anchor: "libraryOptions") {
            PrefRow(label: "Name") {
                TextField(lib.name, text: $emby.libs[i].title).textFieldStyle(.roundedBorder).frame(width: 220)
            }
            PrefRow(label: "View") { menuPicker(bind(lib, "layout", defaultLayout), [("grid", "Grid"), ("list", "List")]) }
            PrefRow(label: "Sort by") {
                menuPicker(bind(lib, "sort", "name"),
                           [("name", "Name"), ("latest", "Recently Added"), ("release", "Release Date"), ("top", "Rating")])
            }
            PrefRow(label: "Show") {
                menuPicker(bind(lib, "watch", "all"), [("all", "All"), ("unwatched", "Unwatched"), ("watched", "Watched")])
            }
            PrefRow(label: "Home row shows") {
                menuPicker($emby.libs[i].style, [("latest", "Latest"), ("top", "Top Rated"), ("random", "Random"), ("az", "A–Z")])
            }.disabled(!lib.onHome || !lib.visible)
        }
    }

    func labeled<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: Glass3DTokens.Space.s) { Text(t).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1).fixedSize(); c() }.fixedSize()
    }
}

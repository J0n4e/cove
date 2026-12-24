import IOKit.pwr_mgt
import SwiftUI
import AVKit

let classicAlphaLetters: [String] = ["#"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map { String($0) }

// MARK: - Library page (header, tabs, sort, filter; choices are remembered per library)

struct ClassicLibraryView: View {
    @EnvironmentObject var emby: Emby
    @Environment(\.appBG) var bg
    let lib: LibPref
    @StateObject private var model: LibraryModel
    /// Bumped by the root when the library already shown is clicked again: reload it from the server.
    var refresh = 0
    /// The page-title icon follows Settings → General → Toolbar style
    @AppStorage(ToolbarStyle.key) private var toolbarStyle = ToolbarStyle.defaultValue.rawValue

    /// A saved view shown on this library (its tab in the top bar), nil = the library itself.
    let savedView: SavedView?
    @ObservedObject private var views = SavedViewStore.shared

    init(lib: LibPref, view: SavedView? = nil, refresh: Int = 0) {
        self.lib = lib
        self.savedView = view
        _model = StateObject(wrappedValue: LibraryModel(lib: lib, view: view))
        self.refresh = refresh
    }

    /// The page title: the view's name and icon, or the library's.
    var pageTitle: String { model.view?.name ?? lib.title }
    var pageIcon: String { model.view?.icon ?? ClassicPageTitle.icon(lib.kind, name: lib.name, style: ToolbarStyle(raw: toolbarStyle)) }
    var countLine: String {
        model.view == nil ? Glass3DTokens.itemCount(model.visibleCount) : lib.title + " \u{00B7} " + Glass3DTokens.itemCount(model.visibleCount)
    }

    var body: some View {
        Group {
            if model.tab != 2 && model.layout != "list" && !model.visibleItems.isEmpty {
                // The posters: AppKit grid (see PosterGrid), which owns the scrolling; the header scrolls with them.
                // While there are none yet (loading, an error, an empty library) the page below shows why.
                GeometryReader { g in
                    PosterGrid(emby: emby, items: model.visibleItems,
                               header: AnyView(header.padding(.leading, Glass3DTokens.Space.pageWide).padding(.trailing, 92).padding(.top, 24)),
                               footer: model.loading ? AnyView(Spinner())
                                   : model.loadFailed ? AnyView(loadFailed) : nil,
                               topInset: g.safeAreaInsets.top, willShow: { i in
                        model.cellWillShow(i)
                    }, open: { ClassicNavState.shared.open($0) })
                    .ignoresSafeArea(edges: .top)   // runs up under the see-through top bar, as the ScrollView did
                    .modifier(ClassicGridTopFade())   // the AppKit grid: soft fade under the bar
                }
            } else {
                ScrollView {
                    VStack(spacing: Glass3DTokens.Space.xl) {
                        header
                        if model.tab == 2 { genreGrid } else { grid }
                    }.padding(.leading, Glass3DTokens.Space.pageWide).padding(.trailing, 92).padding(.vertical, 24)   // room for the A–Z bar
                }
                .classicScrollBars()   // thin overlay bars, only while scrolling
            }
        }
        .background(bg)
        .overlay(alignment: .trailing) {
            if model.tab != 2 {
                // Fits the window height: every other letter when they don't all fit
                GeometryReader { g in
                    alphaBar(AlphaBar.thin(classicAlphaLetters, slots: AlphaBar.slots(height: g.size.height - 40)))
                        .frame(width: g.size.width, height: g.size.height, alignment: .trailing)
                }
            }
        }
        .task(id: model.key) { model.bind(emby); await model.load(reset: true) }
        .onDisappear { model.cancel() }
        .onChange(of: refresh) { model.reload() }
        .task { model.bind(emby); await model.loadGenres() }
        .onChange(of: model.savedKey) { model.save() }
        // Edit… / Rename… on the view's tab: the open page follows
        .onChange(of: views.views) { _, all in
            if let cur = model.view, let n = all.first(where: { $0.id == cur.id }), n != cur { model.viewEdited(n) }
        }
    }

    func alphaBar(_ letters: [String]) -> some View {
        // A slim frosted capsule on the right edge; a glass pill marks the chosen / hovered letter
        ClassicAlphaIndex(letters: letters, active: model.letter) { l, dragged in
            model.letter = AlphaIndex.commit(current: model.letter, picked: l, dragged: dragged)
        }
        .padding(.trailing, Glass3DTokens.Space.page)
    }

    var header: some View {
        VStack(spacing: Glass3DTokens.Space.l) {
            ZStack {
                // Title on the grid's leading edge, the count as small grey text under it
                HStack {
                    VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                        ClassicPageTitle(text: pageTitle, icon: pageIcon)
                        Text(countLine)
                            .cvFont(Glass3DTokens.Text.meta, weight: .medium).foregroundColor(Glass3DTokens.Grey.secondary)
                    }
                    Spacer()
                    LibraryFindField(lib: lib)   // admins: Find to edit… (Edit metadata)
                    ItemAdminLibraryButton(lib: lib)   // admins: ⋯ Items without poster / backdrop
                }
                // Shared with the Now Playing page (Glass3DSegmentTabs), so both stay identical
                Glass3DSegmentTabs(titles: [lib.title, "Collections", "Genres", "Favorites"], selection: $model.tab)
            }
            if model.tab != 2 { controls }
        }
    }

    /// A button's icon and name in the top bar's glossy lettering.
    func glossyLabel(_ title: String, _ icon: String) -> some View {
        Label { Text3D(text: title, size: 16, weight: .semibold) } icon: { Text3D(image: Image(systemName: icon), size: 17) }
    }

    var controls: some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            Button { Task { await model.playFirst() } } label: {
                glossyLabel("Play", "play.fill").classicGlassPill(size: 44, iconOnly: false)
            }.buttonStyle(HoverButton())
            Button { Task { await model.shuffle() } } label: {
                glossyLabel("Shuffle", "shuffle").classicGlassPill(size: 44, iconOnly: false)
            }.buttonStyle(HoverButton())
            // Sort, filter and More open the glass list (not the macOS menu)
            GlassListButton(list: {
                let sorts = [("latest", "Recently Added"), ("name", "Name"), ("release", "Release Date"), ("top", "Rating")]
                let opts = ["Sort by"] + sorts.map(\.1) + ["Order", "Ascending", "Descending"]
                var ck: Set<Int> = [model.desc ? 7 : 6]
                if let i = sorts.firstIndex(where: { $0.0 == model.sort }) { ck.insert(i + 1) }
                return (opts, ck, [0, 5], { i in
                    if (1...4).contains(i) { model.pickSort(sorts[i - 1].0) } else if i == 6 { model.desc = false } else if i == 7 { model.desc = true }
                })
            }) {
                glossyLabel(Glass3DTokens.sortLabel(field: model.sortLabel, ascending: !model.desc), "arrow.up.arrow.down").classicGlassPill(size: 44, iconOnly: false)
            }.helpLabel("Sort")
            GlassListButton(list: { filterList }) {
                Label("Filter", systemImage: model.filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .classicGlassPill(size: 44)
            }.helpLabel("Filter")
            if !model.genre.isEmpty {
                Button { model.genre = "" } label: { glossyLabel(model.genre, "xmark").classicGlassPill(size: 44, iconOnly: false) }
                    .buttonStyle(HoverButton()).helpLabel("Clear genre")
            }
            if model.addedDays > 0 {
                Button { model.addedDays = 0 } label: { glossyLabel(AddedWithin.chipText(model.addedDays), "xmark").classicGlassPill(size: 44, iconOnly: false) }
                    .buttonStyle(HoverButton()).helpLabel("Clear the Added filter")
            }
            layoutToggle
            GlassListButton(list: {
                let opts = (model.canGroup ? ["Group by Collection"] : []) + ["Refresh", "Save as view\u{2026}"]
                return (opts, model.canGroup && model.groupCol ? [0] : [], [], { i in
                    let j = model.canGroup ? i - 1 : i
                    if j < 0 { model.groupCol.toggle() } else if j == 0 { model.reload() } else { saveAsView() }
                })
            }) {
                MoreGlyph().classicGlassPill(size: 44)
            }.helpLabel("More")
            // A saved view whose filters were changed here: keep them in the view, or go back to the saved ones
            if model.viewChanged {
                Button { model.updateView(views) } label: { glossyLabel("Update view", "checkmark").classicGlassPill(size: 44, iconOnly: false) }
                    .buttonStyle(HoverButton()).helpLabel("Save these filters and sort in the view")
                Button { model.revertView() } label: { glossyLabel("Revert", "arrow.uturn.backward").classicGlassPill(size: 44, iconOnly: false) }
                    .buttonStyle(HoverButton()).helpLabel("Back to the view's saved filters and sort")
            }
        }
    }

    /// Library ⋮ → Save as view…: opens the new view's tab once saved.
    func saveAsView() {
        SavedViewWindows.create(lib: lib, filters: model.filters, server: emby.server) { v in
            ClassicNavState.shared.sel = SavedViewNav.id(v)
        }
    }

    /// The Filter list: Status, Added (in the last N days) and Genre sections.
    var filterList: (options: [String], checked: Set<Int>, headers: Set<Int>, pick: (Int) -> Void) {
        var opts: [String] = [], ck: Set<Int> = [], heads: Set<Int> = []
        var acts: [Int: () -> Void] = [:]
        func head(_ t: String) { heads.insert(opts.count); opts.append(t) }
        func row(_ t: String, _ on: Bool, _ a: @escaping () -> Void) {
            if on { ck.insert(opts.count) }
            acts[opts.count] = a; opts.append(t)
        }
        let m = model
        head("Status")
        for (k, t) in [("all", "All"), ("unwatched", "Unwatched"), ("watched", "Watched")] { row(t, m.watch == k) { m.watch = k } }
        head("Added")
        for d in AddedWithin.presets { row(AddedWithin.title(d), m.addedDays == d) { m.addedDays = d } }
        if !AddedWithin.presets.contains(m.addedDays) { row(AddedWithin.title(m.addedDays), true) {} }
        row("Custom\u{2026}", false) { SavedViewWindows.customDays(current: m.addedDays) { m.addedDays = $0 } }
        head("Genre")
        row("All Genres", m.genre.isEmpty) { m.genre = "" }
        for g in m.genres { row(g, m.genre == g) { m.genre = g } }
        let table = acts
        return (opts, ck, heads, { i in table[i]?() })
    }

    var grid: some View {
        VStack(spacing: Glass3DTokens.Space.xl) {
            if model.layout == "list" {
                LazyVStack(spacing: Glass3DTokens.Space.s) {
                    ForEach(model.visibleItems) { it in
                        Glass3DListRow(item: it).onAppear {   // v1.18.6: the poster badges, no hover buttons
                            model.listRowAppeared(it.id)
                        }
                    }
                }
            }   // grid: PosterGrid, see body
            if model.loading {
                // Page loading: poster-shaped blocks for the grid, row blocks for the list
                SkeletonShimmer(layout: model.layout == "list" ? .rows : .posters, rows: model.layout == "list" ? 3 : 12).skeletonCrossfade()
                    .padding(.vertical, Glass3DTokens.Space.xl)
            }
            else if model.loadFailed {
                if model.items.isEmpty { ErrorStateView(message: emby.lastFailure ?? "Couldn't load this library.") { model.reload() } }
                else { loadFailed }
            }
            else if model.opening { EmptyView() }   // a moment, until the saved list is read
            else if model.visibleItems.isEmpty { EmptyState(symbol: "tray", title: "Nothing here.").padding(.vertical, Glass3DTokens.Space.m) }
        }
    }

    /// The next page, or the refresh of the list shown, failed
    var loadFailed: some View {
        LoadMoreFailedView(text: model.stale ? "Couldn't refresh this list." : "Couldn't load more.") { model.retry() }
    }

    var layoutToggle: some View {
        HStack(spacing: 0) {
            ForEach([("grid", "square.grid.2x2"), ("list", "list.bullet")], id: \.0) { m in
                Button { model.layout = m.0 } label: {
                    // Glossy icon, as the top bar's lettering
                    Text3D(image: Image(systemName: m.1), size: 15)
                        .opacity(model.layout == m.0 ? 1 : 0.6)
                        .frame(width: 36, height: 36)
                        .classicSelectedPill(model.layout == m.0)
                        .modifier(SectionHoverGlow(on: !(model.layout == m.0)))   // accent glow on hover, as the top bar
                        .clipShape(Capsule())
                        .contentShape(Rectangle())
                }.buttonStyle(.plainHand).helpLabel(m.0 == "grid" ? "Grid view" : "List view")
            }
        }.padding(Glass3DTokens.Space.xs).frame(height: 44).classicClearGlass()
    }

    var genreGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: Glass3DTokens.Space.m)], spacing: Glass3DTokens.Space.m) {
            ForEach(model.genres, id: \.self) { g in
                Button { model.genre = g; model.tab = 0 } label: {
                    // Glass tiles, as the buttons
                    Text(g).cvFont(13, weight: .bold).foregroundColor(.white).frame(maxWidth: .infinity, minHeight: 70)
                        .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.panel, style: .continuous).fill(Color.black.opacity(0.3)))
                        .background(ClassicGlassBacking(shape: RoundedRectangle(cornerRadius: Glass3DTokens.Radius.panel, style: .continuous)))
                        .contentShape(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.panel))
                }.buttonStyle(HoverButton())
            }
        }
    }
}

/// The Classic A–Z index: a slim frosted-glass capsule (material + 1 pt specular border, brighter on hover) with the
/// letters. A bright glass pill sits behind the chosen letter, and follows the pointer while it hovers or drags
/// (scrubbing) on a spring (instant with Reduce Motion). Click picks a letter (again: show all), a drag picks the
/// letter where it ends. Each letter's hit area is the whole capsule width.
struct ClassicAlphaIndex: View {
    let letters: [String]
    let active: String
    /// (letter, picked by a drag)
    let pick: (String, Bool) -> Void
    @State private var hover: String?
    @State private var inside = false
    @State private var dragged = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private typealias T = Glass3DTokens.AZIndex
    private static let space = "classicAlphaIndex"

    var body: some View {
        let lit = AlphaIndex.highlighted(active: active, hover: hover, letters: letters)
        VStack(spacing: 0) {
            ForEach(letters, id: \.self) { l in
                Text(l).cvFont(T.letterSize, weight: .bold)
                    .foregroundColor(l == lit ? .white : .white.opacity(T.letterOpacity))
                    .frame(width: T.width, height: AlphaBar.rowHeight)
                    .contentShape(Rectangle())   // the whole capsule width
                    .accessibilityElement()
                    .accessibilityLabel(active == l ? "Show all" : l == "#" ? "Titles starting with a number" : "Jump to \(l)")
                    .accessibilityAddTraits(active == l ? [.isButton, .isSelected] : [.isButton])
                    .accessibilityAction { pick(l, false) }
            }
        }
        .background(alignment: .top) {
            if let lit, let y = AlphaIndex.indicatorY(lit, letters: letters, rowHeight: AlphaBar.rowHeight, size: T.indicator) {
                indicator.offset(y: y)
                    .animation(Glass3DTokens.Motion.resolved(T.glide, reduceMotion: reduceMotion), value: lit)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) { preview }
        .contentShape(Rectangle())
        .coordinateSpace(name: Self.space)
        .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
            switch phase {
            case .active(let p): hover = AlphaIndex.letter(atY: p.y, letters: letters, rowHeight: AlphaBar.rowHeight)
            case .ended: if !dragged { hover = nil }
            }
        }
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { v in
                if abs(v.translation.height) > AlphaBar.rowHeight / 2 { dragged = true }
                hover = AlphaIndex.letter(atY: v.location.y, letters: letters, rowHeight: AlphaBar.rowHeight)
            }
            .onEnded { v in
                if let l = AlphaIndex.letter(atY: v.location.y, letters: letters, rowHeight: AlphaBar.rowHeight) { pick(l, dragged) }
                dragged = false
                if !inside { hover = nil }
            })
        .padding(.vertical, Glass3DTokens.Space.s)
        .background(capsule)
        .onHover { h in
            withAnimation(Glass3DTokens.Motion.resolved(T.hover, reduceMotion: reduceMotion)) { inside = h }
            if h { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
    }

    /// The frosted capsule: material, a light fill that brightens on hover, and the 1 pt specular border.
    private var capsule: some View {
        Capsule()
            .fill(Color.white.opacity(inside ? T.hoverFill : T.restFill))
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(T.rimTop), .white.opacity(T.rimBottom)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: T.rimWidth))
            .allowsHitTesting(false)
    }

    /// The bright glass pill behind the active / hovered letter: glass, a brighter fill and a specular rim.
    private var indicator: some View {
        Circle()
            .fill(Color.white.opacity(T.indicatorFill))
            .background(.thinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(LinearGradient(colors: [.white.opacity(T.indicatorRimTop), .white.opacity(T.indicatorRimBottom)],
                                                          startPoint: .top, endPoint: .bottom), lineWidth: T.rimWidth))
            .frame(width: T.indicator, height: T.indicator)
    }

    /// While the pointer is on a letter: a large preview of it beside the capsule, in the teardrop pointing at it.
    @ViewBuilder private var preview: some View {
        if let h = hover, let i = letters.firstIndex(of: h) {
            Text(h).cvFont(19, weight: .heavy).foregroundColor(.black.opacity(0.85))
                .frame(width: 34, height: 36)
                .offset(x: 7, y: -15)
                .padding(.trailing, Glass3DTokens.Space.s)
                .background(TeardropGlass().rotationEffect(.degrees(45), anchor: .trailing))
                .fixedSize()
                .offset(x: -44, y: AlphaBar.rowHeight * CGFloat(i) - 6)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}

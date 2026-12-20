import Foundation

// Arranging the top bar and the sidebar right in the main window: drag a tab or row to reorder it, drag a top-bar tab
// down out of the bar to hide it, right-click for Move left/right (up/down), Hide, Show hidden… and Reset order.
// Nothing new is stored: every change goes through the SAME prefs Settings → Home & Libraries → Your libraries uses
// (NavOrderStore's per-server order + Emby.libs' order and Sidebar boxes, showFavorites / showNowPlaying,
// DiscoverSectionStore, SavedViewStore's Sidebar box), so the Settings list and the bars always agree.
//
// `NavArrange` holds the pure decisions (tested in Tests/NavDragReorderTests.swift); `NavArranger` applies them.

enum NavArrange {
    /// Stored row id (Settings' list) → navigation id (`ClassicNavState.sel`).
    static func navId(_ row: String) -> String {
        switch row {
        case NavOrder.favorites: return "favorites"
        case NavOrder.nowPlaying: return "nowplaying"
        case NavOrder.discover: return DiscoverSection.navId
        default: return row
        }
    }

    /// Navigation id → stored row id.
    static func rowId(_ nav: String) -> String {
        switch nav {
        case "favorites": return NavOrder.favorites
        case "nowplaying": return NavOrder.nowPlaying
        case DiscoverSection.navId: return NavOrder.discover
        default: return nav
        }
    }

    /// `ids` with `id` moved to `target` (clamped). Unknown id: unchanged.
    static func moved(_ ids: [String], _ id: String, to target: Int) -> [String] {
        guard let from = ids.firstIndex(of: id), !ids.isEmpty else { return ids }
        let t = min(max(target, 0), ids.count - 1)
        guard t != from else { return ids }
        var r = ids
        r.remove(at: from)
        r.insert(id, at: t)
        return r
    }

    /// The rows the bar / sidebar shows (Home excluded), in order: the merged entries minus hidden sections and
    /// libraries whose Sidebar box is off (views with the box off are already left out of the entries).
    static func shownRows(_ entries: [NavEntry], hiddenSections: Set<String>) -> [String] {
        entries.compactMap { e in
            switch e {
            case .section(let id): return hiddenSections.contains(id) ? nil : id
            case .library(let lib): return lib.visible ? lib.id : nil
            case .view(let v, _): return SavedViewNav.id(v)
            }
        }
    }

    /// The order string and the library order for a full row list (libraries follow the rows; NavOrder.rows takes
    /// the libraries' order from Emby.libs and anchors the sections/views with the string).
    static func apply(_ rows: [String], libs: [LibPref]) -> (order: String, libs: [LibPref]) {
        let byId = Dictionary(libs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = rows.compactMap { byId[$0] }
        out += libs.filter { !rows.contains($0.id) }
        return (rows.joined(separator: ","), out)
    }

    /// Never hide the last item shown (Home always stays, but the bar must keep a section to arrange).
    static func canHide(_ id: String, shown: [String]) -> Bool { shown.contains(id) && shown.count > 1 }

    /// The selection after hiding `id`: unchanged unless it is the hidden one; then the next shown item, else the
    /// previous, else Home.
    static func selection(afterHiding id: String, sel: String, shown: [String]) -> String {
        guard navId(id) == sel, let i = shown.firstIndex(of: id) else { return sel }
        if i + 1 < shown.count { return navId(shown[i + 1]) }
        if i > 0 { return navId(shown[i - 1]) }
        return "home"
    }

    /// Reset order: the libraries in the server's own order (ones the server didn't list keep their place at the end).
    static func defaultLibs(_ libs: [LibPref], serverOrder: [String]) -> [LibPref] {
        guard !serverOrder.isEmpty else { return libs }
        let known = libs.filter { serverOrder.contains($0.id) }
            .sorted { (serverOrder.firstIndex(of: $0.id) ?? 0) < (serverOrder.firstIndex(of: $1.id) ?? 0) }
        return known + libs.filter { !serverOrder.contains($0.id) }
    }

    /// The default order string: empty = Discover and Favorites after Home, libraries, Activity last (NavOrder.rows).
    static let defaultOrder = ""

    // MARK: Sidebar sections (fixed headers; items only move inside their own section)

    /// Section of each shown row: 0 = above MY MEDIA (the leading sections of `entries`), 1 = MY MEDIA.
    static func groups(entries: [String], shown: [String]) -> [String: Int] {
        let top = Set(entries.prefix { NavOrder.sections.contains($0) })
        return Dictionary(shown.map { ($0, top.contains($0) ? 0 : 1) }, uniquingKeysWith: { a, _ in a })
    }

    /// Moves a sidebar row within its section. `entries` = the sidebar's full entry ids (incl. hidden ones). Returns
    /// the new shown order, or nil when no place in its section keeps every row in its section.
    static func sidebarMoved(entries: [String], shown: [String], _ id: String, to target: Int) -> [String]? {
        let g = groups(entries: entries, shown: shown)
        guard let mine = g[id], let from = shown.firstIndex(of: id) else { return nil }
        let same = shown.indices.filter { g[shown[$0]] == mine }
        guard let lo = same.first, let hi = same.last else { return nil }
        let t = min(max(target, lo), hi)
        for c in candidates(lo: lo, hi: hi, target: t, from: from) {
            if c == from { return shown }
            let s = moved(shown, id, to: c)
            if groups(entries: SavedViewOrder.merge(s, into: entries), shown: s) == g { return s }
        }
        return nil
    }

    /// Places lo...hi nearest the target first (ties: nearest the start).
    static func candidates(lo: Int, hi: Int, target: Int, from: Int) -> [Int] {
        func key(_ c: Int) -> (Int, Int) {
            let toTarget: Int = abs(c - target)
            let toFrom: Int = abs(c - from)
            return (toTarget, toFrom)
        }
        return Array(lo...hi).sorted { (a: Int, b: Int) -> Bool in key(a) < key(b) }
    }
}

/// Applies the arrangements to the shared prefs (the same ones Settings → Home & Libraries edits).
@MainActor
enum NavArranger {
    static let favoritesKey = "showFavorites", activityKey = "showNowPlaying"
    static var defaults: UserDefaults { .standard }

    static func order(_ emby: Emby) -> String { NavOrderStore.shared.order(server: emby.server, libIds: emby.libs.map(\.id)) }

    /// Every stored row (Settings' `allRows`).
    static func fullRows(_ emby: Emby) -> [String] {
        SavedViewOrder.rows(order(emby), libIds: emby.libs.map(\.id), views: SavedViewStore.shared.views, libs: emby.libs, server: emby.server)
    }

    static func entries(_ emby: Emby) -> [NavEntry] {
        SavedViewOrder.entries(order(emby), libs: emby.libs, views: SavedViewStore.shared.views, server: emby.server)
    }

    /// Favorites / Activity (Settings' Sidebar box, every server) and Discover (per server) when switched off.
    static func hiddenSections(server: String, defaults d: UserDefaults = .standard) -> Set<String> {
        var s: Set<String> = []
        if !(d.object(forKey: favoritesKey) as? Bool ?? true) { s.insert(NavOrder.favorites) }
        if !(d.object(forKey: activityKey) as? Bool ?? true) { s.insert(NavOrder.nowPlaying) }
        if !DiscoverSection.shown(server: server, defaults: d) { s.insert(NavOrder.discover) }
        return s
    }

    /// Row ids the bars and the sidebar show (Home excluded), in order.
    static func shown(_ emby: Emby) -> [String] {
        NavArrange.shownRows(entries(emby), hiddenSections: hiddenSections(server: emby.server))
    }

    /// Saves a full row list: the per-server order string and the library order (saved like Settings does on close).
    static func commit(_ rows: [String], _ emby: Emby) {
        let r = NavArrange.apply(rows, libs: emby.libs)
        NavOrderStore.shared.save(r.order, server: emby.server)
        if r.libs.map(\.id) != emby.libs.map(\.id) { emby.libs = r.libs; emby.saveLibs() }
    }

    /// Top bar: moves a tab (navigation id) to a place among the shown tabs.
    static func move(_ nav: String, to target: Int, _ emby: Emby) {
        let s = shown(emby), id = NavArrange.rowId(nav)
        let s2 = NavArrange.moved(s, id, to: target)
        guard s2 != s else { return }
        commit(SavedViewOrder.merge(s2, into: fullRows(emby)), emby)
    }

    /// Sidebar: moves a row within its section (Home and the MY MEDIA header stay put).
    static func moveInSidebar(_ nav: String, to target: Int, _ emby: Emby) {
        let s = shown(emby), id = NavArrange.rowId(nav)
        guard let s2 = NavArrange.sidebarMoved(entries: entries(emby).map(\.id), shown: s, id, to: target), s2 != s else { return }
        commit(SavedViewOrder.merge(s2, into: fullRows(emby)), emby)
    }

    static func index(_ nav: String, _ emby: Emby) -> Int? { shown(emby).firstIndex(of: NavArrange.rowId(nav)) }
    static func canHide(_ nav: String, _ emby: Emby) -> Bool { NavArrange.canHide(NavArrange.rowId(nav), shown: shown(emby)) }

    /// Hides a tab/row (its Settings Sidebar box goes off). The selected one hands the selection to a neighbour first.
    static func hide(_ nav: String, _ emby: Emby) {
        let id = NavArrange.rowId(nav), s = shown(emby)
        guard NavArrange.canHide(id, shown: s) else { return }
        let navState = ClassicNavState.shared
        let next = NavArrange.selection(afterHiding: id, sel: navState.sel, shown: s)
        if next != navState.sel { navState.query = ""; navState.sel = next; navState.popToRoot() }
        setShown(id, false, emby)
    }

    static func unhide(_ row: String, _ emby: Emby) { setShown(row, true, emby) }

    private static func setShown(_ id: String, _ on: Bool, _ emby: Emby) {
        switch id {
        case NavOrder.favorites: defaults.set(on, forKey: favoritesKey); NavOrderStore.shared.objectWillChange.send()
        case NavOrder.nowPlaying: defaults.set(on, forKey: activityKey); NavOrderStore.shared.objectWillChange.send()
        case NavOrder.discover: DiscoverSectionStore.shared.setShown(on, server: emby.server)
        default:
            if let vid = SavedViewNav.viewId(id) { SavedViewStore.shared.set(vid, sidebar: on) }
            else if let i = emby.libs.firstIndex(where: { $0.id == id }) { emby.libs[i].visible = on; emby.saveLibs() }
        }
    }

    /// Hidden items that can come back on this server: (row id, name), in stored order.
    static func hidden(_ emby: Emby) -> [(String, String)] {
        let hiddenSec = hiddenSections(server: emby.server)
        let views = SavedViewStore.shared.views
        return fullRows(emby).compactMap { id in
            if hiddenSec.contains(id) {
                if id == NavOrder.favorites { return (id, "Favorites") }
                if id == NavOrder.nowPlaying { return (id, ActivitySection.title) }
                return (id, DiscoverSectionStore.shared.title(server: emby.server))
            }
            if let lib = emby.libs.first(where: { $0.id == id }) { return lib.visible ? nil : (id, lib.title) }
            if let vid = SavedViewNav.viewId(id), let v = views.first(where: { $0.id == vid }), !v.sidebar,
               SavedViewMatch.library(for: v, libs: emby.libs, server: emby.server) != nil { return (id, v.name) }
            return nil
        }
    }

    /// Reset order: the default order (Discover, Favorites, libraries in the server's order, Activity last).
    static func reset(_ emby: Emby) {
        let s = emby.server, u = emby.userId
        Task { @MainActor in
            let v: ItemList? = try? await emby.get("/Users/\(u)/Views")
            guard emby.server == s, emby.userId == u else { return }
            NavOrderStore.shared.save(NavArrange.defaultOrder, server: s)
            let libs = NavArrange.defaultLibs(emby.libs, serverOrder: v?.Items.map(\.Id) ?? [])
            if libs.map(\.id) != emby.libs.map(\.id) { emby.libs = libs; emby.saveLibs() }
        }
    }
}

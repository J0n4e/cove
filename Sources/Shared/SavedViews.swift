import Foundation
import Combine

// Saved views: a library's filters + sort + layout saved under a name, shown as its own tab in the top bar (and the
// sidebar). They are rows of Settings → Libraries like the libraries: dragged into place there (the same `navOrder`
// list), with a Sidebar box (tab shown) and a Home box (a Home row). A new view sits right after its library.
// Stored on this Mac only (JSON in Application Support), no sync. Pure decisions (matching a view to a server's
// library, the merged order, the selection id, the Home query) are tested in Tests/SavedViewsTests.swift.

/// Everything the library page's controls set.
struct LibraryFilters: Codable, Equatable {
    var tab = 0                    // 0 library, 1 Collections, 3 Favorites (2 = Genres is a picker, not a list)
    var sort = "name"
    var desc = false
    var watch = "all"              // all | unwatched | watched
    var genre = ""
    var addedDays = 0              // 0 = any time
    var groupCollections = false
    var layout = "grid"            // grid | list

    init(tab: Int = 0, sort: String = "name", desc: Bool = false, watch: String = "all", genre: String = "",
         addedDays: Int = 0, groupCollections: Bool = false, layout: String = "grid") {
        self.tab = tab; self.sort = sort; self.desc = desc; self.watch = watch; self.genre = genre
        self.addedDays = addedDays; self.groupCollections = groupCollections; self.layout = layout
    }

    // Tolerant decoding: a field added later falls back to its default instead of dropping the view.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let z = LibraryFilters()
        tab = (try? c.decode(Int.self, forKey: .tab)) ?? z.tab
        sort = (try? c.decode(String.self, forKey: .sort)) ?? z.sort
        desc = (try? c.decode(Bool.self, forKey: .desc)) ?? z.desc
        watch = (try? c.decode(String.self, forKey: .watch)) ?? z.watch
        genre = (try? c.decode(String.self, forKey: .genre)) ?? z.genre
        addedDays = (try? c.decode(Int.self, forKey: .addedDays)) ?? z.addedDays
        groupCollections = (try? c.decode(Bool.self, forKey: .groupCollections)) ?? z.groupCollections
        layout = (try? c.decode(String.self, forKey: .layout)) ?? z.layout
    }
}

struct SavedView: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var icon: String
    /// The library's CollectionType (movies, tvshows, …; nil = mixed folder) and its name, for matching on any server.
    var libraryType: String?
    var libraryName: String
    var filters: LibraryFilters
    /// Set when "Only on this server" was ticked: the server's address as Cove stores it.
    var onlyServer: String?
    /// Order among new views placed after the same library (until they are dragged in Settings → Libraries).
    var order: Int = 0
    /// Settings → Libraries → Sidebar: the view's tab shows in the top bar / sidebar.
    var sidebar: Bool = true
    /// Settings → Libraries → Home: a Home row with the view's items.
    var onHome: Bool = false
}

extension SavedView {
    // Tolerant decoding: files written before a field existed keep their views (the field takes its default).
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        icon = (try? c.decode(String.self, forKey: .icon)) ?? SavedViewIcons.fallback
        libraryType = try? c.decodeIfPresent(String.self, forKey: .libraryType)
        libraryName = try c.decode(String.self, forKey: .libraryName)
        filters = (try? c.decode(LibraryFilters.self, forKey: .filters)) ?? LibraryFilters()
        onlyServer = try? c.decodeIfPresent(String.self, forKey: .onlyServer)
        order = (try? c.decode(Int.self, forKey: .order)) ?? 0
        sidebar = (try? c.decode(Bool.self, forKey: .sidebar)) ?? true
        onHome = (try? c.decode(Bool.self, forKey: .onHome)) ?? false
    }
}

/// The icons offered when saving a view.
enum SavedViewIcons {
    static let all = ["star", "bookmark", "flag", "sparkles", "clock", "calendar", "flame", "heart",
                      "eye", "eye.slash", "film", "tv", "popcorn", "theatermasks", "figure.and.child.holdinghands", "trophy"]
    static let fallback = "bookmark"
}

enum SavedViewMatch {
    /// The library a view opens on this server: same type and same name (any case); otherwise the only library of that
    /// type, if there is exactly one; otherwise none (the view is hidden here). A view saved for one server only is
    /// hidden everywhere else.
    static func library(for v: SavedView, libs: [LibPref], server: String) -> LibPref? {
        if let only = v.onlyServer, !sameServer(only, server) { return nil }
        let typed = libs.filter { $0.kind == v.libraryType }
        if let exact = typed.first(where: { $0.name.caseInsensitiveCompare(v.libraryName) == .orderedSame }) { return exact }
        return typed.count == 1 ? typed[0] : nil
    }

    static func sameServer(_ a: String, _ b: String) -> Bool {
        func norm(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespaces).lowercased()
            while t.hasSuffix("/") { t.removeLast() }
            return t
        }
        return norm(a) == norm(b)
    }
}

/// A view's tab id in the navigation (`nav.sel`), kept apart from library ids.
enum SavedViewNav {
    static let prefix = "view:"
    static func id(_ v: SavedView) -> String { prefix + v.id }
    static func viewId(_ sel: String) -> String? { sel.hasPrefix(prefix) ? String(sel.dropFirst(prefix.count)) : nil }
}

/// One line of the merged order (Settings → Libraries, top bar, sidebar, Home).
enum NavEntry: Identifiable {
    case section(String)
    case library(LibPref)
    /// A view and the library it opens on this server.
    case view(SavedView, LibPref)

    var id: String {
        switch self {
        case .section(let s): return s
        case .library(let l): return l.id
        case .view(let v, _): return SavedViewNav.id(v)
        }
    }
}

/// What a view's Home row asks the server for: the same filters and sort as the view's page (LibraryModel).
struct SavedViewQuery: Equatable {
    var sort: String, desc: Bool, watch: String, genre: String, favorites: Bool, types: String
    var groupCollections: Bool, addedDays: Int

    init(_ f: LibraryFilters, lib: LibPref) {
        sort = f.sort; desc = f.desc; watch = f.watch; genre = f.genre
        favorites = f.tab == 3
        types = (f.tab == 1 || lib.kind == "boxsets") ? "BoxSet" : "Movie,Series,Video,MusicVideo"
        groupCollections = lib.kind == "movies" && f.tab == 0 && f.groupCollections
        addedDays = AddedWithin.clamp(f.addedDays)
    }
}

enum SavedViewOrder {
    /// The views shown on this server after each library id, in their order (a view follows the library it matches).
    static func byLibrary(_ views: [SavedView], libs: [LibPref], server: String) -> [String: [SavedView]] {
        var out: [String: [SavedView]] = [:]
        for v in views.sorted(by: { ($0.order, $0.name) < ($1.order, $1.name) }) {
            if let lib = SavedViewMatch.library(for: v, libs: libs, server: server) { out[lib.id, default: []].append(v) }
        }
        return out
    }

    /// The order for a new view: after every view already next to that library.
    static func nextOrder(_ views: [SavedView]) -> Int { (views.map(\.order).max() ?? -1) + 1 }

    /// Settings → Libraries' rows: libraries and sections (NavOrder.rows) plus every saved view as `view:<id>`.
    /// A view dragged before keeps its saved place (after the nearest earlier line still in the table); a view never
    /// placed goes right after its library (behind views already there); a view with no library here goes last.
    static func rows(_ saved: String, libIds: [String], views: [SavedView], libs: [LibPref], server: String) -> [String] {
        var r = NavOrder.rows(saved, libIds: libIds)
        let list = saved.split(separator: ",").map(String.init)
        let known = Set(views.map { SavedViewNav.id($0) })
        for (i, id) in list.enumerated() where known.contains(id) && !r.contains(id) {
            if let a = list[..<i].reversed().first(where: { r.contains($0) }), let at = r.firstIndex(of: a) {
                r.insert(id, at: at + 1)
            } else {
                r.insert(id, at: 0)
            }
        }
        for v in views.sorted(by: { ($0.order, $0.name) < ($1.order, $1.name) }) where !r.contains(SavedViewNav.id(v)) {
            if let lib = SavedViewMatch.library(for: v, libs: libs, server: server), var at = r.firstIndex(of: lib.id) {
                while at + 1 < r.count, SavedViewNav.viewId(r[at + 1]) != nil { at += 1 }
                r.insert(SavedViewNav.id(v), at: at + 1)
            } else {
                r.append(SavedViewNav.id(v))
            }
        }
        return r
    }

    /// Settings → Libraries shows only the views that open a library on this server (respecting Only on this
    /// server); the rest stay stored and come back on their server.
    static func visibleRows(_ rows: [String], views: [SavedView], libs: [LibPref], server: String) -> [String] {
        let byView = Dictionary(views.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return rows.filter { id in
            guard let vid = SavedViewNav.viewId(id) else { return true }
            guard let v = byView[vid] else { return false }
            return SavedViewMatch.library(for: v, libs: libs, server: server) != nil
        }
    }

    /// Puts a reordered visible list back into the full order: each hidden entry stays right after the line it
    /// followed before (or at the front), so hidden views keep their places relative to each other and their anchors.
    static func merge(_ visible: [String], into full: [String]) -> [String] {
        let shown = Set(visible)
        var lead: [String] = [], after: [String: [String]] = [:]
        var anchor: String?
        for id in full {
            if shown.contains(id) { anchor = id; continue }
            if let a = anchor { after[a, default: []].append(id) } else { lead.append(id) }
        }
        var out = lead
        for id in visible { out.append(id); out += after[id] ?? [] }
        return out
    }

    /// The line under Settings → Libraries for views not listed there; nil when every view is listed.
    static func hiddenNote(_ views: [SavedView], libs: [LibPref], server: String) -> String? {
        let hidden = views.filter { SavedViewMatch.library(for: $0, libs: libs, server: server) == nil }
        guard !hidden.isEmpty else { return nil }
        let other = hidden.filter { v in v.onlyServer.map { !SavedViewMatch.sameServer($0, server) } ?? false }.count
        let n = hidden.count
        if other == n { return n == 1 ? "1 saved view for another server" : "\(n) saved views for other servers" }
        if other == 0 { return n == 1 ? "1 saved view without a matching library here" : "\(n) saved views without a matching library here" }
        return "\(n) saved views not shown here (other servers or no matching library)"
    }

    /// The merged order as entries. Views without a library on this server are left out (Settings hides them too);
    /// `home` false keeps views whose Sidebar box is on (top bar / sidebar), true those whose Home box is on.
    /// Libraries are all listed; callers apply their own Sidebar / Home boxes.
    static func entries(_ saved: String, libs: [LibPref], views: [SavedView], server: String, home: Bool = false) -> [NavEntry] {
        let byLib = Dictionary(libs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let byView = Dictionary(views.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return rows(saved, libIds: libs.map(\.id), views: views, libs: libs, server: server).compactMap { id in
            if NavOrder.sections.contains(id) { return home ? nil : .section(id) }
            if let l = byLib[id] { return .library(l) }
            guard let vid = SavedViewNav.viewId(id), let v = byView[vid], home ? v.onHome : v.sidebar,
                  let lib = SavedViewMatch.library(for: v, libs: libs, server: server) else { return nil }
            return .view(v, lib)
        }
    }

    /// Leading sections (above "MY MEDIA" in the sidebar).
    static func topCount(_ e: [NavEntry]) -> Int {
        e.prefix { if case .section = $0 { return true } else { return false } }.count
    }
}

/// The saved views on this Mac (Application Support/Cove/SavedViews.json).
@MainActor
final class SavedViewStore: ObservableObject {
    static let shared = SavedViewStore()
    @Published private(set) var views: [SavedView] = []
    let url: URL

    init(url: URL? = nil) {
        self.url = url ?? Self.defaultURL
        views = Self.load(from: self.url)
    }

    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Cove", isDirectory: true).appendingPathComponent("SavedViews.json")
    }

    nonisolated static func load(from url: URL) -> [SavedView] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([SavedView].self, from: d)) ?? []
    }

    nonisolated static func encode(_ views: [SavedView]) -> Data? {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? e.encode(views)
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = Self.encode(views) { try? d.write(to: url, options: .atomic) }
    }

    func view(_ id: String) -> SavedView? { views.first { $0.id == id } }

    @discardableResult
    func add(_ v: SavedView) -> SavedView {
        var n = v
        n.order = SavedViewOrder.nextOrder(views)
        views.append(n); persist()
        return n
    }

    func update(_ v: SavedView) {
        guard let i = views.firstIndex(where: { $0.id == v.id }) else { return }
        views[i] = v; persist()
    }

    /// Removes the view and its place in Settings → Libraries' order.
    func delete(_ id: String, defaults: UserDefaults = .standard) {
        views.removeAll { $0.id == id }; persist()
        if let saved = defaults.string(forKey: NavOrder.key) {
            let kept = saved.split(separator: ",").map(String.init).filter { $0 != SavedViewNav.prefix + id }
            defaults.set(kept.joined(separator: ","), forKey: NavOrder.key)
        }
    }

    /// Settings → Libraries' Sidebar / Home boxes.
    func set(_ id: String, sidebar: Bool? = nil, onHome: Bool? = nil) {
        guard let i = views.firstIndex(where: { $0.id == id }) else { return }
        if let sidebar { views[i].sidebar = sidebar }
        if let onHome { views[i].onHome = onHome }
        persist()
    }

    /// The view and the library it opens on this server, for a navigation id.
    func resolve(_ sel: String, libs: [LibPref], server: String) -> (SavedView, LibPref)? {
        guard let id = SavedViewNav.viewId(sel), let v = view(id),
              let lib = SavedViewMatch.library(for: v, libs: libs, server: server) else { return nil }
        return (v, lib)
    }
}

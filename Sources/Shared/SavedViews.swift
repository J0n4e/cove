import Foundation
import Combine

// Saved views: a library's filters + sort + layout saved under a name, shown as its own tab in the top bar (and the
// sidebar) right after its library. Stored on this Mac only (JSON in Application Support), no sync. Pure decisions
// (matching a view to a server's library, bar order, the selection id) are tested in Tests/SavedViewsTests.swift.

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
    /// Order among the views shown after the same library.
    var order: Int = 0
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

enum SavedViewOrder {
    /// The views shown on this server after each library id, in their order (a view follows the library it matches).
    static func byLibrary(_ views: [SavedView], libs: [LibPref], server: String) -> [String: [SavedView]] {
        var out: [String: [SavedView]] = [:]
        for v in views.sorted(by: { ($0.order, $0.name) < ($1.order, $1.name) }) {
            if let lib = SavedViewMatch.library(for: v, libs: libs, server: server) { out[lib.id, default: []].append(v) }
        }
        return out
    }

    /// The bar's ids with the views placed right after their library: `ids` is the bar without views.
    static func insert(into ids: [String], views: [SavedView], libs: [LibPref], server: String) -> [String] {
        let after = byLibrary(views, libs: libs, server: server)
        return ids.flatMap { [$0] + (after[$0] ?? []).map(SavedViewNav.id) }
    }

    /// The order for a new view: after every view already next to that library.
    static func nextOrder(_ views: [SavedView]) -> Int { (views.map(\.order).max() ?? -1) + 1 }

    /// Move left (-1) / right (+1) among the views next to the same library on this server. nil = nothing to move.
    static func moved(_ views: [SavedView], id: String, by step: Int, libs: [LibPref], server: String) -> [SavedView]? {
        guard let v = views.first(where: { $0.id == id }),
              let lib = SavedViewMatch.library(for: v, libs: libs, server: server) else { return nil }
        let group = byLibrary(views, libs: libs, server: server)[lib.id] ?? []
        guard let i = group.firstIndex(where: { $0.id == id }), group.indices.contains(i + step) else { return nil }
        var g = group
        g.swapAt(i, i + step)
        // Renumber the whole list so orders stay unique, keeping the group's new order
        var all = views.sorted { ($0.order, $0.name) < ($1.order, $1.name) }
        let slots = all.indices.filter { idx in g.contains { $0.id == all[idx].id } }
        for (slot, item) in zip(slots, g) { all[slot] = item }
        for i in all.indices { all[i].order = i }
        return all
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

    func delete(_ id: String) { views.removeAll { $0.id == id }; persist() }

    func move(_ id: String, by step: Int, libs: [LibPref], server: String) {
        if let m = SavedViewOrder.moved(views, id: id, by: step, libs: libs, server: server) { views = m; persist() }
    }

    /// The view and the library it opens on this server, for a navigation id.
    func resolve(_ sel: String, libs: [LibPref], server: String) -> (SavedView, LibPref)? {
        guard let id = SavedViewNav.viewId(sel), let v = view(id),
              let lib = SavedViewMatch.library(for: v, libs: libs, server: server) else { return nil }
        return (v, lib)
    }
}

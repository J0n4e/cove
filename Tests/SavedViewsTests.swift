import XCTest
@testable import Cove

/// Saved views (matching, persistence, bar order, More) and the "Added in the last N days" filter.
@MainActor
final class SavedViewsTests: XCTestCase {
    let movies = LibPref(id: "m1", name: "Movies", title: "Movies", kind: "movies")
    let kids = LibPref(id: "m2", name: "Kids Movies", title: "Kids", kind: "movies")
    let shows = LibPref(id: "t1", name: "TV Shows", title: "TV Shows", kind: "tvshows")
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func view(_ name: String = "New", lib: String = "Movies", type: String? = "movies", only: String? = nil, order: Int = 0,
              id: String = UUID().uuidString) -> SavedView {
        SavedView(id: id, name: name, icon: "star", libraryType: type, libraryName: lib,
                  filters: LibraryFilters(sort: "latest", desc: true, watch: "unwatched", addedDays: 30),
                  onlyServer: only, order: order)
    }

    func item(_ id: String, name: String? = nil, added: Date?, rating: Double? = nil) -> Item {
        var o: [String: Any] = ["Id": id, "Name": name ?? id, "Type": "Movie"]
        if let added { o["DateCreated"] = AddedWithin.iso(added) }
        if let rating { o["CommunityRating"] = rating }
        let d = try! JSONSerialization.data(withJSONObject: o)
        return try! JSONDecoder().decode(Item.self, from: d)
    }

    // MARK: Matching

    func testMatchesSameTypeAndNameIgnoringCase() {
        let v = view(lib: "kids movies")
        XCTAssertEqual(SavedViewMatch.library(for: v, libs: [movies, kids, shows], server: "s")?.id, "m2")
    }

    func testFallsBackToTheOnlyLibraryOfThatType() {
        let v = view(lib: "Films")
        XCTAssertEqual(SavedViewMatch.library(for: v, libs: [movies, shows], server: "s")?.id, "m1")
    }

    func testHiddenWhenSeveralOfThatTypeAndNoName() {
        XCTAssertNil(SavedViewMatch.library(for: view(lib: "Films"), libs: [movies, kids, shows], server: "s"))
        XCTAssertNil(SavedViewMatch.library(for: view(lib: "Movies", type: "music"), libs: [movies, shows], server: "s"))
    }

    func testTypeMustMatchEvenWithTheSameName() {
        let v = view(lib: "TV Shows", type: "movies")
        XCTAssertEqual(SavedViewMatch.library(for: v, libs: [movies, shows], server: "s")?.id, "m1")   // fallback, not the show library
    }

    func testOnlyServerRespected() {
        let v = view(only: "https://emby.example.com/")
        XCTAssertEqual(SavedViewMatch.library(for: v, libs: [movies], server: "https://EMBY.example.com")?.id, "m1")
        XCTAssertNil(SavedViewMatch.library(for: v, libs: [movies], server: "https://jelly.example.com"))
    }

    // MARK: Persistence

    func testRoundTripThroughTheFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sv-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = SavedViewStore(url: url)
        let a = store.add(view("Recent"))
        let b = store.add(view("Kids", lib: "Kids Movies", only: "https://s"))
        var c = a; c.name = "Recently added"; store.update(c)
        let again = SavedViewStore(url: url)
        XCTAssertEqual(again.views, [c, b])
        XCTAssertEqual(again.views[0].filters.addedDays, 30)
        XCTAssertEqual(again.views[1].onlyServer, "https://s")
        again.delete(b.id)
        XCTAssertEqual(SavedViewStore(url: url).views.map(\.id), [a.id])
    }

    func testOldFileWithoutNewFieldsStillLoads() throws {
        let json = #"[{"id":"x","name":"Old","icon":"star","libraryName":"Movies","filters":{"sort":"name"},"order":0}]"#
        let v = try JSONDecoder().decode([SavedView].self, from: Data(json.utf8))
        XCTAssertEqual(v.first?.filters, LibraryFilters(sort: "name"))
        XCTAssertNil(v.first?.libraryType)
    }

    // MARK: Order in the bar

    func testNewViewGoesLast() {
        XCTAssertEqual(SavedViewOrder.nextOrder([]), 0)
        XCTAssertEqual(SavedViewOrder.nextOrder([view(order: 0), view(order: 4)]), 5)
    }

    // MARK: Settings → Libraries' merged order

    func testNewViewsGoRightAfterTheirLibraryInTheTable() {
        let a = view("A", order: 0, id: "a"), c = view("C", order: 1, id: "c"), b = view("B", lib: "TV Shows", type: "tvshows", order: 2, id: "b")
        let r = SavedViewOrder.rows("", libIds: ["m1", "t1"], views: [b, c, a], libs: [movies, shows], server: "s")
        XCTAssertEqual(r, ["__discover", "__favorites", "m1", "view:a", "view:c", "t1", "view:b", "__nowplaying"])
    }

    func testSavedOrderIsRespected() {
        // The owner's case: a view dragged before Movies and another after TV Shows keep those places
        let saved = "__favorites,view:a,m1,t1,view:b,__nowplaying"
        let r = SavedViewOrder.rows(saved, libIds: ["m1", "t1"], views: [view("A", id: "a"), view("B", id: "b")],
                                    libs: [movies, shows], server: "s")
        XCTAssertEqual(r, ["__discover", "__favorites", "view:a", "m1", "t1", "view:b", "__nowplaying"])
        // A new view (not saved yet) still lands right after its library
        let r2 = SavedViewOrder.rows(saved, libIds: ["m1", "t1"], views: [view("A", id: "a"), view("B", id: "b"), view("N", order: 5, id: "n")],
                                     libs: [movies, shows], server: "s")
        XCTAssertEqual(r2, ["__discover", "__favorites", "view:a", "m1", "view:n", "t1", "view:b", "__nowplaying"])
    }

    func testSavedAnchorMissingHereFallsBackToAnEarlierLine() {
        // "x9" is a library of another server: the view keeps its place after the line before it that exists here
        let r = SavedViewOrder.rows("m1,x9,view:a,t1", libIds: ["m1", "t1"], views: [view("A", id: "a")], libs: [movies, shows], server: "s")
        XCTAssertEqual(r.firstIndex(of: "view:a"), r.firstIndex(of: "m1")! + 1)
    }

    func testUnmatchedViewIsListedButHiddenFromBarAndHome() {
        var v = view("Elsewhere", only: "https://other", id: "o")
        v.onHome = true
        let r = SavedViewOrder.rows("", libIds: ["m1"], views: [v], libs: [movies], server: "s")
        XCTAssertTrue(r.contains("view:o"))                                   // kept in the stored order
        XCTAssertFalse(SavedViewOrder.visibleRows(r, views: [v], libs: [movies], server: "s").contains("view:o"))
        XCTAssertNil(SavedViewMatch.library(for: v, libs: [movies], server: "s"))
        XCTAssertFalse(SavedViewOrder.entries("", libs: [movies], views: [v], server: "s").contains { $0.id == "view:o" })
        XCTAssertFalse(SavedViewOrder.entries("", libs: [movies], views: [v], server: "s", home: true).contains { $0.id == "view:o" })
    }

    func testSidebarAndHomeBoxes() {
        var on = view("On", id: "on"); on.onHome = true
        var off = view("Off", id: "off"); off.sidebar = false
        let bar = SavedViewOrder.entries("", libs: [movies], views: [on, off], server: "s").map(\.id)
        XCTAssertEqual(bar, ["__discover", "__favorites", "m1", "view:on", "__nowplaying"])
        let home = SavedViewOrder.entries("", libs: [movies], views: [on, off], server: "s", home: true).map(\.id)
        XCTAssertEqual(home, ["m1", "view:on"])                               // Home row only where Home is ticked
        XCTAssertEqual(SavedViewOrder.topCount(SavedViewOrder.entries("", libs: [movies], views: [on], server: "s")), 2)   // Discover + Favorites
    }

    func testNewViewDefaultsSidebarOnHomeOff() throws {
        let v = view()
        XCTAssertTrue(v.sidebar); XCTAssertFalse(v.onHome)
        let json = #"[{"id":"x","name":"Old","icon":"star","libraryName":"Movies","filters":{"sort":"name"},"order":0}]"#
        let old = try JSONDecoder().decode([SavedView].self, from: Data(json.utf8))
        XCTAssertEqual(old.first?.sidebar, true); XCTAssertEqual(old.first?.onHome, false)
    }

    func testHomeQueryUsesTheViewsFilters() {
        let q = SavedViewQuery(LibraryFilters(tab: 0, sort: "latest", desc: true, watch: "unwatched", genre: "Drama", addedDays: 30,
                                              groupCollections: true), lib: movies)
        XCTAssertEqual(q.sort, "latest"); XCTAssertTrue(q.desc); XCTAssertEqual(q.watch, "unwatched"); XCTAssertEqual(q.genre, "Drama")
        XCTAssertEqual(q.addedDays, 30); XCTAssertTrue(q.groupCollections); XCTAssertFalse(q.favorites)
        XCTAssertEqual(SavedViewQuery(LibraryFilters(tab: 1), lib: movies).types, "BoxSet")
        XCTAssertTrue(SavedViewQuery(LibraryFilters(tab: 3), lib: shows).favorites)
        XCTAssertFalse(SavedViewQuery(LibraryFilters(groupCollections: true), lib: shows).groupCollections)
    }

    func testStoreBoxesAndDeleteRemovesTheRow() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sv-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let d = UserDefaults(suiteName: "sv-\(UUID())")!
        let store = SavedViewStore(url: url)
        let a = store.add(view("A"))
        store.set(a.id, sidebar: false, onHome: true)
        XCTAssertEqual(SavedViewStore(url: url).views.first?.sidebar, false)
        XCTAssertEqual(SavedViewStore(url: url).views.first?.onHome, true)
        d.set("m1,view:\(a.id),t1", forKey: NavOrder.key)
        store.delete(a.id, defaults: d)
        XCTAssertEqual(d.string(forKey: NavOrder.key), "m1,t1")
        XCTAssertTrue(SavedViewStore(url: url).views.isEmpty)
    }

    func testNoMoveLeftRightInTheTabMenu() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let menu = try String(contentsOf: root.appendingPathComponent("Sources/Classic/Glass3DSavedViews.swift"), encoding: .utf8)
        XCTAssertFalse(menu.contains("Move Left")); XCTAssertFalse(menu.contains("Move Right"))
        XCTAssertTrue(menu.contains("Button(\"Edit…\")") && menu.contains("Button(\"Rename…\")") && menu.contains("Button(\"Delete…\""))
        let model = try String(contentsOf: root.appendingPathComponent("Sources/Shared/SavedViews.swift"), encoding: .utf8)
        XCTAssertFalse(model.contains("func moved(") || model.contains("func move("))
    }

    func testNavIds() {
        let v = view(id: "z")
        XCTAssertEqual(SavedViewNav.id(v), "view:z")
        XCTAssertEqual(SavedViewNav.viewId("view:z"), "z")
        XCTAssertNil(SavedViewNav.viewId("m1"))
    }

    // MARK: More (⋯) treats views like sections

    func testOverflowTakesViewsButKeepsPinned() {
        let ids = ["home", "m1", "view:a", "t1", "view:b", "nowplaying"]
        let w = Dictionary(uniqueKeysWithValues: ids.map { ($0, CGFloat(100)) })
        let s = ToolbarOverflow.split(ids, widths: w, available: 420, spacing: 0, moreWidth: 40, selected: "view:a")
        XCTAssertTrue(s.visible.contains("view:a"))     // the selected view stays in the bar
        XCTAssertTrue(s.visible.contains("home") && s.visible.contains("nowplaying"))
        XCTAssertTrue(s.overflow.contains("view:b"))    // another view goes into More, in bar order
        XCTAssertEqual(s.visible + s.overflow.filter { !s.visible.contains($0) }, s.visible + s.overflow)
    }

    // MARK: The page model

    func testModelAppliesTheViewAndTracksChanges() {
        let d = UserDefaults(suiteName: "sv-\(UUID())")!
        let v = view()
        let m = LibraryModel(lib: movies, view: v, defaults: d)
        XCTAssertEqual(m.filters, v.filters)
        XCTAssertFalse(m.viewChanged)
        m.addedDays = 7
        XCTAssertTrue(m.viewChanged)
        m.revertView()
        XCTAssertEqual(m.addedDays, 30)
        m.save(d)   // a view's page never writes the library's own choices
        XCTAssertNil(d.dictionary(forKey: "lf-m1"))
    }

    func testLibraryRemembersTheAddedFilter() {
        let d = UserDefaults(suiteName: "sv-\(UUID())")!
        let m = LibraryModel(lib: movies, defaults: d)
        m.addedDays = 14
        XCTAssertTrue(m.filtered)
        m.save(d)
        XCTAssertEqual(LibraryModel(lib: movies, defaults: d).addedDays, 14)
    }

    func testPickSortKeepsUsualOrder() {
        let m = LibraryModel(lib: movies, defaults: UserDefaults(suiteName: "sv-\(UUID())")!)
        m.pickSort("latest"); XCTAssertTrue(m.desc)
        m.pickSort("name"); XCTAssertFalse(m.desc)
    }

    // MARK: Added in the last N days

    func testChipAndTitles() {
        XCTAssertEqual(AddedWithin.chipText(30), "Added: last 30 days")
        XCTAssertEqual(AddedWithin.chipText(1), "Added: last day")
        XCTAssertEqual(AddedWithin.title(0), "Any time")
        XCTAssertEqual(AddedWithin.title(7), "Last 7 days")
        XCTAssertEqual(AddedWithin.presets, [0, 7, 14, 30, 90])
        XCTAssertEqual(AddedWithin.clamp(1000), 365)
        XCTAssertEqual(AddedWithin.clamp(-3), 0)
    }

    func testEmbyGetsMinDateCreatedJellyfinNone() {
        let p = AddedWithin.serverParams(days: 30, jellyfin: false, now: now)
        XCTAssertEqual(p["MinDateCreated"], AddedWithin.iso(now.addingTimeInterval(-30 * 86_400)))
        XCTAssertTrue(p["MinDateCreated"]!.hasSuffix("Z"))
        XCTAssertEqual(AddedWithin.serverParams(days: 30, jellyfin: true, now: now), [:])
        XCTAssertEqual(AddedWithin.serverParams(days: 0, jellyfin: false, now: now), [:])
        XCTAssertTrue(AddedWithin.needsClientFilter(days: 30, jellyfin: true))
        XCTAssertFalse(AddedWithin.needsClientFilter(days: 0, jellyfin: true))
        XCTAssertFalse(AddedWithin.needsClientFilter(days: 30, jellyfin: false))
    }

    func testClientFilterKeepsRecentAndDropsUnknown() {
        let items = [item("new", added: now.addingTimeInterval(-86_400)), item("old", added: now.addingTimeInterval(-40 * 86_400)),
                     item("none", added: nil)]
        XCTAssertEqual(AddedWithin.keep(items, days: 30, now: now).map(\.id), ["new"])
        XCTAssertEqual(AddedWithin.keep(items, days: 0, now: now).count, 3)
        XCTAssertTrue(AddedWithin.admits(now.addingTimeInterval(-86_400), days: 7, now: now))
        XCTAssertFalse(AddedWithin.admits(nil, days: 7, now: now))
        XCTAssertTrue(AddedWithin.admits(nil, days: 0, now: now))
    }

    func testClientPagingStopsAtTheFirstOlderItem() {
        let full = (0..<AddedWithin.clientPage).map { item("n\($0)", added: now.addingTimeInterval(-Double($0)), rating: nil) }
        XCTAssertTrue(AddedWithin.clientStep(page: full, days: 30, now: now).more)
        let mixed = Array(full.prefix(10)) + [item("old", added: now.addingTimeInterval(-90 * 86_400))]
        let s = AddedWithin.clientStep(page: mixed, days: 30, now: now)
        XCTAssertFalse(s.more)
        XCTAssertEqual(s.kept.count, 10)
    }

    func testClientSortMatchesTheServerSorts() {
        let a = item("a", name: "Alpha", added: now.addingTimeInterval(-3), rating: 5)
        let b = item("b", name: "beta", added: now.addingTimeInterval(-1), rating: nil)
        let c = item("c", name: "Gamma", added: now.addingTimeInterval(-2), rating: 8)
        XCTAssertEqual(AddedWithin.sortLocal([c, b, a], sort: "name", desc: nil).map(\.id), ["a", "b", "c"])
        XCTAssertEqual(AddedWithin.sortLocal([a, b, c], sort: "latest", desc: nil).map(\.id), ["b", "c", "a"])
        XCTAssertEqual(AddedWithin.sortLocal([a, b, c], sort: "top", desc: nil).map(\.id), ["c", "a", "b"])   // unknown last
        XCTAssertEqual(AddedWithin.sortLocal([a, b, c], sort: "top", desc: false).map(\.id), ["a", "c", "b"])
    }

    // MARK: Settings list for the current server

    func testVisibleRowsKeepOnlyThisServersViews() {
        let mine = view("Mine", only: "https://s/", id: "a")         // onlyServer matches (trailing slash, case)
        let other = view("Other", only: "https://other", id: "b")    // onlyServer for another server
        let any = view("Any", id: "c")                                // no onlyServer, matches Movies
        let none = view("Docs", lib: "Docs", type: "docs", id: "d")   // no matching library here
        let all = [mine, other, any, none]
        let r = SavedViewOrder.rows("", libIds: ["m1", "t1"], views: all, libs: [movies, shows], server: "HTTPS://S")
        let vis = SavedViewOrder.visibleRows(r, views: all, libs: [movies, shows], server: "HTTPS://S")
        XCTAssertTrue(vis.contains("view:a")); XCTAssertTrue(vis.contains("view:c"))
        XCTAssertFalse(vis.contains("view:b")); XCTAssertFalse(vis.contains("view:d"))
        XCTAssertTrue(vis.contains("m1")); XCTAssertTrue(vis.contains("t1"))
    }

    func testHiddenNoteText() {
        let libs = [movies]
        XCTAssertNil(SavedViewOrder.hiddenNote([view(id: "a")], libs: libs, server: "s"))
        XCTAssertEqual(SavedViewOrder.hiddenNote([view(only: "o", id: "a")], libs: libs, server: "s"), "1 saved view for another server")
        XCTAssertEqual(SavedViewOrder.hiddenNote([view(only: "o", id: "a"), view(only: "p", id: "b")], libs: libs, server: "s"),
                       "2 saved views for other servers")
        XCTAssertEqual(SavedViewOrder.hiddenNote([view(lib: "Shows", type: "tvshows", id: "a")], libs: libs, server: "s"),
                       "1 saved view without a matching library here")
        XCTAssertEqual(SavedViewOrder.hiddenNote([view(lib: "X", type: "tvshows", id: "a"), view(lib: "Y", type: "music", id: "b")], libs: libs, server: "s"),
                       "2 saved views without a matching library here")
        XCTAssertEqual(SavedViewOrder.hiddenNote([view(only: "o", id: "a"), view(lib: "X", type: "tvshows", id: "b")], libs: libs, server: "s"),
                       "2 saved views not shown here (other servers or no matching library)")
    }

    func testReorderingVisibleRowsKeepsHiddenPlaces() {
        let full = ["h0", "m1", "view:a", "view:h1", "view:h2", "t1", "view:b", "view:h3"]
        // drag t1 to the top of the visible list m1, view:a, t1, view:b
        let merged = SavedViewOrder.merge(["t1", "m1", "view:a", "view:b"], into: full)
        XCTAssertEqual(merged, ["h0", "t1", "m1", "view:a", "view:h1", "view:h2", "view:b", "view:h3"])
        XCTAssertEqual(Set(merged), Set(full))
        XCTAssertEqual(merged.filter { $0.contains("h") }, ["h0", "view:h1", "view:h2", "view:h3"])
        // unchanged visible order gives back the same full order
        XCTAssertEqual(SavedViewOrder.merge(["m1", "view:a", "t1", "view:b"], into: full), full)
    }

    // MARK: Wiring

    func testWiredEverywhere() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ p: String) throws -> String { try String(contentsOf: root.appendingPathComponent(p), encoding: .utf8) }
        XCTAssertTrue(try src("Sources/Classic/ClassicLibrary.swift").contains("Save as view"))
        XCTAssertTrue(try src("Sources/Classic/ClassicLibrary.swift").contains("AddedWithin.chipText"))
        XCTAssertTrue(try src("Sources/Classic/Glass3DCleanup.swift").contains("AddedWithin.admits"))
        XCTAssertTrue(try src("Sources/Classic/ClassicRoot.swift").contains("SavedViewOrder.entries"))
        XCTAssertTrue(try src("Sources/Classic/ClassicToolbarClassic.swift").contains("SavedViewOrder.entries"))
        XCTAssertTrue(try src("Sources/Settings.swift").contains("SavedViewOrder.rows"))
        XCTAssertTrue(try src("Sources/Settings.swift").contains("SavedViewOrder.visibleRows"))
        XCTAssertTrue(try src("Sources/Settings.swift").contains("SavedViewOrder.merge"))
        XCTAssertTrue(try src("Sources/Settings.swift").contains("SavedViewOrder.hiddenNote"))
        XCTAssertTrue(try src("Sources/Emby.swift").contains("SavedViewQuery("))
        XCTAssertTrue(try src("Sources/Emby.swift").contains("AddedWithin.serverParams"))
        XCTAssertNotNil(HelpTopics.all.first { $0.id == "saved-views" })
    }
}

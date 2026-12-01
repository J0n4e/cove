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

    func testViewsGoRightAfterTheirLibrary() {
        let v1 = view("A", order: 0, id: "a"), v2 = view("B", lib: "TV Shows", type: "tvshows", order: 1, id: "b")
        let v3 = view("C", order: 2, id: "c")
        let ids = SavedViewOrder.insert(into: ["home", "m1", "t1", "nowplaying"], views: [v3, v2, v1], libs: [movies, shows], server: "s")
        XCTAssertEqual(ids, ["home", "m1", "view:a", "view:c", "t1", "view:b", "nowplaying"])
    }

    func testNewViewGoesLast() {
        XCTAssertEqual(SavedViewOrder.nextOrder([]), 0)
        XCTAssertEqual(SavedViewOrder.nextOrder([view(order: 0), view(order: 4)]), 5)
    }

    func testMoveLeftRightWithinTheLibrary() {
        let v = [view("A", order: 0, id: "a"), view("B", order: 1, id: "b"), view("T", lib: "TV Shows", type: "tvshows", order: 2, id: "t")]
        let m = SavedViewOrder.moved(v, id: "b", by: -1, libs: [movies, shows], server: "s")!
        XCTAssertEqual(SavedViewOrder.byLibrary(m, libs: [movies, shows], server: "s")["m1"]?.map(\.id), ["b", "a"])
        XCTAssertNil(SavedViewOrder.moved(v, id: "a", by: -1, libs: [movies, shows], server: "s"))   // already first
        XCTAssertNil(SavedViewOrder.moved(v, id: "t", by: 1, libs: [movies, shows], server: "s"))    // alone after its library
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

    // MARK: Wiring

    func testWiredEverywhere() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ p: String) throws -> String { try String(contentsOf: root.appendingPathComponent(p), encoding: .utf8) }
        XCTAssertTrue(try src("Sources/Classic/ClassicLibrary.swift").contains("Save as view"))
        XCTAssertTrue(try src("Sources/Classic/ClassicLibrary.swift").contains("AddedWithin.chipText"))
        XCTAssertTrue(try src("Sources/Classic/Glass3DCleanup.swift").contains("AddedWithin.admits"))
        XCTAssertTrue(try src("Sources/Classic/ClassicRoot.swift").contains("SavedViewOrder.byLibrary"))
        XCTAssertTrue(try src("Sources/Classic/ClassicToolbarClassic.swift").contains("SavedViewOrder.byLibrary"))
        XCTAssertTrue(try src("Sources/Emby.swift").contains("AddedWithin.serverParams"))
        XCTAssertNotNil(HelpTopics.all.first { $0.id == "saved-views" })
    }
}

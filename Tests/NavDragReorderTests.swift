import XCTest
@testable import Cove

/// Arranging the top bar / sidebar in the main window (NavArrange, NavArranger): the same prefs as Settings.
@MainActor
final class NavDragReorderTests: XCTestCase {
    private let fav = NavOrder.favorites, act = NavOrder.nowPlaying, dis = NavOrder.discover
    private let server = "https://emby.example.com"

    private func fresh() -> UserDefaults {
        let name = "NavDragReorderTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }
    private func lib(_ id: String, visible: Bool = true) -> LibPref { LibPref(id: id, name: id, title: id, visible: visible) }

    func testMoveGoesToTargetIndex() {
        XCTAssertEqual(NavArrange.moved(["a", "b", "c", "d"], "a", to: 2), ["b", "c", "a", "d"])
        XCTAssertEqual(NavArrange.moved(["a", "b", "c", "d"], "d", to: 0), ["d", "a", "b", "c"])
        XCTAssertEqual(NavArrange.moved(["a", "b"], "a", to: 99), ["b", "a"])     // clamped
        XCTAssertEqual(NavArrange.moved(["a", "b"], "x", to: 0), ["a", "b"])      // unknown: unchanged
    }

    func testNavAndRowIdsRoundTrip() {
        for r in [fav, act, dis, "lib1", "view:abc"] { XCTAssertEqual(NavArrange.rowId(NavArrange.navId(r)), r) }
        XCTAssertEqual(NavArrange.navId(act), "nowplaying")
        XCTAssertEqual(NavArrange.navId(dis), DiscoverSection.navId)
    }

    /// A bar move is saved to the per-server order Settings reads, and Settings' table shows the same order as the bar.
    func testReorderPersistsToSharedPrefsAndSettingsMatchesBar() {
        let store = NavOrderStore(defaults: fresh())
        var libs = [lib("m"), lib("t"), lib("k")]
        let first = store.order(server: server, libIds: libs.map(\.id))
        let full = SavedViewOrder.rows(first, libIds: libs.map(\.id), views: [], libs: libs, server: server)
        let bar = NavArrange.shownRows(SavedViewOrder.entries(first, libs: libs, views: [], server: server), hiddenSections: [])
        XCTAssertEqual(bar, [dis, fav, "m", "t", "k", act])
        // drag Activity to the front, then Kids before Movies
        var s = NavArrange.moved(bar, act, to: 0)
        s = NavArrange.moved(s, "k", to: 3)
        let r = NavArrange.apply(SavedViewOrder.merge(s, into: full), libs: libs)
        store.save(r.order, server: server); libs = r.libs
        let saved = store.order(server: server, libIds: libs.map(\.id))
        XCTAssertEqual(saved, r.order)
        let settings = SavedViewOrder.visibleRows(SavedViewOrder.rows(saved, libIds: libs.map(\.id), views: [], libs: libs, server: server),
                                                  views: [], libs: libs, server: server)
        let barAfter = NavArrange.shownRows(SavedViewOrder.entries(saved, libs: libs, views: [], server: server), hiddenSections: [])
        XCTAssertEqual(barAfter, [act, dis, fav, "k", "m", "t"])
        XCTAssertEqual(settings, barAfter)   // one source for both
    }

    func testHideAndUnhideUseSettingsBoxes() {
        let d = fresh()
        XCTAssertTrue(NavArranger.hiddenSections(server: server, defaults: d).isEmpty)
        d.set(false, forKey: NavArranger.favoritesKey)
        d.set(false, forKey: DiscoverSection.shownKey(server))
        XCTAssertEqual(NavArranger.hiddenSections(server: server, defaults: d), [fav, dis])
        let libs = [lib("m"), lib("t", visible: false)]
        let e = SavedViewOrder.entries("", libs: libs, views: [], server: server)
        XCTAssertEqual(NavArrange.shownRows(e, hiddenSections: NavArranger.hiddenSections(server: server, defaults: d)), ["m", act])
        d.set(true, forKey: NavArranger.favoritesKey)
        XCTAssertEqual(NavArrange.shownRows(e, hiddenSections: NavArranger.hiddenSections(server: server, defaults: d)), [fav, "m", act])
    }

    func testCannotHideLastItem() {
        XCTAssertFalse(NavArrange.canHide("m", shown: ["m"]))
        XCTAssertTrue(NavArrange.canHide("m", shown: ["m", act]))
        XCTAssertFalse(NavArrange.canHide("x", shown: ["m", act]))
    }

    func testHidingSelectedSwitchesSelectionSafely() {
        XCTAssertEqual(NavArrange.selection(afterHiding: "m", sel: "m", shown: ["m", "t"]), "t")
        XCTAssertEqual(NavArrange.selection(afterHiding: act, sel: "nowplaying", shown: ["m", act]), "m")
        XCTAssertEqual(NavArrange.selection(afterHiding: "m", sel: "t", shown: ["m", "t"]), "t")   // not selected: unchanged
        XCTAssertEqual(NavArrange.selection(afterHiding: "m", sel: "m", shown: ["m"]), "home")
    }

    func testResetRestoresDefaultOrder() {
        let store = NavOrderStore(defaults: fresh())
        let libs = [lib("k"), lib("m"), lib("t")]
        store.save([act, "k", fav, "m", "t"].joined(separator: ","), server: server)
        store.save(NavArrange.defaultOrder, server: server)
        let reset = NavArrange.defaultLibs(libs, serverOrder: ["m", "t", "k"])
        XCTAssertEqual(reset.map(\.id), ["m", "t", "k"])
        let o = store.order(server: server, libIds: reset.map(\.id))
        XCTAssertEqual(o, "")   // kept empty, not re-seeded
        XCTAssertEqual(NavOrder.rows(o, libIds: reset.map(\.id)), [dis, fav, "m", "t", "k", act])
        XCTAssertEqual(NavArrange.defaultLibs(libs, serverOrder: []).map(\.id), ["k", "m", "t"])   // offline: unchanged
    }

    func testSidebarReorderStaysWithinSection() {
        // Discover, Favorites above MY MEDIA; then m, t, Activity
        let entries = [dis, fav, "m", "t", act]
        let shown = entries
        XCTAssertEqual(NavArrange.sidebarMoved(entries: entries, shown: shown, fav, to: 0), [fav, dis, "m", "t", act])
        // Favorites can't leave the top section: clamped to its last place
        XCTAssertEqual(NavArrange.sidebarMoved(entries: entries, shown: shown, fav, to: 4), shown)
        // a library can't go above the header
        XCTAssertEqual(NavArrange.sidebarMoved(entries: entries, shown: shown, "t", to: 0), [dis, fav, "t", "m", act])
        // Activity in MY MEDIA can't become the section's first row (it would jump above the header)
        XCTAssertEqual(NavArrange.sidebarMoved(entries: entries, shown: shown, act, to: 2), [dis, fav, "m", act, "t"])
        XCTAssertEqual(NavArrange.sidebarMoved(entries: entries, shown: shown, "x", to: 0), nil)
    }

    func testApplyKeepsLibrariesInRowOrder() {
        let r = NavArrange.apply([fav, "t", act, "m"], libs: [lib("m"), lib("t"), lib("z")])
        XCTAssertEqual(r.order, [fav, "t", act, "m"].joined(separator: ","))
        XCTAssertEqual(r.libs.map(\.id), ["t", "m", "z"])
    }

    func testHelpMentionsDragToArrange() {
        let text = HelpTopics.all.map { t in t.sections.flatMap { $0.blocks }.map { "\($0)" }.joined() }.joined()
        XCTAssertTrue(text.contains("drag a top-bar tab down out of the bar to hide it"))
        XCTAssertTrue(text.contains("Show Hidden and Reset Order"))
    }
}

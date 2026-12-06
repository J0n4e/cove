import XCTest
@testable import Cove

final class DiscoverNavTests: XCTestCase {
    private let dis = NavOrder.discover, fav = NavOrder.favorites, act = NavOrder.nowPlaying
    private let server = "https://Jf.example.com/"

    private func fresh() -> UserDefaults {
        let name = "DiscoverNavTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testSectionRightAfterHomeByDefault() {
        XCTAssertTrue(NavOrder.sections.contains(dis))
        XCTAssertEqual(NavOrder.rows("", libIds: ["m", "t"]).first, dis)
        // An order saved before Discover existed: it still comes first, nothing else moves
        XCTAssertEqual(NavOrder.rows([act, "m", fav, "t"].joined(separator: ","), libIds: ["m", "t"]), [dis, act, "m", fav, "t"])
        let entries = SavedViewOrder.entries("", libs: [LibPref(id: "m", name: "Movies", title: "Movies")], views: [], server: server)
        XCTAssertEqual(entries.first?.id, dis)
        XCTAssertEqual(SavedViewOrder.entries("", libs: [], views: [], server: server, home: true).count, 0, "no Home row")
    }

    func testReorderedThroughTheSameStoreAsLibraries() {
        let d = fresh()
        NavOrder.save(["m", dis, "t", fav, act].joined(separator: ","), server: server, defaults: d)
        let stored = NavOrder.stored(server: server, libIds: ["m", "t"], defaults: d)
        XCTAssertEqual(NavOrder.rows(stored, libIds: ["m", "t"]), ["m", dis, "t", fav, act])
        XCTAssertEqual(NavOrder.after("m", NavOrder.rows(stored, libIds: ["m", "t"])), [dis])
        // Per server: another server still has it after Home
        XCTAssertEqual(NavOrder.rows(NavOrder.stored(server: "https://emby.example.com", libIds: ["e"], defaults: fresh()), libIds: ["e"]).first, dis)
        // Drag in Settings → Libraries: merge keeps it where it was dropped
        let merged = SavedViewOrder.merge(["t", dis, "m", fav, act], into: [dis, fav, "m", "t", act])
        XCTAssertEqual(merged, ["t", dis, "m", fav, act])
    }

    @MainActor func testRenamableAndHideablePerServer() {
        let d = fresh()
        let s = DiscoverSectionStore(defaults: d)
        XCTAssertEqual(s.title(server: server), "Discover")
        XCTAssertTrue(s.shown(server: server))
        s.setTitle("For you", server: server)
        s.setShown(false, server: server)
        XCTAssertEqual(s.title(server: "https://jf.example.com"), "For you")   // same server, normalised
        XCTAssertFalse(s.shown(server: "https://jf.example.com"))
        XCTAssertEqual(s.title(server: "https://emby.example.com"), "Discover") // other server untouched
        XCTAssertTrue(s.shown(server: "https://emby.example.com"))
        s.setTitle("   ", server: server)
        XCTAssertEqual(s.title(server: server), "Discover", "blank name falls back")
        XCTAssertEqual(DiscoverSection.navId, "discover")
        XCTAssertTrue(NavState.fixedPages.contains(DiscoverSection.navId))
        XCTAssertEqual(NavState.selection(DiscoverSection.navId, libIds: ["m"]), DiscoverSection.navId)
    }

    func testEveryNavRendererShowsIt() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ p: String) throws -> String { try String(contentsOf: root.appendingPathComponent(p), encoding: .utf8) }
        let classicRoot = try src("Sources/Classic/ClassicRoot.swift")
        let classicBar = try src("Sources/Classic/ClassicToolbarClassic.swift")
        // Sidebar + Clean bar (ClassicRoot) and Classic bar (ClassicToolbarClassic): each renders the section
        XCTAssertEqual(classicRoot.components(separatedBy: "id == NavOrder.discover").count - 1, 2, "sidebar and Clean bar")
        XCTAssertTrue(classicBar.contains("id == NavOrder.discover"), "Classic toolbar style")
        for s in [classicRoot, classicBar] {
            XCTAssertTrue(s.contains("discoverSection.shown(server: emby.server)"), "hidden in Settings → hidden in the bar")
            XCTAssertTrue(s.contains("discoverSection.title(server: emby.server)"), "renamed in Settings → renamed in the bar")
        }
        XCTAssertTrue(classicRoot.contains("sel == DiscoverSection.navId { ClassicDiscoverView() }"), "the page")
        // The Clean bar's tabs (and the ⋯ More menu, the gliding pill) come from the same entries list
        XCTAssertTrue(classicRoot.contains(".tabPillAnchor(e.id)"))
        let settings = try src("Sources/Settings.swift")
        XCTAssertTrue(settings.contains("NavOrder.discover"), "Settings → Libraries lists it")
        XCTAssertTrue(settings.contains("discoverOptions()"))
        let help = HelpTopics.all.first { $0.id == "discover" }
        XCTAssertNotNil(help)
        XCTAssertTrue(HelpTopics.all.first { $0.id == "settings" }!.bodyText.contains("Discover"))
    }
}

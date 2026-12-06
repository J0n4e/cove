import XCTest
@testable import Cove

final class NavOrderPerServerTests: XCTestCase {
    private let fav = NavOrder.favorites, act = NavOrder.nowPlaying, dis = NavOrder.discover
    private let emby = "https://Emby.example.com/", jelly = "https://jf.example.com"

    private func fresh() -> UserDefaults {
        let name = "NavOrderPerServerTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func setServers(_ d: UserDefaults, active: String) {
        let list = [SavedServer(url: emby, name: "E", user: "u"), SavedServer(url: jelly, name: "J", user: "u")]
        d.set(try! JSONEncoder().encode(list), forKey: ServerStore.listKey)
        d.set(active, forKey: "server")
    }

    func testServerKeyIsNormalised() {
        XCTAssertEqual(NavOrder.serverKey(" https://Emby.example.com// "), "navOrder.https://emby.example.com")
        XCTAssertEqual(NavOrder.serverKey(emby), NavOrder.serverKey("https://emby.example.com"))
    }

    func testReorderOnOneServerDoesNotChangeTheOther() {
        let d = fresh()
        NavOrder.save([fav, "e1", "e2", act].joined(separator: ","), server: emby, defaults: d)
        NavOrder.save([fav, "j1", act, "j2"].joined(separator: ","), server: jelly, defaults: d)
        NavOrder.save([act, "e2", "e1", fav].joined(separator: ","), server: emby, defaults: d)
        XCTAssertEqual(NavOrder.stored(server: jelly, libIds: ["j1", "j2"], defaults: d), [fav, "j1", act, "j2"].joined(separator: ","))
        XCTAssertEqual(NavOrder.rows(NavOrder.stored(server: jelly, libIds: ["j1", "j2"], defaults: d), libIds: ["j1", "j2"]),
                       [dis, fav, "j1", act, "j2"])
        XCTAssertNil(d.string(forKey: NavOrder.key), "legacy key is never written by a per-server save")
    }

    func testMigrationFromLegacyWithMixedIds() {
        let d = fresh()
        // Saved on Jellyfin last: Activity ended up after a Jellyfin library, Favorites at the very top.
        d.set([fav, "e1", "e2", "j1", act, "j2", "view:v1"].joined(separator: ","), forKey: NavOrder.key)
        setServers(d, active: jelly)
        NavOrder.recordLegacyOnce(d)
        let j = NavOrder.stored(server: jelly, libIds: ["j1", "j2"], defaults: d)
        XCTAssertEqual(NavOrder.rows(j, libIds: ["j1", "j2"]), [dis, fav, "j1", act, "j2"], "active server keeps what it showed")
        XCTAssertFalse(j.contains("e1"))
        XCTAssertTrue(j.contains("view:v1"))
        let e = NavOrder.stored(server: emby, libIds: ["e1", "e2"], defaults: d)
        XCTAssertEqual(NavOrder.rows(e, libIds: ["e1", "e2"]), [dis, fav, "e1", "e2", act])
        XCTAssertNotNil(d.string(forKey: NavOrder.key), "legacy kept for rollback")
    }

    func testSectionAnchoredToForeignLibraryTakesUsualPlace() {
        // Emby has no library before Activity/Favorites: anchors are Jellyfin's, so on Emby they go to their usual place.
        let legacy = ["j1", fav, "j2", act, "e1", "e2"].joined(separator: ",")
        let e = NavOrder.seed(legacy: legacy, libIds: ["e1", "e2"], visible: false)
        XCTAssertEqual(NavOrder.rows(e, libIds: ["e1", "e2"]), [dis, fav, "e1", "e2", act])
        // A section that was genuinely on top (no library before it at all) stays on top.
        let top = NavOrder.seed(legacy: [act, "j1", "e1"].joined(separator: ","), libIds: ["e1"], visible: false)
        XCTAssertEqual(NavOrder.rows(top, libIds: ["e1"]), [dis, act, fav, "e1"])
    }

    func testNewServerSeededFromActiveSections() {
        let d = fresh()
        NavOrder.recordLegacyOnce(d)   // nothing legacy
        NavOrder.save([act, "e1", fav].joined(separator: ","), server: emby, defaults: d)
        let j = NavOrder.stored(server: jelly, libIds: ["j1"], defaults: d)
        XCTAssertEqual(NavOrder.rows(j, libIds: ["j1"]), [dis, act, fav, "j1"])
        XCTAssertNotNil(d.string(forKey: NavOrder.serverKey(jelly)))
        // An unseen server with no active order: Favorites first, Activity last.
        let d2 = fresh()
        XCTAssertEqual(NavOrder.rows(NavOrder.stored(server: jelly, libIds: ["j1"], defaults: d2), libIds: ["j1"]), [dis, fav, "j1", act])
    }

    func testNotPersistedBeforeLibrariesLoad() {
        let d = fresh()
        _ = NavOrder.stored(server: emby, libIds: [], defaults: d)
        XCTAssertNil(d.string(forKey: NavOrder.serverKey(emby)))
    }

    func testMoveActivityLastOnlyTouchesLegacy() {
        let d = fresh()
        NavOrder.save([act, "e1"].joined(separator: ","), server: emby, defaults: d)
        d.set([act, "e1"].joined(separator: ","), forKey: NavOrder.key)
        NavOrder.moveActivityLastOnce(d)
        XCTAssertEqual(d.string(forKey: NavOrder.serverKey(emby)), [act, "e1"].joined(separator: ","))
        XCTAssertEqual(d.string(forKey: NavOrder.key), ["e1", act].joined(separator: ","))
    }

    func testDeletingViewRemovesItFromEveryServer() {
        let d = fresh()
        NavOrder.save("e1,view:x,e2", server: emby, defaults: d)
        NavOrder.save("view:x,j1", server: jelly, defaults: d)
        NavOrder.removeEverywhere("view:x", defaults: d)
        XCTAssertEqual(d.string(forKey: NavOrder.serverKey(emby)), "e1,e2")
        XCTAssertEqual(d.string(forKey: NavOrder.serverKey(jelly)), "j1")
    }

    func testNoViewReadsTheGlobalKeyDirectly() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for f in files {
            let s = try String(contentsOf: f, encoding: .utf8)
            XCTAssertFalse(s.contains("@AppStorage(NavOrder.key)"), "\(f.lastPathComponent) reads the global nav order")
            if f.lastPathComponent != "NavOrderStore.swift" && f.lastPathComponent != "Emby.swift" {
                XCTAssertFalse(s.contains("forKey: NavOrder.key"), "\(f.lastPathComponent) uses the global nav order key")
            }
        }
        let root2 = try String(contentsOf: root.appendingPathComponent("Classic/ClassicRoot.swift"), encoding: .utf8)
        XCTAssertTrue(root2.contains("navStore.order(server: emby.server"), "views read the ACTIVE server's order")
    }
}

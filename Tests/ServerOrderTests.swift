import XCTest
@testable import Cove

/// The servers' order in the profile menu: dragging, saving, and what must leave it alone.
final class ServerOrderTests: XCTestCase {
    private func server(_ n: String, token: String? = nil) -> SavedServer {
        SavedServer(url: "https://\(n).example", name: n, user: "u", token: token, userId: "1")
    }

    func testMoved() {
        let l = ["a", "b", "c", "d"]
        XCTAssertEqual(ServerOrder.moved(l, from: 0, to: 2), ["b", "c", "a", "d"])
        XCTAssertEqual(ServerOrder.moved(l, from: 3, to: 0), ["d", "a", "b", "c"])
        XCTAssertEqual(ServerOrder.moved(l, from: 1, to: 1), l)
        XCTAssertEqual(ServerOrder.moved(l, from: 1, to: 4), l)
        XCTAssertEqual(ServerOrder.moved(l, from: -1, to: 0), l)
        XCTAssertEqual(ServerOrder.moved([String](), from: 0, to: 0), [])
    }

    func testArrangedKeepsTheCurrentEntries() {
        // the sign-in changed and a server was added while the drag ran
        let now = [server("a", token: "new"), server("b"), server("c")]
        let out = ServerOrder.arranged(now, by: ["https://b.example", "https://gone.example", "https://a.example"])
        XCTAssertEqual(out.map(\.name), ["b", "a", "c"])
        XCTAssertEqual(out[1].token, "new")
    }

    func testNoHandleForOneServer() {
        XCTAssertFalse(ServerOrder.showsHandles(count: 0))
        XCTAssertFalse(ServerOrder.showsHandles(count: 1))
        XCTAssertTrue(ServerOrder.showsHandles(count: 2))
    }

    @MainActor func testDragStepIsOneRow() {
        let step = Glass3DProfileMenu.rowHeight + Glass3DProfileMenu.rowSpacing
        XCTAssertEqual(LibraryOptionsEdit.dragTarget(from: 0, translation: step, step: step, count: 3), 1)
        XCTAssertEqual(LibraryOptionsEdit.dragTarget(from: 0, translation: step * 9, step: step, count: 3), 2, "never below the last server")
        XCTAssertEqual(LibraryOptionsEdit.dragTarget(from: 2, translation: -step * 9, step: step, count: 3), 0)
    }

    /// Saved, reopened, settings Load and Reset: the user's order, each server with its own sign-in
    func testOrderSurvivesSaveLoadAndReset() throws {
        let name = "cove.tests.order.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        let list = ServerOrder.moved([server("a", token: "A"), server("b", token: "B"), server("c", token: "C")], from: 2, to: 0)
        XCTAssertTrue(ServerStore.save(list, to: d))
        func read() -> [SavedServer] { ServerStore.load(from: d, server: "https://b.example", userId: "1") }
        XCTAssertEqual(read().map(\.name), ["c", "a", "b"], "the server in use isn't moved to the front")
        XCTAssertEqual(read().map(\.token), ["C", "A", "B"])
        SettingsBackup.load(["servers": Data(), "accent": "blue"], into: d, current: d.persistentDomain(forName: name) ?? [:])
        XCTAssertEqual(read().map(\.name), ["c", "a", "b"])
        SettingsBackup.reset(d)
        XCTAssertEqual(read().map(\.name), ["c", "a", "b"])
    }

    func testAddServerStaysLast() {
        let i = ProfileMenuInput(name: "", jellyfin: true, admin: false, hasPicture: false,
                                 servers: [.init(id: "https://b", name: "B"), .init(id: "https://a", name: "A")], currentServer: "https://a")
        let r = ProfileMenuSpec.rows(.servers, i)
        XCTAssertEqual(r.map { ProfileMenuSpec.title($0) }, ["B", "A", "Add server…"])
    }
}

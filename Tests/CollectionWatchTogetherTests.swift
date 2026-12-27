import XCTest
@testable import Cove

/// v1.20.5 beta 16: Watch together on collection (BoxSet) pages plays the collection queue for the group.
@MainActor
final class CollectionWatchTogetherTests: XCTestCase {
    private func item(_ id: String, _ type: String) -> Item {
        try! JSONDecoder().decode(Item.self, from: Data("{\"Id\":\"\(id)\",\"Name\":\"\(id)\",\"Type\":\"\(type)\"}".utf8))
    }
    private func source(_ f: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
    }

    func testVisibility() {
        let box = item("b", "BoxSet"), films = [item("m1", "Movie"), item("m2", "Movie")]
        XCTAssertTrue(CollectionPlay.watchTogetherShown(isJellyfin: true, syncPlay: true, item: box, films: films))
        XCTAssertFalse(CollectionPlay.watchTogetherShown(isJellyfin: true, syncPlay: true, item: box, films: []))
        XCTAssertFalse(CollectionPlay.watchTogetherShown(isJellyfin: false, syncPlay: true, item: box, films: films))   // Emby
        XCTAssertFalse(CollectionPlay.watchTogetherShown(isJellyfin: true, syncPlay: false, item: box, films: films))   // no access
        XCTAssertTrue(CollectionPlay.watchTogetherShown(isJellyfin: true, syncPlay: true, item: films[0], films: []))  // movies unchanged
    }

    func testGroupStartsAtResumeFilmAndPosition() throws {
        let box = item("b", "BoxSet"), films = [item("m1", "Movie"), item("m2", "Movie"), item("m3", "Movie")]
        let g = try XCTUnwrap(CollectionPlay.groupStart(collection: box, films: films, position: { $0.Id == "m3" ? 4378 : 0 }))
        XCTAssertEqual(g.queue.ids, ["m1", "m2", "m3"])
        XCTAssertEqual(g.queue.index, 2)
        XCTAssertEqual(g.start, 4378)
        XCTAssertEqual(Int64(g.start * SyncPlayGroup.ticksPerSecond), 43_780_000_000)
        let fresh = try XCTUnwrap(CollectionPlay.groupStart(collection: box, films: films, position: { _ in 0 }))
        XCTAssertEqual(fresh.queue.index, 0); XCTAssertEqual(fresh.start, 0)
        XCTAssertNil(CollectionPlay.groupStart(collection: box, films: [], position: { _ in 0 }))
    }

    func testFromTheBeginningStartsAtTheFirstFilm() throws {
        let box = item("b", "BoxSet"), films = [item("m1", "Movie"), item("m2", "Movie")]
        let g = try XCTUnwrap(CollectionPlay.groupStart(collection: box, films: films, position: { $0.Id == "m2" ? 60 : 0 }))
        XCTAssertEqual(g.queue.index, 1)
        let first = SyncPlayGroupPicker.fromFirst(g.queue)
        XCTAssertEqual(first.index, 0)
        XCTAssertEqual(first.ids, ["m1", "m2"])
    }

    func testThePlayerOffersWatchTogetherOutsideAGroup() throws {
        let p = try source("Sources/Classic/ClassicPlayer.swift")
        XCTAssertTrue(p.contains("syncPlayOnly: !canStartGroup"))
        XCTAssertTrue(p.contains("SyncPlayPlayerButton(group: emby.syncPlay.group, always: canStartGroup)"))
    }

    func testWiring() throws {
        let d = try source("Sources/Classic/ClassicDetail.swift")
        XCTAssertTrue(d.contains("if item.isBox { WatchTogetherButton(item: item, start: 0, classic: true, films: model.kids) }"))
        let v = try source("Sources/SyncPlay/SyncPlayViews.swift")
        XCTAssertTrue(v.contains("queue: q.ids, index: q.index"))
        XCTAssertTrue(v.contains("CollectionPlay.groupQueue = q"))
        XCTAssertTrue(try source("Sources/Help/HelpTopics.swift").contains("On a collection page, Watch together"))
    }
}

import XCTest
@testable import Cove

final class GroupCollectionsTests: XCTestCase {
    func testJellyfinUsesCollapseBoxSetItems() {
        let q = Emby.groupParams(true, types: "Movie", jellyfin: true)
        XCTAssertEqual(q["CollapseBoxSetItems"], "true")
        XCTAssertNil(q["GroupItemsIntoCollections"])
        XCTAssertNil(q["IncludeItemTypes"], "movies alone give the same collections, 4 times faster")
        XCTAssertEqual(Emby.groupParams(true, types: "Movie,Video", jellyfin: true)["IncludeItemTypes"], "Movie,Video,BoxSet")
    }
    func testEmbyUsesGroupItemsIntoCollections() {
        let q = Emby.groupParams(true, types: "Movie", jellyfin: false)
        XCTAssertEqual(q["GroupItemsIntoCollections"], "true")
        XCTAssertNil(q["CollapseBoxSetItems"])
        XCTAssertEqual(q["IncludeItemTypes"], "Movie,BoxSet")
    }
    func testBoxSetNotDuplicatedAndOffIsEmpty() {
        XCTAssertNil(Emby.groupParams(true, types: "Movie,BoxSet", jellyfin: true)["IncludeItemTypes"])
        XCTAssertTrue(Emby.groupParams(false, types: "Movie", jellyfin: true).isEmpty)
        XCTAssertTrue(Emby.groupParams(false, types: "Movie", jellyfin: false).isEmpty)
    }
}

import XCTest
@testable import Cove

/// Which pictures download when: the screen first, then what comes next, then quietly the rest; nothing ahead in a film.
final class ImageLoadingTests: XCTestCase {
    private func lane(onScreen: Int = 0, soon: Int = 0, soonRunning: Int = 0, quiet: Int = 0, quietRunning: Int = 0,
                      playing: Bool = false, room: Bool = true) -> ImageCache.Lane? {
        ImageCache.nextLane(onScreen: onScreen, soon: soon, soonRunning: soonRunning, quiet: quiet, quietRunning: quietRunning,
                            playing: playing, room: room)
    }

    func testTheScreenComesFirst() {
        XCTAssertNil(lane(onScreen: 1, soon: 10, quiet: 10))
        XCTAssertEqual(lane(soon: 10, quiet: 10), .soon)
    }

    func testLimits() {
        XCTAssertEqual(lane(soon: 1, soonRunning: ImageCache.soonLimit - 1), .soon)
        XCTAssertNil(lane(soon: 1, soonRunning: ImageCache.soonLimit))
        XCTAssertNil(lane(soonRunning: 1, quiet: 5), "quiet only when nothing else runs")
        XCTAssertEqual(lane(quiet: 5, quietRunning: 1), .quiet)
        XCTAssertNil(lane(quiet: 5, quietRunning: ImageCache.quietLimit))
        XCTAssertNil(lane())
    }

    func testNothingAheadDuringAFilm() {
        XCTAssertNil(lane(soon: 10, quiet: 10, playing: true))
    }

    func testSavingAheadStopsBeforeTheDiskLimit() {
        XCTAssertNil(lane(quiet: 5, room: false))
        XCTAssertEqual(lane(soon: 5, room: false), .soon, "what is about to be seen still loads")
        XCTAssertEqual(ImageCache.diskLimit, 1024 * 1024 * 1024)
        XCTAssertTrue(ImageCache.hasRoom(used: 500 * 1024 * 1024, limit: ImageCache.diskLimit))
        XCTAssertFalse(ImageCache.hasRoom(used: 900 * 1024 * 1024, limit: ImageCache.diskLimit))
    }

    /// The pictures saved before this version are still found: same size, quality and tag in the link
    @MainActor func testLinksAreUnchanged() throws {
        let e = Emby()
        e.server = "https://h"
        let it = try JSONDecoder().decode(Item.self, from: Data(#"{"Id":"il1","Name":"n","ImageTags":{"Primary":"new"}}"#.utf8))
        Emby.remember([it])
        XCTAssertEqual(e.image("il1", width: 360)?.absoluteString, "https://h/Items/il1/Images/Primary?maxWidth=360&quality=80&tag=new")
        // A saved list never brings an older picture back
        let old = try JSONDecoder().decode(Item.self, from: Data(#"{"Id":"il1","Name":"n","ImageTags":{"Primary":"old"}}"#.utf8))
        Emby.remember([old], saved: true)
        XCTAssertTrue(e.image("il1", width: 360)?.absoluteString.hasSuffix("tag=new") ?? false)
    }
}

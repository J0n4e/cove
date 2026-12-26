import XCTest
@testable import Cove

final class AirPlayReadAheadTests: XCTestCase {
    typealias P = AirPlayReadAheadPlan

    func testWindowFollowsThePlaylist() {
        var p = P()
        p.add(["init.m3u8"] + (0..<10).map { "s\($0).mp4" })
        XCTAssertEqual(p.window(from: "s2.mp4"), ["s2.mp4", "s3.mp4", "s4.mp4", "s5.mp4", "s6.mp4", "s7.mp4"])
        XCTAssertEqual(p.window(from: "s9.mp4"), ["s9.mp4"])
        XCTAssertEqual(p.window(from: "other.mp4"), [])
    }

    func testSubtitlesAreNotLoadedAhead() {
        var p = P()
        p.add(["a.vtt", "b.vtt", "c.vtt"])
        XCTAssertEqual(p.window(from: "a.vtt"), [])
    }

    func testAtMostThreeAtOnceInOrder() {
        let w = ["a", "b", "c", "d", "e"]
        XCTAssertEqual(P.toStart(window: w, known: [], running: 0, held: 0), ["a", "b", "c"])
        XCTAssertEqual(P.toStart(window: w, known: ["a", "b"], running: 1, held: 0), ["c", "d"])
        XCTAssertEqual(P.toStart(window: w, known: ["a", "b", "c"], running: 3, held: 0), [])
    }

    func testTheOneAskedForAlwaysStarts() {
        XCTAssertEqual(P.toStart(window: ["a", "b"], known: [], running: 3, held: P.maxBytes), ["a"])
    }
}

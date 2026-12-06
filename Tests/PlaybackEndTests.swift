import XCTest
@testable import Cove

/// A stray "played to end" (another item, or a resume stream right after its seek) must not start the next film.
final class PlaybackEndTests: XCTestCase {
    private func source(_ f: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
    }

    func testRealEndAccepted() {
        XCTAssertTrue(PlaybackEnd.accept(sameItem: true, time: 5221, duration: 5225))
        XCTAssertTrue(PlaybackEnd.accept(sameItem: true, time: 5225, duration: 5225))
    }

    func testResumeJustSeekedIsNotTheEnd() {
        // The bug: resume at 1:00:12 of an ~87 min film, end posted at once
        XCTAssertFalse(PlaybackEnd.accept(sameItem: true, time: 3612.27, duration: 5225))
        XCTAssertFalse(PlaybackEnd.accept(sameItem: true, time: 0, duration: 5225))
    }

    func testOtherItemIgnored() {
        XCTAssertFalse(PlaybackEnd.accept(sameItem: false, time: 5225, duration: 5225))
    }

    func testUnknownDurationIgnored() {
        XCTAssertFalse(PlaybackEnd.accept(sameItem: true, time: 10, duration: .nan))
        XCTAssertFalse(PlaybackEnd.accept(sameItem: true, time: 10, duration: .infinity))
        XCTAssertFalse(PlaybackEnd.accept(sameItem: true, time: 10, duration: 0))
    }

    func testPlayerFiltersEndNotification() throws {
        let s = try source("Sources/Classic/ClassicPlayer.swift")
        XCTAssertTrue(s.contains("guard model.acceptEnd(n.object as AnyObject?) else { return }"))
    }
}

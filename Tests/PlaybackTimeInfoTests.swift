import XCTest
@testable import Cove

/// Playback info: position and remaining time with the end clock time (owner).
final class PlaybackTimeInfoTests: XCTestCase {
    func testPosition() {
        XCTAssertEqual(PlaybackTimeInfo.position(time: 5652, duration: 9198), "1:34:12 of 2:33:18 (61%)")
        XCTAssertNil(PlaybackTimeInfo.position(time: 10, duration: 0))
    }

    func testRemainingAndEndTime() {
        let utc = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 23 * 3600 + 55 * 60 + 54)   // 23:55:54 UTC
        XCTAssertEqual(PlaybackTimeInfo.remaining(time: 0, duration: 3546, now: now, timeZone: utc),
                       "59:06 left · ends at 00:55")
        XCTAssertEqual(PlaybackTimeInfo.remaining(time: 9999, duration: 100, now: now, timeZone: utc),
                       "0:00 left · ends at 23:55")
        XCTAssertNil(PlaybackTimeInfo.remaining(time: 0, duration: .nan, now: now))
    }
}

import XCTest
@testable import Cove

/// A cast that never starts without a receiver error (owner's log: Jellyfin, copied 18-20 MB segments).
final class CastStallTests: XCTestCase {
    func testOwnerLogIsAStall() {
        // Last segment done 18 s after the LOAD, then nothing: caught at 24 s
        XCTAssertFalse(CastTranscode.stalled(sinceLoad: 18, relayIdle: 0))
        XCTAssertFalse(CastTranscode.stalled(sinceLoad: 22, relayIdle: 4))
        XCTAssertTrue(CastTranscode.stalled(sinceLoad: 24, relayIdle: 6))
    }

    func testSlowButBusyLoadGetsMoreTime() {
        XCTAssertFalse(CastTranscode.stalled(sinceLoad: 40, relayIdle: 0))
        XCTAssertTrue(CastTranscode.stalled(sinceLoad: 45, relayIdle: 0))
        XCTAssertFalse(CastTranscode.stalled(sinceLoad: 30, relayIdle: nil))
        XCTAssertTrue(CastTranscode.stalled(sinceLoad: 45, relayIdle: nil))
    }

    func testBigCopiedSegmentsAreConverted() {
        // 3 Idiots on Jellyfin: 11.3 Mbps, keyframe segments up to 15 s
        let list = "#EXTM3U\n#EXTINF:10.417000, nodesc\na.ts\n#EXTINF:15.041000, nodesc\nb.ts\n#EXTINF:1.0,\nc.ts"
        XCTAssertEqual(AirPlayHLS.longestSegment(list), 15.041, accuracy: 0.001)
        XCTAssertEqual(AirPlayHLS.longestSegment("#EXTM3U"), 0)
        XCTAssertTrue(CastTranscode.tooBigToCopy(longestSegment: 15.041, bitrate: 11_271_488))
        XCTAssertFalse(CastTranscode.tooBigToCopy(longestSegment: 3, bitrate: 11_271_488))
        XCTAssertFalse(CastTranscode.tooBigToCopy(longestSegment: 10, bitrate: 4_000_000))
        XCTAssertFalse(CastTranscode.tooBigToCopy(longestSegment: 15, bitrate: nil))
        // A converted 3 s segment stays under the limit
        XCTAssertFalse(CastTranscode.tooBigToCopy(longestSegment: 3, bitrate: CastTranscode.videoBitrate))
    }

    func testFreezeInTheMiddleOfAFilm() {
        XCTAssertFalse(CastTranscode.stalledMidFilm(buffering: 5, relayIdle: 8))
        XCTAssertFalse(CastTranscode.stalledMidFilm(buffering: 20, relayIdle: 0), "still loading")
        XCTAssertFalse(CastTranscode.stalledMidFilm(buffering: 20, relayIdle: nil))
        XCTAssertTrue(CastTranscode.stalledMidFilm(buffering: 12, relayIdle: 12))
    }

    func testForcedTranscodeAsksForAGoodPicture() {
        let q = CastTranscode.forceTranscode([URLQueryItem(name: "VideoBitRate", value: "1")])
        let vb = q.filter { $0.name.lowercased() == "videobitrate" }
        XCTAssertEqual(vb.map(\.value), [String(CastTranscode.videoBitrate)])
        XCTAssertGreaterThanOrEqual(CastTranscode.videoBitrate, 10_000_000)
    }
}

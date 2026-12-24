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

    func testForcedTranscodeAsksForAGoodPicture() {
        let q = CastTranscode.forceTranscode([URLQueryItem(name: "VideoBitRate", value: "1")])
        let vb = q.filter { $0.name.lowercased() == "videobitrate" }
        XCTAssertEqual(vb.map(\.value), [String(CastTranscode.videoBitrate)])
        XCTAssertGreaterThanOrEqual(CastTranscode.videoBitrate, 10_000_000)
    }
}

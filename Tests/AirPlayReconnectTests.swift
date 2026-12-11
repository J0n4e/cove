import XCTest
@testable import Cove

final class AirPlayReconnectTests: XCTestCase {
    typealias S = AirPlayReconnect.State

    func testEndClearsReuseAndMarksPickerForRebuild() {
        let s = AirPlayReconnect.ended(S(handoffPresent: true, pickerNeedsRebuild: false))
        XCTAssertFalse(s.handoffPresent)
        XCTAssertTrue(s.pickerNeedsRebuild)
    }
    func testStartKeepsPickerAfterRebuild() {
        let s = AirPlayReconnect.started(S(handoffPresent: false, pickerNeedsRebuild: true))
        XCTAssertFalse(s.pickerNeedsRebuild)
    }
    func testManyCyclesAlwaysEndClean() {
        var s = S(handoffPresent: false, pickerNeedsRebuild: false)
        for _ in 0..<5 {
            s = AirPlayReconnect.started(s); s.handoffPresent = true   // next episode stashed the player
            s = AirPlayReconnect.ended(s)
            XCTAssertEqual(s, S(handoffPresent: false, pickerNeedsRebuild: true))
            XCTAssertTrue(AirPlayReconnect.rebuildPicker(needsRebuild: s.pickerNeedsRebuild, externalActive: false))
        }
    }
    func testPickerNeverRebuiltWhileRouted() {
        XCTAssertFalse(AirPlayReconnect.rebuildPicker(needsRebuild: true, externalActive: true))
        XCTAssertFalse(AirPlayReconnect.rebuildPicker(needsRebuild: false, externalActive: false))
    }
    func testSecondSessionGetsNewPlayerNotStaleOne() {
        // after the first session ended, the next item must not reuse the old AirPlay player
        XCTAssertFalse(AirPlayReconnect.reuseHandoff(handoffPresent: false, fresh: false, sessionActive: false))
        XCTAssertFalse(AirPlayReconnect.reuseHandoff(handoffPresent: true, fresh: true, sessionActive: false))
        XCTAssertTrue(AirPlayReconnect.reuseHandoff(handoffPresent: true, fresh: true, sessionActive: true))
    }
    func testDroppedPlayerIsReleased() {
        XCTAssertTrue(AirPlayReconnect.releaseOnStop(stashed: false, keptForRestart: false))
        XCTAssertFalse(AirPlayReconnect.releaseOnStop(stashed: true, keptForRestart: false))
        XCTAssertFalse(AirPlayReconnect.releaseOnStop(stashed: false, keptForRestart: true))
    }
    func testShortIdStable() {
        let o = NSObject()
        XCTAssertEqual(AirPlayPicker.shortId(o), AirPlayPicker.shortId(o))
        XCTAssertEqual(AirPlayPicker.shortId(nil), "none")
    }
}

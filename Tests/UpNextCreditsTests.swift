import XCTest
@testable import Cove

/// Episode Up next: from a valid credits marker, else the last 30 s (PlayerUIModel.upNextStart).
final class UpNextCreditsTests: XCTestCase {
    private let d: Double = 1200   // 20 min episode

    func testValidMarkerStartsUpNextAtCredits() {
        XCTAssertEqual(PlayerUIModel.upNextStart(marker: 1100, duration: d), 1100)
        XCTAssertEqual(PlayerUIModel.upNextStart(marker: 900, duration: d), 900)   // exactly 75 %
        func show(_ t: Double) -> Bool {
            PlayerUIModel.showUpNext(isEpisode: true, hasNext: true, cancelled: false, time: t, duration: d, marker: 1100)
        }
        XCTAssertFalse(show(1099))   // seeking back before the credits hides it
        XCTAssertTrue(show(1100))
        XCTAssertTrue(show(1199.4))
        XCTAssertFalse(show(1199.5))
        XCTAssertFalse(PlayerUIModel.showUpNext(isEpisode: true, hasNext: true, cancelled: true, time: 1150, duration: d, marker: 1100))
        XCTAssertFalse(PlayerUIModel.showUpNext(isEpisode: true, hasNext: false, cancelled: false, time: 1150, duration: d, marker: 1100))
        XCTAssertEqual(PlayerUIModel.upNextLogLine(marker: 1100, duration: d), "up next: credits marker at 1100s")
    }

    func testTooEarlyMarkerFallsBackTo30s() {
        XCTAssertNil(PlayerUIModel.validCreditsMarker(899, duration: d))
        XCTAssertEqual(PlayerUIModel.upNextStart(marker: 600, duration: d), 1170)
        XCTAssertFalse(PlayerUIModel.showUpNext(isEpisode: true, hasNext: true, cancelled: false, time: 700, duration: d, marker: 600))
    }

    func testMissingMarkerKeeps30sRule() {
        XCTAssertEqual(PlayerUIModel.upNextStart(marker: nil, duration: d), 1170)
        XCTAssertFalse(PlayerUIModel.showUpNext(isEpisode: true, hasNext: true, cancelled: false, time: 1169, duration: d))
        XCTAssertTrue(PlayerUIModel.showUpNext(isEpisode: true, hasNext: true, cancelled: false, time: 1170, duration: d))
        XCTAssertEqual(PlayerUIModel.upNextLogLine(marker: nil, duration: d), "up next: last 30 s (no credits marker)")
    }

    func testMarkerTooCloseToEndFallsBack() {
        XCTAssertEqual(PlayerUIModel.validCreditsMarker(1190, duration: d), 1190)   // exactly 10 s before
        XCTAssertNil(PlayerUIModel.validCreditsMarker(1191, duration: d))
        XCTAssertNil(PlayerUIModel.validCreditsMarker(1250, duration: d))   // past the end
        XCTAssertEqual(PlayerUIModel.upNextStart(marker: 1195, duration: d), 1170)
        XCTAssertEqual(PlayerUIModel.upNextLogLine(marker: 1195, duration: d), "up next: last 30 s (no credits marker)")
    }

    func testCollectionRuleUnchanged() {
        XCTAssertEqual(CollectionPlay.creditsStart(marker: 600, duration: d), 600)
        XCTAssertEqual(CollectionPlay.creditsStart(marker: nil, duration: 7200), 6624)   // 8 % of 2 h = 576 s
    }
}

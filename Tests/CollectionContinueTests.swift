import XCTest
@testable import Cove

final class CollectionContinueTests: XCTestCase {
    private func films(_ n: Int) -> [Item] {
        (1...n).map { (i: Int) in try! JSONDecoder().decode(Item.self, from: Data(#"{"Id":"f\#(i)","Name":"Film \#(i)","Type":"Movie"}"#.utf8)) }
    }

    func testNothingWatchedStartsAtFirst() {
        XCTAssertEqual(CollectionPlay.continueIndex(films: films(5), played: { _ in false }), 0)
    }

    func testRewatchGoesOnAfterFirstFilm() {
        XCTAssertEqual(CollectionPlay.continueIndex(films: films(5), played: { $0.id == "f1" }), 1)
    }

    func testAfterLastWatchedNotFirstGap() {
        // 1 and 3 watched: carry on after 3, not back to 2
        XCTAssertEqual(CollectionPlay.continueIndex(films: films(5), played: { ["f1", "f3"].contains($0.id) }), 3)
    }

    func testAllWatchedOrLastWatchedStartsOver() {
        XCTAssertEqual(CollectionPlay.continueIndex(films: films(3), played: { _ in true }), 0)
        XCTAssertEqual(CollectionPlay.continueIndex(films: films(3), played: { $0.id == "f3" }), 0)
    }

    func testTip() {
        let f = films(3)
        XCTAssertEqual(CollectionPlay.playTip(films: f, start: 1), "Continues with Film 2")
        XCTAssertEqual(CollectionPlay.playTip(films: f, start: 0), "Plays every film from the first")
    }

    func testMenuRow() {
        XCTAssertEqual(Rewatch.title(.playFromStart, type: "BoxSet", name: "X"), "Play collection from the beginning")
        XCTAssertNil(Rewatch.tip(.playFromStart, type: "BoxSet", name: "X"))
        XCTAssertFalse(Rewatch.entries(type: "Series").contains(.playFromStart))
    }
}

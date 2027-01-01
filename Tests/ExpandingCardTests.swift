import XCTest
@testable import Cove

/// Poster hover "Expand": how far the cards of a Home row move.
final class ExpandingCardTests: XCTestCase {
    func testWideCardIsSixteenByNine() {
        XCTAssertEqual(ExpandMath.wide / ExpandMath.height, 16.0 / 9.0, accuracy: 0.001)
    }

    func testOpensToTheRightWhenThereIsRoom() {
        XCTAssertEqual(ExpandMath.shift(x: 166, visible: 0...1400, pointer: 240), 0)
    }

    func testLastPosterOpensToTheLeft() {
        // Ends at 1400: 1250 + 400 + 16 - 1400
        XCTAssertEqual(ExpandMath.shift(x: 1240, visible: 0...1400, pointer: 1300), 250)
        XCTAssertEqual(ExpandMath.shift(x: 1100, visible: 0...1400, pointer: 1150), 116)
    }

    func testStaysUnderThePointer() {
        // Coming from an open card on the right, the pointer is left of this card's place
        let s = ExpandMath.shift(x: 500, visible: 0...1400, pointer: 380)
        XCTAssertLessThanOrEqual(500 - s, 380)
        XCTAssertGreaterThanOrEqual(500 - s + ExpandMath.wide, 380)
        // and coming from the left, right of it
        let r = ExpandMath.shift(x: 1100, visible: 0...1400, pointer: 1390)
        XCTAssertGreaterThanOrEqual(1100 - r + ExpandMath.wide, 1390)
    }

    func testNeverFurtherThanItGrows() {
        XCTAssertEqual(ExpandMath.shift(x: 2000, visible: 0...1400, pointer: nil), 250)
        XCTAssertEqual(ExpandMath.shift(x: 0, visible: 0...300, pointer: 75), 0, "first card of a narrow window")
    }

    func testNeighboursMoveAside() {
        XCTAssertEqual(ExpandMath.offset(index: 3, open: nil, shift: 0), 0)
        XCTAssertEqual(ExpandMath.offset(index: 1, open: 2, shift: 100), -100)
        XCTAssertEqual(ExpandMath.offset(index: 2, open: 2, shift: 100), -100)
        XCTAssertEqual(ExpandMath.offset(index: 3, open: 2, shift: 100), 150)
        // The gap between neighbours stays the same: the open card is 250 wider
        XCTAssertEqual(ExpandMath.offset(index: 3, open: 2, shift: 100) - ExpandMath.offset(index: 2, open: 2, shift: 100), ExpandMath.extra)
    }
}

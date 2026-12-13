import XCTest
@testable import Cove

/// The collection deck opens on the film being watched (owner), not always on the first.
final class CollectionDeckStartTests: XCTestCase {
    private func films(_ n: Int) -> [Item] {
        (0..<n).compactMap { i in
            try? JSONDecoder().decode(Item.self, from: Data("{\"Id\":\"m\(i)\",\"Name\":\"Film \(i)\",\"Type\":\"Movie\"}".utf8))
        }
    }

    func testOpensOnTheFilmInProgress() {
        let m = films(5)
        XCTAssertEqual(CollectionPlay.deckStart(movies: m, resumeId: "m3", played: { _ in false }), 3)
    }

    func testElseFirstUnwatched() {
        let m = films(5)
        XCTAssertEqual(CollectionPlay.deckStart(movies: m, resumeId: nil, played: { ["m0", "m1"].contains($0.id) }), 2)
    }

    func testAllWatchedOrUnknownResumeFallsBackToFirst() {
        let m = films(3)
        XCTAssertEqual(CollectionPlay.deckStart(movies: m, resumeId: nil, played: { _ in true }), 0)
        XCTAssertEqual(CollectionPlay.deckStart(movies: m, resumeId: "other", played: { _ in true }), 0)
    }
}

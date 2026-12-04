import XCTest
@testable import Cove

/// Jellyfin collection posters get one silver disc per film (max 6, no text); Emby draws none (CoverArt bakes them).
final class CollectionDiscsTests: XCTestCase {
    private func source(_ f: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
    }

    func testDiscCountMapping() {
        XCTAssertEqual(CollectionDiscs.count(0), 0)
        XCTAssertEqual(CollectionDiscs.count(1), 1)
        XCTAssertEqual(CollectionDiscs.count(6), 6)
        XCTAssertEqual(CollectionDiscs.count(8), 6)
        XCTAssertEqual(CollectionDiscs.count(nil), 0)
        XCTAssertEqual(CollectionDiscs.count(-3), 0)
    }

    func testEmbyDrawsNothing() {
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: 8, knownFilms: 8, isJellyfin: false), 0)
    }

    func testJellyfinCollectionGetsDiscs() {
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: 3, knownFilms: nil, isJellyfin: true), 3)
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: 8, knownFilms: nil, isJellyfin: true), 6)
        // the films Cove already fetched win over ChildCount
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: 7, knownFilms: 5, isJellyfin: true), 5)
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: nil, knownFilms: nil, isJellyfin: true), 0)
    }

    func testNonCollectionsGetNoDiscs() {
        for t in ["Movie", "Series", "Season", "Episode", nil] as [String?] {
            XCTAssertEqual(CollectionDiscs.count(type: t, childCount: 4, knownFilms: 4, isJellyfin: true), 0)
        }
    }

    func testRowOverlapsAndFits() {
        XCTAssertEqual(CollectionDiscs.rowWidth(0, diameter: 30), 0)
        XCTAssertEqual(CollectionDiscs.rowWidth(1, diameter: 30), 30)
        XCTAssertLessThan(CollectionDiscs.stepShare, 1)   // each disc partly covers the previous one
        // 6 discs stay inside the poster width with room for the inset
        let w: CGFloat = 150
        XCTAssertLessThan(CollectionDiscs.rowWidth(6, diameter: w * CollectionDiscs.diameterShare), w - 2 * PosterBadges.inset)
    }

    func testOverlayHasNoTextAndIsWiredIntoPosterBadges() throws {
        let s = try source("Sources/Classic/Glass3DCollectionDiscs.swift")
        XCTAssertFalse(s.contains("Text("), "discs carry no numbers or text")
        XCTAssertTrue(s.contains("emby.isJellyfin"))
        XCTAssertTrue(try source("Sources/Classic/Glass3DPosterBadges.swift").contains("CollectionDiscsOverlay(item: item)"))
        XCTAssertTrue(try source("Sources/PosterGrid.swift").contains("discs: CollectionDiscs.count(item, emby: emby)"))
    }

    func testGridDecorKeyChangesWithDiscs() {
        let a = PosterGridCell.decorKey(played: false, unwatched: 0, fav: false, rating: nil, progress: 0, accent: "red")
        let b = PosterGridCell.decorKey(played: false, unwatched: 0, fav: false, rating: nil, progress: 0, accent: "red", discs: 3)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a, PosterGridCell.decorKey(played: false, unwatched: 0, fav: false, rating: nil, progress: 0,
                                                  accent: "red", discs: 0))
    }
}

import XCTest
@testable import Cove

/// Jellyfin collection posters get one silver disc with the film count inside, bottom-left; Emby draws none (CoverArt bakes them).
final class CollectionDiscsTests: XCTestCase {
    private func source(_ f: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
    }

    func testDiscCountMapping() {
        XCTAssertEqual(CollectionDiscs.count(0), 0)
        XCTAssertEqual(CollectionDiscs.count(1), 1)
        XCTAssertEqual(CollectionDiscs.count(6), 6)
        XCTAssertEqual(CollectionDiscs.count(nil), 0)
        XCTAssertEqual(CollectionDiscs.count(-3), 0)
    }

    func testEmbyDrawsNothing() {
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: 8, knownFilms: 8, isJellyfin: false), 0)
    }

    func testJellyfinCollectionGetsDiscs() {
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: 3, knownFilms: nil, isJellyfin: true), 3)
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: 8, knownFilms: nil, isJellyfin: true), 8)
        // the films Cove already fetched win over ChildCount
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: 7, knownFilms: 5, isJellyfin: true), 5)
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: nil, knownFilms: nil, isJellyfin: true), 0)
    }

    func testNonCollectionsGetNoDiscs() {
        for t in ["Movie", "Series", "Season", "Episode", nil] as [String?] {
            XCTAssertEqual(CollectionDiscs.count(type: t, childCount: 4, knownFilms: 4, isJellyfin: true), 0)
        }
    }

    func testOverlayIsWiredIntoPosterBadges() throws {
        XCTAssertTrue(try source("Sources/Classic/Glass3DCollectionDiscs.swift").contains("emby.isJellyfin"))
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

    // MARK: count badge

    func testCountIsNotCapped() {
        XCTAssertEqual(CollectionDiscs.count(12), 12)
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: 40, knownFilms: nil, isJellyfin: true), 40)
    }

    func testZeroOrUnknownShowsNoBadge() {
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: 0, knownFilms: nil, isJellyfin: true), 0)
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: nil, knownFilms: 0, isJellyfin: true), 0)
    }

    func testLabelIsTimesN() {
        XCTAssertEqual(CollectionDiscs.label(5), "×5")
        XCTAssertEqual(CollectionDiscs.label(12), "×12")
    }

    func testEmbyShowsNoBadge() {
        XCTAssertEqual(CollectionDiscs.count(type: "BoxSet", childCount: 5, knownFilms: 5, isJellyfin: false), 0)
    }

    func testBadgePlacedBottomLeftAndSmall() throws {
        XCTAssertEqual(CollectionDiscs.alignment, .bottomLeading)
        for w in [CGFloat(90), 150, 300] {
            let d = CollectionDiscs.diameter(posterWidth: w)
            XCTAssertGreaterThanOrEqual(d, 18)
            XCTAssertLessThanOrEqual(d, PosterBadges.size + 4)
        }
        let s = try source("Sources/Classic/Glass3DCollectionDiscs.swift")
        XCTAssertTrue(s.contains(".padding(PosterBadges.inset)"))
        XCTAssertFalse(s.contains("ForEach"), "one disc, not a row")
        XCTAssertFalse(s.contains("hole: false"), "the disc is drawn whole, hole included")
        XCTAssertTrue(s.contains("CollectionDisc(diameter: diameter)"), "full disc, nothing on top")
        XCTAssertTrue(s.contains("HStack(spacing: Glass3DTokens.Space.xs)"), "count sits beside the disc")
        XCTAssertTrue(s.contains(".g3Shadow(Glass3DTokens.shadowSmall)"))
        XCTAssertFalse(s.contains("Color.black.opacity(0.55)"), "no dark hub carrying the number")
        XCTAssertGreaterThanOrEqual(CollectionDiscs.textShare, 0.45)
        XCTAssertLessThanOrEqual(CollectionDiscs.textShare, 0.55)
    }

    // MARK: pill
    func testDiscAndCountShareOneBadgeGlassPill() throws {
        let s = try source("Sources/Classic/Glass3DCollectionDiscs.swift")
        XCTAssertTrue(s.contains(".background(PosterBadgeGlass(shape: Capsule()))"), "same backing as the ♡/✓ badges")
        XCTAssertEqual(s.components(separatedBy: "PosterBadgeGlass(").count - 1, 1, "one pill for disc and count")
        XCTAssertEqual(CollectionDiscs.pillHeight, PosterBadges.size)
        XCTAssertTrue(s.contains(".frame(height: CollectionDiscs.pillHeight)"))
        for w in [CGFloat(60), 150, 400] {
            XCTAssertLessThanOrEqual(CollectionDiscs.diameter(posterWidth: w),
                                     CollectionDiscs.pillHeight - 2 * CollectionDiscs.discInset)
        }
    }
}

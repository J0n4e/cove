import XCTest
@testable import Cove

/// Library grid spacing / corners / shadows and the A–Z index restyle.
@MainActor
final class GridSpacingAZTests: XCTestCase {
    // MARK: Grid
    func testGutterTokenInOwnerRange() {
        let g = Glass3DTokens.Space.posterGutter
        XCTAssertGreaterThanOrEqual(g, 16)
        XCTAssertLessThanOrEqual(g, 20)
        let grid = PosterGrid(emby: Emby(), items: [], open: { _ in })
        XCTAssertEqual(grid.spacing, g)
        XCTAssertEqual(grid.lineSpacing, g)
    }

    func testPosterSizeKeepsTwoByThreeAndColumnsAtLeastOne() {
        for w: CGFloat in [100, 150, 180] {
            let s = PosterGridMetrics.posterSize(width: w)
            XCTAssertEqual(s.height / s.width, 1.5, accuracy: 0.01)
        }
        XCTAssertEqual(PosterLook().size.height / PosterLook().size.width, 1.5, accuracy: 0.01)
        let g = Glass3DTokens.Space.posterGutter
        XCTAssertEqual(PosterGridMetrics.columns(width: 0, item: 150, gutter: g), 1)
        XCTAssertEqual(PosterGridMetrics.columns(width: 100, item: 150, gutter: g), 1)
        XCTAssertEqual(PosterGridMetrics.columns(width: 150 * 4 + g * 3, item: 150, gutter: g), 4)
        XCTAssertEqual(PosterGridMetrics.columns(width: 150 * 4 + g * 3 - 1, item: 150, gutter: g), 3)
        XCTAssertEqual(PosterGridMetrics.columns(width: .infinity, item: 150, gutter: g), 1)
    }

    func testPosterRadiusMatchesCastCards() {
        XCTAssertEqual(PosterLook().radius, Glass3DTokens.Radius.poster)
        XCTAssertEqual(Glass3DTokens.Radius.poster, 10)   // cast cards moved to 12 pt (v1.20.5); posters unchanged
    }

    func testDoubleShadowTokens() {
        let c = Glass3DTokens.PosterShadow.contact, a = Glass3DTokens.PosterShadow.ambient
        XCTAssertLessThan(c.radius, a.radius, "contact is tight, ambient wide")
        XCTAssertGreaterThan(c.opacity, a.opacity, "contact is darker, ambient faint")
        XCTAssertGreaterThan(c.y, 0)
        XCTAssertEqual(PosterGridCell.ambientOpacity(living: false, hovered: true), 1)
        XCTAssertEqual(PosterGridCell.ambientOpacity(living: true, hovered: false), 1)
        XCTAssertEqual(PosterGridCell.ambientOpacity(living: true, hovered: true), 0, "Living glow replaces the ambient shadow")
    }

    func testPosterGridUsesShadowTokensAndShadowPath() throws {
        let src = try source("Sources/PosterGrid.swift")
        XCTAssertTrue(src.contains("Glass3DTokens.PosterShadow.contact"))
        XCTAssertTrue(src.contains("Glass3DTokens.PosterShadow.ambient"))
        XCTAssertTrue(src.contains("l.shadowPath = outline"))
        XCTAssertTrue(src.contains("Glass3DTokens.Radius.poster"))
        XCTAssertFalse(try source("Sources/Classic/ClassicFavorites.swift").contains("lineSpacing: 22"))
    }

    // MARK: A–Z index
    func testCapsuleUsesMaterialAndSpecularBorder() throws {
        let src = try source("Sources/Classic/ClassicLibrary.swift")
        XCTAssertTrue(src.contains(".background(.ultraThinMaterial, in: Capsule())"))
        XCTAssertTrue(src.contains("T.rimTop"))
        XCTAssertTrue(src.contains("lineWidth: T.rimWidth"))
        XCTAssertTrue(src.contains("T.hoverFill"))
        XCTAssertTrue(src.contains("T.glide, reduceMotion: reduceMotion"))
        XCTAssertGreaterThan(Glass3DTokens.AZIndex.rimTop, Glass3DTokens.AZIndex.rimBottom)
        XCTAssertGreaterThan(Glass3DTokens.AZIndex.hoverFill, Glass3DTokens.AZIndex.restFill)
        XCTAssertEqual(Glass3DTokens.AZIndex.rimWidth, 1)
    }

    func testHighlightedLetter() {
        let L = classicAlphaLetters
        XCTAssertEqual(AlphaIndex.highlighted(active: "C", hover: nil, letters: L), "C")
        XCTAssertEqual(AlphaIndex.highlighted(active: "C", hover: "M", letters: L), "M", "hover / scrub wins")
        XCTAssertNil(AlphaIndex.highlighted(active: "", hover: nil, letters: L))
        XCTAssertNil(AlphaIndex.highlighted(active: "B", hover: nil, letters: ["#", "A", "C"]), "thinned out")
    }

    func testLetterAtYAndIndicator() {
        let L = classicAlphaLetters, h = AlphaBar.rowHeight
        XCTAssertEqual(AlphaIndex.letter(atY: 0, letters: L, rowHeight: h), "#")
        XCTAssertEqual(AlphaIndex.letter(atY: h * 1.5, letters: L, rowHeight: h), "A")
        XCTAssertEqual(AlphaIndex.letter(atY: -50, letters: L, rowHeight: h), "#")
        XCTAssertEqual(AlphaIndex.letter(atY: 10_000, letters: L, rowHeight: h), "Z")
        XCTAssertNil(AlphaIndex.letter(atY: 5, letters: [], rowHeight: h))
        let s = Glass3DTokens.AZIndex.indicator
        XCTAssertEqual(AlphaIndex.indicatorY("A", letters: L, rowHeight: h, size: s), h + (h - s) / 2)
        XCTAssertNil(AlphaIndex.indicatorY("?", letters: L, rowHeight: h, size: s))
    }

    func testCommitKeepsClickToggle() {
        XCTAssertEqual(AlphaIndex.commit(current: "", picked: "B", dragged: false), "B")
        XCTAssertEqual(AlphaIndex.commit(current: "B", picked: "B", dragged: false), "", "click again shows all")
        XCTAssertEqual(AlphaIndex.commit(current: "B", picked: "B", dragged: true), "B")
        XCTAssertEqual(AlphaIndex.commit(current: "B", picked: "K", dragged: true), "K")
    }

    // MARK: Helpers
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}

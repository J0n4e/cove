import XCTest
@testable import Cove

/// Detail page below the fold (owner spec): Cast & Crew portrait cards, the About card's double rim and warm tint,
/// its two-column list and link row, and More Like This spacing.
final class DetailBelowFoldTests: XCTestCase {
    typealias T = Glass3DTokens

    // MARK: Tokens
    func testTokens() {
        XCTAssertEqual(T.Radius.castCard, 12)
        XCTAssertEqual(T.Space.moreLikeThis, 12)
        XCTAssertEqual(T.Motion.castHoverScale, 1.03)
        XCTAssertEqual(T.DetailRim.width, 1)
        XCTAssertEqual(T.DetailRim.innerInset, 1)
        XCTAssertGreaterThan(T.DetailRim.outerTop, T.DetailRim.innerTop)       // inner rim is fainter
        XCTAssertGreaterThan(T.DetailRim.castTop, T.DetailRim.castBottom)      // brighter top-left
        XCTAssertLessThan(T.DetailRim.castTop, 0.5)                           // low opacity
    }

    // MARK: Warm tint sampler
    func testWarmedMovesTowardsWarmAndStaysInRange() {
        let cold = AboutTint.RGB(r: 0.1, g: 0.3, b: 0.8)
        let w = AboutTint.warmed(cold)
        XCTAssertGreaterThan(w.r, cold.r)
        XCTAssertLessThan(w.b, cold.b)
        XCTAssertGreaterThan(w.r - w.b, cold.r - cold.b)
        for c in [AboutTint.RGB(r: 1, g: 1, b: 1), AboutTint.RGB(r: 0, g: 0, b: 0), cold] {
            let x = AboutTint.warmed(c, amount: 5)
            for v in [x.r, x.g, x.b] { XCTAssertTrue((0...1).contains(v)) }
        }
        XCTAssertEqual(AboutTint.warmed(cold, amount: 0), cold)
    }

    func testOpacityIsClampedLow() {
        XCTAssertEqual(AboutTint.clampOpacity(-1), AboutTint.minOpacity)
        XCTAssertEqual(AboutTint.clampOpacity(0.9), AboutTint.maxOpacity)
        XCTAssertEqual(AboutTint.clampOpacity(0.1), 0.1)
        XCTAssertLessThanOrEqual(AboutTint.opacity, 0.2)
        XCTAssertGreaterThan(AboutTint.opacity, 0)
    }

    func testCachePerItem() {
        let id = "detail-below-fold-test"
        XCTAssertNil(AboutTint.cached(id))
        AboutTint.store(id, AboutTint.neutralWarm)
        XCTAssertEqual(AboutTint.cached(id), AboutTint.neutralWarm)
        // the fallback is warm
        XCTAssertGreaterThan(AboutTint.neutralWarm.r, AboutTint.neutralWarm.b)
    }

    // MARK: About list
    func testTwoColumnLabels() throws {
        XCTAssertEqual(AboutCard.labels, ["Video", "Audio", "Subtitles", "File", "Genres", "Studios"])
        XCTAssertGreaterThan(AboutCard.labelWidth, 0)
        let rows = AboutCard.rows(streams: [], container: "mkv", size: 1, added: nil, hasFile: true,
                                  genres: ["Drama", "Thriller"], studios: ["A24"])
        XCTAssertEqual(rows.map(\.label), ["File", "Genres", "Studios"])
        XCTAssertEqual(rows[1].lines, ["Drama, Thriller"])
        let s = try source("Sources/Classic/Glass3DAboutCard.swift")
        XCTAssertTrue(s.contains(".frame(width: AboutCard.labelWidth, alignment: .leading)"))
        XCTAssertTrue(s.contains("verticalSpacing: Glass3DTokens.Space.m"))
        XCTAssertTrue(s.contains("\"Show file path\""))
        XCTAssertTrue(s.contains(".underline()"))
        XCTAssertFalse(AboutCard.pathShownByDefault)
    }

    func testDoubleRimAndWarmTintWired() throws {
        let s = try source("Sources/Classic/Glass3DAboutCard.swift")
        XCTAssertTrue(s.contains(".overlay { AboutSpecularRim(radius: Glass3DTokens.Radius.window) }"))
        XCTAssertTrue(s.contains(".inset(by: S.innerInset)"))
        XCTAssertTrue(s.contains("AboutTint.opacity"))
        XCTAssertTrue(s.contains("Task.detached(priority: .utility) { AboutTint.average(cg) }"))
        XCTAssertTrue(s.contains(".blur(radius: Self.blur, opaque: true)"))
        XCTAssertEqual(FrostedAboutCard.blur, 27)
    }

    // MARK: Cast and More Like This
    func testCastCardsAndMoreLikeThis() throws {
        let s = try source("Sources/Classic/ClassicDetail.swift")
        XCTAssertTrue(s.contains("RoundedRectangle(cornerRadius: Glass3DTokens.Radius.castCard"))
        XCTAssertTrue(s.contains(".scaleEffect(hover ? Glass3DTokens.Motion.castHoverScale : 1)"))
        XCTAssertTrue(s.contains(".animation(Glass3DTokens.Motion.castHover, value: hover)"))
        XCTAssertTrue(s.contains("weight: .semibold).foregroundColor(.white)"))
        XCTAssertTrue(s.contains("spacing: Glass3DTokens.Space.moreLikeThis) { ClassicPosterCard(item: model.similar"))
        XCTAssertFalse(s.contains("itemWidth: 150, spacing: Glass3DTokens.Space.l) { ClassicPosterCard(item: model.similar"))
        for size in ["normal", "large"] {
            let p = ClassicCastTile.photoSize(size)
            XCTAssertGreaterThan(p.height, p.width)                 // portrait
            XCTAssertLessThanOrEqual(p.width, CastTile.width(size))
        }
    }

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}

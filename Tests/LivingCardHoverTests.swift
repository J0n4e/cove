import XCTest
@testable import Cove

/// Settings → Appearance → Poster hover: Standard (default, the old hover) or Living card, on both render paths.
final class LivingCardHoverTests: XCTestCase {
    private typealias RGB = LivingCardMath.RGB

    private func source(_ f: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
    }

    // MARK: Setting

    func testDefaultIsStandard() {
        XCTAssertEqual(PosterHoverStyle.key, "posterHoverStyle")
        XCTAssertEqual(PosterHoverStyle.defaultValue, .standard)
        XCTAssertEqual(PosterHoverStyle.resolve(nil), .standard)
        XCTAssertEqual(PosterHoverStyle.options.first?.0, "standard")
        XCTAssertEqual(PosterHoverStyle.options.map(\.1), ["Standard", "Living card", "Expand"])
    }

    func testUnknownValueFallsBackToStandard() {
        XCTAssertEqual(PosterHoverStyle.resolve(""), .standard)
        XCTAssertEqual(PosterHoverStyle.resolve("fog"), .standard)
        XCTAssertEqual(PosterHoverStyle.resolve("Living"), .standard)
        XCTAssertEqual(PosterHoverStyle.resolve("living"), .living)
        XCTAssertEqual(PosterHoverStyle.resolve("expand"), .expand)
        XCTAssertEqual(PosterHoverStyle.zoom(.expand, hover: true, reduceMotion: false), 1.06, "as Standard outside Home's rows")
    }

    func testZoom() {
        // Standard keeps its 1.06 exactly as before (also with Reduce Motion, as before)
        XCTAssertEqual(PosterHoverStyle.zoom(.standard, hover: true, reduceMotion: false), 1.06)
        XCTAssertEqual(PosterHoverStyle.zoom(.standard, hover: true, reduceMotion: true), 1.06)
        XCTAssertEqual(PosterHoverStyle.zoom(.standard, hover: false, reduceMotion: false), 1)
        XCTAssertEqual(PosterHoverStyle.zoom(.living, hover: true, reduceMotion: false), Glass3DTokens.LivingCard.scale)
        XCTAssertEqual(Glass3DTokens.LivingCard.scale, 1.08)
        XCTAssertEqual(PosterHoverStyle.zoom(.living, hover: true, reduceMotion: true), 1)   // no scale
        XCTAssertEqual(PosterHoverStyle.zoom(.living, hover: false, reduceMotion: false), 1)
    }

    // MARK: The text under a raised card

    func testCaptionMovesDownWithTheCardsEdge() {
        XCTAssertEqual(CaptionLift.drop(height: 225, zoom: 1), 0)
        XCTAssertEqual(CaptionLift.drop(height: 225, zoom: 1.06), 6.75, accuracy: 0.001)
        XCTAssertEqual(CaptionLift.drop(height: 225, zoom: 1.08), 9, accuracy: 0.001)
        XCTAssertEqual(CaptionLift.drop(height: 225, zoom: 0.9), 0)
        // The library's next row starts a gutter below the text
        XCTAssertLessThan(CaptionLift.drop(height: 225, zoom: Glass3DTokens.LivingCard.scale), Glass3DTokens.Space.posterGutter)
    }

    func testEveryRaisedCardWithTextBelowMovesIt() throws {
        let grid = try source("Sources/PosterGrid.swift")
        for call in ["moveCaption(zoom: zoomNow, like: z)", "moveCaption(zoom: zoomNow, like: nil)",
                     "moveCaption(zoom: s, like: z)", "moveCaption(zoom: s, like: nil)"] {
            XCTAssertTrue(grid.contains(call), call)
        }
        for f in ["ClassicComponents", "Glass3DDiscover", "ClassicSearch", "ClassicFavorites", "ClassicDetail"] {
            let s = try source("Sources/Classic/\(f).swift")
            XCTAssertTrue(s.contains("CaptionDrop(") || s.contains("CaptionFollowsLift("), f)
        }
        XCTAssertTrue(try source("Sources/Stats/StatsHistory.swift").contains("CaptionDrop("))
    }

    // MARK: Neighbour dimming

    func testDimOnlyOnNonHoveredCards() {
        XCTAssertEqual(LivingCardMath.dim(id: "a", hovered: nil), 1)
        XCTAssertEqual(LivingCardMath.dim(id: "a", hovered: "a"), 1)
        XCTAssertEqual(LivingCardMath.dim(id: "b", hovered: "a"), Glass3DTokens.LivingCard.dim)
        XCTAssertEqual(LivingCardMath.saturation(id: "a", hovered: "a"), 1)
        XCTAssertEqual(LivingCardMath.saturation(id: "b", hovered: nil), 1)
        XCTAssertEqual(LivingCardMath.saturation(id: "b", hovered: "a"), Glass3DTokens.LivingCard.dimSaturation)
        XCTAssertLessThan(Glass3DTokens.LivingCard.dim, 1)
        XCTAssertGreaterThan(Glass3DTokens.LivingCard.dim, 0.7)
    }

    // MARK: Accent sampler

    func testDominantPicksTheBiggestColourGroup() throws {
        let red = RGB(r: 0.8, g: 0.1, b: 0.1), blue = RGB(r: 0.1, g: 0.2, b: 0.8)
        let grey = RGB(r: 0.5, g: 0.5, b: 0.5), black = RGB(r: 0.02, g: 0.02, b: 0.02)
        let px = Array(repeating: red, count: 10) + Array(repeating: blue, count: 4)
            + Array(repeating: grey, count: 50) + Array(repeating: black, count: 50)
        let d = try XCTUnwrap(LivingCardMath.dominant(px))
        XCTAssertEqual(d.r, red.r, accuracy: 0.001)
        XCTAssertEqual(d.g, red.g, accuracy: 0.001)
        XCTAssertEqual(d.b, red.b, accuracy: 0.001)
    }

    func testColourlessPictureFallsBack() {
        let grey = RGB(r: 0.5, g: 0.5, b: 0.5)
        XCTAssertNil(LivingCardMath.dominant(Array(repeating: grey, count: 20)))
        XCTAssertNil(LivingCardMath.dominant([]))
        let accent = RGB(r: 1, g: 0.2, b: 0.3)
        XCTAssertEqual(LivingCardMath.glow(sampled: nil, fallback: accent), accent)
        XCTAssertNotEqual(LivingCardMath.glow(sampled: RGB(r: 0.2, g: 0.6, b: 0.3), fallback: accent), accent)
    }

    func testSaturationIsBoostedAndClamped() {
        let lc = Glass3DTokens.LivingCard.self
        let muted = LivingCardMath.hsb(LivingCardMath.saturated(RGB(r: 0.6, g: 0.4, b: 0.4)))
        XCTAssertEqual(muted.s, min(lc.maxSaturation, LivingCardMath.hsb(RGB(r: 0.6, g: 0.4, b: 0.4)).s * lc.saturationBoost), accuracy: 0.001)
        let vivid = LivingCardMath.hsb(LivingCardMath.saturated(RGB(r: 1, g: 0, b: 0)))
        XCTAssertEqual(vivid.s, lc.maxSaturation, accuracy: 0.001)
        let dark = LivingCardMath.hsb(LivingCardMath.saturated(RGB(r: 0.2, g: 0.05, b: 0.05)))
        XCTAssertGreaterThanOrEqual(dark.v, lc.minBrightness - 0.001)
    }

    func testHSBRoundTrip() {
        for c in [RGB(r: 0.8, g: 0.1, b: 0.1), RGB(r: 0.1, g: 0.7, b: 0.3), RGB(r: 0.2, g: 0.3, b: 0.9), RGB(r: 0.9, g: 0.8, b: 0.1)] {
            let back = LivingCardMath.rgb(LivingCardMath.hsb(c))
            XCTAssertEqual(back.r, c.r, accuracy: 0.001); XCTAssertEqual(back.g, c.g, accuracy: 0.001); XCTAssertEqual(back.b, c.b, accuracy: 0.001)
        }
    }

    func testSpringValues() {
        let k = LivingCardMath.spring(response: 0.5, damping: 1)
        XCTAssertEqual(k.stiffness, pow(2 * Double.pi / 0.5, 2), accuracy: 0.001)
        XCTAssertEqual(k.damping, 2 * (2 * Double.pi / 0.5), accuracy: 0.001)
    }

    // MARK: Both render paths branch on the setting

    func testAppKitGridBranchesOnTheSetting() throws {
        let s = try source("Sources/PosterGrid.swift")
        XCTAssertTrue(s.contains("PosterHoverStyle.current == .living"))
        XCTAssertTrue(s.contains("if living { setLivingHover(on, animated: animated); return }"))
        // Standard: the old zoom and edge kept as they were
        XCTAssertTrue(s.contains("CATransform3DMakeScale(1.06, 1.06, 1)"))
        XCTAssertTrue(s.contains("\"gridEdge|true|\\(lit)\""))
        XCTAssertTrue(s.contains("glow.shadowRadius = 14"))
        // Dimming from the grid's one hovered index; redrawn when the setting changes
        XCTAssertTrue(s.contains("func setDimmed("))
        XCTAssertTrue(s.contains("PosterHoverStyle.key]"))
        XCTAssertTrue(s.contains("Glass3DTokens.Motion.livingCardResponse"))
    }

    func testSwiftUICardBranchesOnTheSetting() throws {
        let s = try source("Sources/Classic/ClassicComponents.swift")
        XCTAssertTrue(s.contains("@AppStorage(PosterHoverStyle.key)"))
        XCTAssertTrue(s.contains("if living { livingBody } else { standardBody }"))
        let standard = s.components(separatedBy: "var standardBody: some View {")[1].components(separatedBy: "var livingBody")[0]
        XCTAssertTrue(standard.contains("ClassicLightCard(radius: Glass3DTokens.Radius.field, hover: hover"))
        XCTAssertTrue(standard.contains(".modifier(HoverLift(hover: hover))"))
        XCTAssertFalse(standard.contains("LivingCardSurface") || standard.contains("LivingLift") || standard.contains("LivingCardDim"))
        let living = s.components(separatedBy: "var livingBody: some View {")[1]
        XCTAssertTrue(living.contains("LivingCardSurface("))
        XCTAssertTrue(living.contains("LivingLift(hover: hover)"))
        XCTAssertTrue(living.contains("LivingCardDim(id: item.id"))
        XCTAssertTrue(living.contains("posterShine(hover: hover"))
        XCTAssertTrue(living.contains("posterBadgeHalo, hover"))
    }

    func testRowsAndGridsShareOneHoveredId() throws {
        for f in ["Sources/Classic/ClassicHome.swift", "Sources/Classic/ClassicDetail.swift", "Sources/Classic/Glass3DDiscover.swift",
                  "Sources/Classic/ClassicFavorites.swift", "Sources/Classic/ClassicPerson.swift"] {
            XCTAssertTrue(try source(f).contains(".livingCardGroup()"), f)
        }
    }

    func testSettingAndHelp() throws {
        XCTAssertTrue(try SettingsSource.all().contains("PrefRow(label: \"Poster hover\") { menuPicker($posterHover, PosterHoverStyle.options) }"))
        XCTAssertTrue(try source("Sources/Help/HelpTopics.swift").contains(".place(\"Settings → General → Advanced → Poster hover\")"))
    }
}

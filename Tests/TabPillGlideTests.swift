import XCTest
import SwiftUI
@testable import Cove

/// The selected top-bar capsule glides between tabs (both toolbar styles), with the token spring and Reduce Motion.
final class TabPillGlideTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private func src(_ f: String) throws -> String { try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8) }

    func testSpringIsTheToken() throws {
        XCTAssertEqual(Glass3DTokens.Motion.tabPillResponse, 0.32)
        XCTAssertEqual(Glass3DTokens.Motion.tabPillDamping, 0.78)
        let tokens = try src("Sources/Classic/Glass3DTokens.swift")
        XCTAssertTrue(tokens.contains("static let tabPill = Animation.spring(response: tabPillResponse, dampingFraction: tabPillDamping)"))
        let glide = try src("Sources/Classic/TabPillGlide.swift")
        XCTAssertTrue(glide.contains("Glass3DTokens.Motion.tabPill"))
    }

    func testDecision() {
        XCTAssertNotNil(TabPillGlide.animation(from: "home", to: "a", visible: nil, reduceMotion: false))
        XCTAssertNil(TabPillGlide.animation(from: "home", to: "a", visible: nil, reduceMotion: true), "Reduce Motion: instant")
        XCTAssertNil(TabPillGlide.animation(from: "home", to: "x", visible: ["home", "a"], reduceMotion: false), "into More: no glide")
        XCTAssertNil(TabPillGlide.animation(from: "x", to: "a", visible: ["home", "a"], reduceMotion: false), "out of More: no glide")
        XCTAssertNotNil(TabPillGlide.animation(from: "home", to: "a", visible: ["home", "a"], reduceMotion: false))
    }

    func testBothStylesUseOneMatchedPill() throws {
        let glide = try src("Sources/Classic/TabPillGlide.swift")
        XCTAssertTrue(glide.contains("matchedGeometryEffect(id: TabPillGlide.id, in: ns)"))
        XCTAssertTrue(glide.contains(".transition(.identity)"), "no crossfade double capsule")
        XCTAssertTrue(glide.contains("accessibilityReduceMotion"))
        XCTAssertTrue(glide.contains("glassEffect(.clear.interactive(), in: Capsule())"), "the glass moves with the pill")
        for f in ["Sources/Classic/ClassicToolbarClassic.swift", "Sources/Classic/ClassicRoot.swift"] {
            let s = try src(f)
            XCTAssertTrue(s.contains("@Namespace private var pillNS"), f)
            XCTAssertTrue(s.contains("TabPillFollow(sel: nav.sel, pill: $pill"), f)
        }
        XCTAssertTrue(try src("Sources/Classic/ClassicToolbarClassic.swift").contains("TabPillBackground(shown:"))
        XCTAssertTrue(try src("Sources/Classic/Glass3DToolbar.swift").contains("TabPillBackground(shown: pillOn, ns: ns)"))
    }
}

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

    func testBothStylesUseOneAnchoredGlidingPill() throws {
        let glide = try src("Sources/Classic/TabPillGlide.swift")
        XCTAssertTrue(glide.contains("anchorPreference(key: TabPillFramesKey.self"), "tabs report their frames")
        XCTAssertTrue(glide.contains("backgroundPreferenceValue(TabPillFramesKey.self)"), "one capsule in the bar")
        XCTAssertTrue(glide.contains(".offset(x: r.minX, y: r.minY)"), "the capsule's frame is what animates")
        XCTAssertTrue(glide.contains("anchors[state.sel]"), "position from the animated selection only")
        XCTAssertTrue(glide.contains("withAnimation(a) { pill.sel = new }"))
        XCTAssertFalse(glide.contains("matchedGeometryEffect"), "matched geometry didn't glide (beta 30)")
        XCTAssertTrue(glide.contains("accessibilityReduceMotion"))
        XCTAssertTrue(glide.contains("glassEffect(.clear.interactive(), in: Capsule())"), "the glass moves with the pill")
        for f in ["Sources/Classic/ClassicToolbarClassic.swift", "Sources/Classic/ClassicRoot.swift"] {
            let s = try src(f)
            XCTAssertTrue(s.contains("TabPillFollow(sel: nav.sel"), f)
            XCTAssertTrue(s.contains(".modifier(TabPillBackground {"), f)
            XCTAssertTrue(s.contains(".tabPillAnchor("), f)
            XCTAssertFalse(s.contains("pill ?? nav.sel"), "\(f): the capsule never follows nav.sel directly")
        }
    }

    @MainActor
    func testSharedStateSurvivesRebuilds() {
        XCTAssertTrue(TabPillState.shared === TabPillState.shared)
    }
}

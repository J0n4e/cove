import XCTest
@testable import Cove

/// The detail page's Watch together button is an icon-only round pill like Trailer / Watched / Favourite.
final class WatchTogetherPillTests: XCTestCase {
    private func source(_ f: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
    }

    func testIconOnlyLikeTheOtherPills() throws {
        let s = try source("Sources/SyncPlay/SyncPlayViews.swift")
        XCTAssertTrue(s.contains(".classicGlassPill(size: DetailInfoPanel.buttonHeight)"))
        XCTAssertTrue(s.contains(".glass3DRoundOutline()"))
        XCTAssertFalse(s.contains("classicGlassPill(size: 44, iconOnly: false)"))
        XCTAssertTrue(s.contains(".helpLabel(\"Watch together\")"))
    }
}

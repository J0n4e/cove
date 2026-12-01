import XCTest
import SwiftUI
@testable import Cove

/// Every More / overflow button shows the shared `MoreGlyph`: ⋮ at rest, turning clockwise into ⋯ while its menu
/// is open, instant with Reduce Motion; no raw "ellipsis" glyph elsewhere.
final class MoreButtonRotateTests: XCTestCase {
    func testAngleClosedAndOpen() {
        XCTAssertEqual(MoreGlyph.angle(open: false), -90)   // vertical ⋮
        XCTAssertEqual(MoreGlyph.angle(open: true), 0)      // horizontal ⋯
        // Opening increases the angle: a clockwise turn on screen
        XCTAssertGreaterThan(MoreGlyph.angle(open: true), MoreGlyph.angle(open: false))
    }

    func testReduceMotionSwapsInstantly() {
        XCTAssertNil(MoreGlyph.animation(reduceMotion: true))
        XCTAssertNotNil(MoreGlyph.animation(reduceMotion: false))
        XCTAssertEqual(Glass3DTokens.Motion.turnResponse, 0.25)
    }

    func testOpenOnlyForItsOwnList() {
        let mine = UUID()
        XCTAssertTrue(DropdownOpenReader<EmptyView>.isOpen(current: mine, mine: mine))
        XCTAssertFalse(DropdownOpenReader<EmptyView>.isOpen(current: UUID(), mine: mine))   // another button's list
        XCTAssertFalse(DropdownOpenReader<EmptyView>.isOpen(current: nil, mine: mine))      // closed
        XCTAssertFalse(DropdownOpenReader<EmptyView>.isOpen(current: nil, mine: nil))
    }

    func testDefaultLabelIsMore() {
        XCTAssertEqual(MoreGlyph().label, "More")
    }

    /// Paths under Sources/ that may name an ellipsis symbol without being a More button.
    static let allowlist: Set<String> = [
        "Shared/MoreGlyph.swift",   // the component itself
        "Help/HelpTopics.swift",    // the Help topic icon for Title tools, not a button
    ]

    func testNoRawEllipsisOutsideComponent() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let sources = root.appendingPathComponent("Sources")
        let e = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
        var hits: [String] = []
        for case let url as URL in e where url.pathExtension == "swift" {
            let rel = String(url.path.dropFirst(sources.path.count + 1))
            if Self.allowlist.contains(rel) { continue }
            let s = try String(contentsOf: url, encoding: .utf8)
            if s.contains("\"ellipsis") { hits.append(rel) }
        }
        XCTAssertEqual(hits, [], "use MoreGlyph() for More buttons")
    }

    func testOpenersReportTheirList() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for f in ["Sources/GlassDropdown.swift", "Sources/Classic/Glass3DToolbar.swift"] {
            let s = try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
            XCTAssertTrue(s.contains("openID = center.list?.id"), f)
            XCTAssertTrue(s.contains("DropdownOpenReader(center: center, listID: openID"), f)
        }
    }
}

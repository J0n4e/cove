import XCTest

/// Guard: detail info-line / action-row popovers open UPWARD (like the "Watched N×" pill),
/// so they never cover the Play / Watch together buttons or the description.
final class DetailPopoverDirectionTests: XCTestCase {
    static let upward = ".popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .top)"
    static let files = [
        "Sources/Classic/Glass3DWatchHistory.swift",
        "Sources/Classic/Glass3DWatchActivity.swift",
        "Sources/RatingButton.swift",
        "Sources/SyncPlay/SyncPlayViews.swift",
        "Sources/Classic/Glass3DCast.swift",
    ]

    func testDetailRowPopoversOpenUpward() throws {
        for f in Self.files {
            let s = try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
            XCTAssertTrue(s.contains(Self.upward), "\(f) popover must open upward")
            XCTAssertFalse(s.contains("arrowEdge: .bottom"), "\(f) must not open downward")
        }
    }

    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }
}

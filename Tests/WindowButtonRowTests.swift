import XCTest

/// Owner: every small glass window's bottom button row sits clear of the rounded bottom edge (bottom margin
/// = a token at least as big as the sides) and uses the app's 3D glass buttons — no flat system buttons, no NSAlert.
final class WindowButtonRowTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private func src(_ f: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
    }

    static let windows = [
        "Sources/UpdateWindow.swift", "Sources/Updater.swift", "Sources/GlassMessage.swift",
        "Sources/AboutWindow.swift", "Sources/ReportIssue.swift",
        "Sources/Classic/Glass3DMetadataEditor.swift", "Sources/Classic/Glass3DItemAdminSheets.swift",
        "Sources/Classic/Glass3DItemAdminImages.swift", "Sources/Classic/Glass3DItemAdminMissing.swift",
        "Sources/Classic/Glass3DProfilePicture.swift", "Sources/Classic/Glass3DCleanup.swift",
        "Sources/Classic/Glass3DDeleteEverywhere.swift",
    ]

    func testWindowsUseTokenBottomMargin() throws {
        for f in Self.windows {
            let t = try src(f)
            XCTAssertTrue(t.contains("bottom, Glass3DTokens.Space.xxl") || t.contains("bottom: Glass3DTokens.Space.xxl"),
                          "\(f): bottom margin must be Glass3DTokens.Space.xxl")
            XCTAssertFalse(t.contains("bottom: 16"), "\(f): raw bottom padding")
        }
    }

    func testWindowsUseGlassButtons() throws {
        for f in Self.windows {
            let t = try src(f)
            XCTAssertTrue(t.contains("AboutButton(") || t.contains("GlassButtonStyle("), "\(f): use the glass button style")
            XCTAssertFalse(t.contains("NSAlert("), "\(f): no system alerts, use GlassMessage")
        }
    }

    func testUpToDateOKIsPrimaryGlass() throws {
        let t = try src("Sources/GlassMessage.swift")
        XCTAssertTrue(t.contains("AboutButton(primary: true"), "OK must be the primary glass button")
        XCTAssertTrue(t.contains(".keyboardShortcut(.defaultAction)"))
        XCTAssertTrue(t.contains("onExitCommand"), "Esc closes")
        XCTAssertFalse(t.contains(".controlSize(.large)"), "no flat system button")
    }

    /// Owner: the delete sheet's title (movie / series / season / episode — one shared view) can be selected & copied.
    func testDeleteSheetTitleSelectable() throws {
        let t = try src("Sources/Classic/Glass3DDeleteEverywhere.swift")
        guard let r = t.range(of: "Text(DeleteConfirmView.shortTitle(p.text.scopeLine))") else { return XCTFail("title Text missing") }
        let line = t[r.lowerBound...].prefix(220)
        XCTAssertTrue(line.contains(".textSelection(.enabled)"), "delete sheet title is selectable")
        XCTAssertTrue(t.contains(".keyboardShortcut(.cancelAction)"), "Escape still cancels")
    }
}

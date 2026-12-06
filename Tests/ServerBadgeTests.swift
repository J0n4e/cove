import XCTest
@testable import Cove

/// Server badge on the profile circle (type mark / letter, grey when offline), its tooltip, and the
/// "Now on <server>" toast after a switch.
final class ServerBadgeTests: XCTestCase {
    func testTypeMarkWhenAlone() {
        XCTAssertEqual(ServerBadge.mark(name: "Home", jellyfin: true, otherKinds: []), .typeMark(jellyfin: true))
        XCTAssertEqual(ServerBadge.mark(name: "Home", jellyfin: false, otherKinds: [true]), .typeMark(jellyfin: false))
    }

    func testLetterWhenAnotherSavedServerHasTheSameType() {
        XCTAssertEqual(ServerBadge.mark(name: "home server", jellyfin: true, otherKinds: [false, true]), .letter("H"))
        XCTAssertEqual(ServerBadge.mark(name: "  4K box", jellyfin: false, otherKinds: [false]), .letter("4"))
        // No letter in the name: keep the type mark
        XCTAssertEqual(ServerBadge.mark(name: "", jellyfin: false, otherKinds: [false]), .typeMark(jellyfin: false))
    }

    func testGreyOnlyWhenKnownOffline() {
        XCTAssertTrue(ServerBadge.greyed(online: false))
        XCTAssertFalse(ServerBadge.greyed(online: true))
        XCTAssertFalse(ServerBadge.greyed(online: nil))
    }

    func testTooltipHasTypeNameUserAndNoAddress() {
        XCTAssertEqual(ServerBadge.tooltip(jellyfin: true, server: "Home", user: "Jonas"), "Jellyfin · Home · Jonas")
        XCTAssertEqual(ServerBadge.tooltip(jellyfin: false, server: "Office", user: ""), "Emby · Office")
    }

    func testToastText() {
        XCTAssertEqual(ServerBadge.toastText(server: "Home"), "Now on Home")
    }

    func testToastOnlyOnARealServerChange() {
        XCTAssertFalse(ServerBadge.showsSwitchToast(previous: nil, current: "https://a"))      // launch
        XCTAssertFalse(ServerBadge.showsSwitchToast(previous: "", current: "https://a"))
        XCTAssertFalse(ServerBadge.showsSwitchToast(previous: "https://A", current: "https://a"))   // other user
        XCTAssertTrue(ServerBadge.showsSwitchToast(previous: "https://a", current: "https://b"))
    }

    /// The shared circle (both toolbar styles) draws the badge, uses the new tooltip and notes switches.
    func testCircleDrawsTheBadge() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let circle = try String(contentsOf: root.appendingPathComponent("Sources/Classic/Glass3DProfileCircle.swift"), encoding: .utf8)
        XCTAssertTrue(circle.contains("ServerBadgeView("))
        XCTAssertTrue(circle.contains("ServerBadge.tooltip("))
        XCTAssertTrue(circle.contains("ServerSwitchWatch.note(emby)"))
        // One circle for every toolbar style: only ClassicTopNavTools places it
        let rootView = try String(contentsOf: root.appendingPathComponent("Sources/Classic/ClassicRoot.swift"), encoding: .utf8)
        XCTAssertEqual(rootView.components(separatedBy: "Glass3DProfileCircle()").count - 1, 1)
        let help = try String(contentsOf: root.appendingPathComponent("Sources/Help/HelpTopics.swift"), encoding: .utf8)
        XCTAssertTrue(help.contains("badge on the circle"))
    }
}

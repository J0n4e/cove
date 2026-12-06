import XCTest
@testable import Cove

/// Server badge on the profile circle (type mark / letter, grey when offline), its tooltip, and the
/// "Now on <server>" toast after a switch.
final class ServerBadgeTests: XCTestCase {
    func testTypeMarkWhenAlone() {
        XCTAssertEqual(ServerKindBadge.mark(name: "Home", jellyfin: true, otherKinds: []), .typeMark(jellyfin: true))
        XCTAssertEqual(ServerKindBadge.mark(name: "Home", jellyfin: false, otherKinds: [true]), .typeMark(jellyfin: false))
    }

    func testLetterWhenAnotherSavedServerHasTheSameType() {
        XCTAssertEqual(ServerKindBadge.mark(name: "home server", jellyfin: true, otherKinds: [false, true]), .letter("H"))
        XCTAssertEqual(ServerKindBadge.mark(name: "  4K box", jellyfin: false, otherKinds: [false]), .letter("4"))
        // No letter in the name: keep the type mark
        XCTAssertEqual(ServerKindBadge.mark(name: "", jellyfin: false, otherKinds: [false]), .typeMark(jellyfin: false))
    }

    func testGreyOnlyWhenKnownOffline() {
        XCTAssertTrue(ServerKindBadge.greyed(online: false))
        XCTAssertFalse(ServerKindBadge.greyed(online: true))
        XCTAssertFalse(ServerKindBadge.greyed(online: nil))
    }

    func testTooltipHasTypeNameUserAndNoAddress() {
        XCTAssertEqual(ServerKindBadge.tooltip(jellyfin: true, server: "Home", user: "Jonas"), "Jellyfin · Home · Jonas")
        XCTAssertEqual(ServerKindBadge.tooltip(jellyfin: false, server: "Office", user: ""), "Emby · Office")
    }

    func testToastText() {
        XCTAssertEqual(ServerKindBadge.toastText(server: "Home"), "Now on Home")
    }

    func testToastOnlyOnARealServerChange() {
        XCTAssertFalse(ServerKindBadge.showsSwitchToast(previous: nil, current: "https://a"))      // launch
        XCTAssertFalse(ServerKindBadge.showsSwitchToast(previous: "", current: "https://a"))
        XCTAssertFalse(ServerKindBadge.showsSwitchToast(previous: "https://A", current: "https://a"))   // other user
        XCTAssertTrue(ServerKindBadge.showsSwitchToast(previous: "https://a", current: "https://b"))
    }

    /// The shared circle (both toolbar styles) draws the badge, uses the new tooltip and notes switches.
    func testCircleDrawsTheBadge() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let circle = try String(contentsOf: root.appendingPathComponent("Sources/Classic/Glass3DProfileCircle.swift"), encoding: .utf8)
        XCTAssertTrue(circle.contains("ServerKindBadgeView("))
        XCTAssertTrue(circle.contains("ServerKindBadge.tooltip("))
        XCTAssertTrue(circle.contains("ServerSwitchWatch.note(emby)"))
        // One circle for every toolbar style: only ClassicTopNavTools places it
        let rootView = try String(contentsOf: root.appendingPathComponent("Sources/Classic/ClassicRoot.swift"), encoding: .utf8)
        XCTAssertEqual(rootView.components(separatedBy: "Glass3DProfileCircle()").count - 1, 1)
        let help = try String(contentsOf: root.appendingPathComponent("Sources/Help/HelpTopics.swift"), encoding: .utf8)
        XCTAssertTrue(help.contains("badge on the circle"))
    }
}

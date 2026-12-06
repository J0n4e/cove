import XCTest
@testable import Cove

/// Server badge on the profile circle (type mark / letter, grey when offline), its tooltip, and the
/// "Now on <server>" toast after a switch.
final class ServerBadgeTests: XCTestCase {
    func testAlwaysTheTypeLogo() {
        XCTAssertEqual(ServerKindBadge.mark(jellyfin: true), .jellyfin)
        XCTAssertEqual(ServerKindBadge.mark(jellyfin: false), .emby)
        XCTAssertGreaterThanOrEqual(ServerKindBadge.size, 15)
    }

    /// Vector logos, brand colour tokens, grey when offline; no letter variant left.
    func testBadgeDrawsVectorLogos() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let badge = try String(contentsOf: root.appendingPathComponent("Sources/Classic/Glass3DServerBadge.swift"), encoding: .utf8)
        XCTAssertTrue(badge.contains("JellyfinLogoShape()"))
        XCTAssertTrue(badge.contains("EmbyLogoShape()"))
        XCTAssertTrue(badge.contains("Glass3DTokens.Brand.jellyfinStart"))
        XCTAssertTrue(badge.contains("Glass3DTokens.Brand.emby"))
        XCTAssertTrue(badge.contains(".saturation(greyed ? 0 : 1)"))
        XCTAssertFalse(badge.contains("case letter"))
        // Official SVG path data, converted 1:1, with sources + licence
        XCTAssertTrue(badge.contains("pt(256.0000, 201.6000)"))
        XCTAssertTrue(badge.contains("pt(89.7114, 0.5453)"))
        XCTAssertTrue(badge.contains("CC BY-SA 4.0"))
    }

    /// The avatar has the subtle glass ring and stays 44 pt.
    func testAvatarHasGlassRing() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let circle = try String(contentsOf: root.appendingPathComponent("Sources/Classic/Glass3DProfileCircle.swift"), encoding: .utf8)
        XCTAssertTrue(circle.contains(".overlay(ProfileGlassRing())"))
        XCTAssertTrue(circle.contains("ProfileAvatar(size: 44)"))
        XCTAssertTrue(circle.contains("static let width: CGFloat = 1.75"))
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

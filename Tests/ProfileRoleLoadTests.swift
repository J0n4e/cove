import XCTest

/// The admin flag must be read for every layout (side panel too), not only by the top-bar profile circle.
final class ProfileRoleLoadTests: XCTestCase {
    private func src(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testRootLoadsRoleForEveryLayout() throws {
        let s = try src("Sources/Classic/ClassicRoot.swift")
        XCTAssertTrue(s.contains("ProfileModel.shared.ensureLoaded(emby)") && s.contains(".modifier(ProfileRoleLoader(emby: emby))"), "role must load at the root, not only in the top bar")
    }

    func testFailedReadIsRetried() throws {
        let s = try src("Sources/Classic/Glass3DProfileModel.swift")
        XCTAssertTrue(s.contains("func ensureLoaded"))
        XCTAssertTrue(s.contains("if key == loadedFor { loadedFor = \"\" }"), "a failed read must not count as loaded")
        XCTAssertTrue(s.contains("func refreshIfUnknown"))
    }

    func testBazarrSettingsAsksAgainWhenUnknown() throws {
        let s = try src("Sources/Classic/Glass3DBazarrSettings.swift")
        XCTAssertTrue(s.contains("profile.refreshIfUnknown(emby)"))
    }
}

import XCTest
@testable import Cove

/// Cove Helper 0.3.0-beta.10/11: Resume Keeper rewatch setting (KeepResumeForPlayed), last-skipped status, schema 6.
final class ResumeKeeperRewatchTests: XCTestCase {
    // MARK: Status decoding

    func testStatusWithNewFields() throws {
        let j = #"""
        {"ResumeKeeper":{"Enabled":true,"Running":true,"MinResumeSeconds":30,"KeepResumeForPlayed":true,"ResumePointsKept":1,
        "LastResumeKeptUtc":"2026-11-30T09:00:00Z","LastItem":"Constantine",
        "LastSkippedUtc":"2026-11-30T09:58:00.1234567Z","LastSkippedItem":"Dune","LastSkippedReason":"already watched (rewatch keeping off)"}}
        """#
        let r = try XCTUnwrap(CoveHelperStatus.decode(Data(j.utf8))?.resumeKeeper)
        XCTAssertEqual(r.keepResumeForPlayed, true)
        XCTAssertEqual(r.lastSkippedItem, "Dune")
        XCTAssertNotNil(r.lastSkipped)
        let now = try XCTUnwrap(ServerAdminDate.parse("2026-11-30T10:00:00Z"))
        XCTAssertTrue(r.line(now: now).hasPrefix("1 resume point kept · last: Constantine"))
        let s = try XCTUnwrap(r.skippedLine(now: now))
        XCTAssertTrue(s.hasPrefix("Last skipped: Dune — already watched (rewatch keeping off) · "), s)
        XCTAssertEqual(s, "Last skipped: Dune — already watched (rewatch keeping off) · " + ServerAdminDate.relative(try XCTUnwrap(r.lastSkipped), now: now))
    }

    func testStatusWithoutNewFields() throws {
        let r = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"ResumeKeeper":{"Enabled":true,"ResumePointsKept":2,"LastItem":"Dune"}}"#.utf8))?.resumeKeeper)
        XCTAssertNil(r.keepResumeForPlayed)
        XCTAssertNil(r.lastSkippedItem)
        XCTAssertNil(r.skippedLine())
        XCTAssertEqual(r.line(), "2 resume points kept · last: Dune")
        // Item without reason or time
        let bare = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"ResumeKeeper":{"LastSkippedItem":"Alien"}}"#.utf8))?.resumeKeeper)
        XCTAssertEqual(bare.skippedLine(), "Last skipped: Alien")
        let empty = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"ResumeKeeper":{"LastSkippedItem":" ","LastSkippedReason":"x"}}"#.utf8))?.resumeKeeper)
        XCTAssertNil(empty.skippedLine())
    }

    func testInfoDecodesKeepResumeForPlayed() throws {
        let i = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["resumeKeeper"],"ResumeKeeper":{"Enabled":true,"KeepResumeForPlayed":false}}"#.utf8)))
        XCTAssertEqual(i.resumeKeeper?.keepResumeForPlayed, false)
        let old = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["resumeKeeper"],"ResumeKeeper":{"Enabled":true}}"#.utf8)))
        XCTAssertNil(old.resumeKeeper?.keepResumeForPlayed)
    }

    // MARK: Config

    func testConfigWithKey() throws {
        let c = try XCTUnwrap(CoveHelperConfig.decode(Data(#"{"KeepShortResume":true,"MinResumeSeconds":60,"KeepResumeForPlayed":false}"#.utf8)))
        XCTAssertTrue(c.hasKeepResumeForPlayed)
        var s = c.settings
        XCTAssertFalse(s.keepResumeForPlayed)
        s.keepResumeForPlayed = true
        XCTAssertEqual(c.applying(s)["KeepResumeForPlayed"] as? Bool, true)
        XCTAssertNotEqual(s, c.settings, "changing it makes the tab dirty (Save/Revert)")
    }

    func testOlderPluginNeverGetsKey() throws {
        let c = try XCTUnwrap(CoveHelperConfig.decode(Data(#"{"KeepShortResume":true,"MinResumeSeconds":60}"#.utf8)))
        XCTAssertFalse(c.hasKeepResumeForPlayed)
        XCTAssertTrue(c.settings.keepResumeForPlayed, "default true")
        var s = c.settings
        s.keepResumeForPlayed = false
        XCTAssertNil(c.applying(s)["KeepResumeForPlayed"])
    }

    // MARK: Schema

    func testSchema6IsKnown() {
        XCTAssertGreaterThanOrEqual(CoveHelperInfo.knownSettingsSchema, 6)
        XCTAssertEqual(CoveHelperInfo.decode(Data(#"{"Capabilities":["manage"],"SettingsSchema":6}"#.utf8))?.hasNewerSettings, false)
        XCTAssertEqual(CoveHelperInfo.decode(Data(#"{"Capabilities":["manage"],"SettingsSchema":7}"#.utf8))?.hasNewerSettings, true)
    }
}

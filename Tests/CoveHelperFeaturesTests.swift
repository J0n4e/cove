import XCTest
@testable import Cove

/// Cove Helper 0.3.0-beta.5: Resume Keeper and Subtitle Watcher (all optional; Cove works without them).
final class CoveHelperFeaturesTests: XCTestCase {
    // MARK: Info

    func testInfoFull() throws {
        let j = #"{"Version":"0.3.0-beta.5","Capabilities":["pauseKeeper","resumeKeeper","subtitleWatcher"],"ResumeKeeper":{"Enabled":true,"MinResumeSeconds":60,"ResumePointsKept":12},"SubtitleWatcher":{"Enabled":true,"Running":true,"Folders":4,"Scans":3}}"#
        let i = try XCTUnwrap(CoveHelperInfo.decode(Data(j.utf8)))
        XCTAssertEqual(i.resumeKeeper?.minResumeSeconds, 60)
        XCTAssertEqual(i.resumeKeeper?.resumePointsKept, 12)
        XCTAssertEqual(i.subtitleWatcher?.folders, 4)
        XCTAssertEqual(i.subtitleWatcher?.running, true)
        XCTAssertEqual(i.resumeKeeperLine, "Resume Keeper: on · 12 kept")
        XCTAssertEqual(i.subtitleWatcherLine, "Subtitle Watcher: on · 3 scans")
    }

    func testInfoPartialAndAbsent() throws {
        // Block present but the setting is off (capability missing)
        let off = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"ResumeKeeper":{"Enabled":false},"SubtitleWatcher":{}}"#.utf8)))
        XCTAssertEqual(off.resumeKeeperLine, "Resume Keeper: off")
        XCTAssertEqual(off.subtitleWatcherLine, "Subtitle Watcher: off")
        // Capability only, no counts
        let cap = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["subtitleWatcher"],"SubtitleWatcher":{"Scans":1}}"#.utf8)))
        XCTAssertEqual(cap.subtitleWatcherLine, "Subtitle Watcher: on · 1 scan")
        XCTAssertNil(cap.resumeKeeperLine)
        // Older plugin: no lines at all
        let old = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Version":"0.3.0","Capabilities":["pauseKeeper"]}"#.utf8)))
        XCTAssertNil(old.resumeKeeper)
        XCTAssertNil(old.subtitleWatcher)
        XCTAssertNil(old.resumeKeeperLine)
        XCTAssertNil(old.subtitleWatcherLine)
    }

    // MARK: Status

    func testStatusFull() throws {
        let j = #"""
        {"ResumeKeeper":{"Enabled":true,"Running":true,"MinResumeSeconds":30,"ResumePointsKept":2,"LastResumeKeptUtc":"2026-11-29T09:00:00.1234567Z","LastItem":"Dune"},
         "SubtitleWatcher":{"Enabled":true,"Running":true,"Folders":4,"Scans":3,"LastSubtitleScan":{"File":"/media/Dune/Dune.de.srt","Item":"Dune","Utc":"2026-11-29T09:00:00Z"}}}
        """#
        let s = try XCTUnwrap(CoveHelperStatus.decode(Data(j.utf8)))
        let r = try XCTUnwrap(s.resumeKeeper)
        XCTAssertEqual(r.minResumeSeconds, 30)
        XCTAssertNotNil(r.lastKept)
        XCTAssertTrue(r.line().hasPrefix("2 resume points kept · last: Dune "))
        let w = try XCTUnwrap(s.subtitleWatcher)
        XCTAssertNotNil(w.lastSubtitleScan?.date)
        XCTAssertFalse(w.unavailable)
        XCTAssertTrue(w.line().hasPrefix("Watching 4 folders · 3 scans · last: Dune.de.srt → Dune "))
    }

    func testStatusPartialAndErrors() throws {
        let s = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"ResumeKeeper":{"ResumePointsKept":1},"SubtitleWatcher":{"Folders":1}}"#.utf8)))
        XCTAssertEqual(s.resumeKeeper?.line(), "1 resume point kept")
        XCTAssertEqual(s.subtitleWatcher?.line(), "Watching 1 folder · 0 scans")
        let e = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"ResumeKeeper":{"Error":"Database locked"},"SubtitleWatcher":{"Error":"No media folders"}}"#.utf8)))
        XCTAssertEqual(e.resumeKeeper?.line(), "Database locked")
        XCTAssertEqual(e.subtitleWatcher?.line(), "Not available (No media folders)")
        XCTAssertEqual(e.subtitleWatcher?.unavailable, true)
        XCTAssertEqual(CoveHelperStatus.SubtitleWatcher(error: "  ").unavailable, false)
        let old = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"Version":"0.3.0","PauseKeeper":{"Enabled":true}}"#.utf8)))
        XCTAssertNil(old.resumeKeeper)
        XCTAssertNil(old.subtitleWatcher)
    }

    // MARK: Config

    func testConfigRoundTripWithNewKeys() throws {
        let j = #"{"Enabled":true,"KeepShortResume":true,"MinResumeSeconds":45,"WatchSubtitles":false,"Future":7}"#
        let c = try XCTUnwrap(CoveHelperConfig.decode(Data(j.utf8)))
        XCTAssertTrue(c.hasResumeKeeper)
        XCTAssertTrue(c.hasSubtitleWatcher)
        var s = c.settings
        XCTAssertEqual(s.minResumeSeconds, 45)
        XCTAssertFalse(s.watchSubtitles)
        s.keepShortResume = false
        s.minResumeSeconds = 99999          // clamped to 3600
        s.watchSubtitles = true
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(c.body(s))) as? [String: Any])
        XCTAssertEqual(o["KeepShortResume"] as? Bool, false)
        XCTAssertEqual(o["MinResumeSeconds"] as? Int, 3600)
        XCTAssertEqual(o["WatchSubtitles"] as? Bool, true)
        XCTAssertEqual(o["Future"] as? Int, 7)
        XCTAssertEqual(CoveHelperSettings.clampSeconds(-5), 0)
    }

    func testOlderPluginConfigHidesCardsAndGetsNoNewKeys() throws {
        let c = try XCTUnwrap(CoveHelperConfig.decode(Data(#"{"Enabled":true,"MaxPauseMinutes":120}"#.utf8)))
        XCTAssertFalse(c.hasResumeKeeper)
        XCTAssertFalse(c.hasSubtitleWatcher)
        let d = c.settings
        XCTAssertTrue(d.keepShortResume && d.watchSubtitles)
        XCTAssertEqual(d.minResumeSeconds, 60)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(c.body(d))) as? [String: Any])
        XCTAssertNil(o["KeepShortResume"])
        XCTAssertNil(o["MinResumeSeconds"])
        XCTAssertNil(o["WatchSubtitles"])
    }

    @MainActor func testNewSettingsAreDirtyTracked() async {
        let cfg = #"{"KeepShortResume":true,"MinResumeSeconds":60,"WatchSubtitles":true}"#
        let api = ServerAdminAPI(call: { _, p in p.hasPrefix("/Plugins/") ? (Data(cfg.utf8), 200) : (nil, 404) }, userId: "u",
                                 send: { _, _, _ in (nil, 204) })
        let m = CoveHelperManageModel(api: api, pluginId: "p")
        await m.loadConfig()
        XCTAssertFalse(m.dirty)
        m.edit.watchSubtitles = false
        XCTAssertTrue(m.dirty)
        m.revert()
        m.edit.minResumeSeconds = 120
        XCTAssertTrue(m.dirty)
        let err = await m.save()
        XCTAssertNil(err)
        XCTAssertFalse(m.dirty)
    }

    // MARK: Wiring

    func testCardsGatedAndFallbackKept() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ f: String) throws -> String { try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8) }
        let tab = try src("Sources/Classic/Glass3DServerCoveHelper.swift")
        XCTAssertTrue(tab.contains("if model.config?.hasResumeKeeper == true { resumeKeeperCard }"))
        XCTAssertTrue(tab.contains("if model.config?.hasSubtitleWatcher == true { subtitleWatcherCard }"))
        XCTAssertTrue(try src("Sources/Classic/Glass3DCoveHelperCard.swift").contains("subtitleWatcherLine"))
        // Fallbacks stay independent of the plugin
        let emby = try src("Sources/Emby+Library.swift")
        XCTAssertTrue(emby.contains("withLocalResume"))
        XCTAssertFalse(emby.contains("resumeKeeper"))
        XCTAssertTrue(try src("Sources/Admin/ItemAdminAPI.swift").contains("Look for new subtitles"))
        let help = try src("Sources/Help/HelpTopics.swift")
        XCTAssertTrue(help.contains("Resume Keeper") && help.contains("Subtitle Watcher"))
        XCTAssertTrue(help.contains("Cove works the same without Resume Keeper and Subtitle Watcher"))
    }
}

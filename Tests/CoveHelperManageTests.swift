import XCTest
@testable import Cove

final class CoveHelperManageTests: XCTestCase {
    // MARK: Status decoding

    func testFullStatusDecodes() throws {
        let j = #"""
        {"Name":"Cove Helper","Version":"0.3.0-beta.4",
         "PauseKeeper":{"Running":true,"Enabled":true,"MaxPauseMinutes":120,"StartedUtc":"2026-11-29T08:00:00.1234567Z",
           "SessionsKeptAlive":3,"TotalPings":1204,"LastPingUtc":"2026-11-29T09:00:00Z","PlayersStopped":2,
           "LastStopUtc":"2026-11-28T22:00:00Z","StopPlayerAtMax":true,
           "Paused":[{"User":"Anna","Device":"Living Room TV","Client":"Emby Theater","Item":"Dune","PausedMinutes":12.4,"Pings":30}]},
         "Update":{"InstalledVersion":"0.3.0-beta.4","LatestSeenVersion":"0.3.0","LastCheckUtc":"2026-11-29T07:00:00Z",
           "LastResult":"Up to date","PendingVersion":"0.3.0","RestartPending":true,"AutoUpdate":true,"AutoRestart":false,
           "BetaUpdates":true,"Channel":"beta","OnBeta":true,"CanSelfRestart":true,"Checking":false}}
        """#
        let s = try XCTUnwrap(CoveHelperStatus.decode(Data(j.utf8)))
        XCTAssertEqual(s.version, "0.3.0-beta.4")
        XCTAssertEqual(s.pauseKeeper?.state, .running)
        XCTAssertNotNil(s.pauseKeeper?.started)
        XCTAssertEqual(s.pauseKeeper?.paused?.first?.line, "Anna · Dune · Living Room TV (Emby Theater) · paused 12 min")
        XCTAssertEqual(s.countsLine, "3 kept alive · 1204 keep-alives · 2 players stopped · 1 paused now")
        XCTAssertEqual(s.update?.restartPendingLine, "Update to v0.3.0 installed — restart pending")
        XCTAssertEqual(s.update?.channelText, "Beta · running a beta")
        XCTAssertEqual(s.update?.canSelfRestart, true)
        XCTAssertNotNil(s.update?.lastCheck)
    }

    func testPartialStatusDecodes() throws {
        let s = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"Version":"0.3.0","PauseKeeper":{"Enabled":false}}"#.utf8)))
        XCTAssertEqual(s.pauseKeeper?.state, .disabled)
        XCTAssertNil(s.update)
        XCTAssertEqual(s.countsLine, "0 kept alive · 0 keep-alives · 0 players stopped · 0 paused now")
        XCTAssertEqual(CoveHelperStatus.decode(Data("{}".utf8))?.pauseKeeper?.state, nil)
        XCTAssertEqual(CoveHelperStatus(pauseKeeper: .init(running: false, enabled: true)).pauseKeeper?.state, .notRunning)
        XCTAssertNil(CoveHelperStatus.decode(Data("<html></html>".utf8)))
        XCTAssertNil(CoveHelperStatus.Update().restartPendingLine)
        XCTAssertEqual(CoveHelperStatus.Update().channelText, "Stable")
        XCTAssertEqual(CoveHelperStatus.Paused(pausedMinutes: 3).line, "paused 3 min")
        XCTAssertEqual(CoveHelperRestartAnswer.decode(Data(#"{"Restarting":false,"Reason":"Something is playing"}"#.utf8))?.reason,
                       "Something is playing")
    }

    // MARK: Config round-trip

    func testConfigRoundTripKeepsUnknownKeys() throws {
        let j = #"{"Enabled":true,"MaxPauseMinutes":90,"StopMessage":"Bye","FutureThing":{"A":[1,2]},"NewFlag":true}"#
        let c = try XCTUnwrap(CoveHelperConfig.decode(Data(j.utf8)))
        var s = c.settings
        XCTAssertEqual(s.maxPauseMinutes, 90)
        XCTAssertEqual(s.stopMessage, "Bye")
        XCTAssertEqual(s.betaUpdates, false)      // missing → default
        XCTAssertEqual(s.autoRestart, true)
        s.enabled = false
        s.maxPauseMinutes = 20000                 // clamped on save
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(c.body(s))) as? [String: Any])
        XCTAssertEqual(out["Enabled"] as? Bool, false)
        XCTAssertEqual(out["MaxPauseMinutes"] as? Int, 10080)
        XCTAssertEqual(out["NewFlag"] as? Bool, true)
        XCTAssertEqual((out["FutureThing"] as? [String: Any])?["A"] as? [Int], [1, 2])
        XCTAssertEqual(out["BetaUpdates"] as? Bool, false)
        XCTAssertNil(CoveHelperConfig.decode(Data("[]".utf8)))
    }

    func testDefaultsMatchThePlugin() {
        let d = CoveHelperConfig(raw: [:]).settings
        XCTAssertEqual(d, CoveHelperSettings())
        XCTAssertEqual(d.maxPauseMinutes, 120)
        XCTAssertEqual(d.stopMessage, "Playback stopped after a long pause.")
        XCTAssertTrue(d.enabled && d.stopPlayerAtMax && d.showStopMessage && d.autoUpdate && d.autoRestart)
        XCTAssertFalse(d.verboseLogging || d.betaUpdates)
    }

    // MARK: canManage

    func testCanManage() {
        func info(_ j: String) -> CoveHelperInfo? { CoveHelperInfo.decode(Data(j.utf8)) }
        XCTAssertEqual(info(#"{"Capabilities":["pauseKeeper","manage"],"SettingsSchema":1}"#)?.canManage, true)
        XCTAssertEqual(info(#"{"Capabilities":["pauseKeeper"],"SettingsSchema":1}"#)?.canManage, false)
        XCTAssertEqual(info(#"{"Capabilities":["manage"]}"#)?.canManage, false)
        XCTAssertEqual(info(#"{"Capabilities":["Manage"],"SettingsSchema":2}"#)?.canManage, true)
        XCTAssertEqual(info(#"{"Capabilities":["manage"],"SettingsSchema":6}"#)?.hasNewerSettings, true)
        XCTAssertEqual(info(#"{"Capabilities":["manage"],"SettingsSchema":3}"#)?.hasNewerSettings, false)
        XCTAssertEqual(info(#"{"Capabilities":["manage"],"SettingsSchema":2}"#)?.hasNewerSettings, false)
        XCTAssertEqual(info(#"{"Capabilities":["manage"],"SettingsSchema":1}"#)?.hasNewerSettings, false)
        XCTAssertEqual(info(#"{"PluginId":"abc"}"#)?.configPluginId, "abc")
        XCTAssertEqual(info("{}")?.configPluginId, "4918235a-c0e2-445d-9b1d-8d8e8b9d472d")
    }

    // MARK: Tab visibility

    func testTabVisibility() {
        let m = CoveHelperInfo.decode(Data(#"{"Capabilities":["manage"],"SettingsSchema":1}"#.utf8))
        let old = CoveHelperInfo.decode(Data(#"{"Capabilities":["pauseKeeper"]}"#.utf8))
        let shown = ServerAdmin.Tab.visible(kind: .emby, isAdmin: true, helper: m)
        XCTAssertEqual(shown.prefix(2), [.overview, .coveHelper])
        XCTAssertEqual(shown.last, .trash)
        XCTAssertEqual(shown.count, ServerAdmin.Tab.allCases.count)
        for v in [ServerAdmin.Tab.visible(kind: .jellyfin, isAdmin: true, helper: m),
                  ServerAdmin.Tab.visible(kind: .emby, isAdmin: false, helper: m),
                  ServerAdmin.Tab.visible(kind: .emby, isAdmin: true, helper: old),
                  ServerAdmin.Tab.visible(kind: .emby, isAdmin: true, helper: nil)] {
            XCTAssertFalse(v.contains(.coveHelper))
            XCTAssertEqual(v.first, .overview)
            XCTAssertEqual(v.last, .trash)
        }
        XCTAssertEqual(ServerAdmin.Tab.coveHelper.title, "Cove Helper")
        XCTAssertEqual(ServerAdmin.Tab.trash.rawValue, 7)   // alert deep links keep their raw values
    }

    // MARK: Model

    @MainActor func testForbiddenShowsAdminRightsNeeded() async {
        let api = ServerAdminAPI(call: { _, _ in (nil, 403) }, userId: "u")
        let m = CoveHelperManageModel(api: api, pluginId: "p")
        await m.load()
        XCTAssertTrue(m.forbidden)
    }

    @MainActor func testSaveIsDirtyTrackedAndPostsFullObject() async throws {
        var posted: Data?
        let cfg = #"{"Enabled":true,"Extra":"keep"}"#
        let api = ServerAdminAPI(call: { _, p in p.hasPrefix("/Plugins/") ? (Data(cfg.utf8), 200) : (nil, 404) }, userId: "u",
                                 send: { _, _, b in posted = b; return (nil, 204) })
        let m = CoveHelperManageModel(api: api, pluginId: "p")
        await m.loadConfig()
        XCTAssertFalse(m.dirty)
        m.edit.verboseLogging = true
        XCTAssertTrue(m.dirty)
        m.revert()
        XCTAssertFalse(m.dirty)
        m.edit.enabled = false
        let err = await m.save()
        XCTAssertNil(err)
        XCTAssertFalse(m.dirty)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posted)) as? [String: Any])
        XCTAssertEqual(o["Extra"] as? String, "keep")
        XCTAssertEqual(o["Enabled"] as? Bool, false)
    }

    func testUIAndHelpWiring() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ f: String) throws -> String { try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8) }
        let tab = try src("Sources/Classic/Glass3DServerCoveHelper.swift")
        XCTAssertTrue(tab.contains("GlassMessage.confirm(\"Restart Emby now?\", \"Playback on all devices stops.\""))
        XCTAssertTrue(tab.contains("Admin rights needed"))
        XCTAssertTrue(tab.contains("await model.poll()"))
        // Owner: no Manage button on the Overview card; the Cove Helper tab is reached through the tab bar
        XCTAssertFalse(try src("Sources/Classic/Glass3DCoveHelperCard.swift").contains("ServerAdmin.Tab.coveHelper.rawValue"))
        XCTAssertTrue(try src("Sources/Help/HelpTopics.swift").contains("Manage server → Cove Helper tab"))
    }
}

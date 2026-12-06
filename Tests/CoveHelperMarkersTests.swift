import XCTest
@testable import Cove

/// Cove Helper 0.3.0-beta.7 Marker Filler: Info/Status decoding, schema 3, config keys, undo answer, card wiring.
final class CoveHelperMarkersTests: XCTestCase {
    private func info(_ j: String) -> CoveHelperInfo? { CoveHelperInfo.decode(Data(j.utf8)) }
    private func status(_ j: String) -> CoveHelperStatus? { CoveHelperStatus.decode(Data(j.utf8)) }

    func testInfoDecodingFullPartialAbsent() {
        let full = info(#"{"Capabilities":["manage","markers"],"SettingsSchema":3,"Markers":{"Enabled":true,"FillCreditsFromSeason":false,"IntrosFilled":12,"CreditsFilled":30,"LastRunUtc":"2026-11-29T10:00:00Z"}}"#)
        XCTAssertEqual(full?.markers?.enabled, true)
        XCTAssertEqual(full?.markers?.fillCreditsFromSeason, false)
        XCTAssertEqual(full?.markers?.introsFilled, 12)
        XCTAssertEqual(full?.markers?.creditsFilled, 30)
        XCTAssertEqual(full?.markers?.lastRunUtc, "2026-11-29T10:00:00Z")
        XCTAssertEqual(full?.markersLine, "Markers: on · 12 intros · 30 credits")
        let partial = info(#"{"Capabilities":["markers"],"Markers":{"Enabled":true}}"#)
        XCTAssertEqual(partial?.markersLine, "Markers: on · 0 intros · 0 credits")
        XCTAssertEqual(info(#"{"Capabilities":["manage"],"Markers":{"Enabled":false}}"#)?.markersLine, "Markers: off")
        let absent = info(#"{"Capabilities":["manage"],"SettingsSchema":2}"#)
        XCTAssertNil(absent?.markers)
        XCTAssertNil(absent?.markersLine)
    }

    func testSchema3IsKnown() {
        XCTAssertGreaterThanOrEqual(CoveHelperInfo.knownSettingsSchema, 3)
        XCTAssertEqual(info(#"{"Capabilities":["manage"],"SettingsSchema":3}"#)?.hasNewerSettings, false)
        XCTAssertEqual(info(#"{"Capabilities":["manage"],"SettingsSchema":7}"#)?.hasNewerSettings, true)
    }

    func testStatusDecodingAndLine() throws {
        let s = status(#"{"Markers":{"Enabled":true,"FillCreditsFromSeason":true,"Running":true,"Busy":false,"IntrosFilled":12,"CreditsFilled":30,"LastRunUtc":"2026-11-29T10:00:00Z","LastRunItems":240,"LastRunIntros":3,"LastRunCredits":5,"Error":null}}"#)
        let m = try XCTUnwrap(s?.markers)
        XCTAssertEqual(m.running, true)
        XCTAssertEqual(m.busy, false)
        XCTAssertEqual(m.lastRunItems, 240)
        XCTAssertEqual(m.lastRunIntros, 3)
        XCTAssertEqual(m.lastRunCredits, 5)
        XCTAssertNil(m.errorText)
        let now = try XCTUnwrap(m.lastRun).addingTimeInterval(300)
        XCTAssertTrue(m.line(now: now).hasPrefix("12 intros · 30 credits filled · last run "))
        XCTAssertTrue(m.line(now: now).hasSuffix("(240 items)"))
        var busy = m; busy.busy = true
        XCTAssertEqual(busy.line(), "Running…")
        var err = m; err.error = "Library locked"
        XCTAssertEqual(err.line(), "Library locked")
        XCTAssertEqual(CoveHelperStatus.Markers().line(), "0 intros · 0 credits filled · not run yet")
        XCTAssertNil(status(#"{"Name":"Cove Helper"}"#)?.markers)   // older plugin
    }

    func testConfigKeysOnlyWrittenWhenPresent() {
        let old = CoveHelperConfig(raw: ["Enabled": true])
        XCTAssertFalse(old.hasMarkers)
        var s = old.settings
        s.fillMarkers = false
        XCTAssertNil(old.applying(s)["FillMarkers"])
        XCTAssertNil(old.applying(s)["FillCreditsFromSeason"])
        let new = CoveHelperConfig(raw: ["Enabled": true, "FillMarkers": true, "FillCreditsFromSeason": false])
        XCTAssertTrue(new.hasMarkers)
        XCTAssertEqual(new.settings.fillMarkers, true)
        XCTAssertEqual(new.settings.fillCreditsFromSeason, false)
        var e = new.settings
        e.fillMarkers = false
        e.fillCreditsFromSeason = true
        let o = new.applying(e)
        XCTAssertEqual(o["FillMarkers"] as? Bool, false)
        XCTAssertEqual(o["FillCreditsFromSeason"] as? Bool, true)
        XCTAssertTrue(CoveHelperSettings().fillMarkers)
        XCTAssertTrue(CoveHelperSettings().fillCreditsFromSeason)
    }

    func testUndoResponseDecoding() {
        let a = CoveHelperMarkersUndo.decode(Data(#"{"ItemsChanged":30,"MarkersRemoved":42,"FillMarkersTurnedOff":true,"Error":null}"#.utf8))
        XCTAssertEqual(a?.itemsChanged, 30)
        XCTAssertEqual(a?.markersRemoved, 42)
        XCTAssertEqual(a?.fillMarkersTurnedOff, true)
        XCTAssertNil(a?.errorText)
        XCTAssertEqual(a?.toast, "Removed 42 markers from 30 items. Filling is turned off.")
        let one = CoveHelperMarkersUndo.decode(Data(#"{"ItemsChanged":1,"MarkersRemoved":1}"#.utf8))
        XCTAssertEqual(one?.toast, "Removed 1 marker from 1 item.")
        XCTAssertEqual(CoveHelperMarkersUndo.decode(Data(#"{"Error":"busy"}"#.utf8))?.errorText, "busy")
    }

    @MainActor func testUndoReloadsConfig() async {
        var undone = false
        let api = ServerAdminAPI(call: { _, p in
            if p.hasPrefix("/Plugins/") { return (Data((undone ? #"{"FillMarkers":false,"FillCreditsFromSeason":true}"# : #"{"FillMarkers":true,"FillCreditsFromSeason":true}"#).utf8), 200) }
            return (nil, 404)
        }, userId: "u", send: { _, p, _ in
            guard p == "/CoveHelper/Markers/Undo" else { return (nil, 404) }
            undone = true
            return (Data(#"{"ItemsChanged":2,"MarkersRemoved":3,"FillMarkersTurnedOff":true}"#.utf8), 200)
        })
        let m = CoveHelperManageModel(api: api, pluginId: "p")
        await m.loadConfig()
        XCTAssertTrue(m.saved.fillMarkers)
        let r = await m.undoMarkers()
        XCTAssertEqual(try? r.get().markersRemoved, 3)
        XCTAssertFalse(m.saved.fillMarkers)
        XCTAssertFalse(m.edit.fillMarkers)
        XCTAssertFalse(m.dirty)
    }

    func testCardHiddenWithoutKeyAndWiring() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ f: String) throws -> String { try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8) }
        let tab = try src("Sources/Classic/Glass3DServerCoveHelper.swift")
        XCTAssertTrue(tab.contains("if model.config?.hasMarkers == true { markersCard }"))
        XCTAssertTrue(tab.contains("ServerAdminCard(title: \"Markers\")"))
        XCTAssertTrue(tab.contains("Fill missing intro and credits markers"))
        XCTAssertTrue(tab.contains("Use the season for missing credits"))
        XCTAssertTrue(tab.contains("Remove all markers Cove Helper added? Markers from Emby stay. Filling is turned off."))
        let newItems = try XCTUnwrap(tab.range(of: "{ newItemsCard }")), markers = try XCTUnwrap(tab.range(of: "{ markersCard }"))
        XCTAssertLessThan(newItems.lowerBound, markers.lowerBound, "Markers comes after New Items")
        XCTAssertFalse(CoveHelperConfig(raw: ["Enabled": true]).hasMarkers)
        XCTAssertTrue(try src("Sources/Classic/Glass3DCoveHelperCard.swift").contains("markersLine"))
        let help = try src("Sources/Help/HelpTopics.swift")
        XCTAssertTrue(help.contains("Markers: fills in missing intro and credits markers"))
        XCTAssertTrue(help.contains("Up next appears from the credits"))
    }
}

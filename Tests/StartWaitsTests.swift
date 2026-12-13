import XCTest
@testable import Cove

/// Start never gated on subtitles; restarts keep the CURRENT position and never save 0; Delete subtitle helpers.
final class StartWaitsTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: Start hang

    func testLegibleSelectWaitsForTheVideo() {
        XCTAssertEqual(StartWaits.legibleSelect(airPlay: false, playing: false, paused: false, waited: 0), .afterStart)
        XCTAssertEqual(StartWaits.legibleSelect(airPlay: false, playing: false, paused: false, waited: 9.9), .afterStart)
        XCTAssertEqual(StartWaits.legibleSelect(airPlay: false, playing: true, paused: false, waited: 0), .now)
        XCTAssertEqual(StartWaits.legibleSelect(airPlay: false, playing: false, paused: true, waited: 0), .now)
        XCTAssertEqual(StartWaits.legibleSelect(airPlay: false, playing: false, paused: false, waited: 10), .now)
        XCTAssertEqual(StartWaits.legibleSelect(airPlay: true, playing: false, paused: false, waited: 0), .now)
    }

    func testStartIsNotGatedOnTheRendition() throws {
        let l = try source("Sources/Player/LegibleSubtitles.swift")
        // At the start the rendition is selected only once the video runs (switches mid-film select at once)
        // (Jellyfin first checks the track is ready: SubtitlePrewarm.swift, which then calls selectLegibleWhenStarted)
        XCTAssertTrue(l.contains("self.selectWhenSubtitleReady(item, g.options[k], in: g, idx: idx, gen: gen)"))
        let w = try source("Sources/Player/SubtitlePrewarm.swift")
        XCTAssertTrue(w.contains("self.selectLegibleWhenStarted(item, option, in: g, idx: idx, gen: gen)"))
        let p = try source("Sources/PlayerModel.swift")
        XCTAssertTrue(p.contains("holdBackLegible(it, gen: gen)"))
        XCTAssertTrue(p.contains("watchStartWaits(p, gen: gen)"))
    }

    // MARK: Restart position

    func testLastGoodIgnoresAClockDropToZero() {
        XCTAssertEqual(StartWaits.nextLastGood(prev: 242.51, tick: 0), 242.51)
        XCTAssertEqual(StartWaits.nextLastGood(prev: 242.51, tick: .nan), 242.51)
        XCTAssertEqual(StartWaits.nextLastGood(prev: 242.51, tick: 243.0), 243.0)
        XCTAssertEqual(StartWaits.nextLastGood(prev: 0, tick: 0.2), 0.2)      // a film from the start
        XCTAssertEqual(StartWaits.nextLastGood(prev: 1, tick: 0), 0)
    }

    func testRestartStartsFromTheCurrentPosition() {
        // Owner's log: paused at 242.51, AirPlay route change, clock reads 0 → not the original 220.78
        XCTAssertEqual(StartWaits.currentPosition(playerNow: 0, lastGood: 242.51), 242.51)
        XCTAssertEqual(StartWaits.currentPosition(playerNow: .nan, lastGood: 242.51), 242.51)
        XCTAssertEqual(StartWaits.currentPosition(playerNow: nil, lastGood: 0, pending: 120), 120)
        XCTAssertEqual(StartWaits.currentPosition(playerNow: 300, lastGood: 242.51), 300)
        XCTAssertEqual(StartWaits.currentPosition(playerNow: 0, lastGood: 0), 0)
    }

    func testRestartAndStopUseIt() throws {
        let p = try source("Sources/PlayerModel.swift")
        XCTAssertTrue(p.contains("r.start = pos"))
        XCTAssertTrue(p.contains("let t = StartWaits.currentPosition(playerNow: p.currentTime().seconds, lastGood: lastGoodTime)"))
        XCTAssertFalse(p.contains("seek: player != nil ? now : max(pendingSeek, time)"))
    }

    // MARK: Delete subtitle

    func testDeleteRequestBothServers() {
        let r = SubtitleFilesAPI.delete(itemId: "abc123", index: 4)
        XCTAssertEqual(r.method, "DELETE")
        XCTAssertEqual(r.path, "/Videos/abc123/Subtitles/4")
    }

    func testExternalFilesOnlyOwnSource() {
        let rec: [String: Any] = ["Id": "m1", "MediaSources": [
            ["Id": "other", "MediaStreams": [["Type": "Subtitle", "Index": 9, "IsExternal": true, "Path": "/x/y.srt"]]],
            ["Id": "m1", "MediaStreams": [
                ["Type": "Video", "Index": 0],
                ["Type": "Subtitle", "Index": 2, "IsExternal": false, "Language": "eng"],
                ["Type": "Subtitle", "Index": 4, "IsExternal": true, "Path": "/m/Film/1.srt", "DisplayTitle": "Und"],
                ["Type": "Subtitle", "Index": 3, "IsExternal": true, "Path": "/m/Film/Film.ro.srt", "Language": "rum",
                 "IsForced": true],
            ]],
        ]]
        let f = SubtitleFilesAPI.externalFiles(rec)
        XCTAssertEqual(f.map(\.index), [3, 4])
        XCTAssertEqual(f.map(\.fileName), ["Film.ro.srt", "1.srt"])
        XCTAssertTrue(f[0].forced)
    }

    func testOthersLeaveBazarrFilesOut() {
        let f = [ServerSubtitleFile(index: 3, path: "/media/Film/Film.ro.srt", language: "rum", title: "", forced: false, hi: false),
                 ServerSubtitleFile(index: 4, path: "/media/Film/1.srt", language: nil, title: "", forced: false, hi: false)]
        XCTAssertEqual(SubtitleFilesAPI.others(f, bazarrPaths: ["/movies/Film/FILM.ro.srt"]).map(\.index), [4])
        XCTAssertEqual(SubtitleFilesAPI.others(f, bazarrPaths: []).map(\.index), [3, 4])
    }

    func testNamesAndSwitchOff() {
        XCTAssertEqual(SubtitleFilesAPI.menuTitle(bazarr: true), "Subtitles (Bazarr)\u{2026}")
        XCTAssertEqual(SubtitleFilesAPI.menuTitle(bazarr: false), "Subtitles\u{2026}")
        XCTAssertEqual(ItemAdminAPI.menuTitle(.bazarr, bazarr: false), "Subtitles\u{2026}")
        XCTAssertEqual(ItemAdminAPI.menuTitle(.refresh, bazarr: false), ItemAdminAPI.Action.refresh.title)
        XCTAssertEqual(SubtitleFilesAPI.deletedToast("Dune"), "Subtitle deleted for \u{201C}Dune\u{201D}")
        XCTAssertTrue(SubtitleFilesAPI.mustSwitchOff(playingItem: "m1", playingSub: 4, itemId: "m1", index: 4))
        XCTAssertFalse(SubtitleFilesAPI.mustSwitchOff(playingItem: "m1", playingSub: 3, itemId: "m1", index: 4))
        XCTAssertFalse(SubtitleFilesAPI.mustSwitchOff(playingItem: "m2", playingSub: 4, itemId: "m1", index: 4))
    }
}

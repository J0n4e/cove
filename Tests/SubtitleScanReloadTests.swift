import XCTest
@testable import Cove

/// Look for new subtitles: the server scans after answering, so the page reloads only once the subtitle tracks
/// changed (ItemAdminAPI.subtitleSet / newSubtitleCount, ItemAdminService.scanSubtitles).
final class SubtitleScanReloadTests: XCTestCase {
    typealias API = ItemAdminAPI

    private func sub(_ i: Int, _ lang: String, ext: Bool = false, path: String? = nil, codec: String = "srt") -> [String: Any] {
        var d: [String: Any] = ["Index": i, "Type": "Subtitle", "Codec": codec, "Language": lang,
                                "IsExternal": ext, "DisplayTitle": lang.uppercased()]
        if let path { d["Path"] = path }
        return d
    }
    private func item(_ streams: [[String: Any]]) -> [String: Any] {
        ["Id": "m1", "MediaSources": [["Id": "s1", "MediaStreams": [["Index": 0, "Type": "Video"]] + streams]]]
    }

    func testNewExternalSubtitleDetected() {
        let before = API.subtitleSet([item([sub(2, "eng")])])
        let after = API.subtitleSet([item([sub(2, "eng"), sub(3, "ger", ext: true, path: "/m/a.de.srt")])])
        XCTAssertTrue(API.subtitlesChanged(before: before, after: after))
        XCTAssertEqual(API.newSubtitleCount(before: before, after: after), 1)
        XCTAssertEqual(API.subtitleScanMessage(found: 1, name: "X"), "Subtitles reloaded for \u{201C}X\u{201D} \u{00B7} 1 new")
    }

    func testRenumberedTracksAreNotNew() {
        let before = API.subtitleSet([item([sub(2, "eng"), sub(3, "fre")])])
        // An external file listed first pushes the embedded tracks to new numbers
        let after = API.subtitleSet([item([sub(2, "ger", ext: true, path: "/m/a.de.srt"), sub(3, "eng"), sub(4, "fre")])])
        XCTAssertEqual(API.newSubtitleCount(before: before, after: after), 1)
        let renumbered = API.subtitleSet([item([sub(5, "eng"), sub(6, "fre")])])
        XCTAssertEqual(API.newSubtitleCount(before: before, after: renumbered), 0)
        XCTAssertFalse(API.subtitlesChanged(before: before, after: renumbered))
    }

    func testSameSetIsNone() {
        let s = API.subtitleSet([item([sub(2, "eng"), sub(3, "fre", ext: true, path: "/m/a.fr.srt")])])
        XCTAssertFalse(API.subtitlesChanged(before: s, after: s))
        XCTAssertEqual(API.newSubtitleCount(before: s, after: s), 0)
        // A re-synced file is the same track: still "reloaded", never "no new subtitles"
        XCTAssertEqual(API.subtitleScanMessage(found: 0, name: "X"), "Subtitles reloaded for \u{201C}X\u{201D}")
        XCTAssertFalse(API.subtitleScanMessage(found: 0, name: "X").contains("No new"))
        XCTAssertTrue(API.subtitleSet([["Id": "m1"]]).isEmpty)
    }

    func testScanSignatureSeesDateModified() {
        var a = item([sub(2, "eng", ext: true, path: "/m/a.en.srt")]); a["DateModified"] = "2026-01-01T00:00:00Z"
        var b = a; b["DateModified"] = "2026-01-02T00:00:00Z"
        XCTAssertNotEqual(API.scanSignature([a]), API.scanSignature([b]))
        XCTAssertEqual(API.newSubtitleCount(before: API.subtitleSet([a]), after: API.subtitleSet([b])), 0)
    }

    // MARK: Cue cache

    func testCueCacheForgetsAllTracksOfTheItems() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("subscan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = SubtitleCache(dir: dir)
        let keys = ["https://srv|m1|s1|2", "https://srv|m1|s1|3|ext~srt~ger~GER~", "https://srv|m1|s2|2",
                    "https://srv|ep1|s9|4", "https://srv|m10|s1|2", "https://other|m1|s1|2"]
        for k in keys { try "1\n00:00:01,000 --> 00:00:02,000\nHi\n".write(to: c.file(k), atomically: true, encoding: .utf8) }
        XCTAssertEqual(c.removeItems(server: "https://SRV", itemIds: ["m1", "ep1"]), 4)
        let left = Set((try FileManager.default.contentsOfDirectory(atPath: dir.path)).compactMap(SubtitleCache.key(ofFile:)))
        XCTAssertEqual(left, ["https://srv|m10|s1|2", "https://other|m1|s1|2"])
        XCTAssertEqual(c.removeItems(server: "https://srv", itemIds: []), 0)
    }

    func testWatchPathsForItemAndShow() {
        XCTAssertEqual(API.subtitleWatchPath(itemId: "m1", userId: "u", folder: false),
                       "/Users/u/Items/m1?Fields=MediaSources,MediaStreams,DateModified,Etag")
        let p = API.subtitleWatchPath(itemId: "s1", userId: "u", folder: true)
        XCTAssertTrue(p.contains("ParentId=s1") && p.contains("IncludeItemTypes=Episode") && p.contains("MediaSources"))
    }

    // MARK: Source guards

    private var root: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent() }
    private func source(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testSubtitlesActionPollsThenReloads() throws {
        let menu = try source("Sources/Classic/Glass3DItemAdminMenu.swift")
        let a = try XCTUnwrap(menu.range(of: "case .subtitles:"))
        let b = try XCTUnwrap(menu.range(of: "case .identify:"))
        let body = String(menu[a.upperBound..<b.lowerBound])
        let scan = try XCTUnwrap(body.range(of: "ItemAdminService.scanSubtitles"))
        let change = try XCTUnwrap(body.range(of: "onChange()"))
        XCTAssertLessThan(scan.lowerBound, change.lowerBound)
        XCTAssertFalse(body.contains("Subtitles checked"))

        let svc = try source("Sources/Admin/ItemAdminService.swift")
        let s = try XCTUnwrap(svc.range(of: "static func scanSubtitles"))
        let rest = String(svc[s.lowerBound...])
        let poll = try XCTUnwrap(rest.range(of: "scanSignature"))
        let forget = try XCTUnwrap(rest.range(of: "emby.forgetSubtitles(ids)"))
        let player = try XCTUnwrap(rest.range(of: "reloadSubtitles(emby"))
        let reload = try XCTUnwrap(rest.range(of: "await reloadItem"))
        XCTAssertLessThan(poll.lowerBound, forget.lowerBound)
        XCTAssertLessThan(forget.lowerBound, player.lowerBound)
        XCTAssertLessThan(player.lowerBound, reload.lowerBound)
        XCTAssertTrue(rest.contains("Task.sleep(for: .seconds(2))"))
        // Always forgets (not only when new tracks appeared): no guard on `found` before it
        XCTAssertFalse(String(rest[..<forget.lowerBound]).contains("found >"))

        let emby = try source("Sources/Emby+Subtitles.swift")
        let f = try XCTUnwrap(emby.range(of: "func forgetSubtitles"))
        let fb = String(emby[f.lowerBound...].prefix(600))
        XCTAssertTrue(fb.contains("SubtitleCache.shared.removeItems") && fb.contains("subtitleFingerprints[k] = nil"))

        // The player reloads its Cove-drawn cues in place, from where it is
        let pm = try source("Sources/PlayerModel.swift")
        let r = try XCTUnwrap(pm.range(of: "func reloadSubtitles"))
        let rb = String(pm[r.lowerBound...].prefix(600))
        XCTAssertTrue(rb.contains("loadCues(emby, r.item.id, r.sourceId, s, from: now)"))
        XCTAssertTrue(rb.contains("!cues.isEmpty || subFetching"))
        XCTAssertTrue(pm.contains("Self.live.add(self)"))

        XCTAssertTrue(try source("Sources/Classic/ClassicDetail.swift").contains("model.reloadKeepingChoices()"))
        XCTAssertTrue(try source("Sources/Help/HelpTopics.swift").contains("also reloads subtitles you edited or re-synced"))
    }
}

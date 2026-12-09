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
        XCTAssertEqual(API.subtitleScanMessage(found: 1, name: "X"), "Found 1 new subtitle for \u{201C}X\u{201D}")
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
        XCTAssertEqual(API.subtitleScanMessage(found: 0, name: "X"), "No new subtitles found for \u{201C}X\u{201D}")
        XCTAssertEqual(API.subtitleScanMessage(found: 2, name: "X"), "Found 2 new subtitles for \u{201C}X\u{201D}")
        XCTAssertTrue(API.subtitleSet([["Id": "m1"]]).isEmpty)
    }

    func testWatchPathsForItemAndShow() {
        XCTAssertEqual(API.subtitleWatchPath(itemId: "m1", userId: "u", folder: false),
                       "/Users/u/Items/m1?Fields=MediaSources,MediaStreams")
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
        let poll = try XCTUnwrap(rest.range(of: "subtitlesChanged"))
        let reload = try XCTUnwrap(rest.range(of: "await reloadItem"))
        XCTAssertLessThan(poll.lowerBound, reload.lowerBound)
        XCTAssertTrue(rest.contains("Task.sleep(for: .seconds(2))"))

        XCTAssertTrue(try source("Sources/Classic/ClassicDetail.swift").contains("model.reloadKeepingChoices()"))
        XCTAssertTrue(try source("Sources/Help/HelpTopics.swift").contains("The page updates by itself"))
    }
}

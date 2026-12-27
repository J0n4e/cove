import XCTest
@testable import Cove

/// "Inside the video" in the Subtitles window: listing the embedded tracks and when one can be saved as a file.
final class EmbeddedSubtitleTests: XCTestCase {
    private func record(_ streams: [[String: Any]]) -> [String: Any] {
        ["Id": "m1", "MediaSources": [["Id": "other", "MediaStreams": [["Type": "Subtitle", "Index": 9, "IsExternal": false]]],
                                      ["Id": "m1", "MediaStreams": streams]]]
    }

    func testListsOnlyTheTracksInsideTheOwnSource() {
        let e = SubtitleFilesAPI.embedded(record([
            ["Type": "Video", "Index": 1],
            ["Type": "Subtitle", "Index": 5, "IsExternal": false, "Language": "eng", "Codec": "PGSSUB"],
            ["Type": "Subtitle", "Index": 0, "IsExternal": true, "Path": "/m/Film.ro.srt", "Language": "rum"],
            ["Type": "Subtitle", "Index": 4, "IsExternal": false, "Language": "rum", "Codec": "subrip",
             "DisplayTitle": "Romanian - SUBRIP", "IsForced": true],
        ]))
        XCTAssertEqual(e.map(\.track.index), [4, 5])
        XCTAssertEqual(e.map(\.id), [0, 1])
        XCTAssertEqual(e[0].track.title, "Romanian - SUBRIP")
        XCTAssertTrue(e[0].track.forced)
        XCTAssertTrue(SubtitleFilesAPI.chips(e[0].track).contains("EMBEDDED"))
    }

    func testRowKeepsItsIdWhenIndexesMove() {
        let before = SubtitleFilesAPI.embedded(record([["Type": "Subtitle", "Index": 2, "IsExternal": false]]))
        let after = SubtitleFilesAPI.embedded(record([["Type": "Subtitle", "Index": 0, "IsExternal": true, "Path": "/m/F.srt"],
                                                      ["Type": "Subtitle", "Index": 3, "IsExternal": false]]))
        XCTAssertEqual(before.map(\.id), after.map(\.id))
        XCTAssertEqual(after[0].track.index, 3)
    }

    func testWhoCanSaveWhat() {
        XCTAssertNil(ServerRepairAPI.saveBlock(isJellyfin: true, isAdmin: true, codec: "subrip"))
        XCTAssertNil(ServerRepairAPI.saveBlock(isJellyfin: true, isAdmin: true, codec: "ass"))
        XCTAssertNil(ServerRepairAPI.saveBlock(isJellyfin: true, isAdmin: true, codec: "mov_text"))
        XCTAssertEqual(ServerRepairAPI.saveBlock(isJellyfin: true, isAdmin: true, codec: "PGSSUB"), .picture)
        XCTAssertEqual(ServerRepairAPI.saveBlock(isJellyfin: true, isAdmin: true, codec: nil), .picture)
        XCTAssertEqual(ServerRepairAPI.saveBlock(isJellyfin: true, isAdmin: nil, codec: "subrip"), .notAdmin)
        XCTAssertEqual(ServerRepairAPI.saveBlock(isJellyfin: false, isAdmin: true, codec: "subrip"), .emby)
    }

    func testAsksWhenTheLanguageIsThereAlready() {
        func f(_ lang: String?, forced: Bool = false) -> ServerSubtitleFile {
            ServerSubtitleFile(index: 1, path: "/m/x.srt", language: lang, title: "", forced: forced, hi: false)
        }
        XCTAssertTrue(SubtitleFilesAPI.hasSame(f("eng"), in: [f("eng")]))
        XCTAssertFalse(SubtitleFilesAPI.hasSame(f("eng"), in: [f("eng", forced: true)]))
        XCTAssertFalse(SubtitleFilesAPI.hasSame(f("eng"), in: [f("rum")]))
        XCTAssertFalse(SubtitleFilesAPI.hasSame(f("eng"), in: []))
    }
}

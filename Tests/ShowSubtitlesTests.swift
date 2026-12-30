import XCTest
@testable import Cove

/// A show's ⋯ → Subtitles…: the episodes with their subtitle languages; and the height of the ⋯ menu.
final class ShowSubtitlesTests: XCTestCase {
    private let answer = Data(#"""
    {"TotalRecordCount":3,"Items":[
      {"Id":"a","Name":"Pilot","ParentIndexNumber":1,"IndexNumber":1,"MediaSources":[{"Id":"a","MediaStreams":[
        {"Type":"Video","Index":0},
        {"Type":"Subtitle","Index":1,"IsExternal":true,"Path":"/tv/a.en.srt","Language":"eng"},
        {"Type":"Subtitle","Index":2,"IsExternal":true,"Path":"/tv/a.ro.srt","Language":"ron"},
        {"Type":"Subtitle","Index":3,"IsExternal":false,"Language":"eng"},
        {"Type":"Subtitle","Index":4,"IsExternal":false,"Language":"eng"},
        {"Type":"Subtitle","Index":5,"IsExternal":false,"Language":"ces"}]}]},
      {"Id":"b","Name":"The Fire","ParentIndexNumber":1,"IndexNumber":2,"MediaSources":[{"Id":"b","MediaStreams":[]}]},
      {"Id":"c","Name":"Extra","ParentIndexNumber":0,"IndexNumber":1,"MediaSources":[{"Id":"c","MediaStreams":[
        {"Type":"Subtitle","Index":1,"IsExternal":false,"Language":"und"}]}]}]}
    """#.utf8)

    func testEpisodesAndLanguages() throws {
        let p = try XCTUnwrap(ShowSubtitles.decode(answer))
        XCTAssertEqual(p.items, 3)
        XCTAssertEqual(p.total, 3)
        let a = p.episodes[0]
        XCTAssertEqual(a.title, "S1·E1 · Pilot")
        XCTAssertEqual(a.files, ["English", "Romanian"])
        XCTAssertEqual(a.inside, ["English", "Czech"], "each language once")
        XCTAssertTrue(a.has("romanian"))
        XCTAssertFalse(p.episodes[1].has("Romanian"))
        XCTAssertEqual(ShowSubtitles.line(a, first: "Romanian"), "Files: Romanian, English · Inside the video: English, Czech")
        XCTAssertEqual(ShowSubtitles.line(p.episodes[1], first: "Romanian"), "No subtitles")
        XCTAssertEqual(ShowSubtitles.line(p.episodes[2], first: "Romanian"), "Inside the video: Unknown language")
        XCTAssertNil(ShowSubtitles.decode(Data("x".utf8)))
    }

    func testLongListsAreCounted() {
        XCTAssertEqual(ShowSubtitles.names(["English", "Czech", "Danish", "Romanian", "Greek"], first: "Romanian"), "Romanian, English, Czech +2")
    }

    func testSpecialsComeLast() throws {
        let p = try XCTUnwrap(ShowSubtitles.decode(answer))
        let odd = EpisodeSubtitles(id: "d", season: nil, number: nil, name: "Odd", files: [], inside: [])
        XCTAssertEqual(ShowSubtitles.seasons([odd] + p.episodes.reversed()).map(\.title), ["Season 1", "Specials", "Other episodes"])
        XCTAssertEqual(odd.title, "Odd")
    }

    func testMenuShowsItsFirstHeader() {
        // A show's ⋯ menu: Watch (3), Admin (7), Danger zone (1) with their headers
        let h = DropdownHeight.list(rows: 14, headers: [0, 4, 12], window: 900)
        // 11 rows of 30, headers 22 + 28 + 28, 12 around
        XCTAssertEqual(h, 420, accuracy: 0.01)
        XCTAssertLessThanOrEqual(DropdownHeight.list(rows: 14, headers: [0, 4, 12], window: 380), 380)
        XCTAssertEqual(DropdownHeight.list(rows: 40, headers: [], window: 900), 372, "plain long lists scroll")
        XCTAssertEqual(DropdownHeight.list(rows: 3, headers: [], window: 900), 102, accuracy: 0.01)
    }
}

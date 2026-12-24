import XCTest
@testable import Cove

/// Beta 6 part B: library options editor rules (LibraryOptionsEdit): full-JSON round trip, reorder, enable/disable, summary.
final class ServerLibrariesB6Tests: XCTestCase {
    typealias E = LibraryOptionsEdit

    let available = [AvailableTypeOptions(type: "Movie",
                                          metadata: [AvailableFetcher(name: "TheMovieDb", defaultEnabled: true),
                                                     AvailableFetcher(name: "The Open Movie Database", defaultEnabled: true)],
                                          images: [AvailableFetcher(name: "TheMovieDb", defaultEnabled: true),
                                                   AvailableFetcher(name: "Fanart", defaultEnabled: false)])]

    func original() -> [String: Any] {
        ["EnableRealtimeMonitor": true, "SaveLocalMetadata": false, "PreferredMetadataLanguage": "en", "MetadataCountryCode": "US",
         "SomethingNew": ["a": 1], "PathInfos": [["Path": "/mnt/movies"]],
         "TypeOptions": [["Type": "Movie", "MetadataFetchers": ["TheMovieDb", "The Open Movie Database"],
                          "MetadataFetcherOrder": ["TheMovieDb", "The Open Movie Database"],
                          "ImageFetchers": ["TheMovieDb"], "ImageFetcherOrder": ["TheMovieDb", "Fanart"],
                          "ImageOptions": [["Type": "Backdrop", "Limit": 3]]] as [String: Any]]]
    }

    func testListsFollowSavedOrderAndEnabled() {
        let l = E.lists(options: original(), available: available)
        XCTAssertEqual(l.count, 1)
        XCTAssertEqual(l[0].metadata.map(\.name), ["TheMovieDb", "The Open Movie Database"])
        XCTAssertEqual(l[0].images, [FetcherRow(name: "TheMovieDb", enabled: true), FetcherRow(name: "Fanart", enabled: false)])
        // No entry yet: defaults
        let d = E.lists(options: [:], available: available)
        XCTAssertEqual(d[0].images.map(\.enabled), [true, false])
    }

    func testRoundTripUnchangedKeepsEverything() {
        let o = original()
        let l = E.lists(options: o, available: available)
        let out = E.apply(original: o, baseline: l, edited: l, bools: E.bools(o), strings: E.strings(o))
        XCTAssertTrue(NSDictionary(dictionary: out).isEqual(to: o))
        XCTAssertTrue(E.summary(original: o, baseline: l, edited: l, bools: E.bools(o), strings: E.strings(o)).isEmpty)
    }

    func testReorderChangesOnlyThatList() {
        let o = original()
        let base = E.lists(options: o, available: available)
        var ed = base
        ed[0].metadata = E.moved(ed[0].metadata, from: 1, to: 0)
        XCTAssertEqual(ed[0].metadata.first?.name, "The Open Movie Database")
        XCTAssertEqual(E.moved(ed[0].metadata, from: 0, to: -1), ed[0].metadata)   // out of range: unchanged
        let out = E.apply(original: o, baseline: base, edited: ed, bools: E.bools(o), strings: E.strings(o))
        let t = (out["TypeOptions"] as? [[String: Any]])?.first
        XCTAssertEqual(t?["MetadataFetcherOrder"] as? [String], ["The Open Movie Database", "TheMovieDb"])
        XCTAssertEqual(t?["MetadataFetchers"] as? [String], ["The Open Movie Database", "TheMovieDb"])
        XCTAssertEqual(t?["ImageFetcherOrder"] as? [String], ["TheMovieDb", "Fanart"])
        XCTAssertNotNil(t?["ImageOptions"])
        XCTAssertNotNil(out["SomethingNew"])
        XCTAssertNotNil(out["PathInfos"])
        XCTAssertEqual(out["EnableRealtimeMonitor"] as? Bool, true)
        XCTAssertTrue(E.metadataChanged("Movie", baseline: base, edited: ed))
        let sum = E.summary(original: o, baseline: base, edited: ed, bools: E.bools(o), strings: E.strings(o))
        XCTAssertEqual(sum, ["Movies metadata: The Open Movie Database → TheMovieDb"])
    }

    private let four = [FetcherRow(name: "A", enabled: true), FetcherRow(name: "B", enabled: false),
                        FetcherRow(name: "C", enabled: true), FetcherRow(name: "D", enabled: false)]

    func testMovedSeveralPlacesKeepsTicks() {
        let down = E.moved(four, from: 0, to: 2)
        XCTAssertEqual(down.map(\.name), ["B", "C", "A", "D"])
        XCTAssertEqual(down.map(\.enabled), [false, true, true, false])
        let up = E.moved(four, from: 3, to: 0)
        XCTAssertEqual(up.map(\.name), ["D", "A", "B", "C"])
        XCTAssertEqual(up.map(\.enabled), [false, true, false, true])
        XCTAssertEqual(E.moved(four, from: 0, to: 3).map(\.name), ["B", "C", "D", "A"])
    }

    func testMovedSamePlaceOrOutOfRangeIsUnchanged() {
        XCTAssertEqual(E.moved(four, from: 2, to: 2), four)
        for (from, to) in [(0, 4), (0, -1), (4, 0), (-1, 0)] {
            XCTAssertEqual(E.moved(four, from: from, to: to), four, "\(from) → \(to)")
        }
        XCTAssertEqual(E.moved([], from: 0, to: 0), [])
    }

    func testDragTargetStepsAndStaysInItsList() {
        XCTAssertEqual(E.dragTarget(from: 1, translation: 10, step: 22, count: 4), 1)    // under half a row
        XCTAssertEqual(E.dragTarget(from: 1, translation: 12, step: 22, count: 4), 2)
        XCTAssertEqual(E.dragTarget(from: 0, translation: 66, step: 22, count: 4), 3)
        XCTAssertEqual(E.dragTarget(from: 1, translation: 900, step: 22, count: 4), 3)
        XCTAssertEqual(E.dragTarget(from: 2, translation: -900, step: 22, count: 4), 0)
    }

    @MainActor func testHandleNeverMovesTheWindowAndRowsFitLargeText() {
        XCTAssertFalse(WindowDragBlocker.Blocker().mouseDownCanMoveWindow)
        XCTAssertEqual(FetcherListView.rowHeight(scale: 1), 20)
        XCTAssertEqual(FetcherListView.rowHeight(scale: 0.8), 20)
        for scale: CGFloat in [1.15, 1.3, 2.0] {
            let font = NSFont.systemFont(ofSize: TextScale.scaledSize(base: 12, scale: scale))
            XCTAssertGreaterThanOrEqual(FetcherListView.rowHeight(scale: scale), font.ascender - font.descender + font.leading)
        }
    }

    func testEnableDisableAndToggles() {
        let o = original()
        let base = E.lists(options: o, available: available)
        var ed = base
        ed[0].images = E.toggled(ed[0].images, name: "Fanart")
        var b = E.bools(o); b["SaveLocalMetadata"] = true
        var s = E.strings(o); s["PreferredMetadataLanguage"] = "ro"
        let out = E.apply(original: o, baseline: base, edited: ed, bools: b, strings: s)
        let t = (out["TypeOptions"] as? [[String: Any]])?.first
        XCTAssertEqual(t?["ImageFetchers"] as? [String], ["TheMovieDb", "Fanart"])
        XCTAssertEqual(t?["MetadataFetchers"] as? [String], ["TheMovieDb", "The Open Movie Database"])
        XCTAssertEqual(out["SaveLocalMetadata"] as? Bool, true)
        XCTAssertEqual(out["PreferredMetadataLanguage"] as? String, "ro")
        XCTAssertEqual(out["MetadataCountryCode"] as? String, "US")
        XCTAssertFalse(E.metadataChanged("Movie", baseline: base, edited: ed))
        let sum = E.summary(original: o, baseline: base, edited: ed, bools: b, strings: s)
        XCTAssertEqual(sum, ["Movies images: TheMovieDb → Fanart", "Save artwork into media folders: on", "Metadata language: en → ro"])
    }

    func testOnlyPresentKeysShownAndNewTypeEntryAppended() {
        XCTAssertEqual(E.shownToggles(["EnableRealtimeMonitor": false]).map(\.key), ["EnableRealtimeMonitor"])
        XCTAssertTrue(E.shownStrings(["X": 1]).isEmpty)
        let base = E.lists(options: [:], available: available)
        var ed = base
        ed[0].metadata = E.toggled(ed[0].metadata, name: "TheMovieDb")
        let out = E.apply(original: ["Keep": 1], baseline: base, edited: ed, bools: [:], strings: [:])
        let t = (out["TypeOptions"] as? [[String: Any]])?.first
        XCTAssertEqual(t?["Type"] as? String, "Movie")
        XCTAssertEqual(t?["MetadataFetchers"] as? [String], ["The Open Movie Database"])
        XCTAssertNil(t?["ImageFetchers"])
        XCTAssertEqual(out["Keep"] as? Int, 1)
    }

    func testDecodeOptionsPerServer() throws {
        let j = try JSONSerialization.data(withJSONObject: [["Name": "Movies", "ItemId": "abc", "Id": "7",
                                                             "LibraryOptions": ["EnableRealtimeMonitor": true]]])
        XCTAssertEqual(E.options(from: j, itemId: "abc", name: "Movies", kind: .jellyfin)?.id, "abc")
        let q = try JSONSerialization.data(withJSONObject: ["Items": [["Name": "Movies", "ItemId": "abc", "Id": 7,
                                                                       "LibraryOptions": ["A": 1]] as [String: Any]]])
        XCTAssertEqual(E.options(from: q, itemId: "abc", name: "Movies", kind: .emby)?.id, "7")
        let av = try JSONSerialization.data(withJSONObject: ["TypeOptions": [["Type": "Movie",
            "MetadataFetchers": [["Name": "TheMovieDb", "DefaultEnabled": true]], "ImageFetchers": []] as [String: Any]]])
        XCTAssertEqual(E.decodeAvailable(av).first?.metadata, [AvailableFetcher(name: "TheMovieDb", defaultEnabled: true)])
        let req = E.save(id: "abc", options: ["A": 1])
        XCTAssertEqual(req.path, "/Library/VirtualFolders/LibraryOptions")
        XCTAssertEqual(E.availablePath("movies"), "/Libraries/AvailableOptions?isNewLibrary=false&libraryContentType=movies")
    }
}

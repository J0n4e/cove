import XCTest
@testable import Cove

/// Sync can use an existing subtitle as the reference (owner); Bazarr reports those files under another mount.
final class BazarrSyncRefTests: XCTestCase {
    private let movie = "/movies/1408.(2007)/1408.(2007).Bluray-1080p.mkv"
    private let syncing = "/movies/1408.(2007)/1408.(2007).Bluray-1080p.en.srt"
    private func refs() -> [BazarrSyncReference] {
        [.init(kind: .audio, value: "a:0", label: "Audio: English (a:0)"),
         .init(kind: .embeddedSubtitle, value: "s:0", label: "Embedded subtitle: English (s:0)"),
         .init(kind: .embeddedSubtitle, value: "s:2", label: "Embedded subtitle: Romanian (s:2)"),
         .init(kind: .externalSubtitle, value: "/media/filme/1408.(2007)/1408.(2007).Bluray-1080p.ro.srt", label: "Subtitle file: ro"),
         .init(kind: .externalSubtitle, value: "/media/filme/1408.(2007)/1408.(2007).Bluray-1080p.en.srt", label: "Subtitle file: en"),
         .init(kind: .externalSubtitle, value: "/media/filme/Mortal.Engines.(2018)/Mortal.Engines.en.srt", label: "Subtitle file: other film")]
    }

    func testOwnFolderFilesKeptDespiteOtherMount() {
        let u = BazarrSyncRefs.usable(refs(), syncing: syncing, mediaPath: movie)
        XCTAssertTrue(u.contains { $0.value.hasSuffix("1408.(2007).Bluray-1080p.ro.srt") })
        XCTAssertFalse(u.contains { $0.value.contains("Mortal.Engines") })            // another film's file
        XCTAssertFalse(u.contains { $0.value.hasSuffix("Bluray-1080p.en.srt") })     // the file being synced
        XCTAssertEqual(u.filter { $0.kind != .externalSubtitle }.count, 3)
    }

    func testDefaultPrefersEmbeddedSameLanguage() {
        let u = BazarrSyncRefs.usable(refs(), syncing: syncing, mediaPath: movie)
        XCTAssertEqual(BazarrSyncRefs.defaultChoice(u, language: "Romanian"), "s:2")
        XCTAssertEqual(BazarrSyncRefs.defaultChoice(u, language: "German"), "s:0")
    }

    func testDefaultFallsBackToFileThenAudio() {
        let files = refs().filter { $0.kind != .embeddedSubtitle }
        let u = BazarrSyncRefs.usable(files, syncing: syncing, mediaPath: movie)
        XCTAssertTrue(BazarrSyncRefs.defaultChoice(u, language: "English").hasSuffix(".ro.srt"))
        XCTAssertEqual(BazarrSyncRefs.defaultChoice(refs().filter { $0.kind == .audio }, language: "English"), "")
    }

    func testFolderName() {
        XCTAssertTrue(BazarrPaths.sameFolderName("/media/filme/A (1)/x.srt", "/movies/A (1)/x.mkv"))
        XCTAssertFalse(BazarrPaths.sameFolderName("/media/filme/B/x.srt", "/movies/A/x.mkv"))
        XCTAssertFalse(BazarrPaths.sameFolderName("x.srt", "x.mkv"))
    }
}

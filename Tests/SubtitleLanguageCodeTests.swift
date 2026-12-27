import XCTest
@testable import Cove

final class SubtitleLanguageCodeTests: XCTestCase {
    typealias L = SubtitleLanguageCode
    private let video = "/movies/The.Golden.Glove.(2019)/The.Golden.Glove.(2019).Bluray-720p.DON.[imdb-tt7670212].mkv"

    private func sub(_ end: String, _ code2: String = "ro", _ code3: String = "ron", name: String = "Romanian",
                     forced: Bool = false, hi: Bool = false) -> BazarrSubtitle {
        BazarrSubtitle(name: name, code2: code2, code3: code3,
                       path: "/movies/The.Golden.Glove.(2019)/The.Golden.Glove.(2019).Bluray-720p.DON.[imdb-tt7670212]" + end,
                       forced: forced, hi: hi, fileSize: nil, embeddedTrackId: nil)
    }

    func testWhichNamesSayTheLanguage() {
        XCTAssertFalse(L.named(sub(".srt"), mediaPath: video))
        XCTAssertFalse(L.named(sub(".forced.srt", forced: true), mediaPath: video))
        for e in [".ro.srt", ".rum.srt", ".ron.srt", ".RO.srt", ".ro.hi.srt", ".Romanian.srt"] {
            XCTAssertTrue(L.named(sub(e), mediaPath: video), e)
        }
        XCTAssertTrue(L.named(sub(".pt-BR.srt", "pt-BR", "pob", name: "Portuguese (Brazil)"), mediaPath: video))
    }

    func testOfferedOnlyWithoutANamedFileOfThatLanguage() {
        let plain = sub(".srt"), en = sub(".en.srt", "en", "eng", name: "English")
        XCTAssertTrue(L.canAdd(plain, in: [plain, en], mediaPath: video))
        // The named file would be replaced
        XCTAssertFalse(L.canAdd(plain, in: [plain, sub(".ro.srt")], mediaPath: video))
        // A forced one is another file
        XCTAssertTrue(L.canAdd(plain, in: [plain, sub(".ro.forced.srt", forced: true)], mediaPath: video))
        XCTAssertFalse(L.canAdd(sub(".ro.srt"), in: [sub(".ro.srt")], mediaPath: video))
        XCTAssertFalse(L.canAdd(sub(".ass"), in: [sub(".ass")], mediaPath: video))
        // Another film's file is never touched
        var other = plain
        other.path = "/movies/Other/Other.srt"
        XCTAssertFalse(L.canAdd(other, in: [other], mediaPath: video))
    }

    private func srt(_ lines: [String]) -> String {
        lines.enumerated().map { "\($0.offset + 1)\n00:00:\(10 + $0.offset),000 --> 00:00:\(10 + $0.offset),900\n\($0.element)\n" }.joined(separator: "\n")
    }

    func testTheOldFileGoesOnlyWhenNothingIsMissing() {
        let old = srt((0..<40).map { "Linia \($0) și încă ceva" })
        XCTAssertEqual(L.check(old: old, new: old.replacingOccurrences(of: "\n", with: "\r\n")), .same)
        XCTAssertEqual(L.check(old: old, new: old.replacingOccurrences(of: "Linia 3 ", with: "Linia 3, ")), .changed)
        XCTAssertEqual(L.check(old: old, new: srt((0..<30).map { "Linia \($0) și încă ceva" })), .damaged)
        XCTAssertEqual(L.check(old: old, new: old.replacingOccurrences(of: "ș", with: "\u{FFFD}")), .damaged)
        XCTAssertEqual(L.check(old: old, new: ""), .damaged)
    }
}
